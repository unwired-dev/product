// Driven by native/private-inbox/integration/upgrade.zsh with two signed StorageHost builds.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { createInterface } from 'node:readline';
import { test } from 'node:test';

import * as Effect from 'effect/Effect';
import * as Schema from 'effect/Schema';

import { createDrafts } from '../src/drafts.ts';
import { decodeDocument, encodeDocument } from '../src/mailbox-document.ts';
import { outgoingMessage } from '../src/outgoing-message.ts';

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

const inbox = {
  version: 1,
  checkpoint: { kind: 'current', historyId: '23' },
  messages: [
    {
      id: '101',
      threadId: '2',
      labels: ['INBOX'],
      sender: 'Synthetic',
      address,
      subject: 'Offline',
      preview: '',
      unread: true,
      receivedAt: '2026-01-01T00:00:00Z',
    },
  ],
};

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
    child.stdin.end('exit\n');
    const [code] = await done;
    assert.equal(code, 0, mode);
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
      mailboxRevision: 0,
      mailbox: await Effect.runPromise(encodeDocument(inbox)),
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
    const mailbox = await Effect.runPromise(
      decodeDocument(opened.mailbox.document),
    );
    assert.deepEqual(mailbox, await parse(latest.mailbox.document));
    assert.equal(mailbox.pending[0].action.kind, 'archive');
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
          const reply = await commit({
            ...edit,
            expected,
            mailboxRevision: opened.mailbox.revision,
            mailbox: await Effect.runPromise(
              encodeDocument({ ...mailbox, notificationHistoryId: '23' }),
            ),
          });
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
    return saved;
  });
  await launch(id, 'verify', async (opened) => {
    assert.deepEqual(opened.drafts, result);
    assert.equal(opened.mailbox.revision, 3);
    const mailbox = await parse(opened.mailbox.document);
    assert.equal(mailbox.notificationHistoryId, '23');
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
