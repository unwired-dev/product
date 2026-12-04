import type { GmailAction } from './gmail-actions.ts';
import type { ImapInbox } from './imap-inbox.ts';
import type { ImapAction, ImapMessage } from './imap-model.ts';
import type { GmailInbox, GmailMessage } from './inbox-store.ts';

import { undoOf } from './gmail-actions.ts';

// A selection of listed mail that may span Mailbox Connections, as All Inboxes lists it (#849).
// It offers only the changes every selected message takes at its own connection, asks each
// connection's store once for its part, and reports one outcome while every part still stands.

// The changes a selection offers, in the order hosts show them.
export const selectionChanges = ['read', 'unread', 'archive', 'trash'] as const;
export type SelectionChange = (typeof selectionChanges)[number];

type Offer<Action> = Readonly<{ name: string; action: Action }>;

// A connection's selected messages, in list order, with the changes its store offers for each:
// its quick actions for the view that lists them.
type Selected<Message, Action> = Readonly<{
  messages: readonly Message[];
  offers: (message: Message) => ReadonlyArray<Offer<Action>>;
}>;

// What a part's store says of its latest change while that change is the part's.
type Reported = Readonly<{ undo: boolean; ready: boolean }>;

// One connection's part of a selection.
export type SelectedPart = Readonly<{
  // The messages `change` changes here, and how to make it; undefined when one of them cannot take
  // it.
  plan: (
    change: SelectionChange,
  ) =>
    | Readonly<{ ids: readonly string[]; make: () => Promise<unknown> }>
    | undefined;
  // How the store reports its latest change, while that is `change` made to exactly `ids`.
  reported: (
    change: SelectionChange,
    ids: readonly string[],
  ) => Reported | undefined;
  undo: () => Promise<unknown>;
}>;

type Notice = Readonly<{
  kind: string;
  action: Readonly<{ kind: string }>;
  message: Readonly<{ id: string }>;
  batch?: ReadonlyArray<Readonly<{ id: string }>>;
  undoing?: true;
}>;

const destination = (action: object) =>
  'destination' in action ? action.destination : undefined;

// The messages a change takes, with the one action the store makes to all of them; undefined when
// a message cannot take it. Mark as Read changes only unread mail and passes over read mail that
// could be marked unread.
const planned = <
  Message extends Readonly<{ id: string }>,
  Action extends Readonly<{ kind: string }>,
>(
  { messages, offers }: Selected<Message, Action>,
  change: SelectionChange,
) => {
  const changed: Array<Readonly<{ message: Message; action: Action }>> = [];
  for (const message of messages) {
    const offered = offers(message);
    const offer = offered.find(({ name }) => name === change);
    if (offer !== undefined) {
      changed.push({ message, action: offer.action });
    } else if (
      change !== 'read' ||
      !offered.some(({ name }) => name === 'unread')
    ) {
      return undefined;
    }
  }
  const [first] = changed;
  // One action reaches each of them, so an IMAP move needs one destination for all.
  return changed.every(
    ({ action }) => destination(action) === destination(first?.action ?? {}),
  )
    ? {
        messages: changed.map(({ message }) => message),
        action: first?.action,
      }
    : undefined;
};

// The store's latest notice while it reports `change` made to exactly `ids`, and is not an Undo.
const current = <Reporting extends Notice>(
  notice: Reporting | undefined,
  change: SelectionChange,
  ids: readonly string[],
) => {
  const reported = notice?.batch ?? (notice ? [notice.message] : []);
  return notice?.kind === 'done' &&
    notice.undoing !== true &&
    notice.action.kind === change &&
    reported.length === ids.length &&
    reported.every(({ id }, index) => id === ids[index])
    ? notice
    : undefined;
};

const part = <
  Message extends Readonly<{ id: string }>,
  Action extends Readonly<{ kind: string }>,
>(
  selected: Selected<Message, Action>,
  store: Readonly<{
    organizeAll: (
      messages: readonly Message[],
      action: Action,
    ) => Promise<unknown>;
    undo: () => Promise<unknown>;
  }>,
  reported: SelectedPart['reported'],
): SelectedPart => ({
  plan: (change) => {
    const made = planned(selected, change);
    if (made === undefined) {
      return undefined;
    }
    const { messages, action } = made;
    return {
      ids: messages.map(({ id }) => id),
      make: async () => {
        if (action !== undefined) {
          await store.organizeAll(messages, action);
        }
      },
    };
  },
  reported,
  undo: store.undo,
});

// A Gmail or Microsoft connection's part of a selection.
export const gmailPart = (
  store: Readonly<GmailInbox>,
  selected: Selected<GmailMessage, GmailAction>,
) =>
  part(selected, store, (change, ids) => {
    const state = store.getSnapshot();
    const notice =
      state.kind === 'ready' && 'sync' in state
        ? current(state.notice, change, ids)
        : undefined;
    // Undo returns the messages only when it can tell where each one was.
    return notice === undefined
      ? undefined
      : {
          undo: (notice.batch ?? [notice.message]).every(
            (message) => undoOf({ ...notice, message }) !== undefined,
          ),
          ready: true,
        };
  });

// An IMAP connection's part of a selection.
export const imapPart = (
  store: Readonly<ImapInbox>,
  selected: Selected<ImapMessage, ImapAction>,
) =>
  part(selected, store, (change, ids) => {
    const state = store.getSnapshot();
    const notice =
      state.kind === 'ready' ? current(state.notice, change, ids) : undefined;
    // A move under way offers its Undo, which waits until the server says where it went.
    return notice === undefined || state.kind !== 'ready'
      ? undefined
      : {
          undo:
            notice.undoable === true &&
            (state.undo ||
              ids.some((id) => state.organizing?.includes(id) === true)),
          ready: state.undo,
        };
  });

// Each part's plan for `change`, leaving out parts it changes nothing in; undefined unless every
// part can take it and it changes something.
const plans = (parts: readonly SelectedPart[], change: SelectionChange) => {
  const each = parts.map((selected) => ({
    part: selected,
    plan: selected.plan(change),
  }));
  const made = each.flatMap(({ part: selected, plan }) =>
    plan === undefined || plan.ids.length === 0
      ? []
      : [{ part: selected, ...plan }],
  );
  return each.some(({ plan }) => plan === undefined) || made.length === 0
    ? undefined
    : made;
};

// The changes the selection offers: Archive and Delete when every selected message takes them,
// Mark as Read when some message is unread, otherwise Mark as Unread.
export const selectionOffers = (parts: readonly SelectedPart[]) =>
  selectionChanges.filter((change) => plans(parts, change) !== undefined);

// A change made to a selection, part by part.
export type SelectionMade = Readonly<{
  change: SelectionChange;
  parts: ReadonlyArray<
    Readonly<{ part: SelectedPart; ids: readonly string[] }>
  >;
  // Settles once every connection settled its part, whichever failed.
  settled: Promise<unknown>;
}>;

// Asks each connection's store once for its part of the change; connections do not wait for each
// other. Undefined, changing nothing, unless the selection offers the change.
export const organizeSelection = (
  parts: readonly SelectedPart[],
  change: SelectionChange,
): SelectionMade | undefined => {
  const made = plans(parts, change);
  return made === undefined
    ? undefined
    : {
        change,
        parts: made.map(({ part: selected, ids }) => ({
          part: selected,
          ids,
        })),
        settled: Promise.allSettled(made.map(({ make }) => make())),
      };
};

// The selection's one outcome while every connection's latest notice is still its part of the
// change: how many messages changed, and one Undo when every part offers one. `ready` is false
// while an IMAP move still has to learn where the server put it.
export const selectionOutcome = ({ change, parts }: SelectionMade) => {
  const reported = parts.map(({ part: selected, ids }) =>
    selected.reported(change, ids),
  );
  if (reported.some((report) => report === undefined)) {
    return undefined;
  }
  const count = parts.reduce((sum, { ids }) => sum + ids.length, 0);
  return reported.every((report) => report?.undo === true)
    ? {
        change,
        count,
        undo: {
          ready: reported.every((report) => report?.ready === true),
          run: () =>
            Promise.allSettled(
              parts.map(({ part: selected }) => selected.undo()),
            ),
        },
      }
    : { change, count };
};
