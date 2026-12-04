import type { SelectedRow } from '@private-email/mail-core/bulk-selection';
import type { ImapInboxState } from '@private-email/mail-core/imap-inbox';
import type { GmailInboxState } from '@private-email/mail-core/inbox-store';

import { english } from '@private-email/localization';
import {
  organizeSelection,
  selectionOffers,
  selectionOutcome,
} from '@private-email/mail-core/bulk-selection';
import {
  gmailAction,
  quickActions,
} from '@private-email/mail-core/gmail-actions';
import { imapQuickActions } from '@private-email/mail-core/imap-actions';
import { createImapInbox } from '@private-email/mail-core/imap-inbox';
import { createInboxStore } from '@private-email/mail-core/inbox-store';
import { createSyntheticGmail } from '@private-email/mail-core/testing/gmail-mailbox';
import { createSyntheticGraph } from '@private-email/mail-core/testing/graph-mailbox';
import { createSyntheticImap } from '@private-email/mail-core/testing/imap-mailbox';

type Store = ReturnType<typeof createInboxStore>;
type Imap = ReturnType<typeof createImapInbox>;

const ready = (state: GmailInboxState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected a ready Inbox, received ${state.kind}`);
  }
  return state;
};

const readyImap = (state: ImapInboxState) => {
  if (state.kind !== 'ready') {
    throw new Error(`Expected a ready IMAP Inbox, received ${state.kind}`);
  }
  return state;
};

const required = <A>(value: A | undefined, name: string): A => {
  if (value === undefined) {
    throw new Error(`Expected ${name}`);
  }
  return value;
};

const listed = (store: Store) => ready(store.getSnapshot()).messages;
const listedImap = (imap: Imap) => readyImap(imap.getSnapshot()).messages;

// The selected rows of the messages with `chosen` subjects, each connection's in its list's order
// and the connections interleaved, as All Inboxes lists them; without `chosen`, all of them.
const selection = (
  {
    google,
    microsoft,
    imap,
  }: Readonly<{ google: Store; microsoft: Store; imap: Imap }>,
  chosen?: readonly string[],
): SelectedRow[] => {
  const picked = <Message extends Readonly<{ subject: string }>>(
    messages: readonly Message[],
  ) => messages.filter(({ subject }) => chosen?.includes(subject) ?? true);
  const lists: SelectedRow[][] = [
    picked(listed(google)).map((message) => ({
      store: google,
      message,
      offers: quickActions(english, message),
    })),
    picked(listed(microsoft)).map((message) => ({
      store: microsoft,
      message,
      offers: quickActions(english, message, {
        provider: 'microsoft-graph',
        unavailableActions: ready(microsoft.getSnapshot()).unavailableActions,
      }),
    })),
    picked(listedImap(imap)).map((message) => ({
      store: imap,
      message,
      offers: imapQuickActions(english, message, readyImap(imap.getSnapshot())),
      imap: true as const,
    })),
  ];
  return Array.from(
    { length: Math.max(...lists.map(({ length }) => length)) },
    (_, index) => lists.flatMap((list) => list.slice(index, index + 1)),
  ).flat();
};

// Three connections, one of each provider, each with an unread and a read message in its Inbox.
// The IMAP server declares Trash, and Archive unless told not to.
const connections = async ({ archive = true } = {}) => {
  const gmail = createSyntheticGmail({ messages: 0 });
  gmail.deliver({ subject: 'Gmail unread', unread: true });
  gmail.deliver({ subject: 'Gmail read', unread: false });
  const graph = createSyntheticGraph({ messages: 0 });
  graph.deliver({ subject: 'Outlook unread', isRead: false });
  graph.deliver({ subject: 'Outlook read', isRead: true });
  const server = createSyntheticImap();
  if (archive) {
    server.addFolder('Archive', ['archive']);
  }
  server.addFolder('Deleted Messages', ['trash']);
  server.deliver('INBOX', { subject: 'IMAP unread' });
  server.deliver('INBOX', { subject: 'IMAP read', flags: [String.raw`\Seen`] });
  const stores = {
    google: createInboxStore(gmail.native),
    microsoft: createInboxStore(graph.native, { provider: 'microsoft-graph' }),
    imap: createImapInbox(server.native),
  };
  await Promise.all([
    stores.google.load(),
    stores.microsoft.load(),
    stores.imap.load(),
  ]);
  return { gmail, graph, imap: server.server, stores };
};

const readMail = ['Gmail read', 'Outlook read', 'IMAP read'];

describe('the changes a selection across connections offers', () => {
  it('offers Mark as Read, Archive and Delete when some selected mail is unread', async () => {
    expect.hasAssertions();
    const { stores } = await connections();
    expect(selectionOffers(selection(stores))).toStrictEqual([
      'read',
      'archive',
      'trash',
    ]);
  });

  it('offers Mark as Unread instead when none of it is unread', async () => {
    expect.hasAssertions();
    const { stores } = await connections();
    expect(selectionOffers(selection(stores, readMail))).toStrictEqual([
      'unread',
      'archive',
      'trash',
    ]);
  });

  it('offers nothing for an empty selection', async () => {
    expect.hasAssertions();
    const { stores } = await connections();
    expect(selectionOffers(selection(stores, []))).toStrictEqual([]);
  });

  it('offers no change one selected connection cannot make, and makes none of it', async () => {
    expect.hasAssertions();
    // The IMAP server has no Archive folder.
    const { gmail, stores } = await connections({ archive: false });
    expect(selectionOffers(selection(stores))).toStrictEqual(['read', 'trash']);
    expect(organizeSelection(selection(stores), 'archive')).toBeUndefined();
    expect(listed(stores.google)).toHaveLength(2);
    expect(gmail.modifies).toStrictEqual([]);
  });

  it('offers Mark as Read for unread mail beside read mail that offers neither read state', async () => {
    expect.hasAssertions();
    const { gmail, stores } = await connections();
    // A message cached before labels were kept offers neither Mark as Read nor Mark as Unread.
    const message = required(
      listed(stores.google).find(({ subject }) => subject === 'Gmail read'),
      'the read message',
    );
    const rows: SelectedRow[] = [
      {
        store: stores.google,
        message,
        offers: quickActions(english, message).filter(
          ({ name }) => name !== 'unread',
        ),
      },
      ...selection(stores, ['IMAP unread']),
    ];
    expect(selectionOffers(rows)).toStrictEqual(['read', 'archive', 'trash']);
    await required(organizeSelection(rows, 'read'), 'a change').settled;
    expect(gmail.modifies).toStrictEqual([]);
    expect(listedImap(stores.imap).every(({ unread }) => !unread)).toBe(true);
  });
});

describe('organizing a selection across connections', () => {
  it('archives each connection’s part as one change there, in list order', async () => {
    expect.hasAssertions();
    const { gmail, graph, imap, stores } = await connections();
    await required(organizeSelection(selection(stores), 'archive'), 'a change')
      .settled;
    expect([
      listed(stores.google),
      listed(stores.microsoft),
      listedImap(stores.imap),
    ]).toStrictEqual([[], [], []]);
    expect(gmail.modifies.map(({ remove }) => remove)).toStrictEqual([
      ['INBOX'],
      ['INBOX'],
    ]);
    expect(graph.modifies).toMatchObject([
      { folder: 'archive' },
      { folder: 'archive' },
    ]);
    // The newest message is listed, and so moved, first.
    expect(imap.changes).toStrictEqual([
      'move INBOX 2 Archive',
      'move INBOX 1 Archive',
    ]);
  });

  it('reports one outcome, whose one Undo returns every message and ends it', async () => {
    expect.hasAssertions();
    const { imap, stores } = await connections();
    const made = required(
      organizeSelection(selection(stores), 'archive'),
      'a change',
    );
    await made.settled;
    const outcome = required(selectionOutcome(made), 'an outcome');
    expect(outcome).toMatchObject({
      change: 'archive',
      count: 6,
      undo: { ready: true },
    });
    await outcome.undo?.run();
    expect([
      listed(stores.google).length,
      listed(stores.microsoft).length,
      listedImap(stores.imap).length,
    ]).toStrictEqual([2, 2, 2]);
    expect(imap.changes.slice(2)).toStrictEqual([
      'move Archive 1 INBOX',
      'move Archive 2 INBOX',
    ]);
    // Each connection reports its own Undo now.
    expect(selectionOutcome(made)).toBeUndefined();
  });

  it('marks only unread mail as read, leaves a connection with none untouched, and offers no Undo', async () => {
    expect.hasAssertions();
    const { gmail, stores } = await connections();
    const made = required(
      organizeSelection(
        selection(stores, ['Gmail unread', ...readMail]),
        'read',
      ),
      'a change',
    );
    await made.settled;
    expect(gmail.modifies).toStrictEqual([
      { id: expect.any(String), add: [], remove: ['UNREAD'] },
    ]);
    expect([
      ready(stores.microsoft.getSnapshot()).notice,
      readyImap(stores.imap.getSnapshot()).notice,
    ]).toStrictEqual([undefined, undefined]);
    expect(selectionOutcome(made)).toStrictEqual({ change: 'read', count: 1 });
  });

  it('makes the other connections’ parts when one cannot make its own, and each reports its own', async () => {
    expect.hasAssertions();
    const { gmail, stores } = await connections();
    const selected = selection(stores);
    // The Gmail connection's Inbox closes once the selection was made.
    stores.google.forget();
    const made = required(organizeSelection(selected, 'trash'), 'a change');
    await made.settled;
    expect(gmail.modifies).toStrictEqual([]);
    expect(selectionOutcome(made)).toBeUndefined();
    expect(ready(stores.microsoft.getSnapshot())).toMatchObject({
      messages: [],
      notice: { kind: 'done', action: gmailAction.trash },
    });
    expect(readyImap(stores.imap.getSnapshot())).toMatchObject({
      messages: [],
      notice: { kind: 'done', action: { kind: 'trash' }, undoable: true },
      undo: true,
    });
  });

  it('ends the selection’s outcome once a connection makes a later change', async () => {
    expect.hasAssertions();
    const { stores } = await connections();
    const made = required(
      organizeSelection(selection(stores, readMail), 'trash'),
      'a change',
    );
    await made.settled;
    expect(selectionOutcome(made)).toMatchObject({ change: 'trash', count: 3 });
    const [left] = listed(stores.google);
    await stores.google.organize(
      required(left, 'the unread message'),
      gmailAction.archive,
    );
    expect(selectionOutcome(made)).toBeUndefined();
  });

  it('does not report its outcome again when a connection repeats its part', async () => {
    expect.hasAssertions();
    const { stores } = await connections();
    const made = required(
      organizeSelection(selection(stores, readMail), 'archive'),
      'a change',
    );
    await made.settled;
    await stores.google.undo();
    const again = listed(stores.google).find(
      ({ subject }) => subject === 'Gmail read',
    );
    await stores.google.organize(
      required(again, 'the returned message'),
      gmailAction.archive,
    );
    expect(selectionOutcome(made)).toBeUndefined();
  });

  it('keeps an Undo taken before a later change from undoing anything', async () => {
    expect.hasAssertions();
    const { stores } = await connections();
    const made = required(
      organizeSelection(selection(stores, readMail), 'archive'),
      'a change',
    );
    await made.settled;
    const undo = required(selectionOutcome(made)?.undo, 'an Undo');
    const [left] = listed(stores.google);
    await stores.google.organize(
      required(left, 'the unread message'),
      gmailAction.trash,
    );
    await undo.run();
    expect([
      listed(stores.google).length,
      listed(stores.microsoft).length,
      listedImap(stores.imap).length,
    ]).toStrictEqual([0, 1, 1]);
  });

  it('leaves a connection’s later change when it comes while Undo runs', async () => {
    expect.hasAssertions();
    const { stores } = await connections();
    const made = required(
      organizeSelection(selection(stores, readMail), 'archive'),
      'a change',
    );
    await made.settled;
    const undo = required(selectionOutcome(made)?.undo, 'an Undo');
    const [unread] = listed(stores.microsoft);
    let later: Promise<void> | undefined = undefined;
    // Gmail's Undo prompts an archive at Microsoft before the selection reaches Microsoft's part.
    const unsubscribe = stores.google.subscribe(() => {
      later ??= stores.microsoft.organize(
        required(unread, 'the unread message'),
        gmailAction.archive,
      );
    });
    await undo.run();
    unsubscribe();
    await later;
    expect([
      listed(stores.google).length,
      listed(stores.microsoft).length,
    ]).toStrictEqual([2, 0]);
  });

  it('offers no ready Undo while a connection can no longer save a change', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 1 });
    const graph = createSyntheticGraph({ messages: 1 });
    let availability: Readonly<{ availability?: 'retry' }> = {};
    const google = createInboxStore({
      ...gmail.native,
      openMailbox: async () => ({
        ...(await gmail.native.openMailbox()),
        ...availability,
      }),
    });
    const microsoft = createInboxStore(graph.native, {
      provider: 'microsoft-graph',
    });
    await Promise.all([google.load(), microsoft.load()]);
    const rows: SelectedRow[] = [google, microsoft].flatMap((store) =>
      listed(store).map((message) => ({
        store,
        message,
        offers: quickActions(english, message),
      })),
    );
    const made = required(organizeSelection(rows, 'archive'), 'a change');
    await made.settled;
    // Gmail reopens with only its saved Inbox, keeping its notice.
    availability = { availability: 'retry' };
    await google.load();
    const undo = required(selectionOutcome(made)?.undo, 'an Undo');
    expect(undo.ready).toBe(false);
    await undo.run();
    expect(listed(microsoft)).toStrictEqual([]);
  });

  it('does not hold one connection’s part behind another’s', async () => {
    expect.hasAssertions();
    const gmail = createSyntheticGmail({ messages: 2 });
    const server = createSyntheticImap();
    server.addFolder('Archive', ['archive']);
    server.deliver('INBOX', { subject: 'Slow' });
    const answer = Promise.withResolvers<undefined>();
    const google = createInboxStore(gmail.native);
    const imap = createImapInbox({
      ...server.native,
      imapMove: async (...args) => {
        await answer.promise;
        return server.native.imapMove(...args);
      },
    });
    await Promise.all([google.load(), imap.load()]);
    const made = required(
      organizeSelection(
        [
          ...listedImap(imap).map((message) => ({
            store: imap,
            message,
            offers: imapQuickActions(
              english,
              message,
              readyImap(imap.getSnapshot()),
            ),
            imap: true as const,
          })),
          ...listed(google).map((message) => ({
            store: google,
            message,
            offers: quickActions(english, message),
          })),
        ],
        'archive',
      ),
      'a change',
    );
    // Each connection's part follows its first row.
    expect(made.parts.map(({ ids }) => ids.length)).toStrictEqual([1, 2]);
    // Gmail receives its part while the IMAP server has not answered, and the IMAP part's Undo
    // waits until the server says where its move went.
    await vi.waitFor(() => {
      expect(gmail.modifies).toHaveLength(2);
    });
    const early = required(selectionOutcome(made)?.undo, 'an Undo');
    expect(early).toMatchObject({ ready: false });
    // Undo does nothing until every part can be undone.
    await early.run();
    expect(listed(google)).toStrictEqual([]);
    answer.resolve(undefined);
    await made.settled;
    expect(server.server.changes).toStrictEqual(['move INBOX 1 Archive']);
    expect(selectionOutcome(made)?.undo).toMatchObject({ ready: true });
  });
});
