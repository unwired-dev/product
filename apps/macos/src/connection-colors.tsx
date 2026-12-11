import type { Translate } from '@private-email/localization';
import type {
  MailboxConnection,
  ProfileColor,
  Registration,
  RegistrationScreen,
} from '@private-email/mail-core/registration';
import type { ReactElement } from 'react';

import { profileMailboxes } from '@private-email/mail-core/mailboxes';
import { profileName } from '@private-email/mail-core/profile-windows';
import {
  defaultProfile,
  profilesOf,
} from '@private-email/mail-core/registration';
import { spacing } from '@private-email/mail-core/theme';
import { useEffect, useRef, useState, useSyncExternalStore } from 'react';
import { StyleSheet, Text, View } from 'react-native';

import type { SettingsDestination } from './settings.tsx';

import { PopUp } from './composer-controls.tsx';
import { Toast } from './design.tsx';
import { useLocalization } from './localization.ts';
import { SettingsGroup, SettingsRow, SettingsRowButton } from './settings.tsx';
import { textStyles, useConnectionPalette, usePalette } from './theme.ts';

const styles = StyleSheet.create({
  // The dot sits a space before the pop-up's color name, as in the frames, over the
  // pop-up's own leading inset.
  dot: { ...textStyles.body, marginRight: -(spacing.xs + spacing.s) },
  focus: { borderWidth: 2, borderRadius: spacing.s },
});

// The keys a focused account row handles: Option-Command-Up and -Down move it, as in Edit
// Favorites.
const moveKeys = [
  { key: 'ArrowUp', altKey: true, metaKey: true },
  { key: 'ArrowDown', altKey: true, metaKey: true },
];

// The Colors Settings offers, as the frames list them, after No color.
const offered = [
  undefined,
  'blue',
  'indigo',
  'purple',
  'teal',
  'green',
] as const;

const colorName = (t: Translate, color: ProfileColor | undefined) =>
  t(color === undefined ? 'connectionColors.none' : `profiles.colors.${color}`);

type Choice = Readonly<{ connection: string; color: ProfileColor | undefined }>;

// A connection's Color as a dot: filled in its Color, or a ring without one.
function Dot({ color }: { readonly color: ProfileColor | undefined }) {
  const fills = useConnectionPalette();
  return (
    <Text style={[styles.dot, { color: fills[color ?? 'none'] }]}>
      {color === undefined ? '○' : '●'}
    </Text>
  );
}

// Saves a connection's Color, keeping the last choice so a failed save can name it and try again.
export function useConnectionColors(store: Registration) {
  const [chosen, setChosen] = useState<Choice>();
  const choose = (connection: string, color: ProfileColor | undefined) => {
    setChosen({ connection, color });
    void store.colorMailbox(connection, color);
  };
  return { chosen, choose };
}

// A failed save: the connection keeps its Color, and Try Again saves the choice again.
export function ConnectionColorToast({
  chosen,
  choose,
  destination,
  mailboxes,
  store,
}: ReturnType<typeof useConnectionColors> & {
  readonly destination: SettingsDestination;
  readonly mailboxes: readonly MailboxConnection[];
  readonly store: Registration;
}) {
  const { t } = useLocalization();
  const { colorFailure } = useSyncExternalStore(
    store.subscribe,
    store.getSnapshot,
  );
  const mailbox = mailboxes.find(({ id }) => id === chosen?.connection);
  if (
    destination !== 'connections' ||
    chosen === undefined ||
    mailbox === undefined
  ) {
    return null;
  }
  const failed = (connection: string) =>
    t('connectionColors.saveFailed', {
      color: colorName(t, chosen.color),
      connection,
      current: colorName(t, mailbox.color),
      ...(chosen.color === undefined && { context: 'cleared' }),
      ...(mailbox.color === undefined && { context: 'uncolored' }),
    });
  return (
    <Toast
      open={colorFailure === chosen.connection}
      symbol="exclamationmark.triangle.fill"
      message={failed(t(`mailProviders.${mailbox.provider}`))}
      messageLabel={failed(mailbox.address)}
      // M2 holds the message 300pt wide.
      messageWidth={300}
      action={t('common.retry')}
      onAction={() => {
        choose(chosen.connection, chosen.color);
      }}
    />
  );
}

// Saves the accounts' order: a dropped order shows until its save settles, a change still saving
// holds further ones so each starts from a stored order, and a refused change can be made again.
export function useConnectionOrder(store: Registration) {
  const [dropped, setDropped] =
    useState<Readonly<{ profile: string; order: readonly string[] }>>();
  const [saving, setSaving] = useState(false);
  const [failed, setFailed] = useState<() => Promise<void>>();
  // Makes `change` for each of `profiles`; a refusal keeps the order and offers the change again.
  const save = async (
    profiles: readonly string[],
    change: (profile: string) => Promise<unknown>,
  ) => {
    setFailed(undefined);
    setSaving(true);
    const refused: string[] = [];
    for (const profile of profiles) {
      await change(profile);
      if (store.getSnapshot().orderFailure === profile) {
        refused.push(profile);
      }
    }
    setDropped(undefined);
    setSaving(false);
    if (refused.length > 0) {
      setFailed(() => () => save(refused, change));
    }
  };
  return {
    dropped,
    saving,
    failed,
    // Closes the toast of a refused order, such as when a later change fails.
    dismiss: () => {
      setFailed(undefined);
    },
    // Arranges `profile`'s accounts in `order`, unless their order changed since `from`.
    arrange: (
      profile: string,
      order: readonly string[],
      from: readonly string[],
    ) => {
      setDropped({ profile, order });
      void save([profile], (owner) =>
        store.arrangeMailboxes(owner, order, from),
      );
    },
    // Returns each of `profiles` to the order its accounts were added.
    reset: (profiles: readonly string[]) => {
      void save(profiles, store.resetMailboxOrder);
    },
  };
}

// An order that could not be saved: the accounts keep their order, and Try Again saves it again.
export function ConnectionOrderToast({
  failed,
  destination,
}: ReturnType<typeof useConnectionOrder> & {
  readonly destination: SettingsDestination;
}) {
  const { t } = useLocalization();
  return (
    <Toast
      open={destination === 'connections' && failed !== undefined}
      symbol="exclamationmark.triangle.fill"
      message={t('mailboxes.orderFailed')}
      action={t('common.retry')}
      onAction={() => {
        void failed?.();
      }}
    />
  );
}

// An account's row: dragged by its name and address within its Profile, and moved one place by
// Option-Command-Up and -Down or VoiceOver's Move Up and Move Down.
function OrderRow({
  moved,
  moves,
  offset,
  onMove,
  onDrag,
  onDrop,
  onHeight,
  render,
}: {
  // While the keyboard or VoiceOver moves the row, a token that changes with each move and each
  // place the row is shown at, so it keeps focus.
  readonly moved: string | undefined;
  // Which ways the row can move by one place, none while an order saves.
  readonly moves: Readonly<{ up: boolean; down: boolean }>;
  // How far the pointer drags the row from where it shows, while it does.
  readonly offset: number | undefined;
  readonly onMove: (by: -1 | 1) => void;
  readonly onDrag: (dy: number) => void;
  // Where the pointer let go, as far from where the drag began; undefined when it was cancelled.
  readonly onDrop: (dy: number | undefined) => void;
  readonly onHeight: (height: number) => void;
  readonly render: (
    textProps: NonNullable<Parameters<typeof SettingsRow>[0]['textProps']>,
  ) => ReactElement;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const [focused, setFocused] = useState(false);
  // Where the pointer pressed the row, while it drags it.
  const [start, setStart] = useState<number>();
  // Moving a row reinserts its view, which loses focus; give it back.
  const ref = useRef<View>(null);
  useEffect(() => {
    if (moved !== undefined) {
      ref.current?.focus();
    }
  }, [moved]);
  return (
    <View
      ref={ref}
      focusable
      enableFocusRing={false}
      keyDownEvents={moveKeys}
      onKeyDown={({ nativeEvent: { key, altKey, metaKey } }) => {
        if (altKey && metaKey && (key === 'ArrowUp' || key === 'ArrowDown')) {
          const by = key === 'ArrowUp' ? -1 : 1;
          if (by === -1 ? moves.up : moves.down) {
            onMove(by);
          }
        }
      }}
      onFocus={() => {
        setFocused(true);
      }}
      onBlur={() => {
        setFocused(false);
      }}
      onLayout={({ nativeEvent }) => {
        onHeight(nativeEvent.layout.height);
      }}
      style={
        offset === undefined
          ? undefined
          : {
              zIndex: 1,
              transform: [{ translateY: offset }],
              backgroundColor: colors.accentSelectionSubtle,
            }
      }>
      {render({
        // AppKit titles each action by its name.
        accessibilityActions: [
          ...(moves.up ? [{ name: t('mailboxes.moveUp') }] : []),
          ...(moves.down ? [{ name: t('mailboxes.moveDown') }] : []),
        ],
        onAccessibilityAction: ({ nativeEvent }) => {
          onMove(nativeEvent.actionName === t('mailboxes.moveUp') ? -1 : 1);
        },
        onStartShouldSetResponder: () => moves.up || moves.down,
        onResponderGrant: ({ nativeEvent }) => {
          setStart(nativeEvent.pageY);
          onDrag(0);
        },
        onResponderMove: ({ nativeEvent }) => {
          onDrag(nativeEvent.pageY - (start ?? nativeEvent.pageY));
        },
        onResponderRelease: ({ nativeEvent }) => {
          onDrop(nativeEvent.pageY - (start ?? nativeEvent.pageY));
        },
        onResponderTerminate: () => {
          onDrop(undefined);
        },
      })}
      {focused ? (
        <View
          pointerEvents="none"
          style={[
            StyleSheet.absoluteFill,
            styles.focus,
            { borderColor: colors.accentInk },
          ]}
        />
      ) : null}
    </View>
  );
}

// Settings › Accounts: each Mail Profile's connections in their order, each with its Color. A
// connection is dragged, or moved by the keyboard or VoiceOver, within its Profile; Use Standard
// Order returns every Profile to the order its connections were added.
export function ConnectionColors({
  destination,
  screen: { actions, mailboxes },
  store,
  choose,
  order,
}: ReturnType<typeof useConnectionColors> & {
  readonly destination: SettingsDestination;
  readonly screen: RegistrationScreen;
  readonly store: Registration;
  readonly order: ReturnType<typeof useConnectionOrder>;
}) {
  const { t } = useLocalization();
  const fills = useConnectionPalette();
  const { busy, snapshot } = useSyncExternalStore(
    store.subscribe,
    store.getSnapshot,
  );
  // The dragged account, the place it started from, how far the pointer moved it, and its
  // Profile's order when the drag began, so an order another device saves meanwhile cancels it.
  const [drag, setDrag] = useState<
    Readonly<{
      id: string;
      from: number;
      dy: number;
      order: readonly string[];
    }>
  >();
  // The account the keyboard or VoiceOver last moved, and how many times in a row.
  const [moved, setMoved] = useState<Readonly<{ id: string; times: number }>>();
  // The height of an account's row, which a dragged row moves by.
  const [height, setHeight] = useState(52);
  if (destination !== 'connections' || !actions.settings) {
    return null;
  }
  const profiles = profilesOf(snapshot);
  const owners = [defaultProfile, ...profiles.map(({ id }) => id)].filter(
    (profile) => profileMailboxes(mailboxes, profile).length > 0,
  );
  const fixed = busy || order.saving;
  const groups = owners.map((profile, index) => {
    const stored = profileMailboxes(mailboxes, profile);
    // A dropped order shows until its save settles.
    const rows =
      order.dropped?.profile === profile
        ? order.dropped.order.flatMap(
            (id) => stored.find((mailbox) => mailbox.id === id) ?? [],
          )
        : stored;
    const ids = rows.map(({ id }) => id);
    // The place `dy` below row `from` falls on.
    const place = (from: number, dy: number) =>
      Math.max(0, Math.min(rows.length - 1, from + Math.round(dy / height)));
    // `id` moved from its place to `to`.
    const arranged = (
      id: string,
      to: number,
      base: readonly string[] = ids,
    ) => {
      const rest = base.filter((each) => each !== id);
      return [...rest.slice(0, to), id, ...rest.slice(to)];
    };
    const dragged = rows.find(({ id }) => id === drag?.id);
    const from = dragged === undefined ? -1 : (drag?.from ?? -1);
    const to = drag === undefined || from === -1 ? from : place(from, drag.dy);
    const shown =
      dragged === undefined
        ? rows
        : arranged(dragged.id, to).flatMap(
            (id) => rows.find((mailbox) => mailbox.id === id) ?? [],
          );
    return (
      <SettingsGroup
        key={profile}
        title={profileName(t, profile, profiles)}
        // As the frames draw it: a hairline above each row but the Profile's last.
        firstSeparator
        footer={
          index === owners.length - 1 ? t('connectionColors.footer') : undefined
        }>
        {shown.map((mailbox, row) => {
          const provider = t(`mailProviders.${mailbox.provider}`);
          const at = ids.indexOf(mailbox.id);
          // Where this row's drag began, or its place now.
          const start = drag?.id === mailbox.id ? drag.from : at;
          return (
            <OrderRow
              key={mailbox.id}
              moved={
                moved?.id === mailbox.id
                  ? `${String(moved.times)} ${String(at)}`
                  : undefined
              }
              moves={{
                up: !fixed && at > 0,
                down: !fixed && at < rows.length - 1,
              }}
              offset={
                drag?.id === mailbox.id
                  ? drag.dy - (to - from) * height
                  : undefined
              }
              onHeight={(measured) => {
                setHeight(measured);
              }}
              onMove={(by) => {
                setMoved({
                  id: mailbox.id,
                  times: moved?.id === mailbox.id ? moved.times + 1 : 1,
                });
                order.arrange(profile, arranged(mailbox.id, at + by), ids);
              }}
              onDrag={(dy) => {
                setMoved(undefined);
                setDrag({
                  id: mailbox.id,
                  from: start,
                  dy,
                  order: drag?.id === mailbox.id ? drag.order : ids,
                });
              }}
              onDrop={(dy) => {
                setDrag(undefined);
                const begun = drag?.id === mailbox.id ? drag.order : ids;
                // An order or a connection another device changed meanwhile cancels the drop.
                if (
                  dy !== undefined &&
                  place(start, dy) !== start &&
                  begun.join('\n') === ids.join('\n')
                ) {
                  order.arrange(
                    profile,
                    arranged(mailbox.id, place(start, dy), begun),
                    begun,
                  );
                }
              }}
              render={(textProps) => (
                <SettingsRow
                  separated={row < shown.length - 1}
                  mark={<Dot color={mailbox.color} />}
                  title={provider}
                  subtitle={mailbox.address}
                  subtitleTone="detail"
                  textProps={textProps}
                  accessibilityLabel={t('connectionColors.row', {
                    provider,
                    address: mailbox.address,
                    color: colorName(t, mailbox.color),
                  })}>
                  <Dot color={mailbox.color} />
                  <PopUp
                    variant="inline"
                    accessibilityLabel={t('connectionColors.choose', {
                      address: mailbox.address,
                    })}
                    disabled={busy}
                    label={colorName(t, mailbox.color)}
                    items={offered.map((color) => ({
                      key: color ?? 'none',
                      title: colorName(t, color),
                      symbol: color === undefined ? 'circle' : 'circle.fill',
                      symbolColor: fills[color ?? 'none'],
                      checked: color === mailbox.color,
                      run: () => {
                        if (color !== mailbox.color) {
                          order.dismiss();
                          choose(mailbox.id, color);
                        }
                      },
                    }))}
                  />
                </SettingsRow>
              )}
            />
          );
        })}
      </SettingsGroup>
    );
  });
  return owners.length === 0 ? null : (
    <>
      {groups}
      <SettingsGroup>
        <SettingsRowButton
          accessibilityRole="button"
          accessibilityLabel={t('mailboxes.standardOrder')}
          accessibilityState={{ disabled: fixed }}
          disabled={fixed}
          onPress={() => {
            order.reset(owners);
          }}>
          <SettingsRow
            title={t('mailboxes.standardOrder')}
            titleTone="accent"
            disabled={fixed}
          />
        </SettingsRowButton>
      </SettingsGroup>
    </>
  );
}
