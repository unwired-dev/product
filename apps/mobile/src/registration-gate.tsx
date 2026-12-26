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
} from '@private-email/mail-core/registration';
import type { RemoteContentSettingsStore } from '@private-email/mail-core/remote-content';
import type { NativeTranslation } from '@private-email/mail-core/translation';
import type { ReactNode } from 'react';

import {
  defaultProfile,
  profilesOf,
  registrationScreen,
} from '@private-email/mail-core/registration';
import { previewInbox } from '@private-email/mail-core/registration-mode';
import { radius, spacing } from '@private-email/mail-core/theme';
import {
  Fragment,
  createContext,
  useContext,
  useEffect,
  useMemo,
  useState,
  useSyncExternalStore,
} from 'react';
import {
  ActivityIndicator,
  AppState,
  Keyboard,
  ScrollView,
  StyleSheet,
  Text,
  View,
} from 'react-native';
import { KeyboardAwareScrollView } from 'react-native-keyboard-controller';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { ScreenStack, ScreenStackItem } from 'react-native-screens';

import type { SettingsDestination, SettingsDetail } from './settings.tsx';

import { AccountPage } from './account-page.tsx';
import {
  AccountActions,
  AccountSettings,
  RecoveryFailureRoom,
} from './account-settings.tsx';
import { useAddMailboxDetail } from './add-mailbox.tsx';
import { AppearanceSettings } from './appearance-settings.tsx';
import { BlockedSenderSettings } from './blocked-senders.tsx';
import {
  ConnectionOrderSettings,
  useConnectionColorDetail,
} from './connection-order.tsx';
import { AnnouncedAlert, ArrowKeys, Button, Glass, Notice } from './design.tsx';
import {
  ErrorReportingContext,
  ErrorReportingDestination,
  ErrorReportingSettings,
} from './error-reporting.tsx';
import { LanguageSelector } from './language-selector.tsx';
import { ListDensitySettings } from './list-density.tsx';
import { useLocalization } from './localization.ts';
import {
  MailAssistanceContext,
  MailAssistanceGate,
  mailAssistance as deviceMailAssistance,
} from './mail-assistance.tsx';
import { AssistanceContext, nativeAssistance } from './message-summary.tsx';
import { Restoring, TrustCard } from './onboarding.tsx';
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
import {
  AccountCard,
  barTitle,
  DetailBack,
  DetailContent,
  PushButtonColumn,
  SettingsBlock,
  SettingsGroup,
  SettingsWorkspace,
  settingsButton,
  settingsColumns,
} from './settings.tsx';
import { usePalette } from './theme.ts';
import { TranslationContext, nativeTranslation } from './translation.tsx';
import {
  TrustedDeviceNotice,
  useTrustedDeviceDetail,
} from './trusted-devices.tsx';

// Whether Settings covers the mail beneath it, which then takes no keys of its own.
export const SettingsCoveredContext = createContext(false);

// The connected Inbox opens Settings and asks a mailbox's provider for permission again through
// this.
export const AccountContext = createContext<
  | Readonly<{
      // Every Mailbox Connection, including those waiting for authorization again.
      mailboxes: readonly MailboxConnection[];
      // Settings opens on the given destination, such as Email Accounts for a password. Its Open
      // Inbox then calls `onInbox`, which shows the kept Inbox when Settings opened from elsewhere.
      // `profile` is the window's Mail Profile, whose preferences Settings shows; Mailboxes opens
      // the password entry of the IMAP connection `mailbox`.
      openAccount: (
        destination?: SettingsDestination,
        onInbox?: () => void,
        scope?: Readonly<{ profile?: string; mailbox?: string }>,
      ) => void;
      // Closes Settings, uncovering the Inbox beneath it.
      closeSettings?: () => void;
      authorizeMailbox: (connection: string) => Promise<unknown>;
      refreshInbox: (load: () => Promise<void>) => Promise<void>;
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
      // Arranges every connection of Mail Profile `profile` in `order`, on every Trusted Device,
      // unless another device changed the order it was made `from`; resolves false when refused.
      arrangeMailboxes?: (
        profile: string,
        order: readonly string[],
        from: readonly string[],
      ) => Promise<boolean>;
    }>
  | undefined
>(undefined);

// A request to open Settings over the connected Inbox; each is a new value, so open Settings
// follows it.
type SettingsRequest = Readonly<{
  account: string;
  profile: string;
  destination: SettingsDestination | undefined;
  onInbox: (() => void) | undefined;
  mailbox?: string | undefined;
}>;

// The Mail Profile whose preferences Settings shows; the account page has no window's.
const settingsProfile = (request: SettingsRequest | undefined) =>
  request?.profile ?? defaultProfile;

// Settings stays open only over the Inbox of the Product Account it opened for, so sign-out,
// locking, pending setup or another Product Account closes it.
const coveringSettings = (
  settings: SettingsRequest | undefined,
  screen: RegistrationScreen,
) =>
  screen.destination === 'inbox' &&
  settings?.account === screen.choices?.inbox.account
    ? settings
    : undefined;

function RegistrationGateContent({
  children,
  store = registration,
  microsoft = microsoftMail(),
  preview = previewInbox,
  remoteContent = deviceRemoteContent,
  mailAssistance = deviceMailAssistance,
  assistance = nativeAssistance,
  translation = nativeTranslation,
}: {
  readonly children: ReactNode;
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
  const reporting = useContext(ErrorReportingContext);
  const registrationState = useSyncExternalStore(
    store.subscribe,
    store.getSnapshot,
  );
  const { snapshot, busy, locked } = registrationState;
  const colors = usePalette();
  const { t } = useLocalization();
  // The person's choice between the account page and a connected Inbox outlasts status updates.
  const [choice, setChoice] = useState<InboxChoice>();
  // Settings, which the connected Inbox opens over itself for one Product Account, and the
  // destination last asked for.
  const [settings, setSettings] = useState<SettingsRequest>();
  const screen = registrationScreen(t, registrationState, choice);
  const { choices } = screen;
  // A choice the shared rule no longer applies is forgotten, so an earlier snapshot cannot revive it.
  if (screen.choice !== choice) {
    setChoice(screen.choice);
  }
  // Settings closes with the Inbox it covers, so a later Inbox does not reopen it.
  const shownSettings = coveringSettings(settings, screen);
  if (shownSettings !== settings) {
    setSettings(shownSettings);
  }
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
  const profiles = useMemo(
    () => profilesOf(registrationState.snapshot),
    [registrationState.snapshot],
  );
  const actions = useMemo(
    () => ({
      mailboxes: screen.mailboxes,
      openAccount: (
        destination?: SettingsDestination,
        onInbox?: () => void,
        {
          profile = defaultProfile,
          mailbox,
        }: Readonly<{ profile?: string; mailbox?: string }> = {},
      ) => {
        if (choices !== undefined) {
          // A field beneath Settings keeps its text but not the keyboard.
          Keyboard.dismiss();
          setSettings({
            account: choices.inbox.account,
            profile,
            destination,
            onInbox,
            mailbox,
          });
        }
      },
      closeSettings: () => {
        setSettings(undefined);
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
      arrangeMailboxes: async (
        profile: string,
        order: readonly string[],
        from: readonly string[],
      ) => {
        await store.arrangeMailboxes(profile, order, from);
        return store.getSnapshot().orderFailure !== profile;
      },
    }),
    [store, screen.mailboxes, choices, profiles],
  );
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
          <SettingsCover
            onClose={() => {
              setSettings(undefined);
            }}
            settings={
              shownSettings === undefined ? undefined : (
                <SettingsPage
                  // Another Product Account starts Settings afresh.
                  key={shownSettings.account}
                  assistance={assistance}
                  microsoft={microsoft}
                  request={shownSettings}
                  screen={screen}
                  store={store}
                  onInbox={() => {
                    setSettings(undefined);
                    shownSettings.onInbox?.();
                  }}
                  onBack={() => {
                    setSettings(undefined);
                  }}
                />
              )
            }>
            <MailAssistanceGate
              account={assistanceAccount}
              assistance={assistance}
              translation={translation}>
              <AccountContext value={actions}>{children}</AccountContext>
            </MailAssistanceGate>
          </SettingsCover>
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

// Settings over the connected Inbox, which stays mounted beneath it with its Draft, mailbox and
// reader, and leaves the accessibility tree to Settings.
function SettingsCover({
  settings,
  onClose,
  children,
}: {
  readonly settings: ReactNode;
  readonly onClose: () => void;
  readonly children: ReactNode;
}) {
  const covered = settings !== undefined;
  const [mailShown, setMailShown] = useState(false);
  if (!settingsColumns) {
    return (
      <ScreenStack style={styles.page}>
        <ScreenStackItem
          screenId="mail"
          activityState={2}
          freezeOnBlur={false}
          headerConfig={{ hidden: true }}
          onAppear={() => {
            setMailShown(true);
          }}>
          <View
            accessibilityElementsHidden={covered}
            importantForAccessibility={covered ? 'no-hide-descendants' : 'auto'}
            style={styles.page}>
            {/* react-native-screens 4.26 gives a split view its columns only when it mounts inside the
                window, which this screen joins after its own first mount (#1111). */}
            {mailShown ? (
              <SettingsCoveredContext value={covered}>
                {children}
              </SettingsCoveredContext>
            ) : null}
          </View>
        </ScreenStackItem>
        {covered ? (
          <ScreenStackItem
            screenId="settings"
            testID="settings-screen"
            activityState={2}
            headerConfig={{ hidden: true }}
            gestureEnabled
            onDismissed={onClose}>
            {settings}
          </ScreenStackItem>
        ) : null}
      </ScreenStack>
    );
  }
  return (
    <>
      <View
        accessibilityElementsHidden={covered}
        importantForAccessibility={covered ? 'no-hide-descendants' : 'auto'}
        style={styles.page}>
        <SettingsCoveredContext value={covered}>
          {children}
        </SettingsCoveredContext>
      </View>
      {covered ? (
        <View
          accessibilityViewIsModal
          style={StyleSheet.absoluteFill}>
          {settings}
        </View>
      ) : null}
    </>
  );
}

// The page over the shown destination: on iPhone Error Reporting over Privacy and Add a Mailbox
// over Email Accounts, and a Trusted Device over Account & Devices.
function pageDetail(
  destination: SettingsDestination | undefined,
  // Each destination's page: a Trusted Device, iPhone's Add a Mailbox and a connection's Color.
  pages: Partial<Record<SettingsDestination, SettingsDetail | undefined>>,
  reporting: Pick<SettingsDetail, 'title' | 'onBack'>,
): {
  readonly destination: SettingsDestination | undefined;
  readonly detail: SettingsDetail | undefined;
} {
  if (!settingsColumns && destination === 'errorReporting') {
    return {
      destination: 'privacy',
      detail: {
        id: 'error-reporting',
        content: <ErrorReportingSettings />,
        ...reporting,
      },
    };
  }
  return {
    destination,
    detail: destination === undefined ? undefined : pages[destination],
  };
}

// Edit for a destination that is an editable list, Blocked Senders or Accounts; `editing` names
// the destination Edit switched to edit mode, so leaving it ends editing.
function listEdit(
  destination: SettingsDestination | undefined,
  editing: SettingsDestination | undefined,
  onEditing: (editing: SettingsDestination | undefined) => void,
) {
  return destination === 'blockedSenders' || destination === 'connections'
    ? {
        editing: editing === destination,
        onEdit: (edit: boolean) => {
          onEditing(edit ? destination : undefined);
        },
      }
    : undefined;
}

// The editable list `destination` shows: Blocked Senders, or Accounts' connections, whose rows open
// their Color page.
function EditableList({
  destination,
  editing,
  profiles,
  mailboxes,
  store,
  onColor,
}: {
  readonly destination: SettingsDestination | undefined;
  readonly editing: boolean;
  readonly profiles: readonly MailProfile[];
  readonly mailboxes: RegistrationScreen['mailboxes'];
  readonly store: Registration;
  readonly onColor: (connection: string) => void;
}) {
  return destination === 'connections' ? (
    <ConnectionOrderSettings
      mailboxes={mailboxes}
      store={store}
      editing={editing}
      onColor={onColor}
    />
  ) : (
    <BlockedSenderSettings
      profiles={profiles}
      editing={editing}
    />
  );
}

// Settings, one destination at a time: over the connected Inbox, or as its account page while
// account setup waits.
function SettingsPage({
  assistance,
  microsoft,
  request,
  screen,
  store,
  onInbox,
  onBack,
}: {
  readonly assistance: NativeAssistance;
  readonly microsoft: boolean;
  readonly request?: SettingsRequest;
  readonly screen: RegistrationScreen;
  readonly store: Registration;
  readonly onInbox: () => void;
  // Closes Settings over what it covers, such as Mailboxes; the account page has nothing beneath.
  readonly onBack?: () => void;
}) {
  const { snapshot, busy, failed, removalFailure, revocationFailure } =
    useSyncExternalStore(store.subscribe, store.getSnapshot);
  const colors = usePalette();
  const { t } = useLocalization();
  const button = settingsButton(busy);
  const approves = screen.privateSync.approvesDevices;
  const trustedDevice = useTrustedDeviceDetail({ approves, button, store });
  const addMailbox = useAddMailboxDetail({ store, button, microsoft });
  const connectionColor = useConnectionColorDetail({
    mailboxes: screen.mailboxes,
    store,
  });
  // An explicit Inbox request wins; otherwise pending setup opens Account & Devices,
  // then iPad's first destination or iPhone's list of them.
  const [destination, setDestination] = useState<
    SettingsDestination | undefined
  >(() => {
    if (request?.destination !== undefined) {
      return request.destination;
    }
    if (screen.setupPending) {
      return 'account';
    }
    return settingsColumns ? 'account' : undefined;
  });
  // The request whose mailbox password entry Email Accounts opens, until the person moves on.
  const [repair, setRepair] = useState(request);
  // A later request names its destination; one without keeps the person's place.
  const [followed, setFollowed] = useState(request);
  if (followed !== request) {
    setFollowed(request);
    setRepair(request);
    if (request?.destination !== undefined) {
      setDestination(request.destination);
      trustedDevice.forget();
      addMailbox.close();
      connectionColor.close();
    }
  }
  const [editing, setEditing] = useState<SettingsDestination>();
  const navigate = (next: typeof destination) => {
    setRepair(undefined);
    setEditing(undefined);
    trustedDevice.forget();
    addMailbox.close();
    connectionColor.close();
    setDestination(next);
  };
  const { destination: selectedDestination, detail } = pageDetail(
    destination,
    {
      account: trustedDevice.shown,
      mailboxes: addMailbox.shown,
      connections: connectionColor.shown,
    },
    {
      title: t('errorReporting.title'),
      onBack: () => {
        navigate('privacy');
      },
    },
  );
  const { copy, actions, identity } = screen;
  if (snapshot.kind === 'signed-out' || identity === undefined) {
    return null;
  }
  const edit = actions.settings
    ? listEdit(selectedDestination, editing, setEditing)
    : undefined;
  const name = identity.name ?? t('settings.productAccount');
  return (
    <AccountPage onInbox={onInbox}>
      <SettingsWorkspace
        account={name}
        privateSync={snapshot.privateSync === 'ready'}
        destination={selectedDestination}
        onDestination={navigate}
        detail={detail}
        edit={edit}
        navigation={{ onBack, onInbox, disabled: busy }}
        accessory={
          busy ? (
            <ActivityIndicator
              accessibilityLabel={t('registration.connecting')}
            />
          ) : null
        }>
        {failed || actions.signIn.length > 0 ? (
          <SettingsGroup>
            <SettingsBlock>
              {failed ? (
                <AnnouncedAlert
                  style={[styles.text, { color: colors.textPrimary }]}>
                  {t('registration.setupFailed')}
                </AnnouncedAlert>
              ) : null}
              <PushButtonColumn>
                {actions.signIn.map(({ offer, provider, label }) => (
                  <Fragment key={`${offer}-${provider}`}>
                    {button(label, () => store.register(provider))}
                  </Fragment>
                ))}
                {actions.retry
                  ? button(t('common.retry'), store.restore)
                  : null}
              </PushButtonColumn>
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
        <ReadingSettings
          destination={destination}
          profiles={profilesOf(snapshot)}
        />
        {destination === 'appearance' ? (
          <>
            <AppearanceSettings />
            <ListDensitySettings
              // Another Profile drops a choice refused in this one.
              key={settingsProfile(request)}
              profile={settingsProfile(request)}
            />
          </>
        ) : null}
        {destination === 'language' ? (
          <LanguageSelector footer={t('language.deviceDetail')} />
        ) : null}
        <ErrorReportingDestination
          destination={selectedDestination}
          onDestination={navigate}
        />
        {edit === undefined ? null : (
          <EditableList
            destination={selectedDestination}
            editing={edit.editing}
            profiles={profilesOf(snapshot)}
            mailboxes={screen.mailboxes}
            store={store}
            onColor={(connection) => {
              connectionColor.open(connection);
            }}
          />
        )}
        {actions.settings && selectedDestination !== undefined ? (
          <AccountSettings
            assistance={assistance}
            button={button}
            destination={selectedDestination}
            microsoft={microsoft}
            request={repair}
            screen={screen}
            store={store}
            trustedDevice={trustedDevice}
            addMailbox={addMailbox}
          />
        ) : null}
        {destination === 'account' ? (
          <AccountActions
            button={button}
            failure={removalFailure}
            pending={snapshot.removalPending}
            store={store}
          />
        ) : null}
      </SettingsWorkspace>
    </AccountPage>
  );
}

// Below a focused field's caret on iPad: the rest of the field, the gap and the step's large action
// beneath it, such as Unlock with Recovery Key, and a margin above the software keyboard.
const padFieldActionRoom = 96;

// Account setup's groups, and over them a Trusted Device's detail as Settings shows it: in the
// sheet on iPad, pushed on iPhone.
function SetupSurface({
  detail,
  children,
}: {
  readonly detail: SettingsDetail | undefined;
  readonly children: ReactNode;
}) {
  const insets = useSafeAreaInsets();
  const colors = usePalette();
  const [failureRoom, setFailureRoom] = useState(0);
  return settingsColumns ? (
    <View style={[styles.page, { backgroundColor: colors.surfaceContent }]}>
      <View
        style={[
          styles.padBackdrop,
          {
            backgroundColor: colors.scrimTouch,
            paddingTop: insets.top + spacing.xxxl,
          },
        ]}>
        <View style={[styles.padSheet, { boxShadow: colors.menuShadow }]}>
          <Glass cornerRadius={radius.ipadSheet} />
          <KeyboardAwareScrollView
            style={styles.padSheetScroll}
            contentContainerStyle={styles.padSheetContent}
            keyboardShouldPersistTaps="handled"
            // A focused field keeps the step's action beneath it above the software keyboard, with a
            // Recovery Key failure between them; a new offset scrolls the field again (#2743).
            bottomOffset={padFieldActionRoom + failureRoom}>
            <View
              style={[
                styles.padSheetGroups,
                detail !== undefined && styles.covered,
              ]}>
              <RecoveryFailureRoom value={setFailureRoom}>
                {children}
              </RecoveryFailureRoom>
            </View>
            {detail === undefined ? null : (
              <ArrowKeys
                contentStyle={styles.padSheetDetail}
                onBack={() => {
                  detail.onBack();
                }}>
                <View style={styles.accountHeading}>
                  <DetailBack
                    onBack={() => {
                      detail.onBack();
                    }}
                  />
                  <Text
                    accessibilityRole="header"
                    style={[
                      styles.padTitle,
                      styles.grow,
                      { color: colors.textPrimary },
                    ]}>
                    {detail.title}
                  </Text>
                </View>
                {detail.content}
              </ArrowKeys>
            )}
          </KeyboardAwareScrollView>
        </View>
      </View>
    </View>
  ) : (
    <ScreenStack style={styles.page}>
      <ScreenStackItem
        screenId="setup"
        activityState={2}
        freezeOnBlur={false}
        headerConfig={{ hidden: true }}>
        <ScrollView
          accessibilityElementsHidden={detail !== undefined}
          importantForAccessibility={
            detail === undefined ? 'auto' : 'no-hide-descendants'
          }
          contentContainerStyle={[
            styles.scroll,
            {
              paddingLeft: insets.left + spacing.xxl,
              paddingRight: insets.right + spacing.xxl,
              paddingTop: insets.top + 62,
              paddingBottom: insets.bottom + 26,
            },
          ]}
          style={[styles.page, { backgroundColor: colors.surfaceContent }]}>
          <View style={[styles.content, { gap: 10 }]}>{children}</View>
        </ScrollView>
      </ScreenStackItem>
      {detail === undefined ? null : (
        <ScreenStackItem
          screenId={detail.id}
          testID={`${detail.id}-detail`}
          activityState={2}
          headerConfig={{
            title: barTitle(detail),
            backgroundColor: colors.surfaceContent,
            color: colors.textPrimary,
            titleColor: colors.textPrimary,
            hideShadow: true,
            backButtonDisplayMode: 'minimal',
          }}
          gestureEnabled
          onDismissed={() => {
            detail.onBack();
          }}
          style={{ backgroundColor: colors.surfaceContent }}>
          <DetailContent detail={detail} />
        </ScreenStackItem>
      )}
    </ScreenStack>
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
  const trustedDevice = useTrustedDeviceDetail({
    approves,
    button: groupButton,
    store,
  });
  const addMailbox = useAddMailboxDetail({
    store,
    button: groupButton,
    microsoft,
  });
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
  const text = [styles.text, settingsColumns && styles.padSheetText];
  const content = (
    <>
      <Text
        accessibilityRole="header"
        style={[
          settingsColumns ? styles.padSheetTitle : styles.title,
          { color: colors.textPrimary },
        ]}>
        {copy.title}
      </Text>
      {organizationApproval ? (
        <Notice
          icon="building.2"
          iconColor={colors.statusWarning}
          message={copy.description}
        />
      ) : (
        <Text style={[text, { color: colors.textSecondary }]}>
          {copy.description}
        </Text>
      )}
      {copy.account === undefined ? null : (
        <Text style={[text, { color: colors.textSecondary }]}>
          {copy.account}
        </Text>
      )}
      {busy ? (
        <ActivityIndicator accessibilityLabel={t('registration.connecting')} />
      ) : null}
      {failed ? (
        <AnnouncedAlert style={[text, { color: colors.textPrimary }]}>
          {t('registration.setupFailed')}
        </AnnouncedAlert>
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
            addMailbox={addMailbox}
          />
        </>
      ) : null}
      <AccountActions
        button={groupButton}
        failure={removalFailure}
        pending={snapshot.removalPending}
        store={store}
      />
    </>
  );
  return (
    <SetupSurface
      detail={
        actions.settings ? (trustedDevice.shown ?? addMailbox.shown) : undefined
      }>
      {content}
    </SetupSurface>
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
