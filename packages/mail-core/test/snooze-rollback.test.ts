import * as Schema from 'effect/Schema';

import { createImapInbox } from '../src/imap-inbox.ts';
import { createInboxStore } from '../src/inbox-store.ts';
import { createSyntheticGmail } from '../src/testing/gmail-mailbox.ts';
import { createSyntheticGraph } from '../src/testing/graph-mailbox.ts';
import { createSyntheticImap } from '../src/testing/imap-mailbox.ts';

// Written by the Swift apps. This client does not read them.
const answered = '"snoozesAnswered":[{"change":"snooze-1","ended":true}]';
const arrived =
  '"gmailArrivals":[{"message":"a1","thread":"t1","history":"18446744073709551615"}]';

const decodeCache = Schema.decodeUnknownPromise(
  Schema.StructWithRest(
    Schema.Struct({ document: Schema.NullOr(Schema.String) }),
    [Schema.Record(Schema.String, Schema.Unknown)],
  ),
);

// A mailbox whose saved document a Swift app wrote last, and the documents saved after that.
const savedBySwift = (
  native: {
    openMailbox: () => Promise<unknown>;
    commitMailbox: (...args: never[]) => Promise<unknown>;
  },
  fields: string,
) => {
  const { openMailbox, commitMailbox } = native;
  const saved: string[] = [];
  native.openMailbox = async () => {
    const cache = await decodeCache(await openMailbox());
    return saved.length > 0 || cache.document === null
      ? cache
      : { ...cache, document: cache.document.replace('{', `{${fields},`) };
  };
  native.commitMailbox = (...args) => {
    saved.push(args[2]!);
    return commitMailbox(...args);
  };
  return saved;
};

describe('opening a mailbox that a Swift app saved', () => {
  it('keeps what ended a Snooze in Gmail through new mail and a new listing', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 2 });
    await createInboxStore(gmail.native).load();
    const saved = savedBySwift(gmail.native, `${answered},${arrived}`);
    gmail.deliver({ subject: 'Reply' });
    await createInboxStore(gmail.native).load();
    expect(saved.at(-1)).toContain(answered);
    expect(saved.at(-1)).toContain(arrived);
    gmail.expireHistory();
    gmail.deliver({ subject: 'Later' });
    await createInboxStore(gmail.native).load();
    expect(saved.at(-1)).toContain(answered);
    expect(saved.at(-1)).toContain(arrived);
  });

  it('keeps what ended a Snooze in Microsoft mail through new mail and a new listing', async () => {
    expect.hasAssertions();
    const graph = createSyntheticGraph({ messages: 2 });
    const open = () =>
      createInboxStore(graph.native, { provider: 'microsoft-graph' });
    await open().load();
    const saved = savedBySwift(graph.native, answered);
    graph.deliver({ subject: 'Reply' });
    await open().load();
    expect(saved.at(-1)).toContain(answered);
    graph.expireDelta();
    await open().load();
    expect(saved.at(-1)).toContain(answered);
  });

  it('keeps what ended a Snooze in IMAP mail through new mail', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    await createImapInbox(imap.native).load();
    const saved = savedBySwift(imap.native, answered);
    imap.deliver('INBOX', { subject: 'Reply' });
    await createImapInbox(imap.native).load();
    expect(saved.at(-1)).toContain(answered);
  });
});
