import * as Schema from 'effect/Schema';

import type { NativeGmailMailbox } from '../src/inbox-store.ts';

import { gmailAction } from '../src/gmail-actions.ts';
import { createImapInbox } from '../src/imap-inbox.ts';
import { createInboxStore } from '../src/inbox-store.ts';
import { createSyntheticGmail } from '../src/testing/gmail-mailbox.ts';
import { createSyntheticGraph } from '../src/testing/graph-mailbox.ts';
import { createSyntheticImap } from '../src/testing/imap-mailbox.ts';
import { first, present, ready } from './expectations.ts';

const Fields = Schema.Record(Schema.String, Schema.Unknown);
const decodeFields = Schema.decodeUnknownSync(Fields);
const Document = Schema.fromJsonString(
  Schema.StructWithRest(
    Schema.Struct({ pending: Schema.optionalKey(Schema.Array(Fields)) }),
    [Fields],
  ),
);
const decodeCache = Schema.decodeUnknownSync(
  Schema.Struct({
    address: Schema.String,
    generation: Schema.String,
    revision: Schema.Finite,
    document: Document,
  }),
);
const encode = Schema.encodeSync(Document);

// What only the Swift apps save in a mailbox's document, and a field that a later one could add.
const swiftFields = {
  transfers: [{ id: 'move-1', attempts: 1, mark: { history: '7' } }],
  rules: { handled: ['m1'], waiting: [], imports: [], later: 'kept' },
  previews: { m1: 'What the reader shows' },
  endings: ['commit-1'],
  snoozesAnswered: [{ change: 'snooze-1', ended: true }],
  snoozedMail: [{ id: 'm3' }],
  leavingMail: [{ id: 'm4' }],
  unplacedMail: [{ id: 'm5' }],
  historyAhead: true,
  gmailArrivals: [{ message: 'm1', history: '18446744073709551615' }],
  laterField: { nested: [1, null] },
};
// What only they save with a queued change.
const swiftChange = { claims: ['claim-1'], laterField: { nested: [1, null] } };

// A Swift app saved the mailbox last. Returns what the document holds after that.
const savedBySwift = async (
  native: Pick<NativeGmailMailbox, 'commitMailbox' | 'openMailbox'>,
  change: Readonly<Record<string, unknown>> = swiftChange,
) => {
  const cache = decodeCache(await native.openMailbox());
  const { pending = [], ...document } = cache.document;
  await native.commitMailbox(
    cache,
    cache.revision,
    encode({
      ...document,
      ...swiftFields,
      // Neither outlasts this client, which does not note what the person does with waiting mail.
      rules: {
        ...swiftFields.rules,
        waiting: [{ message: { id: 'm2' } }],
        began: '2026-01-01T00:00:00Z',
        relisting: 'default',
        listed: { m2: '1' },
      },
      pending: pending.map((item) => ({ ...item, ...change })),
    }),
  );
  return async () => {
    const { document: saved } = decodeCache(await native.openMailbox());
    return saved;
  };
};

describe('a mailbox that a Swift app saved', () => {
  it('keeps what only the Swift apps know of Gmail', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 2 });
    const inbox = createInboxStore(gmail.native);
    await inbox.load();
    gmail.failModify({ code: 'unavailable' }, { code: 'unavailable' });
    await inbox.organize(
      first(ready(inbox.getSnapshot()).messages),
      gmailAction.archive,
    );
    const saved = await savedBySwift(gmail.native);

    // Another attempt to send the change is saved with it.
    await createInboxStore(gmail.native).load();
    const waiting = await saved();
    expect(waiting).toMatchObject(swiftFields);
    expect(waiting.pending).toMatchObject([
      { ...swiftChange, attempts: [{}, {}] },
    ]);

    // The change is sent, and the mailbox is listed again.
    gmail.expireHistory();
    gmail.deliver({ subject: 'Later' });
    await createInboxStore(gmail.native).load();
    const listed = await saved();
    expect(listed).toMatchObject({ ...swiftFields, pending: [] });
    expect(listed.rules).toStrictEqual(swiftFields.rules);
    expect(JSON.stringify(listed.messages)).toContain('Later');
  });

  it('keeps what only the Swift apps know of Microsoft mail', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 2 });
    const open = () =>
      createInboxStore(graph.native, { provider: 'microsoft-graph' });
    await open().load();
    const saved = await savedBySwift(graph.native);

    graph.deliver({ subject: 'Later' });
    await open().load();
    const received = await saved();
    expect(received).toMatchObject(swiftFields);
    expect(JSON.stringify(received.messages)).toContain('Later');

    graph.expireDelta();
    await open().load();
    await expect(saved()).resolves.toMatchObject(swiftFields);
  });

  it('keeps what only the Swift apps know of IMAP mail', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.addFolder('Projects');
    imap.deliver('INBOX', { subject: 'Hello' });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    imap.server.failure = 'offline';
    await inbox.organize(first(ready(inbox.getSnapshot()).messages), {
      kind: 'move',
      destination: 'Projects',
    });
    inbox.forget();
    const waiting = decodeCache(await imap.native.openMailbox()).document;
    // The Swift app was interrupted in the move, so it waits for the person. The message moved
    // before, and no Message-ID names its Thread.
    const interrupted = {
      ...swiftChange,
      attempts: 1,
      folderRole: 'junk',
      message: {
        ...decodeFields(present(waiting.pending, 'the move')[0]?.message),
        thread: '1.3.INBOX',
      },
    };
    const saved = await savedBySwift(imap.native, interrupted);

    imap.server.failure = undefined;
    imap.deliver('INBOX', { subject: 'Later' });
    await createImapInbox(imap.native).load();
    const document = await saved();
    expect(document).toMatchObject(swiftFields);
    expect(document.pending).toMatchObject([interrupted]);
    expect(JSON.stringify(document.mailboxes)).toContain('Later');
  });

  it('keeps the earlier IMAP histories that the Swift apps still read, and notes a partial listing', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Hello' });
    await createImapInbox(imap.native).load();
    const cache = decodeCache(await imap.native.openMailbox());
    const unopened = [
      { folder: 'INBOX', segments: [{ name: 'earlier', count: 1 }] },
    ];
    await imap.native.commitMailbox(
      cache,
      cache.revision,
      encode({ ...cache.document, history: [], listsAll: true, unopened }),
    );
    imap.segments.set('earlier', '[]');

    const inbox = createImapInbox({
      ...imap.native,
      imapListFolders: async (...request) => ({
        ...decodeFields(await imap.native.imapListFolders(...request)),
        skippable: ['Shared/%'],
      }),
    });
    await inbox.load();
    await vi.waitFor(() => {
      expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
    });
    const { document } = decodeCache(await imap.native.openMailbox());
    expect(document).toMatchObject({ listsAll: false, unopened });
    expect(imap.segments.size).toBeGreaterThan(1);
    expect(imap.segments.get('earlier')).toBe('[]');
  });
});
