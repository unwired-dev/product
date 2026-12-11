import type { Translate } from '@private-email/localization';
import type {
  SelectedRow,
  SelectionChange,
  SelectionMade,
} from '@private-email/mail-core/bulk-selection';
import type { MenuSection } from '@private-email/mail-core/context-menu';

import {
  organizeSelection,
  selectionOffers,
  selectionOutcome,
} from '@private-email/mail-core/bulk-selection';
import { useEffect, useState } from 'react';

import type { OrganizeKey } from './design.tsx';

import { useLocalization } from './localization.ts';
import { usePinMessages } from './pins.tsx';
import { usePalette } from './theme.ts';

type Listed = Readonly<{
  mailbox: Readonly<{ id: string }>;
  message: Readonly<{
    id: string;
    threadId?: string;
    unread: boolean;
    sender: string;
  }>;
}>;

const keyOf = ({ mailbox, message }: Listed) => `${mailbox.id}\n${message.id}`;
const noConnections: ReadonlySet<string> = new Set();
const noSections: readonly MenuSection[] = [];

// Selecting messages in iPhone's and iPad's Inbox (#3528, #3547): `keys` are the listed messages in
// list order. Another view, mailbox or search, named by `scope`, ends selecting, and a message that
// leaves the list is no longer selected.
function useListSelection(keys: readonly string[], scope: string) {
  const [state, setState] = useState<
    Readonly<{
      scope: string;
      chosen: ReadonlySet<string>;
      // The row last tapped or extended to, which Shift-Down and Shift-Up extend from.
      last?: string | undefined;
      // Set anew by each Shift-Down or Shift-Up, which scrolls `last` into view.
      extended?: object;
      // The latest Pin or Unpin of the selection, which alone may narrow it once storage answers.
      request?: object;
    }>
  >();
  if (state !== undefined && state.scope !== scope) {
    setState(undefined);
  }
  const selecting = state?.scope === scope;
  const chosen = selecting ? keys.filter((key) => state.chosen.has(key)) : [];
  // A row that leaves the list, as a filter hides it, does not come back selected.
  if (selecting && chosen.length < state.chosen.size) {
    setState({ ...state, chosen: new Set(chosen) });
  }
  return {
    selecting,
    chosen: new Set(chosen),
    // Whether every listed message is selected, so Select All deselects them.
    all: keys.length > 0 && chosen.length === keys.length,
    start: () => {
      setState({ scope, chosen: new Set() });
    },
    end: () => {
      setState(undefined);
    },
    // Keeps the row Shift-Down and Shift-Up extend from.
    selectAll: (all: boolean) => {
      setState((current) => ({
        scope,
        chosen: new Set(all ? keys : []),
        last: current?.last,
      }));
    },
    // A tap selects or deselects its row.
    toggle: (key: string) => {
      setState((current) => {
        const next = new Set(current?.chosen);
        if (!next.delete(key)) {
          next.add(key);
        }
        return { scope, chosen: next, last: key };
      });
    },
    // Shift-Down and Shift-Up (`step` 1 and -1) select the message after or before the one last
    // tapped or extended to, or the first or last with none; a selected one stays selected (#3877).
    extend: (step: 1 | -1) => {
      setState((current) => {
        if (current?.scope !== scope) {
          return current;
        }
        const at = current.last === undefined ? -1 : keys.indexOf(current.last);
        const first = step === 1 ? 0 : keys.length - 1;
        const next = keys[at === -1 ? first : at + step];
        return next === undefined
          ? current
          : {
              scope,
              chosen: new Set([...current.chosen, next]),
              last: next,
              extended: {},
            };
      });
    },
    // The latest Shift-Down or Shift-Up, once rendered, and the message it selected.
    extended: selecting ? state?.extended : undefined,
    last: selecting ? state?.last : undefined,
    // The latest Pin or Unpin of the selection, while the person has not changed it since.
    requested: state?.request,
    // fallow-ignore-start code-duplication -- The apps share no UI package; the Mac window and iPad's selection pane pin a selection's Threads the same way.
    // Starts a Pin or Unpin of the selection, replacing any pending one as the one that narrows it.
    request: () => {
      const request = {};
      setState((current) => current && { ...current, request });
      return request;
    },
    // Keeps those of `kept` still selected, or ends selecting when none is, while `request` is the
    // latest Pin or Unpin and the person has not changed the selection since.
    narrow: (request: object, kept: readonly string[]) => {
      setState((current) => {
        if (current?.request !== request) {
          return current;
        }
        const left = kept.filter((key) => current.chosen.has(key));
        return left.length === 0
          ? undefined
          : { ...current, chosen: new Set(left) };
      });
    },
    // fallow-ignore-end code-duplication
  };
}

// The More menu's Select Messages.
const selectMenu = (t: Translate, run: () => void) => [
  {
    items: [
      {
        key: 'select',
        title: t('selection.selectMessages'),
        symbol: 'checkmark.circle.fill',
        run,
      },
    ],
  },
];

// The last change, and the connections it asked, whose own reports its toast replaces while it
// stands: until every part settles, and afterwards while it has one outcome.
function useMade() {
  const [made, setMade] =
    useState<
      Readonly<{ made: SelectionMade; connections: ReadonlySet<string> }>
    >();
  const [settled, setSettled] = useState<SelectionMade>();
  // Only the latest change settles; an earlier one that finishes later stays replaced.
  useEffect(() => {
    let latest = true;
    const settle = async (change: SelectionMade) => {
      await change.settled;
      if (latest) {
        setSettled(change);
      }
    };
    if (made !== undefined) {
      void settle(made.made);
    }
    return () => {
      latest = false;
    };
  }, [made]);
  const outcome = made === undefined ? undefined : selectionOutcome(made.made);
  // Once its one outcome has been shown and is gone, the connections report their own at once.
  const [shown, setShown] = useState<SelectionMade>();
  if (made !== undefined && outcome !== undefined && shown !== made.made) {
    setShown(made.made);
  }
  const standing =
    made !== undefined &&
    (outcome !== undefined || (settled !== made.made && shown !== made.made));
  return {
    made: made?.made,
    setMade,
    reported: {
      connections: standing ? made.connections : noConnections,
      announced: outcome !== undefined,
    },
  };
}

// A message opened while selecting, as by a notification, takes the reader back.
function useEndOnOpen(
  opened: string,
  selection: Readonly<{ selecting: boolean; end: () => void }>,
) {
  const [shown, setShown] = useState(opened);
  if (opened !== shown) {
    setShown(opened);
    if (opened !== '' && selection.selecting) {
      selection.end();
    }
  }
}

// iPad's parts beside the reader (#3547): Select beside the command input, which closes the reader
// whose place the selection takes, then Done, Select All in the title row and the reader's pane.
function besideReader<Pane>(
  t: Translate,
  {
    beside,
    offered,
    selection,
    onClose,
    selectAll,
    pane,
  }: Readonly<{
    beside: boolean;
    offered: boolean;
    selection: Readonly<{
      selecting: boolean;
      start: () => void;
      end: () => void;
    }>;
    onClose: (() => void) | undefined;
    selectAll: Readonly<{ label: string; onPress: () => void }>;
    pane: Pane;
  }>,
) {
  if (beside && selection.selecting) {
    return {
      select: {
        label: t('selection.done'),
        onPress: selection.end,
        done: true,
      },
      selectAll,
      pane,
    };
  }
  const select =
    beside && offered
      ? {
          label: t('selection.select'),
          onPress: () => {
            onClose?.();
            selection.start();
          },
        }
      : undefined;
  return { select, selectAll: undefined, pane: undefined };
}

// Pin, or Unpin when every chosen message's Thread is pinned, of the chosen messages' Threads, as
// the selection pane's item.
function useSelectionPin<Item extends Listed>({
  chosen,
  pinned,
  selection,
}: Readonly<{
  chosen: readonly Item[];
  pinned: (connection: string, message: Item['message']) => boolean;
  selection: Readonly<{
    requested: object | undefined;
    request: () => object;
    narrow: (request: object, kept: readonly string[]) => void;
  }>;
}>) {
  const { t } = useLocalization();
  const pinMessages = usePinMessages();
  // The Pin or Unpin being written, and whether it unpins; until it settles the pane keeps its label
  // and another press does nothing, while its selection stands.
  const [pinning, setPinning] =
    useState<Readonly<{ request: object; unpins: boolean }>>();
  const allPinned =
    chosen.length > 0 &&
    chosen.every(({ mailbox, message }) => pinned(mailbox.id, message));
  // Like a change, Pin and Unpin end selecting once storage keeps them; until then the messages
  // whose Threads it refused stay selected, unless the selection changed or another Pin or Unpin
  // started meanwhile. Storage skips the Threads it already holds as asked, after any earlier Pin or
  // Unpin, so the ones left selected still offer Pin.
  const pending =
    pinning?.request === selection.requested ? pinning : undefined;
  // fallow-ignore-start code-duplication -- The apps share no UI package; the Mac window and iPad's selection pane pin a selection's Threads the same way.
  const write = async () => {
    if (pending !== undefined) {
      return;
    }
    const request = selection.request();
    setPinning({ request, unpins: allPinned });
    const refused = await pinMessages(
      chosen.map(({ mailbox, message }) => ({
        connection: mailbox.id,
        message,
      })),
      allPinned,
    ).finally(() => {
      setPinning((current) =>
        current?.request === request ? undefined : current,
      );
    });
    selection.narrow(
      request,
      refused.map(({ connection, message }) =>
        keyOf({ mailbox: { id: connection }, message }),
      ),
    );
  };
  // fallow-ignore-end code-duplication
  const unpins = pending?.unpins ?? allPinned;
  return {
    item: {
      id: unpins ? 'unpin' : 'pin',
      symbol: unpins ? ('pin.slash' as const) : ('pin' as const),
      label: t(unpins ? 'contextMenu.unpin' : 'contextMenu.pin'),
      enabled: chosen.length > 0,
    },
    pin: () => {
      void write();
    },
  };
}

// The Inbox selection on iPhone and beside iPad's reader: the listed messages, Drafts and the Outbox
// left out, and each one as its connection takes a change (`rowOf`). Gives iPhone's navigation bar
// More menu or Select All and Done and its count as the title; iPad's Select or Done, Select All
// and its "N of M selected" subtitle, and the reader's selection pane; each row's selection circle,
// the changes and the one outcome of the last change, whose connections' own reports its toast
// replaces while every part stands; until every part settles, one that reported first waits.
// fallow-ignore-next-line complexity -- Its one Pin hook adds the point over the limit; the iPhone and iPad selection suites cover each branch.
export function useInboxSelection<Item extends Listed>({
  listed,
  scope,
  searching,
  toolbar,
  beside,
  opened,
  onClose,
  rowOf,
  pinned,
}: {
  readonly listed: readonly Item[];
  readonly scope: string;
  readonly searching: boolean;
  // Whether the Inbox has iPhone's bar and toolbar, which select.
  readonly toolbar: boolean;
  // Whether the list sits beside iPad's reader, which selects too and shows the selection (#3547).
  readonly beside: boolean;
  // The message open in the reader, as `mailbox\nid`, or ''. Opening one ends selecting.
  readonly opened: string;
  // Closes the reader, as Select does beside it.
  readonly onClose: (() => void) | undefined;
  readonly rowOf: (item: Item) => SelectedRow | undefined;
  // Whether a message's Thread is pinned in its connection.
  readonly pinned: (connection: string, message: Item['message']) => boolean;
}) {
  const { t } = useLocalization();
  const colors = usePalette();
  const byKey = new Map(listed.map((item) => [keyOf(item), item]));
  const selection = useListSelection([...byKey.keys()], scope);
  const { made, setMade, reported } = useMade();
  useEndOnOpen(opened, selection);
  // A window that narrows past the list beside the reader loses Done and the pane: selecting ends.
  if (selection.selecting && !toolbar && !beside) {
    selection.end();
  }
  const chosen = [...byKey.values()].filter((item) =>
    selection.chosen.has(keyOf(item)),
  );
  const rows = chosen.flatMap((item) => {
    const row = rowOf(item);
    return row === undefined ? [] : [row];
  });
  const offers = rows.length === chosen.length ? selectionOffers(rows) : [];
  // Asks each connection once for its part, and ends selecting.
  const change = (asked: SelectionChange) => {
    const making = organizeSelection(rows, asked);
    if (making !== undefined) {
      setMade({
        made: making,
        connections: new Set(
          chosen
            .filter(({ message }) => asked !== 'read' || message.unread)
            .map(({ mailbox }) => mailbox.id),
        ),
      });
      selection.end();
    }
  };
  const pinning = useSelectionPin({ chosen, pinned, selection });
  // Mark keeps the Select Messages frames' envelope with its dot, whichever way it marks.
  const changes = [markOf(chosen), 'archive', 'trash'] as const;
  const symbols = {
    read: 'envelope.badge',
    unread: 'envelope.badge',
    archive: 'archivebox',
    trash: 'trash',
  } as const;
  const selecting = {
    selectAllLabel: t(
      selection.all ? 'selection.deselectAll' : 'selection.selectAll',
    ),
    doneLabel: t('selection.done'),
    accent: colors.accentFill,
    onSelectAll: () => {
      selection.selectAll(!selection.all);
    },
    onDone: selection.end,
  };
  // Runs the change a toolbar item or pane button names.
  const run = (id: string) => {
    const asked = changes.find((each) => each === id);
    if (asked !== undefined) {
      change(asked);
    }
  };
  const items = changes.map((id) => ({
    id,
    symbol: symbols[id],
    label: t(`contextMenu.${id}`),
    enabled: offers.includes(id),
    destructive: id === 'trash',
  }));
  const counted = { selected: chosen.length, total: byKey.size };
  // Selecting starts while the list has messages and search is closed.
  const offered = byKey.size > 0 && !searching;
  const chrome = selection.selecting
    ? selecting
    : {
        menuLabel: t('message.more'),
        menu: offered ? selectMenu(t, selection.start) : noSections,
      };
  return {
    made,
    reported,
    // The navigation bar's More (…) menu, or Select All and Done while selecting.
    chrome: toolbar ? chrome : undefined,
    // While selecting, the count is iPhone's bar title alone, and iPad's subtitle.
    heading: (heading: Readonly<{ title: string; subtitle: string }>) =>
      selection.selecting
        ? selectingHeading(t, { heading, beside, counted })
        : heading,
    ...besideReader(t, {
      beside,
      offered,
      selection,
      onClose,
      selectAll: {
        label: selecting.selectAllLabel,
        onPress: selecting.onSelectAll,
      },
      pane: {
        count: chosen.length,
        senders: [...new Set(chosen.map(({ message }) => message.sender))],
        items,
        pin: pinning.item,
        onPin: pinning.pin,
        onItem: run,
      },
    }),
    selecting: selection.selecting,
    // While selecting, a hardware keyboard's E and Delete press Archive and Delete while the
    // selection offers them, and Shift-L the pane's Pin, as on the Mac (#3746, #3869).
    organize: selection.selecting
      ? (kind: OrganizeKey) => {
          if (kind !== 'pin') {
            if (offers.includes(kind)) {
              change(kind);
            }
          } else if (beside && pinning.item.enabled) {
            pinning.pin();
          }
        }
      : undefined,
    // While selecting, a hardware keyboard's Command-A selects every message, never deselecting,
    // Escape ends selecting, as Done does (#3861), and Shift-Down and Shift-Up extend it (#3877).
    keys: selection.selecting
      ? {
          // When every message is selected, keeps any pending Pin or Unpin request.
          selectAll: () => {
            if (!selection.all) {
              selection.selectAll(true);
            }
          },
          done: selection.end,
          extendDown: () => {
            selection.extend(1);
          },
          extendUp: () => {
            selection.extend(-1);
          },
        }
      : undefined,
    // The message the latest Shift-Down or Shift-Up selected, set anew by each, which the list
    // scrolls into view.
    extended:
      selection.extended === undefined || selection.last === undefined
        ? undefined
        : { item: byKey.get(selection.last), at: selection.extended },
    // A row's selection circle while selecting: whether it is selected.
    checked: (item: Item) =>
      selection.selecting ? selection.chosen.has(keyOf(item)) : undefined,
    // Whether this row and the one drawn below it are both selected, which iPad's seam joins.
    joined: (
      item: Item,
      below:
        | Item
        | Readonly<{ outbox: unknown }>
        | Readonly<{ draft: unknown }>
        | undefined,
    ) =>
      selection.chosen.has(keyOf(item)) &&
      below !== undefined &&
      !('outbox' in below || 'draft' in below) &&
      selection.chosen.has(keyOf(below)),
    // While selecting, a tap selects or deselects the row instead of opening it.
    toggled: (item: Item) => {
      if (selection.selecting) {
        selection.toggle(keyOf(item));
      }
      return selection.selecting;
    },
    toolbar: selection.selecting
      ? {
          selectionItems: items,
          onSelectionItem: ({
            nativeEvent,
          }: Readonly<{ nativeEvent: Readonly<{ id: string }> }>) => {
            run(nativeEvent.id);
          },
        }
      : undefined,
  };
}

// Mark as Unread once none is unread, Mark as Read otherwise.
function markOf(chosen: readonly Listed[]) {
  return chosen.length > 0 && chosen.every(({ message }) => !message.unread)
    ? 'unread'
    : 'read';
}

// The heading while selecting: iPad keeps the title over "N of M selected"; iPhone's count is its
// bar title alone.
function selectingHeading(
  t: Translate,
  {
    heading,
    beside,
    counted,
  }: Readonly<{
    heading: Readonly<{ title: string }>;
    beside: boolean;
    counted: Readonly<{ selected: number; total: number }>;
  }>,
) {
  return beside
    ? { title: heading.title, subtitle: t('selection.status', counted) }
    : {
        title: t('selection.count', { count: counted.selected }),
        subtitle: undefined,
      };
}
