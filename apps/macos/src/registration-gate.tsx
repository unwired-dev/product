import type { NativeAssistance } from '@private-email/mail-core/assistance';
import type { MailAssistanceEnablementStore } from '@private-email/mail-core/assistance-enablement';
import type { ErrorReporting } from '@private-email/mail-core/error-reporting';
import type {
  ChosenFolders,
  InboxChoice,
  MailboxConnection,
  MailProfile,
  ProfileFailure,
  Registration,
  RegistrationScreen,
  RegistrationSnapshot,
} from '@private-email/mail-core/registration';
import type { RemoteContentSettingsStore } from '@private-email/mail-core/remote-content';
import type { NativeTranslation } from '@private-email/mail-core/translation';
import type { ReactNode, RefObject } from 'react';

import {
  defaultProfile,
  profilesOf,
  registrationScreen,
} from '@private-email/mail-core/registration';
import { previewInbox } from '@private-email/mail-core/registration-mode';
import {
  Fragment,
  createContext,
  useContext,
  useEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
} from 'react';
import { ActivityIndicator, AppState, ScrollView, View } from 'react-native';

import type { SettingsRequest } from './settings-window.ts';
import type { Leave, SettingsDestination } from './settings.tsx';

import { AccountPage } from './account-page.tsx';
import { AccountActions, AccountSettings } from './account-settings.tsx';
import { AppearanceSettings } from './appearance-settings.tsx';
import { BlockedSenderSettings } from './blocked-senders.tsx';
import {
  ConnectionColors,
  ConnectionColorToast,
  ConnectionOrderToast,
  useConnectionColors,
  useConnectionOrder,
} from './connection-colors.tsx';
import { Button, Notice } from './design.tsx';
import {
  ErrorReportingContext,
  ErrorReportingDestination,
  ErrorReportingSettings,
} from './error-reporting.tsx';
import { Label } from './label.tsx';
import { LanguageSettings } from './language-selector.tsx';
import { useLocalization } from './localization.ts';
import {
  MailAssistanceContext,
  MailAssistanceGate,
  mailAssistance as deviceMailAssistance,
} from './mail-assistance.tsx';
import { AssistanceContext, nativeAssistance } from './message-summary.tsx';
import { Restoring, TrustCard } from './onboarding.tsx';
import { PreviewLinesSettings } from './preview-lines.tsx';
import { ReadingSettings } from './reading-settings.tsx';
import { FirstMailbox, SignedOutPage } from './registration-onboarding.tsx';
import { registrationStyles as styles } from './registration-styles.ts';
import {
  errorReporting as deviceErrorReporting,
  microsoftMail,
  registration,
  remoteContent as deviceRemoteContent,
} from './registration.ts';
import { RemoteContentContext } from './remote-content.tsx';
import { openSettings, useAccountSettingsRequest } from './settings-window.ts';
import {
  AccountCard,
  CoveredScrollView,
  DetailTitle,
  mayLeave,
  SettingsBlock,
  SettingsGroup,
  SettingsWindow,
  settingsButton,
} from './settings.tsx';
import { usePalette } from './theme.ts';
import { TranslationContext, nativeTranslation } from './translation.tsx';
import {
  TrustedDeviceNotice,
  useTrustedDeviceDetail,
} from './trusted-devices.tsx';

// The connected Inbox opens Settings and asks a mailbox's provider for permission again through
// this.
export const AccountContext = createContext<
  | Readonly<{
      // Every Mailbox Connection, including those waiting for authorization again.
      mailboxes: readonly MailboxConnection[];
      // Settings opens on the given destination, such as Email Accounts for a password, with
      // `mailbox`'s password entry open.
      openAccount: (
        destination?: SettingsDestination,
        mailbox?: string,
      ) => void;
      // Resolves true once the sign-in completed, not when it was cancelled.
      authorizeMailbox: (connection: string) => Promise<unknown>;
      // With 'explicit' and a connection, verifies only that connection with its provider.
      refreshInbox: (
        load: () => Promise<void>,
        mailboxLoading?: 'automatic' | 'explicit',
        routed?: string,
      ) => Promise<void>;
      // The signed-in Product Account, whose Mail Profiles a window's choices belong to.
      account: string;
      // The Mail Profiles besides the Default Profile.
      profiles: readonly MailProfile[];
      // Names a new Mail Profile; resolves why it was refused, if it was.
      createProfile: (name: string) => Promise<ProfileFailure | undefined>;
      // Saves an IMAP connection's Spam and Trash folders; resolves whether they were saved.
      chooseFolders: (
        connection: string,
        folders: ChosenFolders,
      ) => Promise<boolean>;
    }>
  | undefined
>(undefined);

function useMailAssistanceAccount(
  { snapshot, locked }: ReturnType<Registration['getSnapshot']>,
  mailAssistance: MailAssistanceEnablementStore,
  preview = false,
) {
  // Enablement belongs to an admitted Product Account that is not being removed; it is read again
  // whenever that changes, or when locked storage may have become readable.
  const assistanceAccount =
    snapshot.kind === 'signed-out' || snapshot.removalPending !== undefined
      ? undefined
      : snapshot.productAccountId;
  const assistanceScope = JSON.stringify([
    assistanceAccount,
    snapshot.kind === 'device-pending',
    locked === true,
  ]);
  useEffect(() => {
    if (!preview) {
      void mailAssistance.load(assistanceScope);
    }
  }, [preview, mailAssistance, assistanceScope]);
  return assistanceAccount;
}

function useRegistrationActivation(store: Registration, preview = false) {
  const reporting = useContext(ErrorReportingContext);
  useEffect(() => {
    if (preview) {
      return;
    }
    // The host restored at app start. Like the Inbox, restore on every activation, including after
    // protected storage unlocks.
    const subscription = AppState.addEventListener('change', (state) => {
      if (state === 'active') {
        void store.resume();
        void reporting.refresh();
      }
    });
    return () => {
      subscription.remove();
    };
  }, [preview, store, reporting]);
}

// A Draft window belongs to the account it opened in, even across foreground verification.
function useInboxOnlyClose(
  onClose: (() => void) | undefined,
  destination: RegistrationScreen['destination'],
  choices: RegistrationScreen['choices'],
) {
  const account = choices?.inbox.account;
  const [owner, setOwner] = useState(account);
  if (owner === undefined && account !== undefined) {
    setOwner(account);
  }
  const closing =
    onClose !== undefined &&
    destination !== 'restoring' &&
    (destination !== 'inbox' || (owner !== undefined && owner !== account));
  useEffect(() => {
    if (closing) {
      onClose?.();
    }
  }, [closing, onClose]);
  return closing;
}

function RegistrationGateContent({
  children,
  store = registration,
  microsoft = microsoftMail(),
  preview = previewInbox,
  remoteContent = deviceRemoteContent,
  mailAssistance = deviceMailAssistance,
  assistance = nativeAssistance,
  translation = nativeTranslation,
  onClose,
}: {
  readonly children: ReactNode;
  // A window that shows only Inbox content, such as a New Message window, opens the Inbox whenever
  // one can open and closes instead of showing account pages or changing Product Account.
  readonly onClose?: (() => void) | undefined;
  readonly store?: Registration;
  // This build can authorize Microsoft mail.
  readonly microsoft?: boolean;
  readonly preview?: boolean;
  // The device's remote content policies, for the Inbox's readers and the account page.
  readonly remoteContent?: RemoteContentSettingsStore;
  // The device's Mail Assistance Enablement, which permits the model and Translation below.
  readonly mailAssistance?: MailAssistanceEnablementStore;
  readonly assistance?: NativeAssistance;
  readonly translation?: NativeTranslation;
}) {
  const registrationState = useSyncExternalStore(
    store.subscribe,
    store.getSnapshot,
  );
  const { busy } = registrationState;
  const colors = usePalette();
  const { t } = useLocalization();
  // This window's choice between the account page and a connected Inbox outlasts status updates.
  const [choice, setChoice] = useState<InboxChoice>();
  const screen = registrationScreen(t, registrationState, choice);
  const { choices } = screen;
  // A choice the shared rule no longer applies is forgotten, so an earlier snapshot cannot revive it.
  const kept =
    screen.choice ?? (onClose === undefined ? undefined : choices?.inbox);
  if (kept !== choice) {
    setChoice(kept);
  }
  const closing = useInboxOnlyClose(
    onClose,
    preview ? 'inbox' : screen.destination,
    choices,
  );
  const assistanceAccount = useMailAssistanceAccount(
    registrationState,
    mailAssistance,
    preview,
  );
  const profiles = useMemo(
    () => profilesOf(registrationState.snapshot),
    [registrationState.snapshot],
  );
  const actions = useMemo(
    () => ({
      mailboxes: screen.mailboxes,
      openAccount: (destination?: SettingsDestination, mailbox?: string) => {
        if (choices !== undefined) {
          openSettings(choices.inbox.account, destination, mailbox);
        }
      },
      authorizeMailbox: store.authorizeMailbox,
      refreshInbox: store.refreshInbox,
      account: choices?.inbox.account ?? '',
      profiles,
      createProfile: async (name: string) => {
        await store.createProfile(name);
        return store.getSnapshot().profileFailure;
      },
      chooseFolders: store.chooseFolders,
    }),
    [store, screen.mailboxes, choices, profiles],
  );
  useRegistrationActivation(store, preview);
  if (closing) {
    return null;
  }
  // The preview Inbox has no Product Account; its Mock Mail Session answers assistance.
  if (preview) {
    return (
      <AssistanceContext value={assistance}>
        <TranslationContext value={translation}>{children}</TranslationContext>
      </AssistanceContext>
    );
  }
  if (screen.destination === 'inbox') {
    return (
      <RemoteContentContext value={remoteContent}>
        <MailAssistanceContext value={mailAssistance}>
          <MailAssistanceGate
            account={assistanceAccount}
            assistance={assistance}
            translation={translation}>
            <AccountContext value={actions}>{children}</AccountContext>
          </MailAssistanceGate>
        </MailAssistanceContext>
      </RemoteContentContext>
    );
  }
  if (screen.destination === 'account') {
    return (
      <RemoteContentContext value={remoteContent}>
        <MailAssistanceContext value={mailAssistance}>
          <RegistrationPage
            assistance={assistance}
            microsoft={microsoft}
            screen={screen}
            store={store}
            onInbox={
              choices === undefined
                ? undefined
                : () => {
                    setChoice(choices.inbox);
                  }
            }
          />
        </MailAssistanceContext>
      </RemoteContentContext>
    );
  }
  // Until launch reads saved registration, a configured app must not flash Welcome (#1070).
  if (screen.destination === 'restoring') {
    return <Restoring />;
  }
  return (
    <ScrollView
      contentContainerStyle={styles.scroll}
      style={[styles.page, { backgroundColor: colors.surfaceContent }]}>
      <View style={styles.content}>
        <TrustCard
          icon="lock.fill"
          title={t('locked.title')}
          description={t('locked.description')}>
          {busy ? (
            <ActivityIndicator
              accessibilityLabel={t('registration.connecting')}
            />
          ) : null}
        </TrustCard>
      </View>
    </ScrollView>
  );
}

// The Settings window's gate: the connected Inbox's Settings, which it closes once no Inbox can
// open, as when the Product Account signs out or storage locks.
function SettingsGateContent({
  store = registration,
  microsoft = microsoftMail(),
  remoteContent = deviceRemoteContent,
  mailAssistance = deviceMailAssistance,
  assistance = nativeAssistance,
  request,
  onInbox,
  onClose,
}: {
  readonly store?: Registration;
  readonly microsoft?: boolean;
  readonly remoteContent?: RemoteContentSettingsStore;
  readonly mailAssistance?: MailAssistanceEnablementStore;
  readonly assistance?: NativeAssistance;
  readonly request: SettingsRequest;
  readonly onInbox: () => void;
  readonly onClose: () => void;
}) {
  const registrationState = useSyncExternalStore(
    store.subscribe,
    store.getSnapshot,
  );
  const { t } = useLocalization();
  const screen = registrationScreen(t, registrationState, undefined);
  const { snapshot } = registrationState;
  useRegistrationActivation(store);
  useMailAssistanceAccount(registrationState, mailAssistance);
  const scopedRequest = useAccountSettingsRequest(
    snapshot.kind === 'signed-out' ? undefined : snapshot.productAccountId,
    request,
  );
  const privacyAccess =
    snapshot.kind === 'signed-out' &&
    request.account === undefined &&
    request.destination === 'errorReporting';
  // Error Reporting asks nothing before leaving.
  const leave = useRef<Leave>(undefined);
  const open =
    privacyAccess ||
    (screen.destination !== 'locked' &&
      screen.choices !== undefined &&
      snapshot.kind !== 'signed-out');
  useEffect(() => {
    if (!open) {
      onClose();
    }
  }, [open, onClose]);
  if (!open) {
    return null;
  }
  if (privacyAccess) {
    return (
      <AccountPage onInbox={onInbox}>
        <SettingsWindow
          account=""
          destination="errorReporting"
          onDestination={() => undefined}
          onWelcome={onClose}
          leave={leave}>
          <ErrorReportingSettings signedOut />
        </SettingsWindow>
      </AccountPage>
    );
  }
  if (snapshot.kind === 'signed-out') {
    return null;
  }
  return (
    <RemoteContentContext value={remoteContent}>
      <MailAssistanceContext value={mailAssistance}>
        <SettingsPage
          // Another Product Account starts Settings afresh.
          key={snapshot.productAccountId}
          assistance={assistance}
          microsoft={microsoft}
          request={scopedRequest}
          screen={screen}
          store={store}
          onInbox={onInbox}
        />
      </MailAssistanceContext>
    </RemoteContentContext>
  );
}

// Settings, one destination at a time: in the Settings window, or as a connected Inbox's account
// page while account setup waits.
// Blocked Senders scrolls as its own list, shown where AccountSettings shows its destinations.
const blockedSendersList = (
  destination: SettingsDestination,
  settings: boolean,
  snapshot: RegistrationSnapshot,
) =>
  destination === 'blockedSenders' &&
  settings &&
  snapshot.kind !== 'device-pending' ? (
    <BlockedSenderSettings profiles={profilesOf(snapshot)} />
  ) : undefined;

// `then`, once the open Settings page lets itself be left.
function useLeaveThen(leave: RefObject<Leave | undefined>, then: () => void) {
  return async () => {
    if (await mayLeave(leave)) {
      then();
    }
  };
}

function SettingsPage({
  assistance,
  microsoft,
  request,
  screen,
  store,
  onInbox,
}: {
  readonly assistance: NativeAssistance;
  readonly microsoft: boolean;
  // The Settings window follows each request to open it. The account page, which has none,
  // offers Open Inbox instead.
  readonly request?: SettingsRequest;
  readonly screen: RegistrationScreen;
  readonly store: Registration;
  readonly onInbox: () => void;
}) {
  const { snapshot, busy, failed, removalFailure, revocationFailure } =
    useSyncExternalStore(store.subscribe, store.getSnapshot);
  const colors = usePalette();
  const { t } = useLocalization();
  const button = settingsButton(busy);
  const approves = screen.privateSync.approvesDevices;
  const trustedDevice = useTrustedDeviceDetail({ screen, store });
  const connectionColors = useConnectionColors(store);
  const connectionOrder = useConnectionOrder(store);
  // A request's destination wins; otherwise Settings opens Account & Devices.
  const [destination, setDestination] = useState<SettingsDestination>(
    () => request?.destination ?? 'account',
  );
  // The request whose mailbox password entry Email Accounts opens, until the person moves on.
  const [repair, setRepair] = useState(request);
  // A later request names its destination; one without keeps the person's place.
  const [followed, setFollowed] = useState(request);
  // That destination, until the page it replaces lets it go, as the sidebar asks it.
  const [requested, setRequested] = useState<SettingsDestination>();
  if (followed !== request) {
    setFollowed(request);
    setRepair(request);
    if (request?.destination !== undefined) {
      setRequested(request.destination);
      trustedDevice.forget();
    }
  }
  const leave = useRef<Leave>(undefined);
  // The account page's Open Inbox replaces the page, so unsaved edits are asked about first; the
  // Settings window's only brings an Inbox window forward.
  const leaving = useLeaveThen(leave, onInbox);
  useEffect(() => {
    if (requested === undefined) {
      return undefined;
    }
    let current = true;
    void (async () => {
      const left = await mayLeave(leave);
      if (current) {
        setRequested(undefined);
        if (left) {
          setDestination(requested);
        }
      }
    })();
    return () => {
      current = false;
    };
  }, [requested]);
  const navigate = (next: typeof destination) => {
    setRepair(undefined);
    trustedDevice.forget();
    setDestination(next);
  };
  const { copy, actions, identity } = screen;
  if (snapshot.kind === 'signed-out' || identity === undefined) {
    return null;
  }
  const signIn = actions.signIn.map(({ offer, provider, label }) => (
    <Fragment key={`${offer}-${provider}`}>
      {button(label, () => store.register(provider))}
    </Fragment>
  ));
  const name = identity.name ?? t('settings.productAccount');
  return (
    <AccountPage
      onInbox={request === undefined ? () => void leaving() : onInbox}>
      <SettingsWindow
        account={name}
        destination={destination}
        detail={trustedDevice.shown}
        onDestination={navigate}
        leave={leave}
        list={blockedSendersList(destination, actions.settings, snapshot)}
        toast={
          <>
            <ConnectionColorToast
              {...connectionColors}
              destination={destination}
              mailboxes={screen.mailboxes}
              store={store}
            />
            <ConnectionOrderToast
              {...connectionOrder}
              destination={destination}
            />
          </>
        }
        accessory={
          <>
            {busy ? (
              <ActivityIndicator
                accessibilityLabel={t('registration.connecting')}
                size="small"
              />
            ) : null}
            <View style={styles.grow} />
            {request === undefined
              ? button(t('registration.openInbox'), leaving)
              : null}
          </>
        }>
        {failed || signIn.length > 0 ? (
          <SettingsGroup>
            <SettingsBlock>
              {failed ? (
                <Label
                  accessibilityRole="alert"
                  style={[styles.text, { color: colors.textPrimary }]}>
                  {t('registration.setupFailed')}
                </Label>
              ) : null}
              {signIn}
              {actions.retry ? button(t('common.retry'), store.restore) : null}
            </SettingsBlock>
          </SettingsGroup>
        ) : null}
        {destination === 'account' ? (
          <>
            <AccountCard
              name={name}
              detail={identity.provider}
            />
            {/* A removal's outcome, as its frames place it. */}
            <TrustedDeviceNotice
              account={snapshot}
              approves={approves}
              detail={trustedDevice}
              failure={revocationFailure}
            />
            <SettingsGroup footer={copy.description} />
          </>
        ) : null}
        {destination === 'appearance' ? (
          <>
            <AppearanceSettings />
            <PreviewLinesSettings
              profiles={[
                defaultProfile,
                ...profilesOf(snapshot).map(({ id }) => id),
              ]}
            />
          </>
        ) : null}
        {destination === 'reading' ? (
          <ReadingSettings profiles={profilesOf(snapshot)} />
        ) : null}
        {destination === 'language' ? <LanguageSettings /> : null}
        <ErrorReportingDestination
          destination={destination}
          onDestination={navigate}
        />
        {actions.settings ? (
          <AccountSettings
            assistance={assistance}
            button={button}
            destination={destination}
            microsoft={microsoft}
            request={repair}
            screen={screen}
            store={store}
            trustedDevice={trustedDevice}
          />
        ) : null}
        <ConnectionColors
          destination={destination}
          screen={screen}
          store={store}
          order={connectionOrder}
          {...connectionColors}
        />
        {destination === 'account' ? (
          <AccountActions
            button={button}
            failure={removalFailure}
            pending={snapshot.removalPending}
            store={store}
          />
        ) : null}
      </SettingsWindow>
    </AccountPage>
  );
}

function RegistrationPage({
  assistance,
  microsoft,
  screen,
  store,
  onInbox,
}: {
  readonly assistance: NativeAssistance;
  readonly microsoft: boolean;
  readonly screen: RegistrationScreen;
  readonly store: Registration;
  // Returns to the connected Inbox, when it can open.
  readonly onInbox: (() => void) | undefined;
}) {
  const { snapshot, busy, failed, removalFailure, revocationFailure } =
    useSyncExternalStore(store.subscribe, store.getSnapshot);
  const colors = usePalette();
  const { t } = useLocalization();
  const { copy, actions } = screen;
  const groupButton = settingsButton(busy);
  const approves = screen.privateSync.approvesDevices;
  const trustedDevice = useTrustedDeviceDetail({ screen, store });
  // A connected Inbox's account page is Settings.
  if (onInbox !== undefined && snapshot.kind !== 'signed-out') {
    return (
      <SettingsPage
        // Another Product Account starts Settings afresh, on its own pending setup.
        key={snapshot.productAccountId}
        assistance={assistance}
        microsoft={microsoft}
        screen={screen}
        store={store}
        onInbox={onInbox}
      />
    );
  }
  if (snapshot.kind === 'signed-out') {
    return (
      <SignedOutPage
        screen={screen}
        store={store}
      />
    );
  }
  // Setup actions are design push buttons; the account's Settings groups keep their own.
  const button = (
    label: string,
    action: () => Promise<void>,
    fill?: 'accent',
  ) => (
    <Button
      disabled={busy}
      fill={fill ?? 'quiet'}
      label={label}
      onPress={() => {
        void action();
      }}
    />
  );
  // Microsoft's refusal usually means the organization has not approved Unwired Mail yet.
  const organizationApproval =
    snapshot.kind === 'mailbox-needed' &&
    snapshot.reason === 'microsoft-unavailable' &&
    snapshot.removalPending === undefined;
  const detail = trustedDevice.shown;
  return (
    <>
      <CoveredScrollView
        covered={detail !== undefined}
        contentContainerStyle={styles.scroll}
        style={[styles.page, { backgroundColor: colors.surfaceContent }]}>
        <View style={styles.content}>
          <Label
            accessibilityRole="header"
            style={[styles.title, { color: colors.textPrimary }]}>
            {copy.title}
          </Label>
          {organizationApproval ? (
            <Notice
              icon="building.2"
              iconColor={colors.statusWarning}
              message={copy.description}
            />
          ) : (
            <Label style={[styles.text, { color: colors.textSecondary }]}>
              {copy.description}
            </Label>
          )}
          {copy.account === undefined ? null : (
            <Label style={[styles.text, { color: colors.textSecondary }]}>
              {copy.account}
            </Label>
          )}
          {busy ? (
            <ActivityIndicator
              accessibilityLabel={t('registration.connecting')}
            />
          ) : null}
          {failed ? (
            <Label
              accessibilityRole="alert"
              style={[styles.text, { color: colors.textPrimary }]}>
              {t('registration.setupFailed')}
            </Label>
          ) : null}
          {actions.firstMailbox ? (
            <FirstMailbox
              button={button}
              busy={busy}
              microsoft={microsoft}
              store={store}
            />
          ) : null}
          {actions.signIn.map(({ offer, provider, label }) => (
            <Fragment key={`${offer}-${provider}`}>
              {button(label, () => store.register(provider))}
            </Fragment>
          ))}
          {actions.retry ? button(t('common.retry'), store.restore) : null}
          {actions.settings ? (
            <>
              <TrustedDeviceNotice
                account={snapshot}
                approves={approves}
                detail={trustedDevice}
                failure={revocationFailure}
              />
              <AccountSettings
                assistance={assistance}
                button={groupButton}
                microsoft={microsoft}
                screen={screen}
                store={store}
                trustedDevice={trustedDevice}
              />
            </>
          ) : null}
          <AccountActions
            button={groupButton}
            failure={removalFailure}
            pending={snapshot.removalPending}
            store={store}
          />
        </View>
      </CoveredScrollView>
      {detail === undefined ? null : (
        <ScrollView
          contentContainerStyle={styles.scroll}
          style={[styles.page, { backgroundColor: colors.surfaceContent }]}>
          <View style={[styles.content, styles.device]}>
            <View style={styles.inline}>
              <DetailTitle detail={detail} />
            </View>
            {detail.content}
          </View>
        </ScrollView>
      )}
    </>
  );
}

export function RegistrationGate({
  errorReporting = deviceErrorReporting,
  ...props
}: Parameters<typeof RegistrationGateContent>[0] & {
  readonly errorReporting?: ErrorReporting;
}) {
  return (
    <ErrorReportingContext.Provider value={errorReporting}>
      <RegistrationGateContent {...props} />
    </ErrorReportingContext.Provider>
  );
}

export function SettingsGate({
  errorReporting = deviceErrorReporting,
  ...props
}: Parameters<typeof SettingsGateContent>[0] & {
  readonly errorReporting?: ErrorReporting;
}) {
  return (
    <ErrorReportingContext.Provider value={errorReporting}>
      <SettingsGateContent {...props} />
    </ErrorReportingContext.Provider>
  );
}
