import type { Translate } from '@private-email/localization';
import type {
  Favorite,
  MailboxProblem,
  UnifiedRole,
} from '@private-email/mail-core/mailboxes';
import type { MailProvider } from '@private-email/mail-core/registration';
import type { ReactNode } from 'react';

import { sidebarCommands } from '@private-email/mail-core/commands';
import { draftsOf, profileDrafts } from '@private-email/mail-core/drafts';
import {
  allInboxes,
  failedFolders,
  favoriteRow,
  favoriteRows,
  favoriteView,
  gmailMailbox,
  gmailViewRow,
  inboxChoice,
  mailboxSidebar,
  moveFavorite,
  showFavorite,
  showsFavorite,
} from '@private-email/mail-core/mailboxes';
import {
  profileMenu,
  profileName,
  profileStyle,
} from '@private-email/mail-core/profile-windows';
import { radius, spacing } from '@private-email/mail-core/theme';
import {
  Fragment,
  use,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import { Pressable, ScrollView, StyleSheet, Text, View } from 'react-native';

import type { InboxMailbox } from './private-storage.ts';
import type { SavedSearch } from './saved-searches.tsx';

import { RegisterCommands } from './command-palette.tsx';
import {
  Button,
  ContextMenu,
  MenuButton,
  SFSymbol,
  useConfirmation,
  useNow,
  useStoreOrAsk,
} from './design.tsx';
import { useLocalization } from './localization.ts';
import { useAllMailboxes } from './mailbox-list.ts';
import {
  useDrafts,
  useMailboxes,
  useProfile,
  useReloadMailboxes,
} from './mailbox.tsx';
import { useProfileOutbox } from './outbox.tsx';
import { InboxPreferencesContext } from './preview-lines.tsx';
import { ProfileMonogram, promptNewProfile } from './profile-settings.tsx';
import { AccountContext } from './registration-gate.tsx';
import { useSavedSearchActions } from './saved-searches.tsx';
import {
  SyncStatusSidebarWarning,
  limited,
  retryMailboxes,
} from './sync-status.tsx';
import { textStyles, usePalette, useProfilePalette } from './theme.ts';

// What the message list shows: every mailbox of the Profile, one mailbox, one of its folders, a
// Unified Mailbox of every mailbox, the Profile's Outbox, or its Drafts. The Inbox folder is the
// default of a mailbox.
export type MailboxView = Readonly<{
  mailbox?: string | undefined;
  folder?: string | undefined;
  unified?: UnifiedRole | undefined;
  pins?: boolean | undefined;
  outbox?: boolean | undefined;
  drafts?: boolean | undefined;
}>;

// A sidebar row's height, which a dragged Favorites row moves by.
const rowHeight = 28;

const styles = StyleSheet.create({
  fill: { flex: 1 },
  // The window controls' row: AppKit draws them at its leading end, centered 26pt down the
  // window, level with the toggle; the Profile Switcher follows 32pt below that center.
  controls: {
    height: 36,
    marginBottom: 14,
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'flex-end',
    paddingHorizontal: spacing.s,
  },
  list: { paddingHorizontal: spacing.s, paddingBottom: spacing.l },
  sectionRow: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.xs,
    paddingHorizontal: spacing.s,
    paddingTop: spacing.m,
    paddingBottom: spacing.xs,
  },
  section: { ...textStyles.subheadline, fontWeight: '600', flex: 1 },
  warning: { marginRight: spacing.xs },
  row: {
    minHeight: 28,
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    paddingHorizontal: spacing.s,
    borderWidth: 1,
    borderRadius: radius.control,
    borderCurve: 'continuous',
  },
  // The frames' 16pt symbol slot, its glyph drawn at 13pt.
  icon: { width: 16, height: 16 },
  // An Edit Favorites row: checkmark, symbol, name and drag handle, 6pt apart.
  editRow: { height: rowHeight, gap: 6 },
  // The frames' 18pt-wide slot for a row's own symbol.
  editIcon: { width: 18 },
  // Done overlaps the header's trailing end as the frames draw it, so the header keeps its height.
  done: { position: 'absolute', top: 3, right: 0 },
  label: { ...textStyles.body, flex: 1 },
  count: { ...textStyles.body },
  // The frames' footer: Drafts and Settings 6pt apart, 6pt below the separator and 10pt above
  // the sidebar's end.
  footer: {
    marginHorizontal: spacing.s,
    paddingTop: 6,
    paddingBottom: 10,
    gap: 6,
    borderTopWidth: StyleSheet.hairlineWidth,
  },
  switcher: {
    minHeight: 28,
    marginBottom: spacing.xs,
    borderRadius: radius.control,
    borderCurve: 'continuous',
  },
  switcherRow: {
    flexGrow: 1,
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    paddingHorizontal: spacing.xs,
  },
  switcherName: { ...textStyles.bodyEmphasized, flex: 1 },
});

// The window's Profile Switcher: its Mail Profile's monogram, name and chevron. Its system menu
// switches this window's Profile or names a new one.
function ProfileSwitcher({
  onProfile,
}: {
  readonly onProfile: (profile: string) => void;
}) {
  const account = use(AccountContext);
  const profile = useProfile();
  const mailboxes = useAllMailboxes();
  const colors = usePalette();
  const fills = useProfilePalette();
  const { t } = useLocalization();
  if (account === undefined) {
    return null;
  }
  const { profiles } = account;
  const name = profileName(t, profile, profiles);
  return (
    <MenuButton
      accessibilityLabel={t('profiles.switcher', { name })}
      sections={profileMenu(t, {
        profiles,
        connections: account.mailboxes,
        mailboxes,
        current: profile,
        onSwitch: onProfile,
        onCreate: () => {
          promptNewProfile(t, account.createProfile);
        },
        onManage: () => {
          account.openAccount('profiles');
        },
        fills,
      })}
      style={[styles.switcher, { backgroundColor: colors.fillQuiet }]}>
      <View style={styles.switcherRow}>
        <ProfileMonogram
          name={name}
          style={profileStyle(profiles, profile)}
          size={22}
        />
        <Text
          numberOfLines={1}
          style={[styles.switcherName, { color: colors.textPrimary }]}>
          {name}
        </Text>
        <SFSymbol
          name="chevron.down"
          color={colors.textSecondary}
          size={10}
        />
      </View>
    </MenuButton>
  );
}

// Symbols whose ink at 13pt differs from the frames' glyph: tray.2's is larger than their 13.3pt
// glyph, doc's smaller than their 13×16pt one.
const glyphSizes: Partial<Record<string, number>> = { 'tray.2': 11.7, doc: 15 };

// A sidebar item: tinted symbol, label and unread count; selection shows as fill and weight.
function Item({
  icon,
  label,
  accessibilityLabel = label,
  count = 0,
  countValue,
  status,
  selected = false,
  onPress,
}: {
  readonly icon: string;
  readonly label: string;
  readonly accessibilityLabel?: string;
  readonly count?: number;
  // What VoiceOver hears for the count; unread mail by default.
  readonly countValue?: string;
  // A failed read beside the folder, in place of its count.
  readonly status?: string | undefined;
  readonly selected?: boolean;
  readonly onPress: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const [focused, setFocused] = useState(false);
  const value =
    status ??
    (count === 0
      ? undefined
      : (countValue ?? t('mailboxes.unread', { count })));
  return (
    <Pressable
      accessibilityLabel={accessibilityLabel}
      accessibilityRole="button"
      accessibilityState={{ selected }}
      accessibilityValue={value === undefined ? undefined : { text: value }}
      focusable
      onBlur={() => {
        setFocused(false);
      }}
      onFocus={() => {
        setFocused(true);
      }}
      onPress={onPress}
      style={({ pressed }) => [
        styles.row,
        (selected || pressed) && {
          backgroundColor: colors.accentSelectionSubtle,
        },
        { borderColor: focused ? colors.accentInk : 'transparent' },
      ]}>
      <SFSymbol
        name={icon}
        color={colors.accentInk}
        size={glyphSizes[icon] ?? 13}
        style={styles.icon}
      />
      <Text
        numberOfLines={1}
        style={[
          styles.label,
          selected && { fontWeight: '600' },
          { color: colors.textPrimary },
        ]}>
        {label}
      </Text>
      {status === undefined ? null : (
        <SFSymbol
          name="exclamationmark.triangle"
          color={colors.statusWarning}
        />
      )}
      {count === 0 || status !== undefined ? null : (
        <Text style={[styles.count, { color: colors.textSecondary }]}>
          {count}
        </Text>
      )}
    </Pressable>
  );
}

// The warning beside a Mailbox Connection's header while the connection has a problem: the
// frames' 13pt-wide glyph, 9pt before the chevron.
function HeaderWarning() {
  const colors = usePalette();
  return (
    <SFSymbol
      name="exclamationmark.triangle.fill"
      color={colors.statusWarning}
      size={12.5}
      style={styles.warning}
    />
  );
}

// A section's header: its label, its connection's warning, and a trailing disclosure chevron that
// collapses or expands the section's rows.
function SectionHeader({
  label,
  collapsed,
  onToggle,
  trouble,
}: {
  readonly label: string;
  readonly collapsed: boolean;
  readonly onToggle: () => void;
  // The connection's problem, expanded or collapsed.
  readonly trouble?: string | undefined;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  return (
    <Pressable
      accessibilityLabel={
        trouble === undefined ? label : `${label}, ${trouble}`
      }
      // A control, so VoiceOver finds the disclosure among buttons; AppKit's header role is static
      // text.
      accessibilityRole="button"
      accessibilityState={{ expanded: !collapsed }}
      // Mac Fabric announces expanded, but omits the collapsed state from its value.
      accessibilityValue={
        collapsed ? { text: t('mailboxes.collapsed') } : undefined
      }
      accessibilityActions={[{ name: 'activate' }]}
      onAccessibilityAction={onToggle}
      onPress={onToggle}
      style={styles.sectionRow}>
      <Text
        numberOfLines={1}
        style={[styles.section, { color: colors.textSecondary }]}>
        {label}
      </Text>
      {trouble === undefined ? null : <HeaderWarning />}
      <SFSymbol
        name={collapsed ? 'chevron.right' : 'chevron.down'}
        color={colors.textSecondary}
        size={10}
      />
    </Pressable>
  );
}

// The problem beside a mailbox, in the words its Inbox notice uses.
const problemText = (
  t: Translate,
  problem: MailboxProblem | undefined,
  {
    provider,
    name,
  }: Readonly<{ provider: MailProvider | undefined; name: string }>,
) => {
  if (problem === undefined) {
    return undefined;
  }
  if (problem === 'locked' || problem === 'failed') {
    return t(`storage.${problem}`);
  }
  return provider === 'imap'
    ? t(`imapSync.${problem}`)
    : t(`gmailSync.${problem}`, { provider: name });
};

const noSubscription = () => () => undefined;

// A Mailbox Connection's folder rows: an IMAP connection's folders, or a Gmail mailbox's Inbox,
// labels, All Mail, Spam and Trash. A folder or view whose last read failed keeps its warning
// after another mailbox is chosen; the connection's own problem is on its header.
function FolderRows({
  mailbox,
  folders,
  onView,
  viewShown,
}: {
  readonly mailbox: InboxMailbox;
  readonly folders: ReadonlyArray<
    Readonly<{
      name: string;
      inbox: boolean;
      unread: number;
      selected: boolean;
    }>
  >;
  readonly onView: (view: MailboxView) => void;
  // False while a Saved Search shows in place of the view.
  readonly viewShown: boolean;
}) {
  const { t } = useLocalization();
  const { inbox } = mailbox;
  const name = mailbox.address ?? mailbox.id;
  const names = folders.map((folder) => folder.name);
  // JSON strings escape folder-name newlines while keeping the joined snapshot stable.
  const failed = useSyncExternalStore(
    'openFolder' in inbox ? inbox.subscribe : noSubscription,
    () =>
      'openFolder' in inbox
        ? failedFolders(inbox, names)
            .map((folder) => JSON.stringify(folder))
            .join('\n')
        : '',
  ).split('\n');
  const gmail = gmailMailbox(mailbox);
  // A folder or Gmail view's name, SF Symbol and failed-read notice.
  const row = (folder: string, isInbox: boolean) => {
    if (gmail !== undefined) {
      return gmailViewRow(t, gmail, folder);
    }
    return {
      title: isInbox ? t('inbox.title') : folder,
      icon: isInbox ? 'tray' : 'folder',
      failure: failed.includes(JSON.stringify(folder))
        ? t('imap.foldersUnavailable')
        : undefined,
    };
  };
  return folders.map(({ name: folder, inbox: isInbox, unread, selected }) => {
    const { title: label, icon, failure } = row(folder, isInbox);
    return (
      <Item
        key={folder}
        icon={icon}
        label={label}
        accessibilityLabel={t('inbox.rowLabel_mailbox', {
          row: label,
          mailbox: name,
        })}
        count={unread}
        status={failure}
        selected={viewShown && selected}
        onPress={() => {
          onView({
            mailbox: mailbox.id,
            folder: isInbox ? undefined : folder,
          });
          if ('openFolder' in inbox) {
            void inbox.openFolder(folder);
          }
        }}
      />
    );
  });
}

// The window's Profile's Favorites as its Inbox preferences keep them, which its other Trusted
// Devices share. A change storage refuses is asked about again in the sheet of `confirm`.
function useFavorites({
  profile,
  view,
  viewShown,
  onView,
  confirm,
}: Readonly<{
  profile: string;
  view: MailboxView;
  // False while a Saved Search shows in place of the view.
  viewShown: boolean;
  onView: (view: MailboxView) => void;
  confirm: ReturnType<typeof useConfirmation>['confirm'];
}>) {
  const { t } = useLocalization();
  const store = use(InboxPreferencesContext);
  const storeOrAsk = useStoreOrAsk(t, store, profile);
  const entries = useSyncExternalStore(store.subscribe, () =>
    store.favorites(profile),
  );
  const rows = favoriteRows(entries);
  // Applies `edit` to the stored rows, so an edit made before the last one is read keeps it.
  // Resolves the rows stored now, or undefined when storage failed.
  const change = async (
    edit: (stored: typeof entries) => typeof entries | undefined,
  ) =>
    (await storeOrAsk(confirm, () => store.changeFavorites(profile, edit)))
      ? favoriteRows(store.favorites(profile))
      : undefined;
  // Each row's last press that is not stored yet, and whether the row showed before the first.
  const pressed = useRef(
    new Map<string, Readonly<{ showing: boolean; before: boolean }>>(),
  );
  // What the window shows once a change is stored, which Try Again can delay past more navigation.
  const latest = useRef({ profile, view, viewShown });
  useLayoutEffect(() => {
    latest.current = { profile, view, viewShown };
  });
  // Hiding the selected Unified Mailbox or Pins selects the first row still shown.
  const showOrHide = async (row: Favorite) => {
    // Decided at the press, so Try Again asks for the same again; a second press before the first is
    // stored takes it back, and the first then changes nothing.
    const key = `${profile} ${row}`;
    const pending = pressed.current.get(key);
    const isShown = rows.some((entry) => entry.row === row && entry.shown);
    const press = {
      showing: !(pending?.showing ?? isShown),
      before: pending?.before ?? isShown,
    };
    const account = store.account();
    pressed.current.set(key, press);
    const isNewest = () => pressed.current.get(key) === press;
    const stored = await change((kept) =>
      isNewest() ? showFavorite(kept, row, press.showing) : undefined,
    );
    // A refused press can leave an earlier one's hide stored, so the rows kept now still decide,
    // unless the person chose a mailbox since, even this one again.
    const after =
      stored ??
      (press.before &&
      store.account() === account &&
      latest.current.view === view
        ? favoriteRows(store.favorites(profile))
        : undefined);
    // A second press during the write decides what the window shows.
    const newest = isNewest();
    if (newest) {
      pressed.current.delete(key);
    }
    if (
      newest &&
      latest.current.profile === profile &&
      latest.current.viewShown &&
      showsFavorite(latest.current.view, row) &&
      after?.some((entry) => entry.row === row && !entry.shown) === true
    ) {
      const first = after.find(({ shown }) => shown)?.row;
      onView(first === undefined ? {} : favoriteView(first));
    }
  };
  return { rows, change, showOrHide };
}

// The keys an Edit Favorites row handles: Space and Return show or hide it, as a Pressable's do,
// and Command-Option-Up and Down move it.
const editKeys = [
  { key: ' ' },
  { key: 'Enter' },
  { key: 'ArrowUp', altKey: true, metaKey: true },
  { key: 'ArrowDown', altKey: true, metaKey: true },
];

// A Favorites row in Edit mode: the checkmark that shows or hides it, its symbol and name, and the
// handle that drags it to another place. Activating the row shows or hides it, except All
// Inboxes, which stays shown; Move Up and Move Down reorder it from the keyboard and VoiceOver.
function EditRow({
  row,
  shown,
  moved,
  moves,
  offset,
  onToggle,
  onMove,
  onDrag,
  onDrop,
}: {
  readonly row: Favorite;
  readonly shown: boolean;
  // While the keyboard or VoiceOver moves the row, a token that changes with each move and each
  // place the row is shown at, so it keeps focus.
  readonly moved: string | undefined;
  // Which ways the row can move by one place.
  readonly moves: Readonly<{ up: boolean; down: boolean }>;
  // How far the pointer drags the row from where it shows, while it does.
  readonly offset: number | undefined;
  readonly onToggle: () => void;
  readonly onMove: (by: -1 | 1) => void;
  readonly onDrag: (dy: number) => void;
  // Where the pointer let go, as far from where the drag began; undefined when it was cancelled.
  readonly onDrop: (dy: number | undefined) => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const [focused, setFocused] = useState(false);
  const { title, icon } = favoriteRow(t, row);
  // Where the pointer pressed the handle, while it drags the row.
  const start = useRef(0);
  // Moving a row reinserts its view, which loses focus; give it back.
  const ref = useRef<View>(null);
  useEffect(() => {
    if (moved !== undefined) {
      ref.current?.focus();
    }
  }, [moved]);
  return (
    <Pressable
      ref={ref}
      // AppKit titles each action by its name; VoiceOver's Press shows or hides the row.
      accessibilityActions={[
        ...(moves.up ? [{ name: t('mailboxes.moveUp') }] : []),
        ...(moves.down ? [{ name: t('mailboxes.moveDown') }] : []),
      ]}
      accessibilityLabel={title}
      accessibilityRole="button"
      accessibilityValue={{
        text: t(shown ? 'mailboxes.shown' : 'mailboxes.hidden'),
      }}
      focusable
      keyDownEvents={editKeys}
      onAccessibilityAction={({ nativeEvent }) => {
        onMove(nativeEvent.actionName === t('mailboxes.moveUp') ? -1 : 1);
      }}
      onBlur={() => {
        setFocused(false);
      }}
      onFocus={() => {
        setFocused(true);
      }}
      onKeyDown={({ nativeEvent: { key, altKey, metaKey } }) => {
        if (altKey && metaKey && (key === 'ArrowUp' || key === 'ArrowDown')) {
          onMove(key === 'ArrowUp' ? -1 : 1);
        }
      }}
      onPress={onToggle}
      style={[
        styles.row,
        styles.editRow,
        { borderColor: focused ? colors.accentInk : 'transparent' },
        offset === undefined
          ? undefined
          : {
              zIndex: 1,
              transform: [{ translateY: offset }],
              backgroundColor: colors.accentSelectionSubtle,
            },
      ]}>
      <SFSymbol
        name={shown ? 'checkmark.circle.fill' : 'circle'}
        color={shown ? colors.accentFill : colors.textSecondary}
        size={14}
        style={styles.icon}
      />
      <SFSymbol
        name={icon}
        color={colors.accentInk}
        // tray.2's ink at 13pt is larger than the frames' 13.3pt glyph.
        size={icon === 'tray.2' ? 11.7 : 13}
        style={[styles.icon, styles.editIcon]}
      />
      <Text
        numberOfLines={1}
        style={[
          styles.label,
          { color: shown ? colors.textPrimary : colors.textSecondary },
        ]}>
        {title}
      </Text>
      <View
        onStartShouldSetResponder={() => true}
        onResponderGrant={({ nativeEvent }) => {
          start.current = nativeEvent.pageY;
          onDrag(0);
        }}
        onResponderMove={({ nativeEvent }) => {
          onDrag(nativeEvent.pageY - start.current);
        }}
        onResponderRelease={({ nativeEvent }) => {
          onDrop(nativeEvent.pageY - start.current);
        }}
        onResponderTerminate={() => {
          onDrop(undefined);
        }}>
        <SFSymbol
          name="line.3.horizontal"
          color={colors.textSecondary}
          size={12}
          style={styles.icon}
        />
      </View>
    </Pressable>
  );
}

// Favorites in Edit mode: every row the Profile can show, in its order. A row dragged by its
// handle moves to where it is dropped, the rows it passes giving way.
function EditFavorites({
  rows,
  onToggle,
  onMove,
}: {
  readonly rows: ReadonlyArray<Readonly<{ row: Favorite; shown: boolean }>>;
  readonly onToggle: (row: Favorite) => void;
  // Moves `row` to the place `to` gives for its stored place.
  readonly onMove: (row: Favorite, to: (index: number) => number) => void;
}) {
  // The dragged row, the place it started from and how far the pointer moved it.
  const [drag, setDrag] =
    useState<Readonly<{ row: Favorite; from: number; dy: number }>>();
  // The row the keyboard or VoiceOver last moved, and how many times in a row.
  const [moved, setMoved] =
    useState<Readonly<{ row: Favorite; times: number }>>();
  // The place `dy` below row `from` falls on.
  const place = (from: number, dy: number) =>
    Math.max(0, Math.min(rows.length - 1, from + Math.round(dy / rowHeight)));
  const from = drag?.from ?? -1;
  const dragged = rows.find(({ row }) => row === drag?.row);
  const to = drag === undefined ? from : place(from, drag.dy);
  const rest = rows.filter((entry) => entry !== dragged);
  const order =
    dragged === undefined
      ? rows
      : [...rest.slice(0, to), dragged, ...rest.slice(to)];
  return order.map(({ row, shown }) => {
    const index = rows.findIndex((entry) => entry.row === row);
    // Where this row's drag began, or its place now when no drag of it has rendered yet, such
    // as a press and release in one event batch.
    const start = drag?.row === row ? drag.from : index;
    return (
      <EditRow
        key={row}
        row={row}
        shown={shown}
        moved={
          moved?.row === row
            ? `${String(moved.times)} ${String(index)}`
            : undefined
        }
        moves={{ up: index > 0, down: index < rows.length - 1 }}
        offset={
          drag === undefined || row !== drag.row
            ? undefined
            : drag.dy - (to - from) * rowHeight
        }
        onToggle={() => {
          onToggle(row);
        }}
        onMove={(by) => {
          setMoved({
            row,
            times: moved?.row === row ? moved.times + 1 : 1,
          });
          onMove(row, (stored) => stored + by);
        }}
        onDrag={(dy) => {
          setMoved(undefined);
          setDrag({ row, from: start, dy });
        }}
        onDrop={(dy) => {
          setDrag(undefined);
          // Compared with the row's stored place, which another window may have changed.
          if (dy !== undefined && place(start, dy) !== index) {
            onMove(row, () => place(start, dy));
          }
        }}
      />
    );
  });
}

const loadInboxes = (loaded: readonly InboxMailbox[]) => async () => {
  await Promise.allSettled(loaded.map(({ inbox }) => inbox.load()));
};

const noSavedSearches: readonly SavedSearch[] = [];

// The Mailboxes of the window's Profile: every Inbox together, the Unified Mailboxes with the
// Outbox after Sent while it holds a message, then each Mailbox Connection with its folders, its
// Saved Searches, and Drafts and Settings last.
export function Mailboxes({
  view,
  onView,
  savedSearches = noSavedSearches,
  savedSearch,
  onSavedSearch,
  onProfile,
  toggle,
}: {
  readonly view: MailboxView;
  readonly onView: (view: MailboxView) => void;
  // The Profile's Saved Searches, and the one the list shows in place of the view, which then shows
  // as unselected.
  readonly savedSearches?: readonly SavedSearch[];
  readonly savedSearch?: SavedSearch | undefined;
  readonly onSavedSearch?: (search: SavedSearch) => void;
  // Switches the window to another Mail Profile.
  readonly onProfile: (profile: string) => void;
  // The sidebar toggle, at the trailing end of the window controls' row.
  readonly toggle?: ReactNode;
}) {
  const mailboxes = useMailboxes();
  const every = useAllMailboxes();
  const account = use(AccountContext);
  const profile = useProfile();
  const reload = useReloadMailboxes();
  const outbox = useProfileOutbox();
  // The Drafts row counts the Profile's Drafts.
  const drafts = profileDrafts({
    drafts: draftsOf(useDrafts()),
    outbox: [],
    account,
    profile,
  }).drafts.length;
  const colors = usePalette();
  const { t } = useLocalization();
  const now = useNow();
  const sidebar = mailboxSidebar({
    mailboxes,
    connections: account?.mailboxes ?? [],
    profile,
    view,
  });
  // The mailboxes the window's Inbox shows, whose Gmail pause the sidebar reports.
  const inboxShown = inboxChoice({
    mailboxes,
    connections: account?.mailboxes ?? [],
    view,
  }).keepsChoice
    ? mailboxes.filter(({ id }) => id === view.mailbox)
    : mailboxes;
  const tryAgain = retryMailboxes(account, every, loadInboxes);
  const authorize = async (connection: string) => {
    await account?.authorizeMailbox(connection);
    await reload();
  };
  // The window's collapsed sections, by Favorites or Mailbox Connection.
  const [collapsed, setCollapsed] = useState<ReadonlySet<string>>(new Set());
  const section = (key: string, label: string, trouble?: string) => {
    const toggleSection = () => {
      setCollapsed((current) => {
        const next = new Set(current);
        if (!next.delete(key)) {
          next.add(key);
        }
        return next;
      });
    };
    return {
      header: (
        <SectionHeader
          label={label}
          trouble={trouble}
          collapsed={collapsed.has(key)}
          onToggle={toggleSection}
        />
      ),
      shown: !collapsed.has(key),
      toggle: toggleSection,
    };
  };
  const favorites = section('favorites', t('mailboxes.favorites'));
  const viewShown = savedSearch === undefined;
  const saved = section('saved-searches', t('savedSearches.heading'));
  // Rename… and Delete Search ask, or say they failed, on the section's window.
  const savedAnchor = useRef<View>(null);
  const savedActions = useSavedSearchActions(savedAnchor);
  const openSearch = (search: SavedSearch) => {
    const mailbox = mailboxes.find(({ id }) => id === search.view.mailbox);
    if (search.view.folder !== undefined && mailbox !== undefined) {
      const { inbox } = mailbox;
      if ('openFolder' in inbox) {
        void inbox.openFolder(search.view.folder);
      }
    }
    onSavedSearch?.(search);
  };
  // Edit Favorites, per window; it shows Favorites expanded.
  const [editing, setEditing] = useState(false);
  const edit = () => {
    setEditing(true);
    setCollapsed((current) => {
      const next = new Set(current);
      next.delete('favorites');
      return next;
    });
  };
  const { anchor, confirm } = useConfirmation();
  const { rows, change, showOrHide } = useFavorites({
    profile,
    view,
    viewShown,
    onView,
    confirm,
  });
  const shownRows = rows.filter(({ shown }) => shown);
  // The Outbox follows Sent, or ends Favorites while Sent is hidden.
  const outboxRow =
    outbox.length > 0 ? (
      <Item
        icon="tray.and.arrow.up"
        label={t('outbox.heading')}
        selected={viewShown && view.outbox === true}
        onPress={() => {
          onView({ outbox: true });
        }}
      />
    ) : null;
  return (
    <View style={styles.fill}>
      <RegisterCommands
        offer={() =>
          sidebarCommands(t, {
            // The sidebar has its toggle only while it shows.
            favorites: toggle === undefined ? undefined : edit,
            unified: (row) => {
              onView(favoriteView(row));
            },
          })
        }
      />
      <View style={styles.fill}>
        <View
          ref={anchor}
          collapsable={false}
          style={styles.controls}>
          {toggle}
        </View>
        <ScrollView
          style={styles.fill}
          contentContainerStyle={styles.list}>
          <ProfileSwitcher onProfile={onProfile} />
          {editing ? (
            <View style={styles.sectionRow}>
              <Text
                accessibilityRole="header"
                numberOfLines={1}
                style={[styles.section, { color: colors.textSecondary }]}>
                {t('mailboxes.favorites')}
              </Text>
              <View style={styles.done}>
                <Button
                  label={t('mailboxes.done')}
                  fill="accent"
                  onPress={() => {
                    setEditing(false);
                  }}
                />
              </View>
            </View>
          ) : (
            <ContextMenu
              sections={[
                {
                  items: [
                    {
                      key: 'edit-favorites',
                      title: t('mailboxes.editFavorites'),
                      symbol: 'pencil',
                      run: edit,
                    },
                  ],
                },
                {
                  items: [
                    {
                      key: 'collapse-favorites',
                      title: t(
                        favorites.shown
                          ? 'mailboxes.collapseFavorites'
                          : 'mailboxes.expandFavorites',
                      ),
                      symbol: favorites.shown
                        ? 'chevron.down'
                        : 'chevron.right',
                      run: favorites.toggle,
                    },
                  ],
                },
              ]}>
              {favorites.header}
            </ContextMenu>
          )}
          {editing ? (
            <EditFavorites
              rows={rows}
              onToggle={(row) => {
                void showOrHide(row);
              }}
              onMove={(row, to) => {
                void change((stored) =>
                  moveFavorite(
                    stored,
                    row,
                    to(
                      favoriteRows(stored).findIndex(
                        (entry) => entry.row === row,
                      ),
                    ),
                  ),
                );
              }}
            />
          ) : null}
          {!editing && favorites.shown ? (
            <>
              {shownRows.map(({ row }) => {
                const { title, icon } = favoriteRow(t, row);
                return (
                  <Fragment key={row}>
                    {row === allInboxes ? (
                      <Item
                        icon={icon}
                        label={title}
                        count={sidebar.unread}
                        selected={
                          viewShown &&
                          sidebar.allSelected &&
                          view.outbox !== true &&
                          view.drafts !== true
                        }
                        onPress={() => {
                          onView({});
                        }}
                      />
                    ) : (
                      <Item
                        icon={icon}
                        label={title}
                        accessibilityLabel={t('inbox.rowLabel_mailbox', {
                          row: title,
                          mailbox: t('mailboxes.allMailboxes'),
                        })}
                        selected={viewShown && showsFavorite(view, row)}
                        onPress={() => {
                          onView(favoriteView(row));
                        }}
                      />
                    )}
                    {row === 'SENT' ? outboxRow : null}
                  </Fragment>
                );
              })}
              {shownRows.some(({ row }) => row === 'SENT') ? null : outboxRow}
            </>
          ) : null}
          {sidebar.entries.map((entry) => {
            if ('section' in entry) {
              const { mailbox, folders, problem } = entry.section;
              const name = mailbox.address ?? mailbox.id;
              const provider = t(
                `mailProviders.${mailbox.provider ?? 'gmail'}`,
              );
              // Gmail's usage limit pauses the connection rather than leaving it unreachable:
              // the warning below the list says so, not its header.
              const trouble = limited(mailbox.state)
                ? undefined
                : problemText(t, problem, {
                    provider: mailbox.provider,
                    name: provider,
                  });
              const { header, shown } = section(
                mailbox.id,
                `${provider} · ${name}`,
                trouble,
              );
              return (
                <Fragment key={mailbox.id}>
                  {header}
                  {shown ? (
                    <FolderRows
                      mailbox={mailbox}
                      folders={folders}
                      onView={onView}
                      viewShown={viewShown}
                    />
                  ) : null}
                </Fragment>
              );
            }
            const { connection, recovery, selected } = entry.waiting;
            const provider = t(`mailProviders.${connection.provider}`);
            const imap = recovery === 'account';
            const title = `${provider} · ${connection.address}`;
            const trouble = imap
              ? t('mailboxes.states.imap-authorization')
              : t('mailboxes.states.authorization', { provider });
            return (
              <Fragment key={connection.id}>
                {/* A connection waiting for authorization keeps its one row and its action in view. */}
                <View
                  accessible
                  accessibilityRole="header"
                  accessibilityLabel={`${title}, ${trouble}`}
                  style={styles.sectionRow}>
                  <Text
                    numberOfLines={1}
                    style={[styles.section, { color: colors.textSecondary }]}>
                    {title}
                  </Text>
                  <HeaderWarning />
                </View>
                <Item
                  icon="tray"
                  label={t('inbox.title')}
                  accessibilityLabel={t('inbox.rowLabel_mailbox', {
                    row: t('inbox.title'),
                    mailbox: connection.address,
                  })}
                  selected={viewShown && selected}
                  onPress={() => {
                    // IMAP needs its password entered again in Settings' Email Accounts.
                    if (imap) {
                      account?.openAccount('mailboxes');
                    } else {
                      void authorize(connection.id);
                    }
                  }}
                />
              </Fragment>
            );
          })}
          {savedSearches.length === 0 ? null : (
            <View
              ref={savedAnchor}
              collapsable={false}>
              {saved.header}
              {saved.shown
                ? savedSearches.map((search) => (
                    <ContextMenu
                      key={search.id}
                      sections={[
                        {
                          items: [
                            {
                              key: 'rename-search',
                              title: t('savedSearches.rename'),
                              symbol: 'textformat.abc',
                              run: () => savedActions.rename(search),
                            },
                          ],
                        },
                        {
                          items: [
                            {
                              key: 'delete-search',
                              title: t('savedSearches.delete'),
                              symbol: 'trash',
                              run: () => savedActions.remove(search),
                            },
                          ],
                        },
                      ]}>
                      <Item
                        icon="magnifyingglass"
                        label={search.name}
                        selected={savedSearch?.id === search.id}
                        onPress={() => {
                          openSearch(search);
                        }}
                      />
                    </ContextMenu>
                  ))
                : null}
            </View>
          )}
        </ScrollView>
        <SyncStatusSidebarWarning
          shown={inboxShown}
          now={now}
          onTryAgain={tryAgain}
        />
        {account === undefined ? null : (
          <View style={[styles.footer, { borderTopColor: colors.separator }]}>
            <Item
              icon="doc"
              label={t('drafts.heading')}
              count={drafts}
              countValue={t('drafts.count', { count: drafts })}
              selected={viewShown && view.drafts === true}
              onPress={() => {
                onView({ drafts: true });
              }}
            />
            <Item
              icon="gearshape"
              label={t('settings.title')}
              onPress={() => {
                account.openAccount();
              }}
            />
          </View>
        )}
      </View>
    </View>
  );
}
