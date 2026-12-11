import type { Translate } from '@private-email/localization';
import type { SelectionMade } from '@private-email/mail-core/bulk-selection';
import type { CommandTarget } from '@private-email/mail-core/commands';
import type { GmailAction } from '@private-email/mail-core/gmail-actions';
import type {
  ImapAction,
  ImapInbox,
} from '@private-email/mail-core/imap-inbox';
import type { GmailMessage } from '@private-email/mail-core/inbox-store';
import type { PersistentInbox } from '@private-email/mail-core/persistent-inbox';
import type { ReactNode, Ref, RefObject } from 'react';
import type { ViewStyle } from 'react-native';

import { selectionOutcome } from '@private-email/mail-core/bulk-selection';
import {
  commandTarget,
  organizeCommands,
} from '@private-email/mail-core/commands';
import {
  canOrganize,
  gmailAction,
  gmailActionCopy,
  leavesView,
  paletteOnly,
  quickActions,
  undoOf,
} from '@private-email/mail-core/gmail-actions';
import {
  imapActionCopy,
  imapMoveTargets,
  imapQuickActions,
} from '@private-email/mail-core/imap-actions';
import { inboxFolder } from '@private-email/mail-core/imap-inbox';
import {
  listedMessage,
  readerMessage,
} from '@private-email/mail-core/inbox-store';
import { gmailViewName } from '@private-email/mail-core/mailboxes';
import { radius, spacing } from '@private-email/mail-core/theme';
import * as Arr from 'effect/Array';
import * as Order from 'effect/Order';
import {
  createContext,
  use,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import {
  AccessibilityInfo,
  AppState,
  Pressable,
  StyleSheet,
  Text,
  View,
} from 'react-native';

import type { PopUpItem } from './composer-controls.tsx';

import {
  RegisterCommands,
  useMenuCommand,
  useWindowIdentifier,
} from './command-palette.tsx';
import { PopUp } from './composer-controls.tsx';
import {
  GlassGroup,
  Notice,
  SFSymbol,
  Toast,
  ToolbarButton,
} from './design.tsx';
import { useLocalization } from './localization.ts';
import {
  useInbox,
  useInboxActions,
  useMailbox,
  useProfile,
  useProviderName,
} from './mailbox.tsx';
import { useMarkRead } from './mark-read.tsx';
import { usePrintMenu } from './message-print.tsx';
import { useZoomMenu } from './message-zoom.tsx';
import { NewLabel } from './new-label.tsx';
import { usePinAction, usePinned } from './pins.tsx';
import { useThankMenu } from './thank-and-reply.tsx';
import { textStyles, usePalette } from './theme.ts';
import { useUnsubscribeMenu } from './unsubscribe.tsx';

const styles = StyleSheet.create({
  bar: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: spacing.s,
    marginBottom: spacing.xl,
  },
  // Glass groups 10pt apart, their buttons 2pt apart, as the reader toolbar frames space them.
  toolbar: { flexDirection: 'row', flexWrap: 'wrap', gap: 10 },
  group: { gap: 2 },
  button: {
    minHeight: 28,
    minWidth: 28,
    maxWidth: '100%',
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.xs,
    paddingHorizontal: spacing.m,
    borderWidth: 2,
    borderRadius: radius.control,
    borderCurve: 'continuous',
  },
  label: { ...textStyles.body, flexShrink: 1 },
  secondary: { ...textStyles.body },
  status: { paddingHorizontal: spacing.xl, paddingBottom: spacing.s },
});

// A control's focus ring: its border while it has keyboard focus.
export function useFocusRing() {
  const colors = usePalette();
  const [focused, setFocused] = useState(false);
  return {
    border: focused ? colors.accentInk : 'transparent',
    handleFocus: () => {
      setFocused(true);
    },
    handleBlur: () => {
      setFocused(false);
    },
  };
}

// A keyboard-focusable control that shows where focus is, with its symbol when it has one.
export function ActionButton({
  label,
  icon,
  iconSize = 11,
  iconWidth,
  style,
  onPress,
}: {
  readonly label: string;
  readonly icon?: string;
  readonly iconSize?: number;
  // A slot wider than the symbol's point size, the symbol centred in it.
  readonly iconWidth?: number;
  readonly style?: ViewStyle;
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
      style={({ pressed }) => [
        styles.button,
        style,
        {
          backgroundColor: pressed
            ? colors.accentSelectionSubtle
            : colors.fillQuiet,
          borderColor: ring.border,
        },
      ]}>
      {icon === undefined ? null : (
        <SFSymbol
          name={icon}
          size={iconSize}
          color={colors.textPrimary}
          style={iconWidth === undefined ? undefined : { width: iconWidth }}
        />
      )}
      <Text style={[styles.label, { color: colors.textPrimary }]}>{label}</Text>
    </Pressable>
  );
}

// The SF Symbol for each organizing action.
const icons: Readonly<Record<string, string>> = {
  read: 'envelope.open',
  unread: 'envelope.badge',
  archive: 'archivebox',
  trash: 'trash',
  spam: 'xmark.bin',
  restore: 'tray.and.arrow.down',
  pin: 'pin',
  unpin: 'pin.slash',
};

// The message a reader last marked read on opening, and its mailbox's store, kept above the
// provider's actions so a remounted toolbar cannot mark it again.
type Marked = RefObject<Readonly<{ store: object; id: string }> | undefined>;

// After 2 seconds marks a message read once it has stayed open this long with the app in front.
const markReadDelay = 2000;
// Each mailbox's opened message's last automatic mark read, numbered, so a reader in another
// window opened before it leaves a later Mark as Unread alone.
const markedAt = new WeakMap<object, Map<string, number>>();
let claims = 0;

// Whether the app is in front.
function useActive() {
  const [active, setActive] = useState(AppState.currentState === 'active');
  useEffect(() => {
    const subscription = AppState.addEventListener('change', (state) => {
      setActive(state === 'active');
    });
    return () => {
      subscription.remove();
    };
  }, []);
  return active;
}

// Opening a message reads it as its Mail Profile's Mark as Read choice says: Immediately, After 2
// seconds once it stayed open that long with the app in front, or never when Manually. Once the
// reader can change the message, it marks it read with the change Mark as Read makes. Each opening
// marks it once, so a later Mark as Unread stands.
function ReadWhenOpened<M extends Readonly<{ id: string; unread: boolean }>>({
  markedRef,
  store,
  message,
  read,
}: {
  readonly markedRef: Marked;
  readonly store: object;
  readonly message: M;
  readonly read: (message: M) => Promise<unknown>;
}) {
  const choice = useMarkRead(useProfile());
  const active = useActive();
  const { id } = message;
  // Whether this opening began unread, and the message's last automatic mark then: After 2 seconds
  // waits only for an opening that began unread and that no window has marked since, so a reader
  // opened after another window read it, or whose wait leaving the app restarted, leaves a later
  // Mark as Unread alone.
  const opened = () => ({
    store,
    id,
    unread: message.unread,
    marked: markedAt.get(store)?.get(id),
  });
  const [began, setBegan] = useState(opened);
  if (began.store !== store || began.id !== id) {
    setBegan(opened());
  }
  // The opening that has stayed open 2 seconds with the app in front.
  const [elapsed, setElapsed] =
    useState<Readonly<{ store: object; id: string }>>();
  useEffect(() => {
    if (choice !== 'afterTwoSeconds' || !active || !began.unread) {
      return undefined;
    }
    const timer = setTimeout(() => {
      if (
        AppState.currentState === 'active' &&
        markedAt.get(store)?.get(id) === began.marked
      ) {
        setElapsed({ store, id });
      }
    }, markReadDelay);
    return () => {
      clearTimeout(timer);
    };
  }, [choice, active, began.unread, began.marked, store, id]);
  const due =
    choice === 'immediately' ||
    (choice === 'afterTwoSeconds' &&
      elapsed?.store === store &&
      elapsed.id === id);
  useEffect(() => {
    const marked = markedRef.current;
    if (due && (marked?.store !== store || marked.id !== message.id)) {
      const opening = { store, id: message.id };
      markedRef.current = opening;
      // Claimed before the read is saved, so another window's wait leaves a Mark as Unread made
      // meanwhile alone; a read the mailbox could not save gives the claim back and marks it again
      // once the reader can change it.
      const marks = markedAt.get(store) ?? new Map<string, number>();
      markedAt.set(store, marks);
      const before = marks.get(message.id);
      claims += 1;
      const at = claims;
      marks.set(message.id, at);
      const mark = async () => {
        if ((await read(message)) === false) {
          if (marks.get(message.id) === at) {
            if (before === undefined) {
              marks.delete(message.id);
            } else {
              marks.set(message.id, before);
            }
          }
          if (markedRef.current === opening) {
            markedRef.current = undefined;
          }
        }
      };
      void mark();
    }
  }, [due, markedRef, store, message, read]);
  return null;
}

// The reader's actions for the message's provider: glass groups of Archive, Delete and Move,
// the response actions passed as children, then the remaining actions.
export function MessageActions({
  id,
  folder,
  onClose,
  children,
}: {
  readonly id: string;
  // The Gmail view the message was chosen in, when not the Inbox.
  readonly folder?: string | undefined;
  readonly onClose?: (() => void) | undefined;
  readonly children?: ReactNode;
}) {
  const store = useInboxActions();
  // The message this reader last marked read on opening.
  const markedRef: Marked = useRef(undefined);
  if ('setUnread' in store) {
    return (
      <PreviewMessageActions
        id={id}
        inbox={store}
        markedRef={markedRef}
      />
    );
  }
  return 'openFolder' in store ? (
    <ImapMessageActions
      id={id}
      inbox={store}
      markedRef={markedRef}
      onClose={onClose}>
      {children}
    </ImapMessageActions>
  ) : (
    <GmailMessageActions
      id={id}
      view={folder ?? inboxFolder}
      markedRef={markedRef}
      onClose={onClose}>
      {children}
    </GmailMessageActions>
  );
}

// Saved mail remains readable and replyable while provider checks are unavailable.
export function MessageActionsNotice({ id }: { readonly id: string }) {
  const state = useInbox();
  const store = useInboxActions();
  const { t } = useLocalization();
  const provider = useProviderName();
  if (
    'openFolder' in store ||
    state.kind !== 'ready' ||
    !('sync' in state) ||
    !('resolvePending' in store) ||
    state.organize
  ) {
    return null;
  }
  const message = listedMessage(state, id);
  return message !== undefined && canOrganize(message) ? (
    <Notice
      icon="info.circle"
      message={t('gmailActions.savedOnly', { provider })}
    />
  ) : null;
}

type Named = Readonly<{ name: string; label: string; onPress: () => void }>;

// A provider's quick actions as toolbar buttons that run them.
const named = <Action,>(
  actions: ReadonlyArray<
    Readonly<{ name: string; label: string; action: Action }>
  >,
  act: (action: Action) => void,
): Named[] =>
  actions
    .filter(({ name }) => !paletteOnly(name))
    .map(({ name, label, action }) => ({
      name,
      label,
      onPress: () => {
        act(action);
      },
    }));

// Pin or Unpin for the reader's message: its Thread in the reader's Mailbox Connection.
type PinAction = Named &
  Readonly<{ name: 'pin' | 'unpin'; target: CommandTarget }>;

// Pin or Unpin for a message of the reader's mailbox; a failure is explained in a sheet on `anchor`.
function usePinFor(anchor: RefObject<View | null>) {
  const mailbox = useMailbox();
  const pinned = usePinned(mailbox === undefined ? [] : [mailbox.id]);
  const action = usePinAction(anchor);
  return (
    message: Readonly<{ id: string; subject: string; threadId?: string }>,
  ): PinAction | undefined => {
    if (mailbox === undefined) {
      return undefined;
    }
    const { name, label, run } = action(
      mailbox.id,
      message,
      pinned(mailbox.id, message),
    );
    return {
      name,
      label,
      onPress: run,
      target: commandTarget(mailbox.id, message),
    };
  };
}

// The toolbar groups, with the Move control after Archive and Delete, then the response actions,
// and Pin first in the last group, before the More menu.
function Toolbar({
  actions,
  move,
  pin,
  more,
  below,
  children,
  ref,
}: {
  readonly actions: readonly Named[];
  readonly move?: ReactNode;
  readonly pin?: PinAction | undefined;
  readonly more: readonly PopUpItem[];
  // The popovers More opens, below its group: Gmail's Labels and the Unsubscribe confirmation.
  readonly below?: ReactNode;
  readonly children: ReactNode;
  // The view a sheet asked from the toolbar attaches to.
  readonly ref?: Ref<View>;
}) {
  const { t } = useLocalization();
  // Thank and Reply leads More for an introduction, then Print… in its own section; Message
  // Zoom… follows More's other items, after a separator.
  const thank = useThankMenu();
  const print = usePrintMenu();
  const zoom = useZoomMenu();
  // An empty group would leave a second separator.
  const sections = [thank, print, more, zoom.items]
    .filter((items) => items.length > 0)
    .map((items) => ({ items }));
  const button = ({ name, label, onPress }: Named) => (
    <ToolbarButton
      key={name}
      icon={icons[name] ?? 'ellipsis'}
      label={label}
      onPress={onPress}
    />
  );
  // Edit's hidden Archive (E), Delete (Delete) and Pin (Shift-L) press the matching button, while
  // the toolbar offers it; Pin also unpins.
  useMenuCommand('organize', (action) => {
    const found = [...actions, ...(pin === undefined ? [] : [pin])].find(
      ({ name }) => name === action || (action === 'pin' && name === 'unpin'),
    );
    found?.onPress();
  });
  const placing = actions.filter(
    ({ name }) => name === 'archive' || name === 'trash',
  );
  const rest = actions.filter(
    ({ name }) => name !== 'archive' && name !== 'trash',
  );
  return (
    <View
      ref={ref}
      collapsable={false}
      style={styles.toolbar}>
      {placing.length === 0 && move === undefined ? null : (
        <GlassGroup style={styles.group}>
          {placing.map(button)}
          {move}
        </GlassGroup>
      )}
      {children}
      {pin === undefined ? null : (
        <RegisterCommands
          offer={() =>
            organizeCommands(t, {
              target: pin.target,
              actions: [{ name: pin.name, label: pin.label, action: pin }],
              act: ({ onPress }) => {
                onPress();
              },
              destinations: [],
            })
          }
        />
      )}
      <GlassGroup style={styles.group}>
        {pin === undefined ? null : button(pin)}
        {rest.map(button)}
        {sections.length === 0 ? null : (
          <PopUp
            accessibilityLabel={t('message.more')}
            icon="ellipsis"
            sections={sections}
            variant="toolbar"
          />
        )}
        {below}
        {zoom.panel}
      </GlassGroup>
    </View>
  );
}

type Folder = Readonly<{ id: string; name: string; symbol?: string }>;

// Splits off the action More lists instead of the toolbar: Move to Spam, or Not Spam for mail in
// Spam. Trash keeps Move to Inbox in the toolbar.
const splitSpam = (buttons: readonly Named[], inSpam: boolean) => {
  const name = inSpam ? 'restore' : 'spam';
  return {
    spam: buttons.find((button) => button.name === name),
    rest: buttons.filter((button) => button.name !== name),
  };
};

// The More menu holds what the toolbar's own buttons do not: Move to Spam or Not Spam, then for
// Gmail, Labels, each applied label checked, then New Label…. Mark as Read or Unread and Move to
// are toolbar buttons beside it. Keys carry the mailbox and message, so a late choice acts only on
// the message the menu opened for.
const moreMenu = (
  t: Translate,
  target: string,
  {
    spam,
    labels,
  }: Readonly<{
    // Move to Spam, or Not Spam where its action is restore; absent where the connection offers none.
    spam: Named | undefined;
    // Gmail's Labels submenu, in groups.
    labels?: PopUpItem['sections'];
  }>,
): readonly PopUpItem[] => [
  ...(spam === undefined
    ? []
    : [
        {
          key: `${target}\n${spam.name}`,
          title:
            spam.name === 'restore' ? t('contextMenu.notSpam') : spam.label,
          symbol: icons[spam.name] ?? 'ellipsis',
          run: spam.onPress,
        },
      ]),
  ...(labels === undefined
    ? []
    : [
        {
          key: `${target}\nlabels`,
          title: t('gmailActions.labels'),
          symbol: 'tag',
          sections: labels,
        },
      ]),
];

// Move to a folder from the system menu dropped below the Move button; notes are disabled items.
// Keys carry the mailbox and message, so a late choice moves only the message the menu opened for.
function MoveMenu({
  target,
  folders,
  notes,
  onMove,
}: {
  // The mailbox and message, as their command target names them.
  readonly target: string;
  readonly folders: readonly Folder[];
  readonly notes?: readonly string[];
  readonly onMove: (folder: string) => void;
}) {
  const { t } = useLocalization();
  return (
    <PopUp
      icon="folder"
      variant="toolbar"
      accessibilityLabel={t('gmailActions.folders')}
      items={[
        ...folders.map(({ id, name, symbol = 'folder' }) => ({
          key: `${target}\n${id}`,
          title: name,
          accessibilityLabel: t('gmailActions.moveTo', { label: name }),
          symbol,
          run: () => {
            onMove(id);
          },
        })),
        ...(notes ?? []).map((note) => ({
          key: note,
          title: note,
          disabled: true,
          run: () => undefined,
        })),
      ]}
    />
  );
}

// The preview Inbox's read state, the one action its fixture can change.
function PreviewMessageActions({
  inbox,
  id,
  markedRef,
}: {
  readonly inbox: PersistentInbox;
  readonly id: string;
  readonly markedRef: Marked;
}) {
  const state = useInbox();
  const { t } = useLocalization();
  const mailbox = useMailbox();
  const message =
    state.kind === 'ready'
      ? state.messages.find((item) => item.id === id)
      : undefined;
  if (message === undefined) {
    return null;
  }
  const read = message.unread
    ? ({ name: 'read', label: t('message.markRead'), action: false } as const)
    : ({
        name: 'unread',
        label: t('message.markUnread'),
        action: true,
      } as const);
  const act = (unread: boolean) => {
    void inbox.setUnread(message.id, unread);
  };
  return (
    <>
      <ReadWhenOpened
        markedRef={markedRef}
        store={inbox}
        message={message}
        read={async ({ unread }) => {
          if (unread) {
            await inbox.setUnread(message.id, false);
          }
        }}
      />
      <RegisterCommands
        offer={() =>
          organizeCommands(t, {
            target: commandTarget(mailbox?.id, message),
            actions: [read],
            act,
            destinations: [],
          })
        }
      />
      <View style={styles.toolbar}>
        <GlassGroup style={styles.group}>
          <ToolbarButton
            icon={read.name === 'read' ? 'envelope.open' : 'envelope.badge'}
            label={read.label}
            onPress={() => {
              act(read.action);
            }}
          />
        </GlassGroup>
      </View>
    </>
  );
}

// An IMAP message's read state, moves to the folders its server declares for archive, Trash and
// Spam, and Move to any other folder. A message that leaves its folder closes the reader.
function ImapMessageActions({
  inbox,
  id,
  markedRef,
  onClose,
  children,
}: {
  readonly inbox: ImapInbox;
  readonly id: string;
  readonly markedRef: Marked;
  readonly onClose?: (() => void) | undefined;
  readonly children: ReactNode;
}) {
  const state = useInbox();
  const { t } = useLocalization();
  const mailbox = useMailbox();
  const anchor = useRef<View>(null);
  const pinFor = usePinFor(anchor);
  const message = useSyncExternalStore(inbox.subscribe, () =>
    inbox.message(id),
  );
  const unsubscribe = useUnsubscribeMenu(
    inbox,
    id,
    message === undefined ? undefined : new Date(message.receivedAt).getTime(),
  );
  if (state.kind !== 'ready' || !('imap' in state) || message === undefined) {
    return null;
  }
  const act = (action: ImapAction) => {
    void inbox.organize(message, action);
    if ('destination' in action) {
      onClose?.();
    }
  };
  const folders = imapMoveTargets(message, state).map(({ name }) =>
    name === inboxFolder
      ? { id: name, name: t('inbox.title'), symbol: 'tray' }
      : { id: name, name },
  );
  const move = (destination: string) => {
    act({ kind: 'move', destination });
  };
  const actions = imapQuickActions(t, message, state);
  const { spam, rest } = splitSpam(
    named(actions, act),
    state.folders.some(
      ({ name, roles }) => name === message.folder && roles.includes('junk'),
    ),
  );
  const target = commandTarget(mailbox?.id, message).id;
  return (
    <>
      <ReadWhenOpened
        markedRef={markedRef}
        store={inbox}
        message={message}
        read={inbox.readOpened}
      />
      <RegisterCommands
        offer={() =>
          organizeCommands(t, {
            target: commandTarget(mailbox?.id, message),
            actions,
            act,
            destinations: folders.map((folder) => ({
              id: folder.id,
              title: folder.name,
              icon: folder.symbol ?? 'folder',
              run: () => {
                move(folder.id);
              },
            })),
          })
        }
      />
      <Toolbar
        ref={anchor}
        actions={rest}
        pin={pinFor(message)}
        move={
          folders.length === 0 ? undefined : (
            <MoveMenu
              target={target}
              folders={folders}
              onMove={move}
            />
          )
        }
        below={unsubscribe.confirmation(message.sender)}
        more={[...moreMenu(t, target, { spam }), ...unsubscribe.items]}>
        {children}
      </Toolbar>
    </>
  );
}

// When the message `id` the reader shows arrived, once the Inbox knows it.
const receivedOf = (state: ReturnType<typeof useInbox>, id: string) => {
  const message =
    state.kind === 'ready' && 'sync' in state
      ? listedMessage(state, id)
      : undefined;
  return message === undefined
    ? undefined
    : new Date(message.receivedAt).getTime();
};

// The reader's Gmail and Microsoft actions. A message that leaves the view it was chosen in, the
// Inbox or another Gmail view, closes the reader.
function GmailMessageActions({
  id,
  view: opened,
  markedRef,
  onClose,
  children,
}: {
  readonly id: string;
  readonly view: string;
  readonly markedRef: Marked;
  readonly onClose?: (() => void) | undefined;
  readonly children: ReactNode;
}) {
  const state = useInbox();
  const store = useInboxActions();
  const { t } = useLocalization();
  const mailbox = useMailbox();
  const provider = mailbox?.provider ?? 'gmail';
  const anchor = useRef<View>(null);
  const pinFor = usePinFor(anchor);
  const unsubscribe = useUnsubscribeMenu(store, id, receivedOf(state, id));
  // The message New Label… last opened Labels for, and how often it was chosen.
  const [labelling, setLabelling] =
    useState<Readonly<{ message: GmailMessage; opening: number }>>();
  // The reader holds the view it was opened in, so browsing other views cannot evict its message.
  useLayoutEffect(() => {
    if (opened === inboxFolder || !('retainView' in store)) {
      return undefined;
    }
    return store.retainView(opened);
  }, [store, opened]);
  if (
    state.kind !== 'ready' ||
    !('sync' in state) ||
    !('resolvePending' in store)
  ) {
    return null;
  }
  // fallow-ignore-start code-duplication -- The apps share no UI package; iPhone and iPad pick the reader's message the same way.
  // A label or folder the provider removed falls back to the Inbox, as the list does.
  // A mail server result the view does not list offers the actions of the place it is in.
  const { message, view } = readerMessage(state, id, {
    view: gmailViewName(state, opened, provider),
    provider,
  });
  // fallow-ignore-end code-duplication
  // Other mail outside the view can only be zoomed.
  if (message === undefined) {
    return (
      <Toolbar
        ref={anchor}
        actions={[]}
        more={[]}>
        {children}
      </Toolbar>
    );
  }
  // Responses and Pin also work for saved mail without organizing permission.
  if (!canOrganize(message) || !state.organize) {
    return (
      <Toolbar
        ref={anchor}
        actions={[]}
        pin={pinFor(message)}
        below={unsubscribe.confirmation(message.sender)}
        more={unsubscribe.items}>
        {children}
      </Toolbar>
    );
  }
  const act = (action: GmailAction) => {
    void store.organize(message, action);
    if (leavesView(view, message.labels ?? [], action)) {
      onClose?.();
    }
  };
  const applied = new Set(message.labels);
  const move = (folder: string) => {
    act(gmailAction.move(folder, view, provider));
  };
  const actions = quickActions(t, message, {
    provider,
    unavailableActions: state.unavailableActions,
    view,
  });
  const { spam, rest } = splitSpam(named(actions, act), view === 'SPAM');
  const target = commandTarget(mailbox?.id, message).id;
  const limited =
    state.labelsLimited === true
      ? t('gmailActions.foldersLimited', { count: state.labels.length })
      : undefined;
  return (
    <>
      <ReadWhenOpened
        markedRef={markedRef}
        store={store}
        message={message}
        read={store.readOpened}
      />
      <RegisterCommands
        offer={() =>
          organizeCommands(t, {
            target: commandTarget(mailbox?.id, message),
            actions,
            act,
            destinations: state.labels.map((label) => ({
              id: label.id,
              title: label.name,
              run: () => {
                move(label.id);
              },
            })),
          })
        }
      />
      <Toolbar
        ref={anchor}
        actions={rest}
        pin={pinFor(message)}
        move={
          <MoveMenu
            target={target}
            folders={state.labels}
            notes={[
              ...(state.labels.length === 0
                ? [
                    t(
                      provider === 'gmail'
                        ? 'gmailActions.noLabels'
                        : 'gmailActions.noFolders',
                    ),
                  ]
                : []),
              ...(limited === undefined ? [] : [limited]),
            ]}
            onMove={move}
          />
        }
        below={
          <>
            {unsubscribe.confirmation(message.sender)}
            {labelling?.message.id !== message.id ||
            !('createLabel' in store) ? undefined : (
              <NewLabel
                opening={labelling.opening}
                anchor={anchor}
                labels={state.labels}
                onApply={(label) => {
                  void store.organize(
                    labelling.message,
                    gmailAction.label(label),
                  );
                }}
                onCreate={(name) => store.createLabel(labelling.message, name)}
              />
            )}
          </>
        }
        // A Microsoft message is in one folder: it moves, but has no labels to add or remove.
        more={[
          ...moreMenu(t, target, {
            spam,
            labels:
              provider === 'gmail'
                ? [
                    {
                      items: state.labels.map(({ id: label, name }) => ({
                        key: `${target}\nlabel\n${label}`,
                        title: name,
                        checked: applied.has(label),
                        run: () => {
                          act(
                            applied.has(label)
                              ? gmailAction.unlabel(label)
                              : gmailAction.label(label),
                          );
                        },
                      })),
                    },
                    {
                      items: [
                        {
                          key: `${target}\nnewLabel`,
                          title: t('gmailActions.newLabel'),
                          run: () => {
                            setLabelling((last) => ({
                              message,
                              opening: (last?.opening ?? 0) + 1,
                            }));
                          },
                        },
                      ],
                    },
                  ]
                : undefined,
          }),
          ...unsubscribe.items,
        ]}>
        {children}
      </Toolbar>
    </>
  );
}

// Each notice object is announced once, whichever provider's store made it.
const announced = new WeakSet();

// Each window's offered Undos by notice, oldest action first. All Inboxes shows a notice per
// mailbox, and Edit › Undo (Command-Z) undoes only the window's latest organizing action. A notice
// keeps the order it was first offered in, so showing it again after navigation does not make its
// action the latest.
const offeredUndos = new Map<string, readonly object[]>();
const offerOrder = new WeakMap<object, number>();
let offers = 0;
const offeredFirst = Order.mapInput(
  Order.Number,
  (notice: object) => offerOrder.get(notice) ?? 0,
);

// Offers `notice`'s Undo to Edit › Undo, which runs it while it is the newest one in this window.
function useOfferedUndo(
  notice: object | undefined,
  undo: (() => void) | undefined,
) {
  const window = useWindowIdentifier();
  useEffect(() => {
    if (notice === undefined) {
      return undefined;
    }
    if (!offerOrder.has(notice)) {
      offerOrder.set(notice, (offers += 1));
    }
    offeredUndos.set(
      window,
      Arr.sort([...(offeredUndos.get(window) ?? []), notice], offeredFirst),
    );
    return () => {
      const offered = (offeredUndos.get(window) ?? []).filter(
        (each) => each !== notice,
      );
      if (offered.length === 0) {
        offeredUndos.delete(window);
      } else {
        offeredUndos.set(window, offered);
      }
    };
  }, [notice, window]);
  useMenuCommand('undo', () => {
    if (notice !== undefined && offeredUndos.get(window)?.at(-1) === notice) {
      undo?.();
    }
  });
}

// The organizing actions that move mail, whose outcome the toast shows instead of the list.
const moving: ReadonlySet<string> = new Set([
  'archive',
  'trash',
  'spam',
  'move',
  'restore',
]);

type Moved = Parameters<typeof gmailActionCopy>[1] &
  Readonly<{ batch?: readonly object[] }>;

// A selection's part of several messages counts them, as the selection's own toast does, in
// another window or after another part failed.
const countedCopy = (t: Translate, notice: Moved) => {
  const count = notice.batch?.length ?? 1;
  const { kind } = notice.action;
  return notice.kind === 'done' &&
    count > 1 &&
    (kind === 'archive' || kind === 'trash')
    ? t('selection.changed', { context: kind, count })
    : undefined;
};

// Whether a status speaks `notice` now: once, however many windows show it. While a selection's
// toast reports a connection's part, the part waits until its connection shows it.
const speaks = (notice: Moved, reported: boolean) => {
  if (reported || announced.has(notice)) {
    return false;
  }
  announced.add(notice);
  return true;
};

// The latest move, for the toast, with its Undo when it has one. An IMAP move's Undo is also
// offered while the move is under way, and then waits (`ready`) for where the server put it.
function useMoved() {
  // fallow-ignore-start code-duplication -- The apps share no UI package; iPhone and iPad read the latest move the same way.
  const state = useInbox();
  const store = useInboxActions();
  const { t } = useLocalization();
  const provider = useProviderName();
  // A selection's toast reports its part instead.
  const reported = useReportedBySelection();
  if (state.kind !== 'ready' || reported) {
    return undefined;
  }
  // fallow-ignore-end code-duplication
  const shown = (notice: Moved) =>
    notice.kind === 'done' && moving.has(notice.action.kind)
      ? {
          notice,
          symbol: icons[notice.action.kind] ?? 'folder',
          message:
            countedCopy(t, notice) ?? gmailActionCopy(t, notice, provider),
        }
      : undefined;
  if ('imap' in state && 'openFolder' in store) {
    const { notice } = state;
    const moved = notice && shown(notice);
    return moved !== undefined &&
      notice?.undoable === true &&
      (state.undo || state.organizing?.includes(notice.message.id) === true)
      ? {
          ...moved,
          ready: state.undo,
          undo: () => {
            void store.undo();
          },
        }
      : moved;
  }
  if (!('sync' in state) || !('resolvePending' in store)) {
    return undefined;
  }
  const { notice } = state;
  const moved = notice && shown(notice);
  // Undo returns every message of the notice, so only when it can tell where each one was.
  return moved !== undefined &&
    notice !== undefined &&
    (notice.batch ?? [notice.message]).every(
      (message) => undoOf({ ...notice, message }) !== undefined,
    )
    ? {
        ...moved,
        ready: true,
        undo: () => {
          void store.undo(notice);
        },
      }
    : moved;
}

// Outcomes whose Undo was pressed before it could run.
const pressed = new WeakSet();

// The mailbox's latest move, with Undo, as the glass toast above the search bar. It stays until
// the next outcome replaces it.
export function OrganizeToast() {
  const { t } = useLocalization();
  const moved = useMoved();
  // The words outlast the toast so it can fade out.
  const [said, setSaid] = useState(moved);
  if (moved !== undefined && moved.notice !== said?.notice) {
    setSaid(moved);
  }
  const undo =
    moved === undefined || !('undo' in moved)
      ? undefined
      : () => {
          if (moved.ready) {
            moved.undo();
          } else {
            pressed.add(moved.notice);
          }
        };
  useOfferedUndo(undo === undefined ? undefined : moved?.notice, undo);
  useEffect(() => {
    if (
      moved !== undefined &&
      'undo' in moved &&
      moved.ready &&
      pressed.delete(moved.notice)
    ) {
      moved.undo();
    }
  }, [moved]);
  const shown = moved ?? said;
  return shown === undefined ? null : (
    <Toast
      open={moved !== undefined}
      symbol={shown.symbol}
      message={shown.message}
      action={'undo' in shown ? t('gmailActions.undo') : undefined}
      onAction={undo}
    />
  );
}

// The connections whose latest outcome is their part of a change to a selection (#3527): its one
// toast reports them, not each connection's own toast and status.
export const SelectionReportsContext = createContext<ReadonlySet<string>>(
  new Set(),
);

function useReportedBySelection() {
  const id = useMailbox()?.id;
  return id !== undefined && use(SelectionReportsContext).has(id);
}

// What a selection's toast says of `made` while every part of it stands.
const selectionToastOf = (t: Translate, made: SelectionMade | undefined) => {
  const outcome = made === undefined ? undefined : selectionOutcome(made);
  return made === undefined || outcome === undefined
    ? undefined
    : {
        made,
        message: t('selection.changed', {
          context: outcome.change,
          count: outcome.count,
        }),
        symbol: icons[outcome.change] ?? 'checkmark',
        undo: outcome.undo !== undefined,
        ready: outcome.undo?.ready === true,
        run: outcome.undo?.run,
      };
};

// A change to a selection's one outcome while every part of it stands: how many messages it
// changed, with one Undo when every connection offers one. Edit › Undo (Command-Z) undoes it too.
export function SelectionToast({
  made,
}: {
  readonly made: SelectionMade | undefined;
}) {
  const { t } = useLocalization();
  const shown = selectionToastOf(t, made);
  // fallow-ignore-start code-duplication -- The apps share no UI package; iPhone and iPad show a selection's toast the same way.
  // The words outlast the toast so it can fade out.
  const [said, setSaid] = useState(shown);
  if (
    shown !== undefined &&
    (shown.made !== said?.made ||
      shown.message !== said.message ||
      shown.undo !== said.undo)
  ) {
    setSaid(shown);
  }
  const ready = shown?.ready === true;
  const run = shown?.run;
  const undo =
    shown === undefined || run === undefined
      ? undefined
      : () => {
          if (ready) {
            void run();
          } else {
            pressed.add(shown.made);
          }
        };
  useOfferedUndo(undo === undefined ? undefined : made, undo);
  useEffect(() => {
    if (
      made !== undefined &&
      ready &&
      run !== undefined &&
      pressed.delete(made)
    ) {
      void run();
    }
  }, [made, ready, run]);
  const message = shown?.message;
  useEffect(() => {
    if (made !== undefined && message !== undefined && !announced.has(made)) {
      announced.add(made);
      AccessibilityInfo.announceForAccessibility(message);
    }
  }, [made, message]);
  const last = shown ?? said;
  return last === undefined ? null : (
    <Toast
      open={shown !== undefined}
      symbol={last.symbol}
      message={last.message}
      action={last.undo ? t('gmailActions.undo') : undefined}
      onAction={undo}
    />
  );
  // fallow-ignore-end code-duplication
}

// The latest organizing outcome for the mailbox's provider, unless the toast shows it, and changes
// that still wait for it.
export function OrganizeStatus() {
  const store = useInboxActions();
  return 'openFolder' in store ? (
    <ImapOrganizeStatus inbox={store} />
  ) : (
    <GmailOrganizeStatus />
  );
}

// An IMAP change's outcome, and changes saved on this device while the server cannot be reached.
function ImapOrganizeStatus({ inbox }: { readonly inbox: ImapInbox }) {
  const state = useInbox();
  const colors = usePalette();
  const { t } = useLocalization();
  const provider = useProviderName();
  const reported = useReportedBySelection();
  const moved = useMoved() !== undefined || reported;
  const imap = state.kind === 'ready' && 'imap' in state ? state : undefined;
  const notice = imap?.notice;
  useEffect(() => {
    if (notice !== undefined && speaks(notice, reported)) {
      AccessibilityInfo.announceForAccessibility(
        countedCopy(t, notice) ?? imapActionCopy(t, notice, provider),
      );
    }
  }, [notice, provider, t, reported]);
  if (imap === undefined) {
    return null;
  }
  const waiting =
    imap.pending > 0 &&
    (imap.status === 'retry' || imap.status === 'authentication');
  return (
    <View style={styles.status}>
      {notice === undefined || moved ? null : (
        <View
          accessible
          accessibilityLabel={imapActionCopy(t, notice, provider)}
          accessibilityRole={notice.kind === 'done' ? 'text' : 'alert'}>
          <Text style={[styles.secondary, { color: colors.textPrimary }]}>
            {imapActionCopy(t, notice, provider)}
          </Text>
        </View>
      )}
      {imap.blocked === undefined ? null : (
        <ActionButton
          label={t('gmailActions.discardChange')}
          onPress={() => {
            if (imap.blocked !== undefined) {
              void inbox.discardPending(imap.blocked);
            }
          }}
        />
      )}
      {waiting ? (
        <Text style={[styles.secondary, { color: colors.textSecondary }]}>
          {t('gmailActions.pending', { count: imap.pending, provider })}
        </Text>
      ) : null}
    </View>
  );
}

// A Gmail or Microsoft change's outcome, and changes that still wait for the provider.
function GmailOrganizeStatus() {
  const state = useInbox();
  const store = useInboxActions();
  const colors = usePalette();
  const { t } = useLocalization();
  const provider = useProviderName();
  const reported = useReportedBySelection();
  const moved = useMoved() !== undefined || reported;
  const notice =
    state.kind === 'ready' && 'sync' in state ? state.notice : undefined;
  // VoiceOver announces the outcome once, however many windows show it; the action that caused it
  // may have closed the reader. A selection's toast announces its own.
  useEffect(() => {
    if (notice !== undefined && speaks(notice, reported)) {
      AccessibilityInfo.announceForAccessibility(
        countedCopy(t, notice) ?? gmailActionCopy(t, notice, provider),
      );
    }
  }, [notice, provider, t, reported]);
  if (
    state.kind !== 'ready' ||
    !('sync' in state) ||
    !('resolvePending' in store)
  ) {
    return null;
  }
  const waiting =
    state.pending > 0 &&
    (state.sync === 'retry' || state.sync === 'authentication');
  return (
    <View style={styles.status}>
      {notice === undefined || moved ? null : (
        <View
          accessible
          accessibilityLabel={gmailActionCopy(t, notice, provider)}
          // Keep refusal semantics; the effect above owns the explicit announcement.
          accessibilityRole={notice.kind === 'done' ? 'text' : 'alert'}>
          <Text style={[styles.secondary, { color: colors.textPrimary }]}>
            {gmailActionCopy(t, notice, provider)}
          </Text>
        </View>
      )}
      {state.savingKinds.some((kind) => !moving.has(kind)) ? (
        <Text
          accessibilityRole="alert"
          style={[styles.secondary, { color: colors.textSecondary }]}>
          {t('gmailActions.saving')}
        </Text>
      ) : null}
      {state.blockedAction === undefined ? null : (
        <>
          <Text
            accessibilityRole="alert"
            style={[styles.secondary, { color: colors.textSecondary }]}>
            {gmailActionCopy(
              t,
              { ...state.blockedAction, kind: 'blocked' },
              provider,
            )}
          </Text>
          <View style={styles.bar}>
            <ActionButton
              label={t('gmailActions.retryChange')}
              onPress={() => {
                void store.resolvePending('retry', state.blockedAction?.id);
              }}
            />
            <ActionButton
              label={t('gmailActions.discardChange')}
              onPress={() => {
                void store.resolvePending('discard', state.blockedAction?.id);
              }}
            />
          </View>
        </>
      )}
      {waiting ? (
        <Text style={[styles.secondary, { color: colors.textSecondary }]}>
          {t('gmailActions.pending', { count: state.pending, provider })}
        </Text>
      ) : null}
    </View>
  );
}
