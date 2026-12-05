import * as Schema from 'effect/Schema';

import type { ImapInboxState, ImapMessage } from '../src/imap-inbox.ts';

import { createImapInbox } from '../src/imap-inbox.ts';
import { createSyntheticImap } from '../src/testing/imap-mailbox.ts';

type Imap = ReturnType<typeof createSyntheticImap>;
type Inbox = ReturnType<typeof createImapInbox>;

const decodeSegment = Schema.decodeUnknownSync(
  Schema.fromJsonString(
    Schema.Array(
      Schema.Struct({
        folder: Schema.String,
        subject: Schema.String,
        recipients: Schema.optionalKey(Schema.Array(Schema.String)),
      }),
    ),
  ),
);

const recipients = [
  'maya@example.invalid',
  'ben@example.invalid',
  'MAYA@example.invalid',
  'not an address',
  'secret@example.invalid',
];
const kept = [
  'maya@example.invalid',
  'ben@example.invalid',
  'secret@example.invalid',
];

const createServer = (sentRoles = ['sent']) => {
  const imap = createSyntheticImap();
  imap.addFolder('Sent', sentRoles);
  imap.addFolder('Archive', ['archive']);
  return imap;
};
const first = <T>(items: readonly T[]) => {
  const [item] = items;
  if (item === undefined) {
    throw new Error('Expected an item');
  }
  return item;
};
const ready = (state: ImapInboxState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected a ready IMAP Inbox, received ${state.kind}`);
  }
  return state;
};
const found = async (inbox: Inbox, query: string) => {
  const page = await inbox.searchGmail(query);
  if (page.kind !== 'found') {
    throw new Error(`Expected search results, received ${page.reason}`);
  }
  return page.messages;
};
// The recipients every saved history row keeps, with its folder, so no row hides another.
const saved = (imap: Imap) =>
  [...imap.segments.values()].flatMap((text) =>
    decodeSegment(text).map(({ folder, subject, recipients: to }) => [
      `${folder}/${subject}`,
      to,
    ]),
  );
// The recipients each listed message keeps, by subject.
const bySubject = (
  messages: ReadonlyArray<Pick<ImapMessage, 'subject' | 'recipients'>>,
) => new Map(messages.map((message) => [message.subject, message.recipients]));
const listed = (inbox: Inbox, folder: string) => {
  const view = inbox.folder(folder);
  if (view.kind !== 'ready') {
    throw new Error(`Expected a ready folder, received ${view.kind}`);
  }
  return view.messages;
};
const opened = async (imap: Imap, ...folders: readonly string[]) => {
  const inbox = createImapInbox(imap.native);
  await inbox.load();
  for (const folder of folders) {
    await inbox.openFolder(folder);
  }
  return inbox;
};
const downloaded = async (imap: Imap, inbox: Inbox) => {
  await vi.waitFor(() => {
    expect(ready(inbox.getSnapshot()).history?.complete).toBe(true);
  });
  return bySubject(
    [...imap.segments.values()].flatMap((text) => decodeSegment(text)),
  );
};

describe('the recipients IMAP mail keeps on the device', () => {
  it('keeps To, Cc and Bcc of the Sent folder only, through arrivals, search and relaunch', async () => {
    expect.hasAssertions();
    const imap = createServer();
    imap.deliver('INBOX', { subject: 'Plan received', recipients });
    imap.deliver('Archive', { subject: 'Plan filed', recipients });
    imap.deliver('Sent', { subject: 'Plan sent', recipients });
    imap.deliver('Sent', { subject: 'Plan to nobody' });
    const inbox = await opened(imap, 'Sent', 'Archive');
    expect(bySubject(ready(inbox.getSnapshot()).messages)).toStrictEqual(
      new Map([['Plan received', undefined]]),
    );
    expect(bySubject(listed(inbox, 'Archive'))).toStrictEqual(
      new Map([['Plan filed', undefined]]),
    );
    imap.deliver('Sent', { subject: 'Plan later', recipients });
    await inbox.openFolder('Sent');
    const sent = new Map<string, readonly string[]>([
      ['Plan later', kept],
      ['Plan to nobody', []],
      ['Plan sent', kept],
    ]);
    expect(bySubject(listed(inbox, 'Sent'))).toStrictEqual(sent);
    expect(bySubject(await found(inbox, 'Plan'))).toStrictEqual(
      new Map([
        ...sent,
        ['Plan received', undefined],
        ['Plan filed', undefined],
      ]),
    );
    const relaunched = createImapInbox(imap.native);
    await relaunched.load();
    expect(bySubject(listed(relaunched, 'Sent'))).toStrictEqual(sent);
  });

  it('keeps them in the Sent folder’s downloaded history only', async () => {
    expect.hasAssertions();
    const imap = createServer();
    imap.deliver('INBOX', { subject: 'Received', recipients });
    imap.deliver('Sent', { subject: 'Sent', recipients });
    const inbox = await opened(imap);
    await expect(downloaded(imap, inbox)).resolves.toStrictEqual(
      new Map([
        ['Received', undefined],
        ['Sent', kept],
      ]),
    );
  });

  it('keeps none of a message moved out of Sent, also in the notice that can undo the move', async () => {
    expect.hasAssertions();
    const imap = createServer();
    imap.deliver('Sent', { subject: 'Sent', recipients });
    const inbox = await opened(imap, 'Sent');
    await inbox.organize(first(listed(inbox, 'Sent')), {
      kind: 'move',
      destination: 'Archive',
    });
    await inbox.openFolder('Archive');
    expect(listed(inbox, 'Sent')).toStrictEqual([]);
    expect(bySubject(listed(inbox, 'Archive'))).toStrictEqual(
      new Map([['Sent', undefined]]),
    );
    expect(imap.cache.document).not.toContain('secret@example.invalid');
    await inbox.undo();
    await inbox.openFolder('Sent');
    expect(bySubject(listed(inbox, 'Sent'))).toStrictEqual(
      new Map([['Sent', kept]]),
    );
  });

  it.each([
    ['no folder is marked Sent', []],
    ['the Sent folder also holds all mail', ['sent', 'all']],
  ])('keeps none while %s', async (_, roles) => {
    expect.hasAssertions();
    const imap = createServer(roles);
    imap.deliver('Sent', { subject: 'Sent', recipients });
    const inbox = await opened(imap, 'Sent');
    expect(bySubject(listed(inbox, 'Sent'))).toStrictEqual(
      new Map([['Sent', undefined]]),
    );
  });

  it('keeps none while two folders are marked Sent', async () => {
    expect.hasAssertions();
    const imap = createServer();
    imap.addFolder('Outgoing', ['sent']);
    imap.deliver('Sent', { subject: 'Sent', recipients });
    const inbox = await opened(imap, 'Sent');
    expect(bySubject(listed(inbox, 'Sent'))).toStrictEqual(
      new Map([['Sent', undefined]]),
    );
  });

  it('keeps none of mail read after the server stops marking the folder', async () => {
    expect.hasAssertions();
    const imap = createServer();
    imap.deliver('Sent', { subject: 'Before', recipients });
    const inbox = await opened(imap, 'Sent');
    // The same folder, at its UIDVALIDITY and UIDs, without its role.
    imap.addFolder('Sent');
    imap.deliver('Sent', { subject: 'Before', recipients });
    imap.deliver('Sent', { subject: 'After', recipients });
    await inbox.load();
    await inbox.openFolder('Sent');
    expect(bySubject(listed(inbox, 'Sent'))).toStrictEqual(
      new Map([
        ['After', undefined],
        ['Before', kept],
      ]),
    );
  });

  it('keeps none of search results whose folder stopped being marked while the search ran', async () => {
    expect.hasAssertions();
    const imap = createServer();
    imap.deliver('Sent', { subject: 'Plan', recipients });
    const closing = Promise.withResolvers<undefined>();
    const held = Promise.withResolvers<undefined>();
    const inbox = await opened(imap);
    const close = imap.native.imapClose;
    vi.spyOn(imap.native, 'imapClose').mockImplementationOnce(
      async (...request) => {
        closing.resolve(undefined);
        await held.promise;
        return close(...request);
      },
    );
    const searching = found(inbox, 'Plan');
    await closing.promise;
    imap.addFolder('Sent');
    await inbox.load();
    held.resolve(undefined);
    expect(bySubject(await searching)).toStrictEqual(
      new Map([['Plan', undefined]]),
    );
  });

  it('keeps none in history of a message moved out of Sent, as soon as the move is saved', async () => {
    expect.hasAssertions();
    const imap = createServer();
    imap.deliver('Sent', { subject: 'Moved', recipients });
    imap.deliver('Sent', { subject: 'Stays', recipients });
    const inbox = await opened(imap, 'Sent');
    await downloaded(imap, inbox);
    const reading = vi.spyOn(imap.native, 'imapHistory');
    const moved = listed(inbox, 'Sent').filter(
      ({ subject }) => subject === 'Moved',
    );
    await inbox.organize(first(moved), {
      kind: 'move',
      destination: 'Archive',
    });
    expect(saved(imap)).toStrictEqual([
      ['Sent/Stays', kept],
      ['Sent/Moved', []],
    ]);
    expect(reading).not.toHaveBeenCalled();
    inbox.forget();
    const relaunched = await opened(imap);
    await vi.waitFor(() => {
      expect(saved(imap)).toStrictEqual([
        ['Sent/Stays', kept],
        ['Archive/Moved', undefined],
      ]);
    });
    relaunched.forget();
  });

  it('keeps none in history of a message moved out of the folder after the server stops marking it', async () => {
    expect.hasAssertions();
    const imap = createServer();
    imap.deliver('Sent', { subject: 'Moved', recipients });
    const inbox = await opened(imap);
    await downloaded(imap, inbox);
    expect(saved(imap)).toStrictEqual([['Sent/Moved', kept]]);
    // The same folder, at its UIDVALIDITY and UIDs, without its role.
    imap.addFolder('Sent');
    imap.deliver('Sent', { subject: 'Moved', recipients });
    await inbox.load();
    await inbox.organize(first(await found(inbox, 'Moved')), {
      kind: 'move',
      destination: 'Archive',
    });
    expect(saved(imap)).toStrictEqual([['Sent/Moved', []]]);
  });

  it('counts no downloaded row of a message moved out of any folder', async () => {
    expect.hasAssertions();
    const imap = createServer();
    imap.deliver('INBOX', { subject: 'Kept', recipients });
    imap.deliver('INBOX', { subject: 'Moved', recipients });
    const inbox = await opened(imap);
    await downloaded(imap, inbox);
    const [moved, kept] = ready(inbox.getSnapshot()).messages;
    await inbox.organize(moved!, { kind: 'move', destination: 'Archive' });
    await expect(
      inbox.savedThreadMail([moved!.id, kept!.id]),
    ).resolves.toMatchObject({ kind: 'read', messages: [{ id: kept!.id }] });
  });

  it('settles a move whose saved history cannot be read', async () => {
    expect.hasAssertions();
    const imap = createServer();
    imap.deliver('Sent', { subject: 'Moved', recipients });
    const inbox = await opened(imap, 'Sent');
    await downloaded(imap, inbox);
    imap.segments.clear();
    await inbox.organize(first(listed(inbox, 'Sent')), {
      kind: 'move',
      destination: 'Archive',
    });
    expect(ready(inbox.getSnapshot()).notice?.kind).toBe('done');
    expect(imap.cache.document).not.toContain('"pending":[{');
    expect(listed(inbox, 'Sent')).toStrictEqual([]);
  });

  it('leaves Sent rows and history stored without recipients as they are, and lists nothing again', async () => {
    expect.hasAssertions();
    const imap = createServer();
    imap.deliver('Sent', { subject: 'Sent', recipients });
    const expunged = imap.deliver('Sent', { subject: 'Expunged', recipients });
    const before = await opened(imap, 'Sent');
    await downloaded(imap, before);
    before.forget();
    // As they were stored before rows kept recipients.
    const without = (text: string) =>
      text.replaceAll(/,"recipients":\[[^\]]*\]/gu, '');
    imap.cache.document = without(String(imap.cache.document));
    for (const [name, segment] of imap.segments) {
      imap.segments.set(name, without(segment));
    }
    // An expunge check makes the store read and rewrite the older segment.
    imap.expunge('Sent', expunged);
    const reading = vi.spyOn(imap.native, 'imapEnvelopes');
    const inbox = await opened(imap, 'Sent');
    expect(bySubject(listed(inbox, 'Sent'))).toStrictEqual(
      new Map([['Sent', undefined]]),
    );
    await vi.waitFor(() => {
      expect(saved(imap)).toStrictEqual([['Sent/Sent', undefined]]);
    });
    expect(reading).not.toHaveBeenCalled();
  });
});
