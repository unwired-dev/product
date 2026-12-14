import type { Translate } from '@private-email/localization';
import type { Message } from '@private-email/mail-core';
import type { SelectedRow } from '@private-email/mail-core/bulk-selection';
import type { Draft } from '@private-email/mail-core/drafts';
import type { ImapMessage } from '@private-email/mail-core/imap-inbox';
import type { GmailMessage } from '@private-email/mail-core/inbox-store';
import type { OutboxSnapshotEntry } from '@private-email/mail-core/outbox';
import type { MailProvider } from '@private-email/mail-core/registration';
import type { ComponentProps, ContextType, ReactNode, RefObject } from 'react';
import type { HostInstance, TextInput } from 'react-native';

import { lastUpdated } from '@private-email/localization';
import { inboxCommands } from '@private-email/mail-core/commands';
import { draftsOf, profileDrafts } from '@private-email/mail-core/drafts';
import {
  leavesView,
  paletteOnly,
  quickActions,
  resultView,
} from '@private-email/mail-core/gmail-actions';
import { imapQuickActions } from '@private-email/mail-core/imap-actions';
import { inboxFolder } from '@private-email/mail-core/imap-inbox';
import {
  gmailViewName,
  inboxChoice,
  inboxMessages,
  messageDateSections,
  motionIdentityOf,
  organizingWork,
  profileMailboxes,
  resultKey,
  emptyDetail,
  hasNoMail,
  listLoading,
  spansMailboxes,
  withoutSearchLeft,
  withoutSearchOnly,
} from '@private-email/mail-core/mailboxes';
import { profileName } from '@private-email/mail-core/profile-windows';
import { connectionFill } from '@private-email/mail-core/registration';
import {
  use,
  useDeferredValue,
  useEffect,
  useEffectEvent,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import { SectionList, Text, View } from 'react-native';

import type { RowAction } from './inbox-rows.tsx';
import type { InboxMailbox } from './private-storage.ts';
import type { SavedSearch } from './saved-searches.tsx';
import type { MailboxView } from './sidebar.tsx';

import { Action } from './action.tsx';
import { RegisterCommands, useMenuCommand } from './command-palette.tsx';
import { DraftList, useOpenDraft } from './composer.tsx';
import {
  Button,
  Notice,
  SFSymbol,
  useNow,
  useOutcomeAnnouncement,
} from './design.tsx';
import { ErrorReportingContext } from './error-reporting.tsx';
import { FolderChoice } from './folder-choice.tsx';
import {
  FloatingBar,
  ReaderToastContext,
  useReaderToastPlace,
} from './inbox-bar.tsx';
import {
  DateDivider,
  DownloadingOlder,
  DraftListRow,
  MessageRow,
  SkeletonRows,
} from './inbox-rows.tsx';
import { styles } from './inbox-styles.ts';
import { Label } from './label.tsx';
import { useLocalization } from './localization.ts';
import { useListedMailbox, useSearchedHistory } from './mailbox-folders.tsx';
import { useAllMailboxes } from './mailbox-list.ts';
import {
  MailboxScope,
  useDrafts,
  useGmailSearch,
  useInbox,
  useInboxActions,
  useLeaveComposer,
  useMailbox,
  useProviderName,
  useMailboxes,
  useOutboxEntries,
  useProfile,
  useReloadMailboxes,
  useSavedBodies,
  useSavedResults,
} from './mailbox.tsx';
import { MovingRow, useRowMotion } from './organize-motion.tsx';
import {
  OrganizeStatus,
  OrganizeToast,
  SelectionReportsContext,
  SelectionToast,
} from './organize.tsx';
import {
  OutboxRow,
  forgetRetired,
  useOutboxActions,
  useOutboxNotice,
  useOutboxView,
} from './outbox.tsx';
import { usePinAction, usePinned } from './pins.tsx';
import { AccountContext } from './registration-gate.tsx';
import { useSavedSearchActions } from './saved-searches.tsx';
import {
  SelectAllLink,
  SelectToggle,
  SelectionPaneContext,
  useEndedByOpening,
  useInboxSelection,
} from './selection.tsx';
import {
  checking,
  offline,
  refused,
  retryMailboxes,
  SyncStatusCapsule,
} from './sync-status.tsx';
import { useConnectionPalette, usePalette } from './theme.ts';

// The open-Draft callback for an Inbox without Drafts, stable so Draft rows stay memoized.
const composeNothing = () => undefined;

// A Draft as a row of the Drafts screen.
type DraftItem = Readonly<{ draft: Draft }>;
type OutboxItem = Readonly<{ outbox: OutboxSnapshotEntry }>;

// The Drafts an Inbox lists: none where it offers no composer.
const listedDrafts = (
  state: Parameters<typeof draftsOf>[0],
  composing: boolean,
): readonly Draft[] => (composing ? draftsOf(state) : []);

// A message in a mailbox; Gmail message IDs are unique only within their mailbox.
// A Gmail message also names the view it was chosen in, which its actions can take it out of.
export type Selection = Readonly<{
  mailbox: string;
  id: string;
  folder?: string;
}>;

interface InboxProps {
  readonly selected: Selection | undefined;
  readonly onSelect: (selection: Selection) => void;
  // A collapsed overlay keeps editing while the reader's selection changes beneath it.
  readonly onSelectBehindComposer?:
    | ((selection: Selection) => void)
    | undefined;
  // Closes the reader when a row action takes its message out of the Inbox.
  readonly onClose?: (() => void) | undefined;
  // Told, once the list has read this device's mail, whether it lists the selected message the
  // window restored.
  readonly onRestoredSelection?: ((listed: boolean) => void) | undefined;
  // Opens a Draft in the composer; without it the Inbox offers no Drafts.
  readonly onCompose?: ((id: string) => void) | undefined;
  readonly composing?: string | undefined;
  // The mailbox or folder the list shows; every mailbox of the Profile without one.
  readonly view?: MailboxView;
  readonly onView?: (view: MailboxView) => void;
  // Set to the function that searches for its text, as typing it does; the empty text ends the
  // search, as the reader's View in Outbox does.
  readonly searchRef?: RefObject<((text: string) => void) | undefined>;
  // The Saved Search the list shows, which hides the search field, and closing it, which leaves its
  // text in the field.
  readonly savedSearch?: SavedSearch | undefined;
  readonly onSavedSearchClosed?: () => void;
  // A control in the window controls' row above the title, such as the window's sidebar toggle.
  readonly leading?: ReactNode;
  // Whether the window's sidebar shows, which reports Gmail's pause in the Sync Status Capsule's
  // place.
  readonly sidebarShown?: boolean;
  // The pane beside the list; the floating search bar spans both.
  readonly reader?: ReactNode;
}

const allInboxes: MailboxView = {};
const keepView = () => undefined;
// While the list is scrolled, synchronization keeps its topmost visible row in place; at the top,
// new mail, Drafts and the Outbox appear above what was shown.
const keepTopRow = { minIndexForVisible: 0 };

// A list row's identity, which a row keeps while it leaves and when it returns.
const rowKey = (
  item:
    | Readonly<{ outbox: OutboxSnapshotEntry }>
    | Readonly<{ draft: Draft }>
    | Parameters<typeof motionIdentityOf>[0],
) => {
  if ('outbox' in item) {
    return `outbox\n${item.outbox.id}`;
  }
  return 'draft' in item ? `draft\n${item.draft.id}` : motionIdentityOf(item);
};

// The displayed content is stable even when a Draft or Outbox row wrapper is recreated.
const rowContent = (item: Parameters<typeof rowKey>[0]) => {
  if ('outbox' in item) {
    return item.outbox;
  }
  return 'draft' in item ? item.draft : item.message;
};

// Names the mailbox a notice is about when the Inbox holds more than one.
const about = (t: Translate, address: string | undefined, text: string) =>
  address === undefined ? text : t('inbox.about', { address, text });

// A provider that refused this mailbox's grant asks for access again; the Sync Status Capsule
// reports other synchronization trouble.
function SyncNotice({ address }: { readonly address: string | undefined }) {
  const state = useInbox();
  const actions = useInboxActions();
  const mailbox = useMailbox();
  const account = use(AccountContext);
  const colors = usePalette();
  const { t } = useLocalization();
  const provider = useProviderName();
  if (
    state.kind !== 'ready' ||
    !('sync' in state) ||
    state.sync !== 'authentication'
  ) {
    return null;
  }
  // Synchronizes again once access for this mailbox is authorized.
  const handleAllowGmail = async (authorize: () => Promise<unknown>) => {
    await authorize();
    await actions.load();
  };
  return (
    <Notice
      announce="polite"
      icon="person.crop.circle.badge.exclamationmark"
      iconColor={colors.statusWarning}
      message={about(t, address, t('gmailSync.authentication', { provider }))}>
      {account !== undefined && mailbox !== undefined ? (
        <Button
          fill="accent"
          label={t('common.allowAccess', { provider })}
          onPress={() => {
            void handleAllowGmail(() => account.authorizeMailbox(mailbox.id));
          }}
        />
      ) : null}
    </Notice>
  );
}

// One mailbox's storage, synchronization and organizing status.
function MailboxStatus({ address }: { readonly address: string | undefined }) {
  const state = useInbox();
  const actions = useInboxActions();
  const { t } = useLocalization();
  return (
    <>
      {state.kind === 'failed' || state.kind === 'locked' ? (
        <Notice
          icon={state.kind === 'locked' ? 'lock' : 'exclamationmark.triangle'}
          message={about(
            t,
            address,
            state.kind === 'locked' ? t('storage.locked') : t('storage.failed'),
          )}
          messageRole="alert">
          <Button
            label={t('common.retry')}
            onPress={() => {
              void actions.load();
            }}
          />
        </Notice>
      ) : null}
      <SyncNotice address={address} />
      <ImapNotice address={address} />
      <OrganizeStatus />
    </>
  );
}

// An IMAP server that refused the password asks for it again in Settings; the Sync Status
// Capsule reports other synchronization trouble.
function ImapNotice({ address }: { readonly address: string | undefined }) {
  const state = useInbox();
  const mailbox = useMailbox();
  const account = use(AccountContext);
  const colors = usePalette();
  const { t } = useLocalization();
  if (
    state.kind !== 'ready' ||
    !('imap' in state) ||
    state.status !== 'authentication'
  ) {
    return null;
  }
  return (
    <Notice
      announce="polite"
      icon="person.crop.circle.badge.exclamationmark"
      iconColor={colors.statusWarning}
      message={about(t, address, t('imapSync.authentication'))}>
      {account === undefined ? null : (
        <Button
          fill="accent"
          label={t('mailboxes.enterPassword', {
            address: mailbox?.address ?? state.address,
          })}
          onPress={() => {
            account.openAccount('mailboxes');
          }}
        />
      )}
    </Notice>
  );
}

// A connection whose grant its provider refused has no Inbox until it is authorized again.
function AuthorizationNeeded({
  address,
  provider: mailProvider,
  onAllow,
}: {
  readonly address: string;
  readonly provider: MailProvider;
  readonly onAllow: () => Promise<void>;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const provider = t(`mailProviders.${mailProvider}`);
  return (
    <Notice
      announce="polite"
      icon="person.crop.circle.badge.exclamationmark"
      iconColor={colors.statusWarning}
      message={about(t, address, t('gmailSync.authentication', { provider }))}>
      <Button
        fill="accent"
        label={t('mailboxes.allow', { address, provider })}
        onPress={() => {
          void onAllow();
        }}
      />
    </Notice>
  );
}

// A saved IMAP connection needs its own password, independently of Gmail consent.
function ImapAuthorizationNeeded({
  address,
  onRepair,
}: {
  readonly address: string;
  readonly onRepair: () => void;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  return (
    <Notice
      announce="polite"
      icon="person.crop.circle.badge.exclamationmark"
      iconColor={colors.statusWarning}
      message={about(t, address, t('imapSync.authentication'))}>
      <Button
        fill="accent"
        label={t('mailboxes.enterPassword', { address })}
        onPress={onRepair}
      />
    </Notice>
  );
}

// A search result's saved state, once known.
const savedStatus = (t: Translate, saved: boolean | undefined) => {
  if (saved === undefined) {
    return undefined;
  }
  return saved ? t('search.saved') : t('search.download');
};

// Gmail's own search, asked once typing pauses, below the results saved on this device, which it
// never replaces. Each mailbox that Gmail could not search says why.
// A mail server search that failed, left IMAP folders out or has another page has not answered
// whether nothing matches.
const searchIncomplete = (search: ReturnType<typeof useGmailSearch>) =>
  search.found !== undefined &&
  (search.found.failures.length > 0 ||
    search.found.limited.length > 0 ||
    search.found.next.size > 0);

// No Results claims nothing matches once neither saved mail nor a complete mail server answer does.
const claimsNoResults = (
  ready: boolean,
  results: readonly unknown[] | undefined,
  search: ReturnType<typeof useGmailSearch>,
) =>
  ready &&
  results?.length === 0 &&
  !search.searching &&
  !search.found?.results.length &&
  !searchIncomplete(search);

function OnlineResults({
  search,
  query,
}: {
  readonly search: ReturnType<typeof useGmailSearch>;
  readonly query: string;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const { found, searching } = search;
  if (!search.available || (found === undefined && !searching)) {
    return null;
  }
  return (
    <View>
      {found?.results.length === 0 && !searchIncomplete(search) ? (
        <Text style={[styles.notice, { color: colors.textSecondary }]}>
          {t('search.onlineEmpty', { query })}
        </Text>
      ) : null}
      {searching ? (
        <SkeletonRows
          count={5}
          label={t('search.searching')}
        />
      ) : null}
      {!searching && found !== undefined && found.next.size > 0 ? (
        <View style={styles.noticeAction}>
          <Action
            label={t('search.more')}
            onPress={() => {
              void search.more();
            }}
          />
        </View>
      ) : null}
      {!searching && found !== undefined && found.failures.length > 0 ? (
        <View style={styles.noticeAction}>
          <Action
            label={t('search.retry')}
            onPress={() => {
              void search.search();
            }}
          />
        </View>
      ) : null}
    </View>
  );
}

// The online section announces its source and each connection's failure before its rows.
function OnlineHeading({
  search,
  several,
}: {
  readonly search: ReturnType<typeof useGmailSearch>;
  readonly several: boolean;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const { found } = search;
  return (
    <View>
      <Text
        accessibilityRole="header"
        style={[styles.footer, { color: colors.textSecondary }]}>
        {t('search.onlineHeading')}
      </Text>
      {found?.failures.map(({ mailbox, reason }) => (
        <Text
          key={mailbox.id}
          accessibilityLiveRegion="polite"
          style={[styles.footer, { color: colors.textSecondary }]}>
          {about(
            t,
            several ? mailbox.address : undefined,
            t(`search.unavailable.${reason}`),
          )}
        </Text>
      ))}
      {found?.limited.map((mailbox) => (
        <Text
          key={`limited\n${mailbox.id}`}
          style={[styles.footer, { color: colors.textSecondary }]}>
          {about(
            t,
            several ? mailbox.address : undefined,
            t('search.foldersLimited'),
          )}
        </Text>
      ))}
    </View>
  );
}

// The shown mailbox's address, or what the list holds when it shows several or none.
function scopeOf(
  t: Translate,
  shown: readonly InboxMailbox[],
  {
    unified,
    several,
    gmail,
    waiting,
  }: Readonly<{
    // Whether the list is a Unified Mailbox, which spans every mailbox.
    unified: boolean;
    several: boolean;
    gmail: boolean;
    // The chosen connection while it waits for authorization, which has no Inbox to show.
    waiting: Readonly<{ address: string }> | undefined;
  }>,
) {
  if (unified) {
    return t('mailboxes.allMailboxes');
  }
  if (waiting !== undefined) {
    return waiting.address;
  }
  const [only] = shown;
  if (shown.length === 1 && only?.address !== undefined) {
    return only.address;
  }
  if (several) {
    return t('inbox.allInboxes');
  }
  return gmail ? t('inbox.gmail') : t('inbox.subtitle');
}

// The provider of a shown connection that needs sign-in again. The subtitle names it after the
// count, in place of the scope and update time, as the frames draw it; a chosen connection waiting
// for authorization already says so in its status.
const signInOf = (
  shown: readonly InboxMailbox[],
  waiting: ReadonlyArray<Readonly<{ provider: MailProvider }>>,
): MailProvider | undefined =>
  [
    ...shown.flatMap(({ provider, state }) =>
      refused(state) ? [provider ?? 'gmail'] : [],
    ),
    ...waiting.map(({ provider }) => provider),
  ][0];

// Below a view's listed mail: its older mail still downloading, or that only its newest mail is
// saved on this device.
function FolderFooter({
  limited,
  downloading,
  oldest,
  now,
}: Readonly<{
  limited: string | undefined;
  downloading: string | undefined;
  oldest: ComponentProps<typeof DownloadingOlder>['oldest'];
  now: number;
}>) {
  const colors = usePalette();
  if (downloading !== undefined) {
    return (
      <DownloadingOlder
        oldest={oldest}
        now={now}
      />
    );
  }
  return limited === undefined ? null : (
    <Text style={[styles.footer, { color: colors.textSecondary }]}>
      {limited}
    </Text>
  );
}

// The subtitle's status: checking the server, cut off from it, how much of All Mail's history has
// downloaded, or how much is unread and when the shown Inboxes were last brought up to date.
function statusOf(
  t: Translate,
  shown: readonly InboxMailbox[],
  {
    unread,
    searchOffline,
    waiting,
    downloading,
    now,
    inbox,
    signIn,
  }: Readonly<{
    unread: number;
    searchOffline: boolean;
    // The chosen connection while it waits for authorization, whose unread mail is unknown.
    waiting: Readonly<{ provider: MailProvider }> | undefined;
    downloading: string | undefined;
    now: number;
    // Whether the Inbox is listed; another folder or view was not necessarily brought up to date.
    inbox: boolean;
    // Whether the subtitle names a connection that needs sign-in, in place of the update time.
    signIn: boolean;
  }>,
) {
  if (waiting !== undefined) {
    return waiting.provider === 'imap'
      ? t('mailboxes.states.imap-authorization')
      : t('mailboxes.states.authorization', {
          provider: t(`mailProviders.${waiting.provider}`),
        });
  }
  if (shown.some(({ state }) => checking(state))) {
    return t('inbox.syncing');
  }
  if (searchOffline || shown.some(({ state }) => offline(state))) {
    return t('inbox.offline');
  }
  if (downloading !== undefined) {
    return downloading;
  }
  const status =
    unread === 0 ? t('inbox.noUnread') : t('inbox.unread', { count: unread });
  if (!inbox || signIn) {
    return status;
  }
  const updated = lastUpdated(
    t,
    shown.flatMap(({ state }) =>
      state.kind === 'ready' &&
      'synchronizedAt' in state &&
      state.synchronizedAt !== undefined
        ? [state.synchronizedAt]
        : [],
    ),
    now,
  );
  return updated === undefined
    ? status
    : t('inbox.statusUpdated', { status, updated });
}

// fallow-ignore-start code-duplication -- iPhone and iPad list mail server answers by the same rule in their own inbox.tsx: the apps share no UI package.
type OnlineSections<T> = Readonly<{
  found?:
    | Readonly<{
        results: readonly T[];
        failures: readonly unknown[];
        limited: readonly unknown[];
      }>
    | undefined;
}>;

// Section data lets the native list virtualize online pages together with saved rows. The section
// and its heading hold mail server rows and the connections it could not search; Searching and No
// Results stand alone beneath the saved results, as the frames draw them.
const searchSections = <T,>(
  saved: ReadonlyArray<Readonly<{ key: string; data: readonly T[] }>>,
  { found }: OnlineSections<T>,
) => [
  ...saved,
  ...(found !== undefined &&
  (found.results.length > 0 ||
    found.failures.length > 0 ||
    found.limited.length > 0)
    ? [{ key: 'gmail', data: found.results }]
    : []),
];
// fallow-ignore-end code-duplication

// The Outbox view lists the Outbox alone and the Drafts screen the Drafts alone; otherwise the list
// shows received mail, or a search's matching messages.
function inboxSections<M>({
  outbox,
  drafts,
  messages,
  online,
}: Readonly<{
  // The Outbox's messages while the Outbox view shows them.
  outbox: readonly OutboxSnapshotEntry[] | undefined;
  // The Drafts screen while it shows the Drafts.
  drafts:
    | Readonly<{
        sections: ReadonlyArray<
          Readonly<{ key: string; data: readonly DraftItem[] }>
        >;
      }>
    | undefined;
  messages: ReadonlyArray<Readonly<{ key: string; data: readonly M[] }>>;
  online: OnlineSections<M>;
}>) {
  if (outbox !== undefined) {
    return [
      {
        key: 'outbox',
        data: outbox.map((entry): OutboxItem | DraftItem | M => ({
          outbox: entry,
        })),
      },
    ];
  }
  if (drafts !== undefined) {
    return drafts.sections.map(({ key, data }) => ({
      key,
      data: data.map((item): OutboxItem | DraftItem | M => item),
    }));
  }
  return searchSections<OutboxItem | DraftItem | M>(messages, online);
}

// The view that lists its own rows, with no older mail: the Outbox view, or else the Drafts screen.
const ownListOf = <O, D>(outbox: O | undefined, drafts: D | undefined) =>
  outbox ?? drafts;

// When a Draft was last edited, which names the day it is listed under.
const editedAt = (draft: Draft) => new Date(draft.updatedAt).toISOString();

// The Drafts screen: the window Profile's Drafts alone, newest first under the list's date headings,
// while Drafts is chosen and the window offers a composer. A search lists mail instead.
function draftsScreen(
  t: Translate,
  {
    drafts,
    chosen,
    loaded,
    canCompose,
    searching,
    now,
    settings,
  }: Readonly<{
    drafts: readonly Draft[];
    chosen: boolean;
    // Whether the Drafts store has loaded: until then its notice, not an empty state, shows.
    loaded: boolean;
    canCompose: boolean;
    searching: boolean;
    now: number;
    settings: Parameters<typeof messageDateSections>[2];
  }>,
) {
  if (!chosen || !canCompose || searching) {
    return undefined;
  }
  const days = messageDateSections(
    drafts.map((draft) => ({
      draft,
      message: { receivedAt: editedAt(draft) },
    })),
    now,
    settings,
  );
  return {
    title: t('drafts.heading'),
    subtitle: t('drafts.count', { count: drafts.length }),
    sections: days.map(({ key, data }) => ({
      key,
      data: data.map(({ draft }): DraftItem => ({ draft })),
    })),
    footer:
      loaded && drafts.length === 0 ? (
        <EmptyInbox
          icon="doc"
          title={t('drafts.empty')}
          detail={t('drafts.emptyDetail')}
        />
      ) : null,
  };
}

// A mail server the online search could not reach, which the subtitle reports as Offline.
const searchOffline = (search: ReturnType<typeof useGmailSearch>) =>
  search.found?.failures.some(({ reason }) => reason === 'offline') === true;

type Account = NonNullable<ContextType<typeof AccountContext>>;

// A Mail Profile that owns no mailbox lists nothing and synchronizes nothing until one moves in.
const unconnectedAccount = (
  account: Account | undefined,
  connections: readonly unknown[],
  mailboxes: readonly unknown[],
) => (connections.length === 0 && mailboxes.length === 0 ? account : undefined);

function EmptyInbox({
  icon = 'tray.2',
  title,
  detail,
  children,
}: Readonly<{
  icon?: string;
  title: string;
  detail: string;
  children?: ReactNode;
}>) {
  const colors = usePalette();
  return (
    <View style={styles.empty}>
      <View style={styles.emptyIcon}>
        <SFSymbol
          name={icon}
          size={36}
          color={colors.textSecondary}
        />
      </View>
      <Label style={[styles.emptyTitle, { color: colors.textSecondary }]}>
        {title}
      </Label>
      <Label style={[styles.emptyText, { color: colors.textSecondary }]}>
        {detail}
      </Label>
      {children}
    </View>
  );
}

// Neither saved mail nor a mail server's answer matches; VoiceOver hears it once as it appears.
// An incomplete mail server search shows its failure or skipped folders instead.
function NoResults({
  ready,
  results,
  search,
  scope,
  query,
}: Readonly<{
  ready: boolean;
  results: readonly unknown[] | undefined;
  search: ReturnType<typeof useGmailSearch>;
  scope: string;
  query: string;
}>) {
  const { t } = useLocalization();
  const shown = claimsNoResults(ready, results, search);
  const title = t('search.noResults');
  useOutcomeAnnouncement(shown ? title : undefined, true);
  return shown ? (
    <EmptyInbox
      icon="magnifyingglass"
      title={title}
      detail={t('search.noResultsDetail', { scope, query })}
    />
  ) : null;
}

// A Mail Profile without mailboxes offers only Manage Mail Profiles…, with nothing to synchronize.
function InboxFooter({
  unconnected,
  profile,
  children,
}: Readonly<{
  unconnected: Account | undefined;
  profile: string;
  children: ReactNode;
}>) {
  const { t } = useLocalization();
  if (unconnected === undefined) {
    return children;
  }
  return (
    <EmptyInbox
      title={t('inbox.noMailboxes')}
      detail={t('inbox.noMailboxesDetail', {
        profile: profileName(t, profile, unconnected.profiles),
      })}>
      <View style={styles.emptyAction}>
        <Button
          label={t('profiles.manage')}
          onPress={() => {
            unconnected.openAccount('profiles');
          }}
        />
      </View>
    </EmptyInbox>
  );
}

// Below a listed view: what it says when it lists nothing, the online search's results, its older
// mail and where its mail comes from.
function ListFooter({
  unconnected,
  profile,
  results,
  noMail,
  empty,
  ready,
  unlisted,
  scope,
  syncing,
  query,
  search,
  folder,
  gmail,
}: Readonly<{
  unconnected: Account | undefined;
  profile: string;
  results: readonly unknown[] | undefined;
  noMail: boolean;
  // What the empty list says will fill it.
  empty: string;
  ready: boolean;
  unlisted: boolean;
  scope: string;
  syncing: boolean;
  query: string;
  search: ReturnType<typeof useGmailSearch>;
  folder: ComponentProps<typeof FolderFooter>;
  gmail: boolean;
}>) {
  const colors = usePalette();
  const { t } = useLocalization();
  const searching = results !== undefined;
  return (
    <InboxFooter
      unconnected={unconnected}
      profile={profile}>
      {!searching && noMail ? (
        <EmptyInbox
          title={t('inbox.empty')}
          detail={empty}
        />
      ) : null}
      <NoResults
        ready={ready && !unlisted}
        results={results}
        search={search}
        scope={scope}
        query={query}
      />
      {!searching && syncing ? <SkeletonRows /> : null}
      {/* No Results alone says that the mail servers found nothing, as the frames draw it. */}
      {claimsNoResults(ready && !unlisted, results, search) ? null : (
        <OnlineResults
          query={query}
          search={search}
        />
      )}
      {searching ? null : <FolderFooter {...folder} />}
      <Text style={[styles.footer, { color: colors.textSecondary }]}>
        {gmail ? t('inbox.footerConnected') : t('inbox.footer')}
      </Text>
    </InboxFooter>
  );
}

// The mail servers search whole mailboxes, so the Searching and No Results subtitles name a single
// one by its address and several as All Mailboxes, as the frames do, not their Inboxes. Only ready
// mailboxes that search their server are asked, as the search store does, and More from Mail
// Servers asks only those with another page.
function searchedScope(
  t: Translate,
  shown: readonly InboxMailbox[],
  {
    scopeName,
    more,
  }: Readonly<{
    scopeName: string;
    more?: Readonly<{ next: ReadonlyMap<string, string> }> | undefined;
  }>,
) {
  const searched = shown.filter(
    ({ id, state, inbox }) =>
      state.kind === 'ready' &&
      'searchGmail' in inbox &&
      inbox.searchGmail !== undefined &&
      (more === undefined || more.next.has(id)),
  );
  const [only] = searched;
  return searched.length > 1
    ? t('search.allMailboxes')
    : (only?.address ?? scopeName);
}

// A search's title: the name of the Saved Search the list shows, or Search.
const searchTitle = (t: Translate, saved: SavedSearch | undefined) =>
  saved?.name ?? t('search.title');

// A search's result count: a Saved Search counts its results alone, a search names its scope.
const resultsSubtitle = (
  t: Translate,
  saved: SavedSearch | undefined,
  { count, scope }: Readonly<{ count: number; scope: string }>,
) =>
  saved === undefined
    ? t('search.subtitleRegular', { count, scope })
    : t('savedSearches.subtitle', { count });

function headingOf(
  t: Translate,
  {
    scope,
    folder,
    scopeName,
    status,
    shown,
    results,
    search,
    unconnected,
    unlisted,
    unified,
    signIn,
    saved,
  }: Readonly<{
    // The Saved Search the list shows.
    saved: SavedSearch | undefined;
    scope: string | undefined;
    folder: string | undefined;
    // A Unified Mailbox, whose No Results names the mailboxes searched rather than its title.
    unified: boolean;
    scopeName: string;
    status: string;
    shown: readonly InboxMailbox[];
    results: readonly unknown[] | undefined;
    search: ReturnType<typeof useGmailSearch>;
    unconnected: boolean;
    // The listed folder or view is still opening or could not be read, so it has not answered.
    unlisted: boolean;
    // A shown connection that needs sign-in again, which the subtitle names after the count.
    signIn: MailProvider | undefined;
  }>,
) {
  const title =
    results === undefined
      ? (folder ??
        t(scope === undefined ? 'inbox.unifiedTitle' : 'inbox.title'))
      : searchTitle(t, saved);
  const emptyScope = folder ?? scopeName;
  // A Mail Profile without mailboxes has no provider or synchronization to report.
  if (unconnected) {
    return { title, subtitle: t('profiles.noMailboxes'), emptyScope };
  }
  if (
    results === undefined ||
    searchOffline(search) ||
    shown.some(({ state }) => checking(state) || offline(state))
  ) {
    return {
      title,
      subtitle:
        signIn === undefined || results !== undefined
          ? t('inbox.subtitleLabel', { scope: scopeName, status })
          : t('inbox.statusSignIn', {
              status,
              provider: t(`mailProviders.${signIn}`),
            }),
      emptyScope,
    };
  }
  // Syncing and Offline above take precedence over a mail server search in progress.
  const count = results.length + (search.found?.results.length ?? 0);
  if (search.searching) {
    return {
      title,
      // A search already answered is asked for its next pages.
      subtitle: t('search.searchingScope', {
        scope: searchedScope(t, shown, { scopeName, more: search.found }),
      }),
      emptyScope,
    };
  }
  // No Results names the folder its empty state names; the mail servers search the whole mailbox.
  // Without a complete answer, or a ready mailbox to give one, nothing is claimed about matches.
  if (count === 0) {
    return {
      title,
      subtitle:
        unlisted ||
        searchIncomplete(search) ||
        !shown.some(({ state }) => state.kind === 'ready')
          ? emptyScope
          : resultsSubtitle(t, saved, {
              count,
              scope:
                unified || folder === undefined
                  ? searchedScope(t, shown, { scopeName })
                  : folder,
            }),
      emptyScope,
    };
  }
  return {
    title,
    subtitle: resultsSubtitle(t, saved, { count, scope: scopeName }),
    emptyScope,
  };
}

// The search field, hidden under the window's composer until Search reveals it, and while a Saved
// Search shows, which Search closes.
function useComposeSearch(
  composing: string | undefined,
  search: RefObject<TextInput | null>,
  saved: Readonly<{ open: boolean; close: (() => void) | undefined }>,
) {
  // Focused once the closed Saved Search's field shows.
  const focusPending = useRef(false);
  useLayoutEffect(() => {
    if (focusPending.current && !saved.open) {
      focusPending.current = false;
      search.current?.focus();
    }
  });
  const [presentation, setPresentation] = useState({
    draft: composing,
    revealed: false,
  });
  if (presentation.draft !== composing) {
    setPresentation({ draft: composing, revealed: false });
  }
  useLayoutEffect(() => {
    if (presentation.revealed) {
      search.current?.focus();
    }
  }, [presentation, search]);
  return {
    hidden: saved.open || (composing !== undefined && !presentation.revealed),
    reveal: () => {
      if (saved.open) {
        focusPending.current = true;
        saved.close?.();
      }
      if (composing === undefined || presentation.revealed) {
        search.current?.focus();
      } else {
        setPresentation({ draft: composing, revealed: true });
      }
    },
  };
}

// A search's results, but not the Outbox's or a Saved Search's, offer Save Search….
const offersSave = (
  results: unknown,
  outboxView: unknown,
  savedSearch: SavedSearch | undefined,
) =>
  results !== undefined &&
  outboxView === undefined &&
  savedSearch === undefined;

// Top Hits above a search's results, with Save Search…, which asks for the search's name.
function SaveSearchRow({
  shown,
  query,
  view,
}: Readonly<{ shown: boolean; query: string; view: MailboxView }>) {
  const colors = usePalette();
  const { t } = useLocalization();
  const anchor = useRef<View>(null);
  const actions = useSavedSearchActions(anchor);
  return shown ? (
    <View
      ref={anchor}
      collapsable={false}
      style={styles.saveSearchRow}>
      {/* React Native macOS shows plain Text to accessibility only through a labelled view. */}
      <View
        accessible
        accessibilityRole="header"
        accessibilityLabel={t('search.topHits')}
        style={styles.fill}>
        <Text
          numberOfLines={1}
          style={[styles.topHits, { color: colors.textSecondary }]}>
          {t('search.topHits')}
        </Text>
      </View>
      <View style={styles.saveSearchTarget}>
        <Action
          label={t('savedSearches.save')}
          variant="banner"
          onPress={() => {
            // Searching from the Outbox searches every Inbox.
            void actions.save(
              query,
              view.outbox === true || view.drafts === true ? allInboxes : view,
            );
          }}
        />
      </View>
    </View>
  ) : null;
}

// With the sidebar hidden, the window controls' row above the title holds the sidebar toggle.
function WindowControlsRow({ children }: { readonly children: ReactNode }) {
  return children === undefined ? null : (
    <View style={styles.controls}>{children}</View>
  );
}

export function Inbox({
  selected,
  onSelect,
  onSelectBehindComposer,
  onClose,
  onRestoredSelection,
  onCompose,
  composing,
  view = allInboxes,
  onView = keepView,
  searchRef,
  savedSearch,
  onSavedSearchClosed,
  leading,
  sidebarShown = false,
  reader,
}: InboxProps) {
  const reporting = use(ErrorReportingContext);
  const mailboxes = useMailboxes();
  const every = useAllMailboxes();
  // The reader's toast, such as a saved attachment's, with the bar's notices.
  const [readerToast, showReaderToast] = useReaderToastPlace();
  // The view a Pin or Unpin that storage refused explains itself on.
  const pinAnchor = useRef<View>(null);
  const mailboxIds = mailboxes.map(({ id }) => id);
  const pinned = usePinned(mailboxIds);
  const pinAction = usePinAction(pinAnchor);
  const leave = useLeaveComposer();
  const select = async (selection: Selection) => {
    if (onSelectBehindComposer !== undefined) {
      reporting.breadcrumb({ operation: 'reader', stage: 'open' });
      onSelectBehindComposer(selection);
      return;
    }
    if (await leave()) {
      reporting.breadcrumb({ operation: 'reader', stage: 'open' });
      onSelect(selection);
    }
  };
  const draftState = useDrafts();
  const outbox = useOutboxEntries();
  useEffect(() => {
    forgetRetired(outbox);
  }, [outbox]);
  const openDraft = useOpenDraft(composing, onCompose ?? composeNothing);
  const outboxActions = useOutboxActions(openDraft);
  const reload = useReloadMailboxes();
  const account = use(AccountContext);
  const colors = usePalette();
  const { t, settings } = useLocalization();
  const profile = useProfile();
  // The window Profile's Drafts, which the Drafts screen lists.
  const { drafts } = profileDrafts({
    drafts: listedDrafts(draftState, onCompose !== undefined),
    outbox: [],
    account,
    profile,
  });
  const search = useRef<TextInput>(null);
  const composeSearch = useComposeSearch(composing, search, {
    open: savedSearch !== undefined,
    close: onSavedSearchClosed,
  });
  const connections = profileMailboxes(account?.mailboxes ?? [], profile);
  const fills = useConnectionPalette();
  const unreadColor = (mailbox: string) =>
    connectionFill(fills, connections, mailbox);
  const unconnected = unconnectedAccount(account, connections, mailboxes);
  // Connections waiting for provider authorization have no Inbox until it is given again.
  const { keepsChoice, chosenWaiting, waiting } = inboxChoice({
    mailboxes,
    connections,
    view,
  });
  // A plain conditional of the view, so React Compiler can preserve the memo below.
  const scope = keepsChoice ? view.mailbox : undefined;
  const scoped = useMemo(() => ({ profile, mailbox: scope }), [profile, scope]);
  // Kept between renders, so the lists and search results built from it are too.
  const shown = useMemo(
    () => mailboxes.filter(({ id }) => scope === undefined || id === scope),
    [mailboxes, scope],
  );
  // With more than one mailbox, every row and notice names its own.
  const several = (account === undefined ? mailboxes : connections).length > 1;
  const gmail = account !== undefined;
  const spans = spansMailboxes(view);
  const [query, setQuery] = useState('');
  // Set while the list is scrolled from its top, so synchronization keeps the reading position.
  const [keepPosition, setKeepPosition] = useState<typeof keepTopRow>();
  // Typing stays responsive while the list catches up with the latest query.
  const searched = useDeferredValue(query.trim());
  const inboxListed = useMemo(
    () => inboxMessages(mailboxes, scoped),
    [mailboxes, scoped],
  );
  const {
    folder,
    limited,
    downloading,
    listed,
    unlisted,
    title: folderTitle,
    failure,
    missing,
    folderOf,
    history,
    showOlder,
  } = useListedMailbox(shown, inboxListed, { view, onView });
  // A mailbox the Profile no longer connects, or that awaits authorization and so opens no Inbox,
  // holds no message to restore.
  const connected = connections.some(
    ({ id, state }) => id === selected?.mailbox && state !== 'authorization',
  );
  useEffect(() => {
    if (
      onRestoredSelection !== undefined &&
      (!connected || (!unlisted && shown.length > 0))
    ) {
      onRestoredSelection(
        connected &&
          listed.some(
            ({ mailbox, message }) =>
              mailbox.id === selected?.mailbox && message.id === selected.id,
          ),
      );
    }
  }, [onRestoredSelection, connected, unlisted, shown, listed, selected]);
  // A message chosen outside the Inbox names its folder, which its actions can take it out of.
  const selectionOf = (mailbox: string, id: string) => {
    const listedIn = folderOf(mailbox, id);
    return listedIn === inboxFolder ? {} : { folder: listedIn };
  };
  // Searches only the mail saved on this device, so it works offline and asks Gmail nothing.
  // Search leaves out the rows a mailbox's search leaves out, which the list keeps (#3958).
  const searchable = useMemo(
    () => withoutSearchLeft(listed, folderOf),
    [listed, folderOf],
  );
  const { results, bodiesSearched } = useSavedResults(searchable, searched);
  // Saved search covers the shown views' downloaded history too.
  const savedAnswered = useSearchedHistory(searched, history, bodiesSearched);
  // Asked again when a result is opened or the reader closes, since opening saves the body.
  const saved = useSavedBodies(
    results,
    selected === undefined ? '' : `${selected.mailbox}\n${selected.id}`,
  );
  const online = useGmailSearch(shown, searched, scoped);
  const searchFor = (text: string) => {
    online.typed(text);
    setQuery(text);
  };
  const endSearch = () => {
    searchFor('');
  };
  useEffect(() => {
    if (searchRef !== undefined) {
      searchRef.current = searchFor;
    }
  });
  // The list leaves out rows a mailbox lists only for a search, here or in another window.
  const ordinary = withoutSearchOnly(listed, folderOf, view.pins);
  const messages = results ?? ordinary;
  const now = useNow();
  const dated = useMemo(
    () => messageDateSections(messages, now, settings),
    [messages, now, settings],
  );
  const outboxView = useOutboxView({
    chosen: view.outbox === true,
    onEmptied: () => {
      onView(allInboxes);
    },
    canCompose: onCompose !== undefined,
    searching: results !== undefined,
  });
  const outboxNotice = useOutboxNotice({
    canCompose: onCompose !== undefined,
    listed: outboxView !== undefined,
    // View in Outbox ends a search, which would list mail instead.
    onView: () => {
      endSearch();
      onView({ outbox: true });
    },
  });
  const draftsView = draftsScreen(t, {
    drafts,
    chosen: view.drafts === true,
    loaded: draftState.kind === 'ready',
    canCompose: onCompose !== undefined,
    searching: results !== undefined,
    now,
    settings,
  });
  const sections = inboxSections({
    drafts: draftsView,
    outbox: outboxView?.entries,
    messages: dated,
    online,
  });
  // The listed messages a selection can hold, in list order, with the section listing each.
  const selectableRows = sections.flatMap(({ key, data }) =>
    data.flatMap((item) =>
      'outbox' in item || 'draft' in item
        ? []
        : [{ ...item, server: key === 'gmail', section: key }],
    ),
  );
  // A listed message as a selection's change takes it: its store and its quick actions there.
  const selectedRowOf = (
    mailbox: InboxMailbox,
    message: Message | GmailMessage | ImapMessage,
  ): SelectedRow | undefined => {
    const { state, inbox } = mailbox;
    if (state.kind !== 'ready') {
      return undefined;
    }
    if ('openFolder' in inbox && 'imap' in state && 'folder' in message) {
      return {
        message,
        store: inbox,
        imap: true,
        offers: imapQuickActions(t, message, state),
      };
    }
    return 'resolvePending' in inbox &&
      'organize' in state &&
      state.organize &&
      'threadId' in message
      ? {
          message,
          store: inbox,
          offers: quickActions(t, message, {
            provider: mailbox.provider ?? 'gmail',
            unavailableActions: state.unavailableActions,
            view: folderOf(mailbox.id, message.id),
          }),
        }
      : undefined;
  };
  const selection = useInboxSelection({
    listed: selectableRows,
    mailboxes: mailboxIds,
    scope: JSON.stringify([profile, scope, folder, view, searched]),
    rowOf: selectedRowOf,
    pinned,
    pinAnchor,
    onClose,
  });
  useEndedByOpening(selected, selection.end);
  // Rows an organizing outcome takes away keep leaving, and rows it brings back return.
  const motion = useRowMotion({
    sections,
    scope: [
      profile,
      scope,
      folder,
      view.unified,
      view.pins,
      outboxView === undefined,
      draftsView === undefined,
      searched,
      ...shown.map(({ inbox }) => inbox),
      ...shown.map(({ state }) => state.kind === 'ready'),
    ],
    keyOf: rowKey,
    contentOf: rowContent,
    selected,
    ...organizingWork(shown),
  });
  // The rows the list shows, with leaving rows beside their former neighbours.
  const placed = motion.place();
  const list =
    useRef<
      SectionList<
        (typeof placed)[number]['data'][number],
        (typeof placed)[number]
      >
    >(null);
  // The message rows shown, by section and row, which Next Message and Previous Message measure.
  const rendered = useRef(new Map<string, HostInstance>());
  // The sections the list last rendered, in which a scroll finds its row, kept before a retry can run.
  const listedSections = useRef(placed);
  useLayoutEffect(() => {
    listedSections.current = placed;
  });
  // The row last scrolled to, by section and row, which a scroll to a row not measured yet tries
  // again.
  const revealing = useRef<{
    section: string;
    row: string;
    top: boolean;
    tries: number;
  }>(undefined);
  // Scrolls to that row, unless it left the list. A section's header takes its first index. A row
  // scrolled to the bottom clears the floating search bar.
  const scrollToRow = (pending: NonNullable<typeof revealing.current>) => {
    const sectionIndex = listedSections.current.findIndex(
      ({ key }) => key === pending.section,
    );
    const itemIndex =
      listedSections.current[sectionIndex]?.data.findIndex(
        (row) => rowKey(row) === pending.row,
      ) ?? -1;
    if (itemIndex === -1) {
      revealing.current = undefined;
      return;
    }
    list.current?.scrollToLocation({
      sectionIndex,
      itemIndex: itemIndex + 1,
      viewPosition: pending.top ? 0 : 1,
      viewOffset: pending.top ? 0 : -styles.list.paddingBottom,
    });
  };
  // The message row last opened, by section and row, as a search can list a message twice: saved
  // and on the server.
  const opened = useRef('');
  // Opens a message row as clicking it does; a server result names no folder.
  const openRow = (
    item: Readonly<{ mailbox: InboxMailbox; message: { id: string } }>,
    section: string,
  ) => {
    opened.current = `${section}\n${rowKey(item)}`;
    // An earlier scroll still trying again no longer moves the list away from this row.
    revealing.current = undefined;
    motion.interrupt();
    void select({
      mailbox: item.mailbox.id,
      id: item.message.id,
      ...(section === 'gmail'
        ? {}
        : selectionOf(item.mailbox.id, item.message.id)),
    });
  };
  // Whether a listed message row shows the reader's open message.
  const isOpen = (index: number) => {
    const row = selectableRows[index];
    return (
      row !== undefined &&
      selected?.mailbox === row.mailbox.id &&
      selected.id === row.message.id
    );
  };
  // The listed message row the reader's message was opened from, else the first listing it; -1 when
  // the list shows none.
  const openIndex = () => {
    const last = selectableRows.findIndex(
      (row, index) =>
        `${row.section}\n${rowKey(row)}` === opened.current && isOpen(index),
    );
    return last === -1
      ? selectableRows.findIndex((_, index) => isOpen(index))
      : last;
  };
  // Scrolls a listed message row into view; one not rendered yet scrolls to the top when `up`. A
  // later reveal replaces it, even before its measures answer.
  const reveal = (target: (typeof selectableRows)[number], up: boolean) => {
    const pending = {
      section: target.section,
      row: rowKey(target),
      top: up,
      tries: 0,
    };
    revealing.current = pending;
    const scroll = (top: boolean) => {
      if (revealing.current === pending) {
        pending.top = top;
        scrollToRow(pending);
      }
    };
    const row = rendered.current.get(`${target.section}\n${rowKey(target)}`);
    if (row === undefined) {
      scroll(up);
      return;
    }
    // A row wholly above the floating search bar stays where it is.
    row.measureInWindow((...[, top, , height]) => {
      list.current
        ?.getScrollResponder()
        ?.getNativeScrollRef()
        ?.measureInWindow((...[, start, , visible]) => {
          if (top < start) {
            scroll(true);
          } else if (
            top + height >
            start + visible - styles.list.paddingBottom
          ) {
            scroll(false);
          }
        });
    });
  };
  // View › Next Message (J) and Previous Message (K), and Down and Up in the search field, open the
  // message row below or above the selected one and scroll it into view. Without a listed
  // selection, Next Message opens the first.
  const moveSelection = (direction: string | undefined) => {
    if (selection.selecting) {
      return;
    }
    const step = direction === 'next' ? 1 : -1;
    const at = openIndex();
    if (at === -1 && step === -1) {
      return;
    }
    // A message listed twice opens once.
    let to = at === -1 ? 0 : at + step;
    while (isOpen(to)) {
      to += step;
    }
    const target = selectableRows[to];
    if (target === undefined) {
      return;
    }
    openRow(target, target.section);
    reveal(target, at === -1 || step === -1);
  };
  useMenuCommand('moveSelection', moveSelection);
  // Shift-Down and Shift-Up, View's hidden Extend Selection, select the message row below or above
  // the last one selected, starting from the open message outside selecting.
  useMenuCommand('extendSelection', (direction) => {
    selection.extend(
      direction === 'next' ? 1 : -1,
      selection.selecting ? -1 : openIndex(),
    );
  });
  // Once it renders, the row Extend Selection selected scrolls into view, and the reader closes as
  // Select closes it. Ending or otherwise changing that selection stops a scroll still under way.
  const onExtended = useEffectEvent((up: boolean) => {
    const target = selectableRows[selection.last];
    if (target !== undefined) {
      onClose?.();
      reveal(target, up);
    }
  });
  useEffect(() => {
    if (selection.extended === undefined) {
      revealing.current = undefined;
    } else {
      onExtended(selection.extended.up);
    }
    // `revealing` is a ref, which never changes; oxlint cannot tell here.
  }, [selection.extended, revealing]);
  // Rows render again when the selection or a result's saved state changes.
  const rows = useMemo(
    () => ({ selected, saved, composing }),
    [selected, saved, composing],
  );
  useMenuCommand('selectAll', () => {
    selection.start(true);
  });
  const ready = shown.some(({ state }) => state.kind === 'ready');
  useMenuCommand('allInboxes', () => {
    onView(allInboxes);
  });
  // As the Command Palette's Search command, Search does nothing until the Inbox can search.
  useMenuCommand('search', () => {
    if (ready) {
      composeSearch.reveal();
    }
  });
  const syncing = listLoading(
    shown.some(({ state }) => checking(state)),
    { view, unlisted, failure },
  );
  // Synchronizing clears a recovered connection's status; a listed IMAP folder is read again after
  // it, since the folder read hides an evicted folder's rows from the synchronization's body prune.
  const load = (loaded: readonly InboxMailbox[]) => async () => {
    await Promise.allSettled(
      loaded.map(async ({ inbox }) => {
        await inbox.load();
        if (folder !== inboxFolder && 'openFolder' in inbox) {
          await inbox.openFolder(folder);
        }
      }),
    );
  };
  const synchronize = (loaded: readonly InboxMailbox[]) =>
    account === undefined ? load(loaded)() : account.refreshInbox(load(loaded));
  const tryAgain = retryMailboxes(account, every, load);
  const [refreshing, setRefreshing] = useState(false);
  useMenuCommand('refresh', () => {
    const refresh = async () => {
      setRefreshing(true);
      try {
        await synchronize(shown);
      } catch {
        // The Sync Status Capsule reports a failure, and the list keeps its saved mail.
      }
      // Not in `finally`: React Compiler cannot compile a finally clause.
      setRefreshing(false);
    };
    void refresh();
  });
  const scopeName = scopeOf(t, shown, {
    unified: spans,
    several,
    gmail,
    waiting: chosenWaiting,
  });
  const signIn =
    chosenWaiting === undefined ? signInOf(shown, waiting) : undefined;
  const status = statusOf(t, shown, {
    unread: ordinary.filter(({ message }) => message.unread).length,
    searchOffline: searchOffline(online),
    waiting: chosenWaiting,
    downloading,
    now,
    inbox: !spans && folder === inboxFolder,
    signIn: signIn !== undefined,
  });
  const listHeading = headingOf(t, {
    scope,
    folder: folderTitle,
    scopeName,
    status,
    shown,
    results,
    search: online,
    unconnected: unconnected !== undefined,
    unlisted,
    unified: spans,
    signIn,
    saved: savedSearch,
  });
  const { emptyScope } = listHeading;
  const own = ownListOf(outboxView, draftsView);
  const onEndReached = () => {
    if (own === undefined && results === undefined) {
      showOlder();
    }
  };
  const { title, subtitle: heading } = own ?? listHeading;
  // While selecting, the subtitle counts the selection.
  const subtitle = selection.subtitle(heading);
  // fallow-ignore-start code-duplication -- The apps share no UI package; iPhone and iPad offer a row's actions the same way.
  // A listed message's actions at its provider, or a mail server result's at `place`, the place it
  // is in; one that takes the open message away closes it.
  const rowActions = (
    mailbox: InboxMailbox,
    message: Message | GmailMessage | ImapMessage,
    place?: string,
  ): readonly RowAction[] => {
    const { state, inbox } = mailbox;
    const listedIn = folderOf(mailbox.id, message.id);
    const leaving = (away: boolean) => {
      if (
        away &&
        selected?.mailbox === mailbox.id &&
        message.id === selected.id
      ) {
        onClose?.();
      }
    };
    if (state.kind !== 'ready') {
      return [];
    }
    const pin = pinAction(mailbox.id, message, pinned(mailbox.id, message));
    if ('openFolder' in inbox && 'imap' in state && 'folder' in message) {
      return [
        pin,
        ...imapQuickActions(t, message, state).map(
          ({ name, label, action }) => ({
            name,
            label,
            run: () => {
              leaving('destination' in action);
              void inbox.organize(message, action);
            },
          }),
        ),
      ];
    }
    if (
      'resolvePending' in inbox &&
      'organize' in state &&
      state.organize &&
      'threadId' in message
    ) {
      const shownIn =
        place ??
        gmailViewName(state, selected?.folder ?? inboxFolder, mailbox.provider);
      return [
        pin,
        ...quickActions(t, message, {
          provider: mailbox.provider ?? 'gmail',
          unavailableActions: state.unavailableActions,
          view: place ?? listedIn,
        }).map(({ name, label, action }) => ({
          name,
          label,
          run: () => {
            leaving(leavesView(shownIn, message.labels ?? [], action));
            void inbox.organize(message, action);
          },
        })),
      ];
    }
    return [pin];
  };
  // A mail server result's actions: those of the place it is in, in its mailbox as it is now rather
  // than as the search found it.
  const resultActions = (
    found: InboxMailbox,
    message: Message | GmailMessage | ImapMessage,
  ) => {
    const mailbox = mailboxes.find(({ id }) => id === found.id) ?? found;
    return rowActions(
      mailbox,
      message,
      'threadId' in message ? resultView(message, mailbox.provider) : undefined,
    );
  };
  // fallow-ignore-end code-duplication
  return (
    <View style={styles.panes}>
      <View
        style={[
          styles.column,
          {
            backgroundColor: colors.surfaceContent,
            borderRightColor: colors.separator,
          },
        ]}>
        <RegisterCommands
          offer={() =>
            inboxCommands(t, {
              // The search field, once the Inbox can search.
              search: ready
                ? () => {
                    composeSearch.reveal();
                  }
                : undefined,
              inbox:
                onClose === undefined
                  ? undefined
                  : async () => {
                      if (await leave()) {
                        onClose();
                      }
                    },
              account:
                account === undefined
                  ? undefined
                  : () => {
                      account.openAccount();
                    },
            })
          }
        />
        <WindowControlsRow>{leading}</WindowControlsRow>
        <View style={styles.headingRow}>
          <View
            // While selecting, Select All in the subtitle is a button of its own.
            accessible={!selection.selecting}
            accessibilityRole="header"
            accessibilityLabel={t('inbox.heading', {
              title,
              subtitle,
            })}
            style={styles.heading}>
            {/* While selecting, the title and the count are read on their own. */}
            <View
              accessible={selection.selecting}
              accessibilityRole="header"
              accessibilityLabel={title}>
              <Text
                accessibilityRole="header"
                numberOfLines={1}
                style={[styles.title, { color: colors.textPrimary }]}>
                {title}
              </Text>
            </View>
            <View style={styles.subtitle}>
              <View
                accessible={selection.selecting}
                accessibilityLiveRegion="polite"
                accessibilityLabel={subtitle}
                style={styles.subtitleLabel}>
                <Text
                  accessibilityLiveRegion="polite"
                  numberOfLines={1}
                  style={[
                    styles.subtitleText,
                    { color: colors.textSecondary },
                  ]}>
                  {subtitle}
                </Text>
              </View>
              <SelectAllLink
                shown={selection.more}
                onPress={() => {
                  selection.selectAll();
                }}
              />
            </View>
          </View>
          <SelectToggle
            selecting={selection.selecting}
            listed={selection.listed}
            onStart={() => {
              selection.start(false);
            }}
            onEnd={() => {
              selection.end();
            }}
          />
        </View>

        <SaveSearchRow
          shown={offersSave(results, outboxView, savedSearch)}
          query={query}
          view={view}
        />
        <View
          ref={pinAnchor}
          collapsable={false}
          style={styles.notices}>
          {failure === undefined ? null : (
            <Notice
              icon="exclamationmark.triangle"
              iconColor={colors.statusWarning}
              message={failure}
              messageRole="alert"
            />
          )}
          {missing.map(({ mailbox, detail }) => (
            <Notice
              key={`missing\n${mailbox.id}`}
              icon="exclamationmark.triangle.fill"
              iconColor={colors.statusWarning}
              message={t('mailboxes.notIncluded', {
                mailbox: mailbox.address ?? mailbox.id,
              })}
              detail={t(detail, {
                view: folderTitle,
              })}>
              {detail === 'mailboxes.notIncludedSpamTrash' &&
              mailbox.state.kind === 'ready' &&
              'folders' in mailbox.state ? (
                <FolderChoice
                  connection={mailbox.id}
                  folders={mailbox.state.folders}
                />
              ) : null}
            </Notice>
          ))}
          {shown.map((mailbox) => (
            <MailboxScope
              key={mailbox.id}
              id={mailbox.id}>
              <SelectionReportsContext value={selection.reported}>
                <MailboxStatus
                  address={several ? mailbox.address : undefined}
                />
              </SelectionReportsContext>
            </MailboxScope>
          ))}
          {waiting.map((mailbox) =>
            mailbox.provider === 'imap' ? (
              <ImapAuthorizationNeeded
                key={mailbox.id}
                address={mailbox.address}
                onRepair={() => {
                  account?.openAccount('mailboxes');
                }}
              />
            ) : (
              <AuthorizationNeeded
                key={mailbox.id}
                address={mailbox.address}
                provider={mailbox.provider}
                onAllow={async () => {
                  await account?.authorizeMailbox(mailbox.id);
                  await reload();
                }}
              />
            ),
          )}
        </View>
        <SectionList
          ref={list}
          // A far row is not measured yet: scroll near it by the average row height, and try again
          // once the rows there render.
          onScrollToIndexFailed={({ averageItemLength, index }) => {
            list.current
              ?.getScrollResponder()
              ?.scrollTo({ y: averageItemLength * index });
            const pending = revealing.current;
            if (pending !== undefined && pending.tries < 10) {
              pending.tries += 1;
              setTimeout(() => {
                if (revealing.current === pending) {
                  scrollToRow(pending);
                }
              }, 100);
            }
          }}
          accessibilityLabel={t('inbox.messages')}
          maintainVisibleContentPosition={keepPosition}
          onScroll={({ nativeEvent }) => {
            // A scroll takes effect at once, so rows still leaving finish.
            motion.interrupt();
            setKeepPosition(
              nativeEvent.contentOffset.y > 0 ? keepTopRow : undefined,
            );
          }}
          contentContainerStyle={styles.list}
          onEndReached={onEndReached}
          sections={placed}
          stickySectionHeadersEnabled={false}
          renderSectionHeader={({ section }) => {
            if (section.key === 'gmail') {
              return (
                <OnlineHeading
                  search={online}
                  several={several}
                />
              );
            }
            const [first] = section.data;
            if (section.key === 'saved' || first === undefined) {
              return null;
            }
            if ('draft' in first) {
              return (
                <DateDivider
                  receivedAt={editedAt(first.draft)}
                  now={now}
                />
              );
            }
            return 'message' in first ? (
              <View style={selection.selecting && styles.selectingDivider}>
                <DateDivider
                  receivedAt={first.message.receivedAt}
                  now={now}
                />
              </View>
            ) : null;
          }}
          extraData={[rows, selection.selecting, selection.chosen]}
          keyExtractor={rowKey}
          ListHeaderComponent={onCompose === undefined ? null : <DraftList />}
          ListFooterComponent={
            own === undefined ? (
              <ListFooter
                unconnected={unconnected}
                profile={profile}
                results={results}
                noMail={hasNoMail({
                  ready,
                  syncing,
                  count: messages.length,
                  failure,
                })}
                empty={emptyDetail(t, view, emptyScope)}
                ready={ready}
                // No Results waits for the saved bodies' and downloaded history's answers too.
                unlisted={unlisted || !savedAnswered}
                scope={emptyScope}
                syncing={syncing}
                query={searched}
                search={online}
                folder={{ limited, downloading, oldest: ordinary.at(-1), now }}
                gmail={gmail}
              />
            ) : (
              own.footer
            )
          }
          ListFooterComponentStyle={styles.listFooter}
          renderItem={({ item, section, index }) => {
            // The next day's divider follows a day's last row.
            const beforeDivider =
              index === section.data.length - 1 &&
              placed[placed.indexOf(section) + 1]?.key.startsWith('saved\n') ===
                true;
            if ('outbox' in item) {
              const { draft, invitation } = item.outbox;
              return (
                <OutboxRow
                  actions={outboxActions.actions}
                  entry={item.outbox}
                  onOpenInvitation={
                    invitation === undefined
                      ? undefined
                      : () => {
                          void select({
                            mailbox: draft.connection,
                            id: invitation.message,
                          });
                        }
                  }
                />
              );
            }
            return 'draft' in item ? (
              <DraftListRow
                draft={item.draft}
                now={now}
                onOpen={openDraft}
                selected={composing === item.draft.id}
                beforeDivider={beforeDivider}
              />
            ) : (
              <MovingRow
                ref={(node) => {
                  const at = `${section.key}\n${rowKey(item)}`;
                  if (node !== null) {
                    rendered.current.set(at, node);
                  }
                  return () => {
                    rendered.current.delete(at);
                  };
                }}
                motion={motion.motionOf(rowKey(item))}
                onSettled={() => {
                  motion.settle(rowKey(item));
                }}>
                <MessageRow
                  mailbox={several || spans ? item.mailbox.address : undefined}
                  unreadColor={unreadColor(item.mailbox.id)}
                  message={item.message}
                  pinned={pinned(item.mailbox.id, item.message)}
                  // fallow-ignore-next-line code-duplication -- iPhone and iPad list a row the same way.
                  actions={(section.key === 'gmail'
                    ? resultActions(item.mailbox, item.message)
                    : rowActions(item.mailbox, item.message)
                  ).filter(({ name }) => !paletteOnly(name))}
                  beforeDivider={beforeDivider}
                  now={now}
                  onSelect={(extend) => {
                    if (selection.selecting) {
                      selection.toggle(
                        {
                          mailbox: item.mailbox.id,
                          message: item.message.id,
                          server: section.key === 'gmail',
                        },
                        extend,
                      );
                    } else {
                      openRow(item, section.key);
                    }
                  }}
                  selected={
                    !selection.selecting &&
                    selected?.mailbox === item.mailbox.id &&
                    selected.id === item.message.id
                  }
                  connection={item.mailbox.id}
                  checked={selection.checked(item.mailbox.id, item.message.id)}
                  status={
                    section.key === 'gmail' || results === undefined
                      ? undefined
                      : savedStatus(t, saved?.get(resultKey(item)))
                  }
                />
              </MovingRow>
            );
          }}
        />
      </View>
      <ReaderToastContext value={showReaderToast}>
        <SelectionPaneContext value={selection.pane}>
          {reader}
        </SelectionPaneContext>
      </ReaderToastContext>
      <FloatingBar
        hidden={composeSearch.hidden}
        onMove={moveSelection}
        search={search}
        onCompose={onCompose}
        onQuery={(text) => {
          online.typed(text);
          setQuery(text);
        }}
        query={query}
        ready={ready}
        scope={scope}
        notice={
          <>
            <SyncStatusCapsule
              now={now}
              onTryAgain={tryAgain}
              refreshing={refreshing}
              shown={shown}
              sidebarShown={sidebarShown}
            />
            {outboxActions.toast}
            {readerToast}
          </>
        }
        moved={
          <>
            {shown.map(({ id }) => (
              <MailboxScope
                key={id}
                id={id}>
                <SelectionReportsContext value={selection.reported}>
                  <OrganizeToast />
                </SelectionReportsContext>
              </MailboxScope>
            ))}
            <SelectionToast made={selection.made} />
            {outboxNotice}
          </>
        }
      />
    </View>
  );
}
