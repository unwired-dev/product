import type { Message } from '@private-email/mail-core';
import type {
  SelectedRow,
  SelectionChange,
  SelectionMade,
} from '@private-email/mail-core/bulk-selection';
import type { ImapMessage } from '@private-email/mail-core/imap-inbox';
import type { GmailMessage } from '@private-email/mail-core/inbox-store';
import type { ReactNode, RefObject } from 'react';

import {
  organizeSelection,
  selectionOffers,
  selectionOutcome,
} from '@private-email/mail-core/bulk-selection';
import { radius, spacing } from '@private-email/mail-core/theme';
import { createContext, use, useEffect, useState } from 'react';
import { Pressable, StyleSheet, Text, View } from 'react-native';

import type { InboxMailbox } from './private-storage.ts';

import {
  useMenuCommand,
  usePaletteClose,
  useWindowIdentifier,
} from './command-palette.tsx';
import { Glass, GlassGroup, SFSymbol, ToolbarButton } from './design.tsx';
import { styles as inboxStyles } from './inbox-styles.ts';
import { Label } from './label.tsx';
import { useLocalization } from './localization.ts';
import { ReaderToolbar } from './message-detail.tsx';
import { ActionButton, useFocusRing } from './organize.tsx';
import { usePinMessages } from './pins.tsx';
import { windowHost } from './settings-window-client.ts';
import { textStyles, usePalette } from './theme.ts';

const styles = StyleSheet.create({
  fill: { flex: 1 },
  // Centred in the whole reader with the toolbar floating above, 20pt above the middle as the frame
  // draws it.
  pane: {
    position: 'absolute',
    top: 0,
    right: 0,
    bottom: 0,
    left: 0,
    alignItems: 'center',
    justifyContent: 'center',
    paddingHorizontal: spacing.xxxl,
    paddingBottom: spacing.xxxl,
    gap: 10,
  },
  tile: {
    width: 72,
    height: 72,
    alignItems: 'center',
    justifyContent: 'center',
    borderRadius: radius.paneTile,
    borderCurve: 'continuous',
  },
  title: { ...textStyles.title2, textAlign: 'center' },
  names: { ...textStyles.body, textAlign: 'center' },
  actions: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    justifyContent: 'center',
    gap: spacing.s,
    paddingTop: spacing.m,
  },
  action: {
    minWidth: 130,
    minHeight: 28,
    flexDirection: 'row',
    alignItems: 'center',
    gap: 6,
    paddingHorizontal: 12,
    borderWidth: 2,
    borderRadius: radius.control,
    borderCurve: 'continuous',
  },
  label: { ...textStyles.body },
  hint: { ...textStyles.subheadline, textAlign: 'center' },
  group: { gap: 2 },
  // Select and Done, in the list's title row: a 28pt capsule 18pt down and 14pt in from the trailing
  // edge, as the List Header frame draws it.
  selectButton: {
    minHeight: 28,
    justifyContent: 'center',
    marginTop: 18,
    marginRight: 14,
    // With the 2pt focus border, the label sits 12pt in.
    paddingHorizontal: 10,
    borderWidth: 2,
    borderRadius: radius.chip,
    borderCurve: 'continuous',
  },
  // The glass fills the whole 28pt capsule, under the focus ring's border.
  selectGlass: {
    position: 'absolute',
    top: -2,
    right: -2,
    bottom: -2,
    left: -2,
  },
  selectLabel: { ...textStyles.body },
  doneLabel: { ...textStyles.bodyEmphasized },
});

// Select, a glass capsule, starts selecting; Done, filled, ends it.
function SelectButton({
  label,
  done = false,
  onPress,
}: {
  readonly label: string;
  readonly done?: boolean;
  readonly onPress: () => void;
}) {
  const colors = usePalette();
  const ring = useFocusRing();
  return (
    <Pressable
      accessibilityLabel={label}
      accessibilityRole="button"
      focusable
      onBlur={ring.handleBlur}
      onFocus={ring.handleFocus}
      onPress={onPress}
      style={[
        styles.selectButton,
        {
          // Glass casts the small shadow GlassGroup gives toolbar glass.
          backgroundColor: done ? colors.accentFill : colors.surfaceContent,
          boxShadow: done ? undefined : colors.smallGlassShadow,
          borderColor: ring.border,
        },
      ]}>
      {done ? null : (
        <View
          collapsable={false}
          style={styles.selectGlass}>
          <Glass cornerRadius={radius.chip} />
        </View>
      )}
      <Text
        style={
          done
            ? [styles.doneLabel, { color: colors.accentOnFill }]
            : [styles.selectLabel, { color: colors.textPrimary }]
        }>
        {label}
      </Text>
    </Pressable>
  );
}

// The messages selected in the list, one key per message.
type Selecting = Readonly<{
  scope: string;
  chosen: ReadonlySet<string>;
  // The row last clicked, which Shift-click extends from.
  last?: string | undefined;
  // The latest Pin or Unpin of the selection, which alone may narrow it once storage answers.
  request?: object;
  // Set anew by each Extend Selection, which scrolls `last` into view upward or downward.
  extended?: Readonly<{ up: boolean }>;
}>;

// A listed row: its own ID, and the key of the message it lists.
type Row = Readonly<{ row: string; key: string }>;

// The selection still made in `scope`, without the messages `keys` no longer lists; unchanged when
// it lists every one.
function keptIn(
  state: Selecting | undefined,
  scope: string,
  keys: readonly string[],
) {
  if (state?.scope !== scope) {
    return undefined;
  }
  const listed = new Set(keys);
  const chosen = [...state.chosen].filter((key) => listed.has(key));
  return chosen.length === state.chosen.size
    ? state
    : { ...state, chosen: new Set(chosen) };
}

// Shift-Down and Shift-Up (`step` 1 and -1) select the row after or before the one last clicked or
// extended to, which Shift-click then extends from. Outside selecting they start selecting with row
// `from` and the row after or before it, or `from` alone at the list's end, or with the first or
// last row when `from` is -1. Gives the selection, if any.
function extended(
  rows: readonly Row[],
  current: Selecting | undefined,
  {
    step,
    from,
    scope,
  }: Readonly<{ step: 1 | -1; from: number; scope: string }>,
) {
  const at =
    current === undefined
      ? from
      : rows.findIndex(({ row }) => row === current.last);
  const first = step === 1 ? 0 : rows.length - 1;
  const beyond = at === -1 ? first : at + step;
  const to = rows[beyond] === undefined && current === undefined ? at : beyond;
  const next = rows[to];
  if (next === undefined) {
    return undefined;
  }
  const kept = current?.chosen ?? rows.slice(at, at + 1).map(({ key }) => key);
  return {
    scope,
    chosen: new Set([...kept, next.key]),
    last: next.row,
    extended: { up: step === -1 },
  };
}

// Selecting messages in the list (#3527): `rows` in list order, a message listed twice once per
// row. Another view, mailbox or search, named by `scope`, ends selecting, and a message that leaves
// the list is no longer selected.
function useListSelection(rows: readonly Row[], scope: string) {
  const keys = [...new Set(rows.map(({ key }) => key))];
  const [state, setState] = useState<Selecting>();
  const made = keptIn(state, scope, keys);
  if (made !== state) {
    setState(made);
  }
  const selecting = made !== undefined;
  const end = () => {
    setState(undefined);
  };
  useClearSelection(selecting, end);
  return {
    selecting,
    chosen: selecting ? keys.filter((key) => made.chosen.has(key)) : [],
    start: () => {
      setState({ scope, chosen: new Set() });
    },
    end,
    selectAll: () => {
      setState({ scope, chosen: new Set(keys) });
    },
    // A click selects or deselects its row; Shift-click selects every row from the last clicked.
    toggle: (row: string, extend: boolean) => {
      setState((current) => {
        const chosen = new Set(current?.chosen);
        const at = rows.findIndex((each) => each.row === row);
        const from = rows.findIndex((each) => each.row === current?.last);
        if (extend && from !== -1 && at !== -1) {
          for (const { key } of rows.slice(
            Math.min(from, at),
            Math.max(from, at) + 1,
          )) {
            chosen.add(key);
          }
        } else {
          const key = rows[at]?.key;
          if (key !== undefined && !chosen.delete(key)) {
            chosen.add(key);
          }
        }
        return { scope, chosen, last: row };
      });
    },
    // Shift-Down and Shift-Up (`step` 1 and -1), as `extended` describes, from the selection after
    // every change still to render.
    extend: (step: 1 | -1, from: number) => {
      setState(
        (current) =>
          extended(rows, keptIn(current, scope, keys), { step, from, scope }) ??
          current,
      );
    },
    // The latest Extend Selection, once rendered, and the index of the row it selected.
    extended: made?.extended,
    last: rows.findIndex(({ row }) => row === made?.last),
    // Starts a Pin or Unpin of the selection, replacing any pending one as the one that narrows it.
    request: () => {
      const request = {};
      setState((current) => current && { ...current, request });
      return request;
    },
    // Keeps those of `kept` still listed selected, or ends selecting when none is, while `request`
    // is the latest Pin or Unpin and the person has not changed the selection since.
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
    state: made,
  };
}

// The selection's pane, which the window shows in the reader's place while messages are selected.
export const SelectionPaneContext = createContext<ReactNode>(undefined);

export function SelectionOrReader({
  children,
}: {
  readonly children: ReactNode;
}) {
  return use(SelectionPaneContext) ?? children;
}

// The selected messages, as the Bulk Selection frame draws them: how many, their senders, Mark as
// Read or Mark as Unread and Pin or Unpin, and the toolbar's Archive and Delete when every
// selected message takes them.
function SelectedMessages({
  count,
  senders,
  offers,
  pinned,
  onChange,
  onPin,
}: {
  readonly count: number;
  readonly senders: readonly string[];
  readonly offers: readonly SelectionChange[];
  // Whether every selected message's Thread is pinned, so Pin unpins them.
  readonly pinned: boolean;
  readonly onChange: (change: SelectionChange) => void;
  readonly onPin: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const placing = offers.filter(
    (change) => change === 'archive' || change === 'trash',
  );
  const reading = offers.find(
    (change) => change === 'read' || change === 'unread',
  );
  // Edit's hidden Archive (E), Delete (Delete) and Pin (Shift-L) press the matching button while
  // the selection offers it; Pin also unpins.
  useMenuCommand('organize', (action) => {
    const change = placing.find((offered) => offered === action);
    if (change !== undefined) {
      onChange(change);
    } else if (action === 'pin') {
      onPin();
    }
  });
  return (
    <View style={styles.fill}>
      <View style={styles.pane}>
        <View style={[styles.tile, { backgroundColor: colors.fillQuiet }]}>
          <SFSymbol
            name="tray.2"
            size={25}
            color={colors.textSecondary}
          />
        </View>
        <Label
          accessibilityRole="header"
          style={[styles.title, { color: colors.textPrimary }]}>
          {t('selection.selected', { count })}
        </Label>
        <Label
          numberOfLines={2}
          style={[styles.names, { color: colors.textSecondary }]}>
          {senders.join(', ')}
        </Label>
        <View style={styles.actions}>
          {reading === undefined ? null : (
            <ActionButton
              style={styles.action}
              icon={reading === 'read' ? 'envelope.open' : 'envelope.badge'}
              label={t(`contextMenu.${reading}`)}
              onPress={() => {
                onChange(reading);
              }}
            />
          )}
          <ActionButton
            style={styles.action}
            icon={pinned ? 'pin.slash' : 'pin'}
            iconSize={8}
            iconWidth={10}
            label={t(pinned ? 'contextMenu.unpin' : 'contextMenu.pin')}
            onPress={onPin}
          />
        </View>
        <Label style={[styles.hint, { color: colors.textSecondary }]}>
          {t('selection.hint')}
        </Label>
      </View>
      {/* After the pane, so the toolbar floats above it. */}
      {placing.length === 0 ? null : (
        <ReaderToolbar>
          <GlassGroup style={styles.group}>
            {placing.map((change) => (
              <ToolbarButton
                key={change}
                icon={change === 'archive' ? 'archivebox' : 'trash'}
                label={t(`contextMenu.${change}`)}
                onPress={() => {
                  onChange(change);
                }}
              />
            ))}
          </GlassGroup>
        </ReaderToolbar>
      )}
    </View>
  );
}

// Select All after the subtitle's count while some listed message is not selected.
export function SelectAllLink({
  shown,
  onPress,
}: {
  readonly shown: boolean;
  readonly onPress: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  return shown ? (
    <Pressable
      accessibilityRole="button"
      onPress={onPress}>
      <Text
        numberOfLines={1}
        style={[inboxStyles.subtitleText, { color: colors.textSecondary }]}>
        {t('selection.selectAll')}
      </Text>
    </Pressable>
  ) : null;
}

// Select in the list's title row while it lists a message, and Done while selecting.
export function SelectToggle({
  selecting,
  listed,
  onStart,
  onEnd,
}: {
  readonly selecting: boolean;
  readonly listed: number;
  readonly onStart: () => void;
  readonly onEnd: () => void;
}) {
  const { t } = useLocalization();
  if (selecting) {
    return (
      <SelectButton
        label={t('selection.done')}
        done
        onPress={onEnd}
      />
    );
  }
  return listed === 0 ? null : (
    <SelectButton
      label={t('selection.select')}
      onPress={onStart}
    />
  );
}

type Listed = Message | GmailMessage | ImapMessage;

// A listed message a selection can hold; a server result offers no change to its message.
export type Selectable = Readonly<{
  mailbox: InboxMailbox;
  message: Listed;
  server: boolean;
}>;

const keyOf = (mailbox: string, message: string) => `${mailbox}\n${message}`;
// A listed row: the message's saved listing, or its result from the mail server when `server`.
const listingOf = (mailbox: string, message: string, server: boolean) =>
  `${keyOf(mailbox, message)}${server ? '\nserver' : ''}`;
const noConnections: ReadonlySet<string> = new Set();

// A selection's latest change, whose one toast stands in for the connections it asked until every
// part settles, and while every part stands.
function useSelectionMade(mailboxes: readonly string[]) {
  const [made, setMade] =
    useState<
      Readonly<{ made: SelectionMade; connections: ReadonlySet<string> }>
    >();
  const [settled, setSettled] = useState<SelectionMade>();
  useEffect(() => {
    if (made === undefined) {
      return;
    }
    // A newer change replaces this one, so it no longer settles.
    let current = true;
    const settle = async () => {
      await made.made.settled;
      if (current) {
        setSettled(made.made);
      }
    };
    void settle();
    return () => {
      current = false;
    };
  }, [made]);
  // A connection that leaves the window's Mail Profile takes the change's toast and Undo with it.
  if (
    made !== undefined &&
    ![...made.connections].every((id) => mailboxes.includes(id))
  ) {
    setMade(undefined);
  }
  const standing =
    made !== undefined &&
    (settled !== made.made || selectionOutcome(made.made) !== undefined);
  return {
    made: made?.made,
    reported: standing ? made.connections : noConnections,
    setMade,
  };
}

// Selecting the Inbox's listed messages (#3527), in list order, within `scope`: the pane shown in the
// reader's place, the subtitle's count, and the change made last.
// Selecting closes the reader, so a message `selected` since, as by a tapped notification, `end`s it.
export function useEndedByOpening(
  selected: Readonly<{ mailbox: string; id: string }> | undefined,
  end: () => void,
) {
  const opened =
    selected === undefined ? '' : `${selected.mailbox}\n${selected.id}`;
  const [shown, setShown] = useState(opened);
  if (opened !== shown) {
    setShown(opened);
    if (opened !== '') {
      end();
    }
  }
}

// Escape ends selecting as Done does; the app takes it only while the window reports it is
// selecting, so Escape otherwise reaches whatever else takes it. The open Command Palette takes it
// first, as when one of its rows has keyboard focus.
function useClearSelection(selecting: boolean, end: () => void) {
  const window = useWindowIdentifier();
  const closePalette = usePaletteClose();
  useEffect(() => {
    if (!selecting) {
      return undefined;
    }
    windowHost()?.setInboxSelecting(window, true);
    return () => {
      windowHost()?.setInboxSelecting(window, false);
    };
  }, [window, selecting]);
  useMenuCommand('clearSelection', closePalette ?? end);
}

// Pin, or Unpin when every chosen message's Thread is pinned, of the chosen messages' Threads; a
// refusal is explained in a sheet on `anchor`'s window.
function useSelectionPin({
  chosen,
  pinned,
  selection,
  anchor,
}: Readonly<{
  chosen: readonly Selectable[];
  pinned: (connection: string, message: Listed) => boolean;
  selection: ReturnType<typeof useListSelection>;
  anchor: RefObject<View | null>;
}>) {
  const pinMessages = usePinMessages(anchor);
  // The Pin or Unpin being written, and whether it unpins; until it settles the pane keeps its label
  // and another press does nothing, while its selection stands.
  const [pinning, setPinning] =
    useState<Readonly<{ request: object; unpins: boolean }>>();
  const allPinned = chosen.every(({ mailbox, message }) =>
    pinned(mailbox.id, message),
  );
  // Like a change, Pin and Unpin end selecting once storage keeps them; until then the messages
  // whose Threads it refused stay selected, unless the selection changed or another Pin or Unpin
  // started meanwhile. Storage skips the Threads it already holds as asked, after any earlier Pin or
  // Unpin, so the ones left selected still offer Pin.
  const pending =
    pinning?.request === selection.state?.request ? pinning : undefined;
  const pin = async () => {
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
      refused.map(({ connection, message }) => keyOf(connection, message.id)),
    );
  };
  return { unpins: pending?.unpins ?? allPinned, pin };
}

export function useInboxSelection({
  listed,
  mailboxes,
  scope,
  rowOf,
  pinned,
  pinAnchor,
  onClose,
}: {
  readonly listed: readonly Selectable[];
  // The window's Mailbox Connections.
  readonly mailboxes: readonly string[];
  readonly scope: string;
  // The listed message as a change takes it at its connection, when that connection can change it.
  readonly rowOf: (
    mailbox: InboxMailbox,
    message: Listed,
  ) => SelectedRow | undefined;
  readonly pinned: (connection: string, message: Listed) => boolean;
  readonly pinAnchor: RefObject<View | null>;
  readonly onClose: (() => void) | undefined;
}) {
  const { t } = useLocalization();
  // A message listed twice, saved and from the mail server, is selected once, as listed first.
  const selectable = new Map<string, Selectable>();
  for (const item of listed) {
    const key = keyOf(item.mailbox.id, item.message.id);
    if (!selectable.has(key)) {
      selectable.set(key, item);
    }
  }
  const selection = useListSelection(
    listed.map(({ mailbox, message, server }) => ({
      row: listingOf(mailbox.id, message.id, server),
      key: keyOf(mailbox.id, message.id),
    })),
    scope,
  );
  const { made, reported, setMade } = useSelectionMade(mailboxes);
  const chosen = selection.chosen.flatMap((key) => {
    const item = selectable.get(key);
    return item === undefined ? [] : [item];
  });
  const offerable = chosen.flatMap(({ mailbox, message, server }) => {
    const row = server ? undefined : rowOf(mailbox, message);
    return row === undefined ? [] : [row];
  });
  // fallow-ignore-start code-duplication -- The apps share no UI package; iPhone and iPad ask for a selection's change the same way.
  // Asks each connection once for its part, and ends selecting.
  const change = (asked: SelectionChange) => {
    const outcome = organizeSelection(offerable, asked);
    if (outcome !== undefined) {
      setMade({
        made: outcome,
        connections: new Set(
          chosen
            .filter(({ message }) => asked !== 'read' || message.unread)
            .map(({ mailbox }) => mailbox.id),
        ),
      });
      selection.end();
    }
  };
  // fallow-ignore-end code-duplication
  const { unpins, pin } = useSelectionPin({
    chosen,
    pinned,
    selection,
    anchor: pinAnchor,
  });
  const checked = new Set(selection.chosen);
  const total = selectable.size;
  // While selecting, the subtitle counts the selection and offers Select All until all are.
  const more = selection.selecting && chosen.length < total;
  const counted = { selected: chosen.length, total };
  const status = more
    ? t('selection.status', { context: 'more', ...counted })
    : t('selection.status', counted);
  return {
    selecting: selection.selecting,
    chosen: selection.chosen,
    listed: total,
    // The list's subtitle, which counts the selection while selecting.
    subtitle: (shown: string) => (selection.selecting ? status : shown),
    more,
    made,
    reported,
    // Whether a row shows a checked circle, while selecting.
    checked: (mailbox: string, message: string) =>
      selection.selecting ? checked.has(keyOf(mailbox, message)) : undefined,
    toggle: (
      row: Readonly<{ mailbox: string; message: string; server: boolean }>,
      extend: boolean,
    ) => {
      selection.toggle(listingOf(row.mailbox, row.message, row.server), extend);
    },
    // Select, and Edit › Select All (Command-A), start selecting in place of reading.
    start: (all: boolean) => {
      if (total === 0) {
        return;
      }
      onClose?.();
      if (all) {
        selection.selectAll();
      } else {
        selection.start();
      }
    },
    selectAll: selection.selectAll,
    // Extend Selection: as `useListSelection`'s, with `from` and `last` indexes into `listed`.
    extend: selection.extend,
    extended: selection.extended,
    last: selection.last,
    end: selection.end,
    pane:
      chosen.length === 0 ? undefined : (
        <SelectedMessages
          count={chosen.length}
          senders={[...new Set(chosen.map(({ message }) => message.sender))]}
          offers={
            offerable.length === chosen.length ? selectionOffers(offerable) : []
          }
          pinned={unpins}
          onChange={change}
          onPin={() => {
            void pin();
          }}
        />
      ),
  };
}
