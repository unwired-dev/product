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

import { useLocalization } from './localization.ts';
import { usePalette } from './theme.ts';

type Listed = Readonly<{
  mailbox: Readonly<{ id: string }>;
  message: Readonly<{ id: string; unread: boolean }>;
}>;

const keyOf = ({ mailbox, message }: Listed) => `${mailbox.id}\n${message.id}`;
const noConnections: ReadonlySet<string> = new Set();
const noSections: readonly MenuSection[] = [];

// Selecting messages in iPhone's Inbox (#3528): `keys` are the listed messages in list order.
// Another view, mailbox or search, named by `scope`, ends selecting, and a message that leaves the
// list is no longer selected.
function useListSelection(keys: readonly string[], scope: string) {
  const [state, setState] =
    useState<Readonly<{ scope: string; chosen: ReadonlySet<string> }>>();
  if (state !== undefined && state.scope !== scope) {
    setState(undefined);
  }
  const selecting = state?.scope === scope;
  const chosen = selecting ? keys.filter((key) => state.chosen.has(key)) : [];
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
    selectAll: (all: boolean) => {
      setState({ scope, chosen: new Set(all ? keys : []) });
    },
    // A tap selects or deselects its row.
    toggle: (key: string) => {
      setState((current) => {
        const next = new Set(current?.chosen);
        if (!next.delete(key)) {
          next.add(key);
        }
        return { scope, chosen: next };
      });
    },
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

// iPhone's Inbox selection: the listed messages, Drafts and the Outbox left out, and each one as
// its connection takes a change (`rowOf`). Gives the navigation bar's More menu or Select All and
// Done, the count as the title, each row's selection circle, the toolbar's changes and the one
// outcome of the last change, whose connections' own reports its toast replaces while every part
// stands; until every part settles, one that reported first waits.
export function useInboxSelection<Item extends Listed>({
  listed,
  scope,
  searching,
  toolbar,
  rowOf,
}: {
  readonly listed: readonly Item[];
  readonly scope: string;
  readonly searching: boolean;
  // Whether the Inbox has iPhone's bar and toolbar, the only ones that select.
  readonly toolbar: boolean;
  readonly rowOf: (item: Item) => SelectedRow | undefined;
}) {
  const { t } = useLocalization();
  const colors = usePalette();
  const byKey = new Map(listed.map((item) => [keyOf(item), item]));
  const selection = useListSelection([...byKey.keys()], scope);
  const { made, setMade, reported } = useMade();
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
  // Mark as Unread once none is unread. Mark keeps the Select Messages frames' envelope with its
  // dot, whichever way it marks.
  const changes = [
    chosen.length > 0 && chosen.every(({ message }) => !message.unread)
      ? 'unread'
      : 'read',
    'archive',
    'trash',
  ] as const;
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
  const chrome = selection.selecting
    ? selecting
    : {
        menuLabel: t('message.more'),
        menu:
          byKey.size > 0 && !searching
            ? selectMenu(t, selection.start)
            : noSections,
      };
  return {
    made,
    reported,
    // The navigation bar's More (…) menu, or Select All and Done while selecting.
    chrome: toolbar ? chrome : undefined,
    // While selecting, the count is the bar's title alone.
    heading: (shown: Readonly<{ title: string; subtitle: string }>) =>
      selection.selecting
        ? {
            title: t('selection.count', { count: chosen.length }),
            subtitle: undefined,
          }
        : shown,
    // A row's selection circle while selecting: whether it is selected.
    checked: (item: Item) =>
      selection.selecting ? selection.chosen.has(keyOf(item)) : undefined,
    // While selecting, a tap selects or deselects the row instead of opening it.
    toggled: (item: Item) => {
      if (selection.selecting) {
        selection.toggle(keyOf(item));
      }
      return selection.selecting;
    },
    toolbar: selection.selecting
      ? {
          selectionItems: changes.map((id) => ({
            id,
            symbol: symbols[id],
            label: t(`contextMenu.${id}`),
            enabled: offers.includes(id),
            destructive: id === 'trash',
          })),
          onSelectionItem: ({
            nativeEvent,
          }: Readonly<{ nativeEvent: Readonly<{ id: string }> }>) => {
            const asked = changes.find((id) => id === nativeEvent.id);
            if (asked !== undefined) {
              change(asked);
            }
          },
        }
      : undefined,
  };
}
