import type { GmailAction } from './gmail-actions.ts';
import type { ImapInbox, ImapNotice } from './imap-inbox.ts';
import type { ImapAction, ImapMessage } from './imap-model.ts';
import type {
  GmailInbox,
  GmailMessage,
  OrganizeNotice,
} from './inbox-store.ts';

import { undoOf } from './gmail-actions.ts';

// A selection of listed mail that may span Mailbox Connections, as All Inboxes lists it (#849).
// It offers only the changes every selected message takes at its own connection, asks each
// connection's store once for its part, and reports one outcome while every part still stands.

// The changes a selection offers, in the order hosts show them.
export const selectionChanges = ['read', 'unread', 'archive', 'trash'] as const;
export type SelectionChange = (typeof selectionChanges)[number];

type Offer<Action> = Readonly<{ name: string; action: Action }>;

type Row<Message, Action> = Readonly<{
  message: Message;
  offers: ReadonlyArray<Offer<Action>>;
}>;

// A selected message, as its list shows it, with its connection's store and the changes that store
// offers it there: its quick actions for the view that lists it.
export type SelectedRow =
  | (Row<GmailMessage, GmailAction> &
      Readonly<{ store: Readonly<GmailInbox>; imap?: false }>)
  | (Row<ImapMessage, ImapAction> &
      Readonly<{ store: Readonly<ImapInbox>; imap: true }>);

type Notice = Readonly<{
  kind: string;
  action: Readonly<{ kind: string }>;
  message: Readonly<{ id: string }>;
  batch?: ReadonlyArray<Readonly<{ id: string }>>;
  undoing?: true;
}>;

// What a store says of its latest notice: whether Undo reverses it, and whether it can yet.
type Reported = Readonly<{ undo: boolean; ready: boolean }>;

// What a selection needs of a connection's store.
type Connection<Message, Action, Noticed extends Notice> = Readonly<{
  organizeAll: (
    messages: readonly Message[],
    action: Action,
  ) => Promise<unknown>;
  undo: () => Promise<unknown>;
  subscribe: (listener: () => void) => () => void;
  notice: () => Noticed | undefined;
  reported: (notice: Noticed) => Reported;
}>;

const messagesOf = (notice: Notice) => notice.batch ?? [notice.message];

const destination = (action: object) =>
  'destination' in action ? action.destination : undefined;

// The messages a change takes, with the one action the store makes to all of them; undefined when
// a message cannot take it. Mark as Read passes over mail already read.
const planned = <
  Message extends Readonly<{ unread: boolean }>,
  Action extends object,
>(
  rows: ReadonlyArray<Row<Message, Action>>,
  change: SelectionChange,
) => {
  const taking =
    change === 'read' ? rows.filter(({ message }) => message.unread) : rows;
  const changed = taking.flatMap(({ message, offers }) =>
    offers
      .filter(({ name }) => name === change)
      .slice(0, 1)
      .map(({ action }) => ({ message, action })),
  );
  const [first] = changed;
  // One action reaches each of them, so an IMAP move needs one destination for all.
  return changed.length === taking.length &&
    changed.every(
      ({ action }) => destination(action) === destination(first?.action ?? {}),
    )
    ? { messages: changed.map(({ message }) => message), action: first?.action }
    : undefined;
};

// Whether `notice` reports `change` made to exactly `ids`, and is not an Undo.
const reports = (
  notice: Notice | undefined,
  change: SelectionChange,
  ids: readonly string[],
) => {
  const reported = notice === undefined ? [] : messagesOf(notice);
  return (
    notice?.kind === 'done' &&
    notice.undoing !== true &&
    notice.action.kind === change &&
    reported.length === ids.length &&
    reported.every(({ id }, index) => id === ids[index])
  );
};

// A connection's part of a change once asked for.
type MadePart = Readonly<{
  ids: readonly string[];
  settled: Promise<unknown>;
  reported: () => Reported | undefined;
  undo: () => Promise<unknown>;
}>;

// One connection's part of a change: its messages, and, once made, what its store says of the
// notice this change produced, while that notice is the store's latest.
const part =
  <
    Message extends Readonly<{ id: string; unread: boolean }>,
    Action extends object,
    Noticed extends Notice,
  >(
    connection: Connection<Message, Action, Noticed>,
    rows: ReadonlyArray<Row<Message, Action>>,
  ) =>
  (change: SelectionChange) => {
    const made = planned(rows, change);
    if (made === undefined) {
      return undefined;
    }
    const { messages, action } = made;
    const ids = messages.map(({ id }) => id);
    return {
      ids,
      make: (): MadePart => {
        const before = connection.notice();
        let produced: Noticed | undefined = undefined;
        // The first notice reporting this change once it was asked for is the one it produced.
        const watch = () => {
          const latest = connection.notice();
          if (
            produced === undefined &&
            latest !== before &&
            reports(latest, change, ids)
          ) {
            produced = latest;
          }
        };
        const unsubscribe = connection.subscribe(watch);
        const settled = (async () => {
          try {
            if (action !== undefined) {
              await connection.organizeAll(messages, action);
            }
          } finally {
            unsubscribe();
          }
        })();
        watch();
        const ours = () => {
          const latest = connection.notice();
          return latest !== undefined && latest === produced
            ? latest
            : undefined;
        };
        return {
          ids,
          settled,
          reported: () => {
            const notice = ours();
            return notice === undefined
              ? undefined
              : connection.reported(notice);
          },
          // The store undoes its latest notice, so only while that is still this part's.
          undo: async () => {
            if (ours() !== undefined) {
              await connection.undo();
            }
          },
        };
      },
    };
  };

type Part = ReturnType<typeof part>;

const gmailConnection = (
  store: Readonly<GmailInbox>,
): Connection<GmailMessage, GmailAction, OrganizeNotice> => ({
  organizeAll: store.organizeAll,
  undo: store.undo,
  subscribe: store.subscribe,
  notice: () => {
    const state = store.getSnapshot();
    return state.kind === 'ready' && 'sync' in state ? state.notice : undefined;
  },
  // Undo returns the messages only when it can tell where each one was, and only while the store
  // can save a change: not while only the saved Inbox is open.
  reported: (notice) => {
    const state = store.getSnapshot();
    return {
      undo: (notice.batch ?? [notice.message]).every(
        (message) => undoOf({ ...notice, message }) !== undefined,
      ),
      ready: state.kind === 'ready' && 'sync' in state && state.organize,
    };
  },
});

const imapConnection = (
  store: Readonly<ImapInbox>,
): Connection<ImapMessage, ImapAction, ImapNotice> => ({
  organizeAll: store.organizeAll,
  undo: store.undo,
  subscribe: store.subscribe,
  notice: () => {
    const state = store.getSnapshot();
    return state.kind === 'ready' ? state.notice : undefined;
  },
  // A move under way offers its Undo, which waits until the server says where it went.
  reported: (notice) => {
    const state = store.getSnapshot();
    const ready = state.kind === 'ready' && state.undo;
    const organizing = state.kind === 'ready' ? (state.organizing ?? []) : [];
    return {
      undo:
        notice.undoable === true &&
        (ready || messagesOf(notice).some(({ id }) => organizing.includes(id))),
      ready,
    };
  },
});

// The selected rows of each store, in list order.
const grouped = <Selected extends Readonly<{ store: object }>>(
  rows: readonly Selected[],
) => {
  const groups = new Map<Selected['store'], Selected[]>();
  for (const row of rows) {
    const group = groups.get(row.store) ?? [];
    group.push(row);
    groups.set(row.store, group);
  }
  return [...groups];
};

// Each connection's part of the selection, in the order the connections first appear in it.
const partsOf = (rows: readonly SelectedRow[]): Part[] =>
  grouped(rows).flatMap(([, group]) => {
    const imap = group.flatMap((row) => (row.imap === true ? [row] : []));
    const gmail = group.flatMap((row) => (row.imap === true ? [] : [row]));
    const [imapRow] = imap;
    const [gmailRow] = gmail;
    return [
      ...(imapRow === undefined
        ? []
        : [part(imapConnection(imapRow.store), imap)]),
      ...(gmailRow === undefined
        ? []
        : [part(gmailConnection(gmailRow.store), gmail)]),
    ];
  });

// Each part's plan for `change`, leaving out parts it changes nothing in; undefined unless every
// part can take it and it changes something.
const plans = (parts: readonly Part[], change: SelectionChange) => {
  const each = parts.map((selected) => selected(change));
  const made = each.flatMap((plan) =>
    plan === undefined || plan.ids.length === 0 ? [] : [plan],
  );
  return each.includes(undefined) || made.length === 0 ? undefined : made;
};

// The changes the selection offers: Archive and Delete when every selected message takes them,
// Mark as Read when some message is unread, otherwise Mark as Unread.
export const selectionOffers = (rows: readonly SelectedRow[]) => {
  const parts = partsOf(rows);
  return selectionChanges.filter(
    (change) => plans(parts, change) !== undefined,
  );
};

// Asks each connection's store once for its part of the change; connections do not wait for each
// other. Undefined, changing nothing, unless the selection offers the change.
export const organizeSelection = (
  rows: readonly SelectedRow[],
  change: SelectionChange,
) => {
  const made = plans(partsOf(rows), change)?.map(({ make }) => make());
  return made === undefined
    ? undefined
    : {
        change,
        parts: made,
        // Settles once every connection settled its part, whichever failed.
        settled: Promise.allSettled(made.map(({ settled }) => settled)),
      };
};

// A change made to a selection, part by part.
export type SelectionMade = Readonly<{
  change: SelectionChange;
  parts: readonly MadePart[];
  settled: Promise<unknown>;
}>;

// What each part's store says of its change, while every one's latest notice is its part's.
const reportedParts = ({ parts }: SelectionMade) => {
  const reported = parts.map(({ reported: of }) => of());
  return reported.every((report) => report !== undefined)
    ? reported
    : undefined;
};

// The selection's one outcome while every connection's latest notice is the one its part of the
// change produced: how many messages changed, and one Undo when every part offers one. `ready` is
// false while an IMAP move still has to learn where the server put it.
export const selectionOutcome = (made: SelectionMade) => {
  const reported = reportedParts(made);
  if (reported === undefined) {
    return undefined;
  }
  const { change, parts } = made;
  const count = parts.reduce((sum, { ids }) => sum + ids.length, 0);
  return reported.every(({ undo }) => undo)
    ? {
        change,
        count,
        undo: {
          ready: reported.every(({ ready }) => ready),
          // Undoes every part, or nothing unless every part can be undone now.
          run: async () => {
            const now = reportedParts(made);
            if (now?.every(({ undo, ready }) => undo && ready) === true) {
              await Promise.allSettled(parts.map(({ undo }) => undo()));
            }
          },
        },
      }
    : { change, count };
};
