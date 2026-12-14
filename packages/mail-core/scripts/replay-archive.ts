// Run in a separate Node process by the MailClient contract test.
import assert from 'node:assert/strict';
import { mock } from 'node:test';

import * as Effect from 'effect/Effect';

import type { MailboxDocument } from '../src/mailbox-document.ts';

import trace from '../../../native/mail-client/Tests/Fixtures/archive-v1.json' with { type: 'json' };
import { gmailAction } from '../src/gmail-actions.ts';
import { createInboxStore } from '../src/inbox-store.ts';
import {
  decodeCache,
  decodeDocument,
  encodeDocument,
} from '../src/mailbox-document.ts';
import { createSyntheticGmail } from '../src/testing/gmail-mailbox.ts';

assert.equal(trace.version, 1);
const { target } = trace;

function mailbox(connection: string, replies: readonly string[]) {
  const address = `${trace.account}.${connection}@example.invalid`;
  const gmail = createSyntheticGmail({ address, messages: trace.messages });
  let cacheOnly = false;
  let effects = 0;
  const inInbox = () => gmail.labelsOf(target).includes('INBOX');
  const open = () =>
    createInboxStore(
      {
        ...gmail.native,
        openMailbox: async () => ({
          ...(await Effect.runPromise(
            decodeCache(await gmail.native.openMailbox()),
          )),
          ...(cacheOnly ? { availability: 'retry' } : {}),
        }),
        gmailModify: async (change, owner) => {
          assert.equal(change.message, target);
          const reply = replies[gmail.modifies.length];
          if (reply === 'offline') {
            gmail.failModify({ code: 'unavailable' });
          } else if (reply === 'lost') {
            gmail.failModify({ lost: true });
          } else {
            assert.equal(reply, 'ok');
          }
          const before = inInbox();
          try {
            return await gmail.native.gmailModify(change, owner);
          } finally {
            if (before !== inInbox()) {
              effects += 1;
            }
          }
        },
      },
      { connection },
    );

  let inbox = open();
  const ready = () => {
    const state = inbox.getSnapshot();
    assert.equal(state.kind, 'ready');
    return state;
  };
  const apply = async (command: string) => {
    switch (command) {
      case 'archive': {
        const message = ready().messages.find(({ id }) => id === target);
        assert.ok(message);
        await inbox.organize(message, gmailAction.archive);
        break;
      }
      case 'undo': {
        await inbox.undo();
        break;
      }
      case 'restart': {
        const revision = gmail.commits.length;
        cacheOnly = true;
        inbox = open();
        await inbox.load();
        assert.equal(gmail.commits.length, revision);
        break;
      }
      case 'reconnect': {
        cacheOnly = false;
        await inbox.load();
        break;
      }
      default: {
        assert.fail('Unknown pilot command');
      }
    }
  };
  const checkOwnerRoundTrip = async (saved: MailboxDocument) => {
    const owner = {
      account: trace.account,
      connection,
      profile: 'personal',
      epoch: '1',
    };
    const entries = saved.pending ?? [];
    const pending = entries.map((item) => ({ ...item, owner }));
    const encoded = await Effect.runPromise(
      encodeDocument({ ...saved, pending }),
    );
    const restored = await Effect.runPromise(decodeDocument(encoded));
    assert.deepEqual(restored.pending, pending);
    return entries;
  };
  let revision = 0;
  let queue = '[]';
  let inspected = 0;
  const observe = async () => {
    const cache = await Effect.runPromise(
      decodeCache(await gmail.native.openCachedMailbox()),
    );
    assert.equal(cache.address, address);
    assert.equal(cache.revision, gmail.commits.length);
    const saved = await Effect.runPromise(decodeDocument(cache.document));
    const entries = await checkOwnerRoundTrip(saved);
    // Exclude backfill, history and freshness writes from the action revision.
    for (const commit of gmail.commits.slice(inspected)) {
      const document = await Effect.runPromise(decodeDocument(commit));
      const next = JSON.stringify(document.pending ?? []);
      if (next !== queue) {
        revision += 1;
      }
      queue = next;
    }
    inspected = gmail.commits.length;
    const pending = entries.map(({ action, attempts, message }) => {
      assert.equal(message.id, target);
      return { action: action.kind, at: attempts?.at(-1)?.at };
    });
    const state = ready();
    assert.equal(state.pending, pending.length);
    assert.equal(
      state.sync,
      cacheOnly || pending.length > 0 ? 'retry' : 'current',
    );
    return {
      visible: state.messages.some(({ id }) => id === target),
      stored: saved.messages.some(({ id }) => id === target),
      provider: inInbox(),
      pending,
      revision,
      requests: gmail.modifies.length,
      effects,
    };
  };
  return { apply, observe, load: inbox.load };
}

async function replay() {
  const results = [];
  let now = trace.start;
  mock.method(Date, 'now', () => now);
  for (const scenario of trace.cases) {
    now = trace.start;
    const client = mailbox(scenario.connection, scenario.replies);
    await client.load();
    for (const { command } of scenario.steps) {
      await client.apply(command);
      results.push(await client.observe());
      now += 1000;
    }
  }
  process.stdout.write(JSON.stringify(results));
}

// oxlint-disable-next-line node/no-top-level-await -- Swift launches this ESM script directly. A rejected replay must fail the process.
await replay();
