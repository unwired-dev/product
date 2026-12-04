import { english } from '@private-email/localization';

import type { ImapInboxState } from '../src/imap-inbox.ts';
import type { GmailInboxState } from '../src/inbox-store.ts';

import {
  gmailPart,
  imapPart,
  organizeSelection,
  selectionOffers,
  selectionOutcome,
} from '../src/bulk-selection.ts';
import { gmailAction, quickActions } from '../src/gmail-actions.ts';
import { imapQuickActions } from '../src/imap-actions.ts';
import { createImapInbox } from '../src/imap-inbox.ts';
import { createInboxStore } from '../src/inbox-store.ts';
import { createSyntheticGmail } from '../src/testing/gmail-mailbox.ts';
import { createSyntheticGraph } from '../src/testing/graph-mailbox.ts';
import { createSyntheticImap } from '../src/testing/imap-mailbox.ts';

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

// Each connection's part of a selection of the messages with `chosen` subjects, as its list shows
// them; without `chosen`, all of them.
const selection = (
  {
    google,
    microsoft,
    imap,
  }: Readonly<{ google: Store; microsoft: Store; imap: Imap }>,
  chosen?: readonly string[],
) => {
  const picked = <Message extends Readonly<{ subject: string }>>(
    messages: readonly Message[],
  ) => messages.filter(({ subject }) => chosen?.includes(subject) ?? true);
  return [
    gmailPart(google, {
      messages: picked(listed(google)),
      offers: (message) => quickActions(english, message),
    }),
    gmailPart(microsoft, {
      messages: picked(listed(microsoft)),
      offers: (message) =>
        quickActions(english, message, {
          provider: 'microsoft-graph',
          unavailableActions: ready(microsoft.getSnapshot()).unavailableActions,
        }),
    }),
    imapPart(imap, {
      messages: picked(listedImap(imap)),
      offers: (message) =>
        imapQuickActions(english, message, readyImap(imap.getSnapshot())),
    }),
  ];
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
          imapPart(imap, {
            messages: listedImap(imap),
            offers: (message) =>
              imapQuickActions(english, message, readyImap(imap.getSnapshot())),
          }),
          gmailPart(google, {
            messages: listed(google),
            offers: (message) => quickActions(english, message),
          }),
        ],
        'archive',
      ),
      'a change',
    );
    // Gmail receives its part while the IMAP server has not answered, and the IMAP part's Undo
    // waits until the server says where its move went.
    await vi.waitFor(() => {
      expect(gmail.modifies).toHaveLength(2);
    });
    expect(selectionOutcome(made)?.undo).toMatchObject({ ready: false });
    answer.resolve(undefined);
    await made.settled;
    expect(server.server.changes).toStrictEqual(['move INBOX 1 Archive']);
    expect(selectionOutcome(made)?.undo).toMatchObject({ ready: true });
  });
});
