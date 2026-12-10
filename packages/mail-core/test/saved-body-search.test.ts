import type { ImapFolderView } from '../src/imap-inbox.ts';
import type { GmailInboxState } from '../src/inbox-store.ts';

import { createImapInbox } from '../src/imap-inbox.ts';
import { createInboxStore } from '../src/inbox-store.ts';
import { savedBodyMatches, searchMessages } from '../src/mailboxes.ts';
import { createSyntheticGmail } from '../src/testing/gmail-mailbox.ts';
import { createSyntheticImap } from '../src/testing/imap-mailbox.ts';

type Listed = Readonly<{
  id: string;
  subject: string;
  receivedAt: string;
  unread: boolean;
  attachment?: true;
}>;

const listed = (state: GmailInboxState | ImapFolderView): readonly Listed[] =>
  state.kind === 'ready' ? state.messages : [];

const readyMessages = (state: GmailInboxState) =>
  state.kind === 'ready' ? state.messages : [];

const idOf = (messages: readonly Listed[], subject: string) => {
  const message = messages.find((entry) => entry.subject === subject);
  if (message === undefined) {
    throw new Error(`Expected a listed ${subject}`);
  }
  return message.id;
};

// The saved results of `query` among one connection's listed messages, as Search shows them.
const search = async (
  inbox: Parameters<typeof savedBodyMatches>[0][number]['mailbox']['inbox'],
  messages: readonly Listed[],
  query: string,
) => {
  const listing = messages.map((message) => ({
    ...message,
    sender: '',
    address: '',
  }));
  const mailbox = {
    id: 'connection',
    profile: 'default',
    state: { kind: 'ready', messages: listing },
    inbox,
  };
  const entries = listing.map((message) => ({ mailbox, message }));
  const found = await savedBodyMatches(
    entries,
    searchMessages(entries, query, 'UTC'),
    { query, timeZone: 'UTC' },
  );
  return found.map(({ message }) => message.subject);
};

// A Gmail Inbox whose Lunch, Styled and Formatted bodies are saved on this device, newest first:
// Lunch, Receipt, Styled, Formatted, Not saved.
const savedGmail = async () => {
  const gmail = createSyntheticGmail();
  gmail.deliver({ subject: 'Not saved', content: { text: 'Café receipt' } });
  const formatted = gmail.deliver({
    subject: 'Formatted',
    content: {
      text: 'See the formatted version.',
      html: '<p>Lisbon ferry</p>',
    },
  });
  const styled = gmail.deliver({
    subject: 'Styled',
    content: {
      html: '<style>.receipt{}</style><p>Your Caf&eacute; <b>receipt</b></p>',
    },
  });
  gmail.deliver({ subject: 'Receipt' });
  const lunch = gmail.deliver({
    subject: 'Lunch',
    content: { text: 'The CAFÉ sent a receipt.' },
  });
  const inbox = createInboxStore(gmail.native);
  onTestFinished(() => {
    inbox.forget();
  });
  await inbox.load();
  await inbox.readMessage(lunch);
  await inbox.readMessage(styled);
  await inbox.readMessage(formatted);
  return { gmail, inbox, lunch, messages: listed(inbox.getSnapshot()) };
};

describe('searching saved bodies', () => {
  it('finds Gmail messages by the words of their saved bodies, in list order, until the Inbox closes', async () => {
    expect.hasAssertions();
    const { inbox, lunch, messages } = await savedGmail();

    // A body that is not saved matches by its subject alone.
    await expect(
      search(inbox, messages, 'cafe receipt'),
    ).resolves.toStrictEqual(['Lunch', 'Styled']);
    await expect(search(inbox, messages, 'receipt')).resolves.toStrictEqual([
      'Lunch',
      'Receipt',
      'Styled',
    ]);
    // Markup is not body text.
    await expect(search(inbox, messages, 'style')).resolves.toStrictEqual([
      'Styled',
    ]);
    // The reader shows the HTML, whose words the plain alternative may leave out.
    await expect(search(inbox, messages, 'lisbon')).resolves.toStrictEqual([
      'Formatted',
    ]);

    // A closed Inbox answers nothing.
    inbox.forget();
    await expect(inbox.searchBodies([lunch], ['cafe'])).resolves.toStrictEqual(
      new Set(),
    );
  });

  it('narrows the saved results by from:, has:attachment, after: and before:, in the device time zone', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    const anna = 'Anna Horáková <anna@studio.invalid>';
    // Received at 00:30 on 1 October in Prague, still 30 September in UTC.
    gmail.deliver({
      subject: 'September notes',
      from: anna,
      at: Date.UTC(2026, 8, 30, 22, 30),
    });
    // A single readable part: no attachment.
    gmail.deliver({
      subject: 'Correction',
      from: 'Anna Beneš <benes@example.invalid>',
      at: Date.UTC(2026, 9, 3, 12),
      content: { single: true, text: 'The VAT number was wrong.' },
    });
    const studio = gmail.deliver({
      subject: 'Studio',
      at: Date.UTC(2026, 9, 7, 12),
      content: { text: 'Here is the receipt.' },
    });
    const workshop = gmail.deliver({
      subject: 'Workshop',
      from: anna,
      at: Date.UTC(2026, 9, 19, 12),
      content: { text: 'Thanks, the receipt is attached.' },
    });
    const inbox = createInboxStore(gmail.native);
    onTestFinished(() => {
      inbox.forget();
    });
    await inbox.load();
    await inbox.readMessage(studio);
    await inbox.readMessage(workshop);
    const mailbox = {
      id: 'connection',
      profile: 'default',
      state: inbox.getSnapshot(),
      inbox,
    };
    const entries = readyMessages(inbox.getSnapshot()).map((message) => ({
      mailbox,
      message,
    }));
    const search = async (query: string, timeZone: string) => {
      const found = await savedBodyMatches(
        entries,
        searchMessages(entries, query, timeZone),
        { query, timeZone },
      );
      return found.map(({ message }) => message.subject);
    };
    const results = async (queries: readonly string[], timeZone: string) =>
      Object.fromEntries(
        await Promise.all(
          queries.map(async (query) => [query, await search(query, timeZone)]),
        ),
      );
    const expected = {
      // The sender's name or address, ignoring case and accents.
      'FROM:anna': ['Workshop', 'Correction', 'September notes'],
      'from:horakova': ['Workshop', 'September notes'],
      'from:studio.invalid': ['Workshop', 'September notes'],
      'from:anna has:attachment': ['Workshop', 'September notes'],
      // after: includes the day it names and before: leaves it out, as Gmail reads them.
      'after:2026-10-01': [
        'Workshop',
        'Studio',
        'Correction',
        'September notes',
      ],
      'after:2026/10/1 before:2026-10-07': ['Correction', 'September notes'],
      // A saved body matches the other words only where the fields select its message.
      receipt: ['Workshop', 'Studio'],
      'from:anna receipt': ['Workshop'],
      // An unknown field or an unreadable date stays a word, which nothing holds.
      'has:pdf': [],
      'after:2026-02-31': [],
      'after:2026/10-01': [],
      'from:': [],
    };

    await expect(
      results(Object.keys(expected), 'Europe/Prague'),
    ).resolves.toStrictEqual(expected);
    await expect(results(['after:2026-10-01'], 'UTC')).resolves.toStrictEqual({
      'after:2026-10-01': ['Workshop', 'Studio', 'Correction'],
    });
  });

  it('narrows the saved results by subject: and is:unread', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail();
    gmail.deliver({ subject: 'Invoice 2026-114', unread: false });
    gmail.deliver({ subject: 'Studio invoice' });
    const receipt = gmail.deliver({
      subject: 'Receipt',
      from: 'Invoice Desk <billing@example.invalid>',
      content: { text: 'The invoice is attached.' },
    });
    const inbox = createInboxStore(gmail.native);
    onTestFinished(() => {
      inbox.forget();
    });
    await inbox.load();
    await inbox.readMessage(receipt);
    const mailbox = {
      id: 'connection',
      profile: 'default',
      state: inbox.getSnapshot(),
      inbox,
    };
    const entries = readyMessages(inbox.getSnapshot()).map((message) => ({
      mailbox,
      message,
    }));
    const search = async (query: string) => {
      const found = await savedBodyMatches(
        entries,
        searchMessages(entries, query, 'UTC'),
        { query, timeZone: 'UTC' },
      );
      return found.map(({ message }) => message.subject);
    };
    const expected = {
      // The subject alone, ignoring case: not the sender's name, nor the saved body.
      'SUBJECT:invoice': ['Studio invoice', 'Invoice 2026-114'],
      'is:unread': ['Receipt', 'Studio invoice'],
      'subject:invoice is:unread': ['Studio invoice'],
      // The other words still match the sender, subject or saved body of the selected mail.
      'is:unread invoice': ['Receipt', 'Studio invoice'],
      'is:unread attached': ['Receipt'],
      // A saved body never answers for the subject.
      'subject:invoice attached': [],
      // Any other state stays a word, which nothing holds.
      'is:starred': [],
    };

    await expect(
      Promise.all(
        Object.keys(expected).map(async (query) => [
          query,
          await search(query),
        ]),
      ).then(Object.fromEntries),
    ).resolves.toStrictEqual(expected);
  });

  it('keeps the metadata results when saved bodies cannot be read', async () => {
    expect.hasAssertions();
    const { gmail, inbox, messages } = await savedGmail();
    vi.spyOn(gmail.native, 'readMessageBodies').mockRejectedValue(
      new Error('locked'),
    );
    const logs = vi.spyOn(console, 'error').mockReturnValue(undefined);

    await expect(search(inbox, messages, 'receipt')).resolves.toStrictEqual([
      'Receipt',
    ]);
    expect(logs).toHaveBeenCalledWith(
      expect.any(String),
      'Saved bodies could not be searched:',
      expect.anything(),
    );
  });

  it('answers nothing once the Inbox locks during a read', async () => {
    expect.hasAssertions();
    const { gmail, inbox, lunch } = await savedGmail();
    const read = gmail.native.readMessageBodies;
    const held = Promise.withResolvers<undefined>();
    vi.spyOn(gmail.native, 'readMessageBodies').mockImplementation(
      async (...args) => {
        await held.promise;
        return read(...args);
      },
    );
    // Search takes words folded as a query folds them.
    const searching = inbox.searchBodies([lunch], ['CAFE']);
    await vi.waitFor(() => {
      expect(gmail.native.readMessageBodies).toHaveBeenCalledWith(
        expect.anything(),
        [lunch],
      );
    });
    gmail.failOpen('locked');
    await inbox.load();
    expect(inbox.getSnapshot().kind).toBe('locked');
    held.resolve(undefined);

    await expect(searching).resolves.toStrictEqual(new Set());
  });

  it('answers nothing for a search the Inbox locked and reopened under', async () => {
    expect.hasAssertions();
    const { gmail, inbox, lunch } = await savedGmail();
    const list = gmail.native.listMessageBodies;
    const held = Promise.withResolvers<undefined>();
    const read = vi.spyOn(gmail.native, 'readMessageBodies');
    vi.spyOn(gmail.native, 'listMessageBodies').mockImplementationOnce(
      async (...args) => {
        await held.promise;
        return list(...args);
      },
    );
    const searching = inbox.searchBodies([lunch], ['CAFE']);
    gmail.failOpen('locked');
    await inbox.load();
    await inbox.load();
    expect(inbox.getSnapshot().kind).toBe('ready');
    held.resolve(undefined);

    await expect(searching).resolves.toStrictEqual(new Set());
    // Not one saved body is decrypted for it.
    expect(read).not.toHaveBeenCalled();
  });

  it('searches a body saved again by its new text, whatever an older read answers', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', {
      subject: 'Lunch',
      body: 'The CAFÉ sent a receipt.',
    });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const lunch = idOf(listed(inbox.folder('INBOX')), 'Lunch');
    // An older body is read while the reader saves the message again.
    const held = Promise.withResolvers<undefined>();
    vi.spyOn(imap.native, 'listMessageBodies').mockResolvedValueOnce({
      stored: [lunch],
      excluded: [],
    });
    vi.spyOn(imap.native, 'readMessageBodies').mockImplementationOnce(
      async () => {
        await held.promise;
        return {
          documents: [
            JSON.stringify({ version: 2, id: lunch, text: 'Old notes' }),
          ],
        };
      },
    );
    const searching = inbox.searchBodies([lunch], ['NOTES']);
    await vi.waitFor(() => {
      expect(imap.native.readMessageBodies).toHaveBeenCalledWith(
        expect.anything(),
        [lunch],
      );
    });
    const release = inbox.retainMessage(lunch);
    await inbox.readMessage(lunch);
    release();
    held.resolve(undefined);
    await searching;

    await expect(inbox.searchBodies([lunch], ['CAFE'])).resolves.toStrictEqual(
      new Set([lunch]),
    );
    await expect(inbox.searchBodies([lunch], ['NOTES'])).resolves.toStrictEqual(
      new Set(),
    );
  });

  it('finds IMAP messages by the words of their saved bodies, never a prefetch exclusion marker', async () => {
    expect.hasAssertions();
    const imap = createSyntheticImap();
    imap.deliver('INBOX', { subject: 'Not saved', body: 'Café receipt' });
    imap.deliver('INBOX', {
      subject: 'Lunch',
      body: 'The CAFÉ sent a receipt.',
    });
    const inbox = createImapInbox(imap.native);
    await inbox.load();
    const messages = listed(inbox.folder('INBOX'));
    const lunch = idOf(messages, 'Lunch');
    const release = inbox.retainMessage(lunch);
    await inbox.readMessage(lunch);
    release();

    await expect(
      search(inbox, messages, 'cafe receipt'),
    ).resolves.toStrictEqual(['Lunch']);

    // Once its body is only an exclusion marker, it no longer matches.
    vi.spyOn(imap.native, 'listMessageBodies').mockResolvedValue({
      stored: [lunch],
      excluded: [lunch],
    });
    await expect(
      search(inbox, messages, 'cafe receipt'),
    ).resolves.toStrictEqual([]);

    inbox.forget();
    await expect(inbox.searchBodies([lunch], ['cafe'])).resolves.toStrictEqual(
      new Set(),
    );
  });
});
