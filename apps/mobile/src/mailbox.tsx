import type { ComposerNavigation } from '@private-email/mail-core/composer-navigation';
import type { Drafts } from '@private-email/mail-core/drafts';
import type {
  MailboxMessage,
  ViewScope,
} from '@private-email/mail-core/mailboxes';
import type { Outbox } from '@private-email/mail-core/outbox';
import type { ProfileChoicesStore } from '@private-email/mail-core/profile-windows';
import type { ReactNode } from 'react';

import { createComposerNavigation } from '@private-email/mail-core/composer-navigation';
import {
  createGmailSearch,
  profileMailboxes,
  readingProfile,
  savedBodyMatches,
  savedMessageBodies,
  searchMessages,
} from '@private-email/mail-core/mailboxes';
import { windowProfile } from '@private-email/mail-core/profile-windows';
import { defaultProfile } from '@private-email/mail-core/registration';
import { router } from 'expo-router';
import {
  createContext,
  use,
  useEffect,
  useEffectEvent,
  useLayoutEffect,
  useMemo,
  useState,
  useSyncExternalStore,
} from 'react';
import { AccessibilityInfo, AppState } from 'react-native';

import type { MailTemplates } from './mail-templates-context.ts';
import type {
  InboxMailbox,
  InboxStore,
  MailboxList,
} from './private-storage.ts';
import type { SettingsDestination } from './settings.tsx';

import { InboxPreferencesContext } from './list-density.tsx';
import { useLocalization } from './localization.ts';
import { MailTemplatesContext } from './mail-templates-context.ts';
import {
  MailboxesContext,
  useAllMailboxes,
  useMailboxList,
} from './mailbox-state.ts';
import { ReadingPreferencesContext } from './mark-read.tsx';
import { mailboxes as defaultMailboxes } from './private-storage.ts';
import { AccountContext } from './registration-gate.tsx';
import {
  blockedSenders,
  composePreferences,
  drafts as defaultDrafts,
  mailTemplates as defaultMailTemplates,
  outbox as defaultOutbox,
  pins,
  savedSearches,
  sendReminders as defaultSendReminders,
} from './registration.ts';

type SendReminders = typeof defaultSendReminders;

const DraftsContext = createContext<Drafts>(defaultDrafts);
const OutboxContext = createContext<Outbox>(defaultOutbox);
const SendRemindersContext = createContext(defaultSendReminders);
// The Mail Profile whose mail the hooks below read.
const ProfileContext = createContext(defaultProfile);
// The mailbox a reader or status belongs to.
const MailboxContext = createContext<InboxMailbox | undefined>(undefined);

const ComposerNavigationContext = createContext(createComposerNavigation());
export function useComposerNavigation() {
  return use(ComposerNavigationContext);
}
export function useLeaveComposer() {
  return useComposerNavigation().leave;
}
// While mounted and `enabled`, leaving for another destination first runs the composer's latest
// `finish`, registered once rather than on every render.
export function useLeaveGuard(finish: () => Promise<boolean>, enabled = true) {
  const navigation = useComposerNavigation();
  const latest = useEffectEvent(finish);
  useLayoutEffect(
    () => (enabled ? navigation.register(() => latest()) : undefined),
    [enabled, navigation],
  );
}
// The mounted Inbox's composer navigation, for links Expo Router opens outside React.
let mountedNavigation: ComposerNavigation | undefined = undefined;
export function leaveComposerForLink() {
  return mountedNavigation?.leave() ?? Promise.resolve(true);
}

const waitingForMailbox = { kind: 'loading' } as const;

export function InboxProvider({
  children,
  mailboxes = defaultMailboxes,
  drafts = defaultDrafts,
  outbox = defaultOutbox,
  mailTemplates = defaultMailTemplates,
  sendReminders = defaultSendReminders,
}: {
  readonly children: ReactNode;
  readonly mailboxes?: MailboxList;
  readonly drafts?: Drafts;
  // Sends the Drafts admitted to `drafts`' Outbox.
  readonly outbox?: Outbox;
  readonly mailTemplates?: MailTemplates | undefined;
  readonly sendReminders?: SendReminders | undefined;
}) {
  const account = use(AccountContext);
  const inboxPreferences = use(InboxPreferencesContext);
  const readingPreferences = use(ReadingPreferencesContext);
  const navigation = useMemo(() => createComposerNavigation(), []);
  useEffect(() => {
    mountedNavigation = navigation;
    return () => {
      if (mountedNavigation === navigation) {
        mountedNavigation = undefined;
      }
    };
  }, [navigation]);
  useEffect(() => {
    void drafts.load();
    void mailTemplates.synchronize();
    void blockedSenders.synchronize();
    void sendReminders.synchronize();
    void inboxPreferences.load();
    void inboxPreferences.synchronize();
    void readingPreferences.synchronize();
    void composePreferences.synchronize();
    void pins.synchronize();
    void savedSearches.synchronize();
    // Returning picks up other devices' Draft, Mail Template, Blocked Sender, Send Reminder, Inbox,
    // reading and compose preference, Pin and Saved Search changes; leaving publishes this device's.
    const subscription = AppState.addEventListener('change', (state) => {
      if (state === 'active' || state === 'background') {
        void drafts.syncInBackground();
        void mailTemplates.synchronize();
        void blockedSenders.synchronize();
        void sendReminders.synchronize();
        void inboxPreferences.synchronize();
        void readingPreferences.synchronize();
        void composePreferences.synchronize();
        void pins.synchronize();
        void savedSearches.synchronize();
      }
    });
    return () => {
      subscription.remove();
    };
  }, [
    drafts,
    mailTemplates,
    inboxPreferences,
    readingPreferences,
    sendReminders,
  ]);
  useEffect(() => {
    void mailboxes.load();
    const subscription = AppState.addEventListener('change', (state) => {
      if (state === 'active') {
        void (account === undefined
          ? mailboxes.load()
          : account.refreshInbox(mailboxes.load));
      }
    });
    return () => {
      subscription.remove();
    };
  }, [account, mailboxes]);
  return (
    <MailboxesContext value={mailboxes}>
      <DraftsContext value={drafts}>
        <MailTemplatesContext value={mailTemplates}>
          <SendRemindersContext value={sendReminders}>
            <OutboxContext value={outbox}>
              <ComposerNavigationContext value={navigation}>
                {children}
              </ComposerNavigationContext>
            </OutboxContext>
          </SendRemindersContext>
        </MailTemplatesContext>
      </DraftsContext>
    </MailboxesContext>
  );
}

export function useSendReminders() {
  return use(SendRemindersContext);
}

export function useOutbox() {
  return use(OutboxContext);
}

// The Outbox of the signed-in Product Account, oldest Send first.
export function useOutboxEntries() {
  const outbox = use(OutboxContext);
  return useSyncExternalStore(outbox.subscribe, outbox.getSnapshot);
}

// The signed-in Product Account's Drafts store and its state.
export function useDraftStore() {
  return use(DraftsContext);
}

export function useDrafts() {
  const drafts = use(DraftsContext);
  return useSyncExternalStore(drafts.subscribe, drafts.getSnapshot);
}

// VoiceOver hears once why the Drafts did not open or were not saved, though the list and the
// reader of each window may both ask for it.
let heardDrafts: string | undefined = undefined;
export function useDraftsNotice() {
  const state = useDrafts();
  const { t } = useLocalization();
  let notice: string | undefined = undefined;
  if (state.kind === 'locked' || state.kind === 'failed') {
    notice =
      state.kind === 'locked' ? t('drafts.listLocked') : t('drafts.listFailed');
  } else if (
    state.kind === 'ready' &&
    (state.save === 'failed' || state.save === 'locked')
  ) {
    notice = t(`drafts.unsaved.${state.save}`);
  }
  // A save under way has not ended the last failure, so typing does not repeat it.
  const saving = state.kind === 'ready' && state.save === 'saving';
  useEffect(() => {
    if (!saving && notice !== heardDrafts) {
      heardDrafts = notice;
      if (notice !== undefined) {
        AccessibilityInfo.announceForAccessibility(notice);
      }
    }
  }, [notice, saving]);
}

// Scopes the Inbox hooks below to one Mail Profile, such as a window's or a deep link's, and the
// Settings they open to its preferences.
export function ProfileScope({
  profile,
  children,
}: {
  readonly profile: unknown;
  readonly children: ReactNode;
}) {
  const owner = readingProfile(profile);
  const account = use(AccountContext);
  const scoped = useMemo(
    () =>
      account && {
        ...account,
        openAccount: (
          destination?: SettingsDestination,
          onInbox?: () => void,
          scope?: Readonly<{ mailbox?: string }>,
        ) => {
          account.openAccount(destination, onInbox, {
            ...scope,
            profile: owner,
          });
        },
      },
    [account, owner],
  );
  return (
    <AccountContext value={scoped}>
      <ProfileContext
        key={owner}
        value={owner}>
        {children}
      </ProfileContext>
    </AccountContext>
  );
}

export function useProfile() {
  return use(ProfileContext);
}

// Scopes the window to its Mail Profile: a targeted link's, which every navigation after a switch
// also names, then the Profile it last showed, the Startup Profile and the Default Profile. Only a
// Profile a link chose is saved, so an unlisted saved Profile returns once it is listed again.
export function WindowProfileScope({
  link: routed,
  routeAccount,
  onRouteAccount,
  savedChoices,
  children,
}: {
  readonly link: unknown;
  readonly savedChoices: ProfileChoicesStore;
  // The Product Account the route's Profile was chosen in, kept above the registration gate.
  readonly routeAccount: string | undefined;
  readonly onRouteAccount: (account: string) => void;
  readonly children: ReactNode;
}) {
  const account = use(AccountContext);
  const profiles = account?.profiles;
  const owner = account?.account ?? '';
  // After signing into another Product Account, the previous account's route names none of its
  // Profiles, so the window returns to its own choices.
  const foreign =
    routed !== undefined &&
    account !== undefined &&
    routeAccount !== undefined &&
    routeAccount !== account.account;
  const link = foreign ? undefined : routed;
  useEffect(() => {
    if (foreign) {
      router.replace({ pathname: '/' });
    } else if (account !== undefined && routeAccount !== account.account) {
      onRouteAccount(account.account);
    }
  }, [foreign, account, routeAccount, onRouteAccount]);
  const choices = useSyncExternalStore(savedChoices.subscribe, () =>
    savedChoices.getSnapshot(owner),
  );
  useEffect(() => {
    if (savedChoices.getSnapshot(owner) === undefined) {
      void savedChoices.load(owner);
    }
  }, [owner, savedChoices]);
  const profile = windowProfile({
    link,
    restored: choices?.restored,
    startup: choices?.startup,
    profiles: profiles ?? [],
  });
  useEffect(() => {
    if (choices !== undefined && link !== undefined && profile !== '') {
      void savedChoices.restore(owner, profile);
    }
  }, [choices, link, owner, profile, savedChoices]);
  // Until the saved choices are read, a window without a link shows no Profile yet.
  return choices === undefined && link === undefined ? null : (
    <ProfileScope profile={profile}>{children}</ProfileScope>
  );
}

// Every mailbox of the scoped Profile the Inbox shows, in the order the connections were added.
// Another Profile's mailboxes never appear, so readers and searches cannot reach them.
export function useMailboxes() {
  const profile = use(ProfileContext);
  const all = useAllMailboxes();
  return useMemo(() => profileMailboxes(all, profile), [all, profile]);
}

export function useReloadMailboxes() {
  return useMailboxList().load;
}

// Scopes the Inbox hooks below to one of the scoped Profile's mailboxes; without it, `fallback`
// shows instead.
export function MailboxScope({
  id,
  children,
  fallback = null,
}: {
  readonly id: string;
  readonly children: ReactNode;
  readonly fallback?: ReactNode;
}) {
  const mailbox = useMailboxes().find((item) => item.id === id);
  return mailbox === undefined ? (
    fallback
  ) : (
    <MailboxContext value={mailbox}>{children}</MailboxContext>
  );
}

export function useMailbox() {
  return use(MailboxContext);
}

// The scoped mailbox's provider name, which copy about it uses; the preview fixture reads as Gmail.
export function useProviderName() {
  const { t } = useLocalization();
  return t(`mailProviders.${use(MailboxContext)?.provider ?? 'gmail'}`);
}

// The scoped mailbox's Inbox state.
export function useInbox(): InboxMailbox['state'] {
  return use(MailboxContext)?.state ?? waitingForMailbox;
}

export function useInboxActions(): InboxStore {
  const mailbox = use(MailboxContext);
  if (mailbox === undefined) {
    throw new Error('Inbox actions need a MailboxScope');
  }
  return mailbox.inbox;
}

type Result = Readonly<{
  mailbox: InboxMailbox;
  message: Readonly<{ id: string }>;
}>;

// Whether each search result's body opens from this device, by `resultKey`; absent while unknown.
// Each answer belongs to the results and `refresh` it was asked for, so a slower reply for an
// earlier query, scope or set of mailboxes never replaces the current one. A new `refresh`, such
// as a reader opening or closing a result, asks again, and so does any body saved or pruned in
// the background while the results are shown; only the latest of those answers is kept.
export function useSavedBodies(
  results: readonly Result[] | undefined,
  refresh: string,
) {
  const { bodies } = useMailboxList();
  const [answer, setAnswer] = useState<
    Readonly<{
      results: readonly Result[];
      refresh: string;
      saved: ReadonlyMap<string, boolean>;
    }>
  >();
  useEffect(() => {
    if (results === undefined) {
      return;
    }
    let current = true;
    let asked = 0;
    const lookup = async () => {
      asked += 1;
      const question = asked;
      const saved = await savedMessageBodies(results);
      if (current && question === asked) {
        setAnswer({ results, refresh, saved });
      }
    };
    void lookup();
    const unsubscribe = bodies?.subscribe(() => {
      void lookup();
    });
    return () => {
      current = false;
      unsubscribe?.();
    };
  }, [results, refresh, bodies]);
  return answer !== undefined &&
    answer.results === results &&
    answer.refresh === refresh
    ? answer.saved
    : undefined;
}

// The saved results of `query` among `entries`: those whose sender, address or subject matches at
// once, then with those whose saved body holds every word once each connection's cache has
// answered, which `bodiesSearched` waits for. Each answer belongs to the entries and query it was
// asked for, so a slower reply for an earlier query, scope or set of mailboxes is never shown; any
// body saved or pruned while the results are shown asks again, and keeps them until it answers.
export function useSavedResults(
  entries: ReadonlyArray<MailboxMessage<InboxMailbox>>,
  query: string,
) {
  const { bodies } = useMailboxList();
  const { timeZone } = useLocalization().settings;
  const matched = useMemo(
    () => (query === '' ? undefined : searchMessages(entries, query, timeZone)),
    [entries, query, timeZone],
  );
  const [answer, setAnswer] = useState<
    Readonly<{
      matched: typeof matched;
      results: ReadonlyArray<MailboxMessage<InboxMailbox>>;
      asking?: true;
    }>
  >();
  useEffect(() => {
    if (matched === undefined) {
      return;
    }
    let current = true;
    let asked = 0;
    const lookup = async () => {
      asked += 1;
      const question = asked;
      const results = await savedBodyMatches(entries, matched, {
        query,
        timeZone,
      });
      if (current && question === asked) {
        setAnswer({ matched, results });
      }
    };
    void lookup();
    const unsubscribe = bodies?.subscribe(() => {
      setAnswer((previous) => previous && { ...previous, asking: true });
      void lookup();
    });
    return () => {
      current = false;
      unsubscribe?.();
    };
  }, [entries, matched, query, timeZone, bodies]);
  const answered = answer !== undefined && answer.matched === matched;
  return {
    results: answered ? answer.results : matched,
    bodiesSearched:
      matched === undefined || (answered && answer.asking === undefined),
  };
}

// Each query/view owns a separate shared store. A changed view hides the previous store during
// render, before its effect cleanup, including when the person later returns to that view.
export function useGmailSearch(
  shown: readonly InboxMailbox[],
  query: string,
  scope: ViewScope,
) {
  const [search, setSearch] = useState(() =>
    createGmailSearch(shown, query, scope),
  );
  if (!search.matches(shown, query, scope)) {
    setSearch(search.replaced(shown, query, scope));
  }
  const state = useSyncExternalStore(search.subscribe, search.getSnapshot);
  useEffect(() => search.forget, [search]);
  return {
    ...state,
    available: search.available,
    search: search.search,
    more: search.more,
    // Called by the field's change handler, before React renders the change.
    typed: search.typed,
  };
}
