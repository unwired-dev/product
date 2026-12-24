// Driven by native/private-inbox/integration/upgrade.zsh with two signed StorageHost builds.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { createInterface } from 'node:readline';
import { test } from 'node:test';

import { createDrafts } from '@private-email/mail-core/drafts';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { outgoingMessage } from '@private-email/mail-core/outgoing-message';
import * as Schema from 'effect/Schema';

const parse = Schema.decodeUnknownPromise(Schema.UnknownFromJsonString);
const bridge = './BRIDGE.app/Contents/MacOS/StorageHost';
const swift = './SWIFT_CLIENT.app/Contents/MacOS/StorageHost';
const owner = 'synthetic-account';
const address = 'from@example.invalid';
const bytes = 'Synthetic attachment';
const file = {
  id: 'asset001',
  name: 'file.txt',
  type: 'text/plain',
  state: 'complete',
  size: bytes.length,
  digest: createHash('sha256').update(bytes).digest('hex'),
};

function seed(connection) {
  const draft = {
    id: 'draft',
    connection,
    from: address,
    subject: 'Original',
    updatedAt: 1,
    to: [{ address: 'to@example.invalid' }],
    cc: [],
    bcc: [],
    body: [{ kind: 'paragraph', spans: [{ text: 'Offline' }] }],
    attachments: [file],
  };
  const outbox = ['handoff', 'uncertain', 'queued'].map((id, index) => {
    const frozen = { ...draft, id };
    return {
      id,
      draft: frozen,
      epoch: 'epoch',
      claim: 'held',
      message: outgoingMessage(frozen, { date: 0, boundary: `unwired${id}` }),
      state: ['sending', 'unknown', 'queued'][index],
      sendAt: index === 2 ? 4_102_444_800_000 : 1,
    };
  });
  return {
    version: 1,
    drafts: [draft],
    outbox,
    synced: [{ id: 'deleted', version: 7, draft: null, updatedAt: 12 }],
  };
}

const offline = {
  id: '101',
  threadId: '2',
  labels: ['INBOX'],
  sender: 'Synthetic',
  address,
  subject: 'Offline',
  preview: '',
  unread: true,
  receivedAt: '2026-01-01T00:00:00Z',
};
// The mailbox with an automatic read that the person then also asked for in the Swift client.
const inbox = (connection) => ({
  version: 1,
  checkpoint: { kind: 'current', historyId: '23' },
  messages: [offline],
  pending: [
    {
      owner: { account: owner, connection, profile: 'default', epoch: 'epoch' },
      id: '00000000-0000-4000-8000-000000000001',
      attempts: [],
      quiet: true,
      claimed: true,
      action: { kind: 'read', add: [], remove: ['UNREAD'] },
      message: offline,
    },
  ],
});

async function run(binary, id, mode) {
  const child = spawn(binary, [id, mode], {
    stdio: 'inherit',
    timeout: 15_000,
  });
  const [code] = await once(child, 'close');
  assert.equal(code, 0, mode);
}

async function launch(id, mode, action) {
  const binary = mode === 'seed' || mode === 'rollback' ? bridge : swift;
  const child = spawn(binary, [id, mode], {
    stdio: ['pipe', 'pipe', 'inherit'],
    timeout: 30_000,
  });
  const done = once(child, 'close');
  const lines = createInterface({ input: child.stdout })[
    Symbol.asyncIterator
  ]();
  const read = async () => {
    const line = await lines.next();
    assert.equal(line.done, false, mode);
    return parse(line.value);
  };
  try {
    const opened = await read();
    await run(binary === bridge ? swift : bridge, id, 'blocked');
    return await action(opened, async (commit) => {
      child.stdin.write(`${JSON.stringify(commit)}\n`);
      return read();
    });
  } finally {
    child.stdin.end(binary === swift ? 'exit\n' : undefined);
    const [code] = await done;
    assert.equal(code, 0, mode);
  }
}

// Save an uncertain response through the maintained Inbox writer. No provider is contacted.
const response = {
  uid: 'meeting',
  sequence: 1,
  kind: 'unknown',
  choice: 'accepted',
  boundary: 'example',
};

async function updateMailbox(opened, commit) {
  const store = createInboxStore(
    {
      openMailbox: async () => opened.mailbox,
      retainMessageBodies: async () => undefined,
      commitMailbox: async (scope, expected, document) => {
        assert.equal(scope.generation, opened.mailbox.generation);
        const reply = await commit({ expected, document });
        return reply.mailbox;
      },
    },
    { connection: opened.connection },
  );
  try {
    await store.showSaved();
    const state = store.getSnapshot();
    assert.equal(state.kind, 'ready');
    assert.equal(state.pending, 2);
    assert.deepEqual(state.messages, []);
    assert.equal(await store.recordResponse(response, response), true);
  } finally {
    store.forget();
  }
}

async function journey(id) {
  const original = await launch(id, 'seed', async (opened, commit) => {
    assert.equal(opened.drafts.revision, 0);
    const document = seed(opened.connection);
    await commit({
      expected: 0,
      document: JSON.stringify(document),
      keep: [file.id],
    });
    await commit({
      expected: 0,
      document: JSON.stringify(inbox(opened.connection)),
    });
    return document;
  });
  const latest = await launch(id, 'upgrade', (opened) => opened);
  const updated = await parse(latest.drafts.document);
  assert.equal(latest.drafts.revision, 3);
  assert.equal(updated.drafts[0].subject, 'Swift');
  assert.deepEqual(updated.synced, original.synced);
  assert.deepEqual(
    updated.outbox,
    original.outbox.map((entry) =>
      entry.state === 'sending' ? { ...entry, state: 'unknown' } : entry,
    ),
  );
  const result = await launch(id, 'rollback', async (opened, commit) => {
    assert.deepEqual(opened.drafts, latest.drafts);
    assert.equal(opened.mailbox.revision, 2);
    assert.equal(opened.mailbox.document, latest.mailbox.document);
    const snapshot = {
      kind: 'connected',
      productAccountId: owner,
      signInProvider: 'google',
      mailboxes: JSON.stringify([
        { id: opened.connection, address, state: 'connected' },
      ]),
    };
    let saved = undefined;
    const store = createDrafts(
      {
        openDrafts: async () => opened.drafts,
        openComposerRecovery: async () => ({ owner, records: [] }),
        commitDrafts: async (account, expected, edit) => {
          assert.equal(account, owner);
          const reply = await commit({ ...edit, expected });
          saved = reply.drafts;
          return saved;
        },
      },
      {
        subscribe: () => () => undefined,
        getSnapshot: () => ({ snapshot, busy: false, failed: false }),
      },
    );
    await store.load();
    assert.deepEqual(store.getOutbox(), updated.outbox);
    const [draft] = store.getSnapshot().drafts;
    await store.update({ ...draft, subject: 'Rollback' }, draft);
    assert.equal(saved.revision, 4);
    const rolledBack = await parse(saved.document);
    assert.deepEqual(rolledBack.outbox, updated.outbox);
    assert.deepEqual(rolledBack.synced, original.synced);
    await updateMailbox(opened, commit);
    return saved;
  });
  await launch(id, 'verify', async (opened) => {
    assert.deepEqual(opened.drafts, result);
    assert.equal(opened.mailbox.revision, 3);
    const mailbox = await parse(opened.mailbox.document);
    const prior = await parse(latest.mailbox.document);
    assert.equal(prior.pending[0].claimed, true);
    assert.equal(prior.pending[1].action.kind, 'archive');
    assert.deepEqual(mailbox, { ...prior, responses: [response] });
  });
}

for (const damage of ['new-schema', 'new-mailbox', 'lose-key']) {
  test(`Signed upgrade, rollback, reopen, contention and refusal (${damage})`, async () => {
    const id = randomUUID();
    try {
      await journey(id);
      await run(bridge, id, 'deployment');
      await run(swift, id, 'deployment');
      await run(swift, id, damage);
      const failure = damage === 'lose-key' ? 'missing' : 'future';
      await run(bridge, id, failure);
      await run(swift, id, failure);
    } finally {
      await run(bridge, id, 'cleanup');
    }
  });
}

for (const binary of [bridge, swift]) {
  test(`Only acknowledged removal resumes without a key (${binary})`, async () => {
    const id = randomUUID();
    try {
      await journey(id);
      await run(bridge, id, 'pending');
      await run(binary, id, 'missing');
      await run(bridge, id, 'acknowledge');
      await run(binary, id, 'deployment');
      await run(binary, id, 'resume');
    } finally {
      await run(bridge, id, 'cleanup');
    }
  });
}
