import type {
  NativeAssistance,
  NativePrivateCloud,
} from '@private-email/mail-core/assistance';
import type { MailProfile } from '@private-email/mail-core/registration';
import type { NativeTranslation } from '@private-email/mail-core/translation';
import type { ReactNode } from 'react';

import {
  createAssistanceAvailability,
  createPrivateCloudReadiness,
} from '@private-email/mail-core/assistance';
import {
  createMailAssistanceEnablement,
  mailAssistanceEnabled,
  privateCloudEnabled,
} from '@private-email/mail-core/assistance-enablement';
import { defaultProfile } from '@private-email/mail-core/registration';
import { spacing } from '@private-email/mail-core/theme';
import {
  createContext,
  use,
  useLayoutEffect,
  useMemo,
  useRef,
  useSyncExternalStore,
} from 'react';
import {
  ActivityIndicator,
  Alert,
  Platform,
  StyleSheet,
  Switch,
  View,
} from 'react-native';

import type { SettingsButton } from './settings.tsx';

import { Action } from './action.tsx';
import { OnDeviceMarker } from './design.tsx';
import { useLocalization } from './localization.ts';
import {
  MailAssistanceContext,
  MailAssistanceProfileContext,
  useMailAssistanceLifetime,
} from './mail-assistance-lifetime.ts';
import { AssistanceContext, nativePrivateCloud } from './message-summary.tsx';
import { native } from './registration.ts';
import {
  settingsColumns,
  SettingsBlock,
  SettingsGroup,
  SettingsRow,
} from './settings.tsx';
import { usePalette } from './theme.ts';
import { TranslationContext } from './translation.tsx';

export { MailAssistanceContext } from './mail-assistance-lifetime.ts';

const styles = StyleSheet.create({
  // On iPhone an action's 44pt target reaches into its row's padding, as a pop-up's does.
  action: { marginVertical: settingsColumns ? 0 : -spacing.m },
});

// fallow-ignore-start code-duplication -- The Mac keeps the same Mail Assistance consent plumbing: the apps share no UI package.
// This device's Mail Assistance Enablement.
export const mailAssistance = createMailAssistanceEnablement({
  mailAssistance: () => native().mailAssistance(),
  setMailAssistance: (owner, profiles, privateCloud) =>
    native().setMailAssistance(owner, profiles, privateCloud),
});

const noSubscription = () => () => undefined;

const MailAssistanceEnginesContext = createContext<
  | Readonly<{
      account: string | undefined;
      assistance: NativeAssistance;
      translation: NativeTranslation;
    }>
  | undefined
>(undefined);

function useEnabled(account: string | undefined, profile: string) {
  const store = use(MailAssistanceContext);
  const enablement = useSyncExternalStore(
    store?.subscribe ?? noSubscription,
    () => store?.getSnapshot(),
  );
  return mailAssistanceEnabled(enablement, account, profile);
}

// The retained native engines. Nothing at this level runs Mail Assistance: readers and Drafts
// enable them with their own Profile's consent.
export function MailAssistanceGate({
  account,
  assistance,
  translation,
  children,
}: {
  readonly account: string | undefined;
  readonly assistance: NativeAssistance;
  readonly translation: NativeTranslation;
  readonly children: ReactNode;
}) {
  const engines = useMemo(
    () => ({ account, assistance, translation }),
    [account, assistance, translation],
  );
  return (
    <MailAssistanceEnginesContext value={engines}>
      {children}
    </MailAssistanceEnginesContext>
  );
}

// A reader's window Profile or a Draft's owning Profile applies its own consent; a Draft whose
// sender has no mailbox has no Profile and so no assistance.
export function ProfileMailAssistanceGate({
  profile,
  children,
}: {
  readonly profile: string | undefined;
  readonly children: ReactNode;
}) {
  const engines = use(MailAssistanceEnginesContext);
  const enabled =
    useEnabled(engines?.account, profile ?? defaultProfile) &&
    profile !== undefined;
  // Preview readers without a Product Account keep their supplied synthetic engines.
  if (engines === undefined) {
    return children;
  }
  return (
    <MailAssistanceProfileContext value={profile ?? defaultProfile}>
      <AssistanceContext value={enabled ? engines.assistance : undefined}>
        <TranslationContext value={enabled ? engines.translation : undefined}>
          {children}
        </TranslationContext>
      </AssistanceContext>
    </MailAssistanceProfileContext>
  );
}

// fallow-ignore-end code-duplication
const device = Platform.OS === 'ios' && Platform.isPad ? 'ipad' : 'iphone';

// The account page's opt-in for this device: one switch for each Mail Profile, as each Profile
// gives its own consent, and then each Profile's separate Private Cloud choice.
export function MailAssistanceSettings({
  account,
  assistance,
  button,
  privateCloud = nativePrivateCloud,
  profiles,
}: {
  readonly account: string;
  readonly assistance: NativeAssistance;
  readonly button: SettingsButton;
  readonly privateCloud?: NativePrivateCloud;
  // The Mail Profiles besides the Default Profile.
  readonly profiles: readonly MailProfile[];
}) {
  const { t } = useLocalization();
  const store = use(MailAssistanceContext);
  const enablement = useSyncExternalStore(
    store?.subscribe ?? noSubscription,
    () => store?.getSnapshot(),
  );
  const saveState = useSyncExternalStore(
    store?.subscribe ?? noSubscription,
    () => store?.getSaveState() ?? 'idle',
  );
  if (store === undefined || enablement?.owner !== account) {
    return null;
  }
  // Availability is checked while any Profile has opted in, within that Profile's consent.
  const enabled = [defaultProfile, ...profiles.map(({ id }) => id)].find(
    (profile) => mailAssistanceEnabled(enablement, account, profile),
  );
  return (
    <>
      <SettingsGroup
        title={t('mailAssistance.title')}
        accessory={<OnDeviceMarker label={t('settings.onDevice')} />}
        footer={t('mailAssistance.description')}>
        <ProfileSwitch
          account={account}
          label={t('mailAssistance.title')}
          profile={defaultProfile}
          saveState={saveState}
          title={t('mailAssistance.title')}
        />
        {profiles.map(({ id, name }) => (
          <ProfileSwitch
            key={id}
            account={account}
            label={t('mailAssistance.profile', { name })}
            profile={id}
            saveState={saveState}
            title={name}
          />
        ))}
        {saveState === 'failed' ? (
          <SettingsBlock>
            {button(t('mailAssistance.retrySave'), () =>
              store.retrySave(account),
            )}
          </SettingsBlock>
        ) : null}
        {enabled === undefined ? null : (
          <MailAssistanceProfileContext
            key={enabled}
            value={enabled}>
            <AssistanceAvailability
              key={account}
              account={account}
              assistance={assistance}
            />
          </MailAssistanceProfileContext>
        )}
      </SettingsGroup>
      <SettingsGroup
        title={t('privateCloud.title')}
        footer={t('privateCloud.footer', {
          device: t('privateCloud.device', { context: device }),
        })}>
        {[{ id: defaultProfile, name: t('profiles.primary') }, ...profiles].map(
          ({ id, name }) => (
            <MailAssistanceProfileContext
              key={id}
              value={id}>
              <PrivateCloudChoice
                key={account}
                account={account}
                name={name}
                privateCloud={privateCloud}
                saveState={saveState}
                titled={id !== defaultProfile}
              />
            </MailAssistanceProfileContext>
          ),
        )}
      </SettingsGroup>
    </>
  );
}

// One Mail Profile's Private Cloud consent, confirmed before it turns on, and its explicit
// readiness check. Neither opening Settings nor turning it on checks or generates anything.
function PrivateCloudChoice({
  account,
  name,
  privateCloud,
  saveState,
  titled,
}: {
  readonly account: string;
  readonly name: string;
  readonly privateCloud: NativePrivateCloud;
  readonly saveState: 'idle' | 'saving' | 'failed';
  // The Default Profile's switch carries the section's own title.
  readonly titled: boolean;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const store = use(MailAssistanceContext);
  const profile = use(MailAssistanceProfileContext);
  const assisted = useEnabled(account, profile);
  const enablement = useSyncExternalStore(
    store?.subscribe ?? noSubscription,
    () => store?.getSnapshot(),
  );
  const enabled = privateCloudEnabled(enablement, account, profile);
  const committed = useRef<typeof store>(undefined);
  useLayoutEffect(() => {
    committed.current = store;
    return () => {
      committed.current = undefined;
    };
  }, [store]);
  const failed = store?.getFailedSave();
  // Turning it on failed: it stays off, without the switch claiming otherwise.
  const unsaved =
    saveState === 'failed' &&
    failed?.choice === 'privateCloud' &&
    failed.enabled &&
    failed.profile === profile;
  const named = {
    profile: name,
    device: t('privateCloud.device', { context: device }),
  };
  if (store === undefined) {
    return null;
  }
  const subtitle = () => {
    if (!assisted) {
      return t('privateCloud.needsAssistance');
    }
    if (unsaved) {
      return t('privateCloud.saveFailed');
    }
    if (saveState === 'saving') {
      return t('mailAssistance.saving');
    }
    return t(enabled ? 'privateCloud.on' : 'privateCloud.off', named);
  };
  const turnOn = () => {
    Alert.alert(
      t('privateCloud.confirmTitle', named),
      t('privateCloud.confirmMessage', named),
      [
        { text: t('common.cancel'), style: 'cancel' },
        {
          text: t('privateCloud.turnOn'),
          onPress: () => {
            if (committed.current === store) {
              void store.setPrivateCloud(account, profile, true);
            }
          },
        },
      ],
    );
  };
  return (
    <>
      <SettingsRow
        title={titled ? name : t('privateCloud.use')}
        subtitle={subtitle()}
        subtitleTone={assisted && unsaved ? 'warning' : undefined}
        disabled={!assisted}>
        <Switch
          accessibilityLabel={
            titled ? t('privateCloud.profile', { name }) : t('privateCloud.use')
          }
          disabled={!assisted}
          onValueChange={(on) => {
            if (on) {
              turnOn();
            } else {
              void store.setPrivateCloud(account, profile, false);
            }
          }}
          trackColor={{ false: colors.fillTrack, true: colors.accentFill }}
          value={enabled}
        />
      </SettingsRow>
      {enabled ? (
        <PrivateCloudReadiness
          account={account}
          named={named}
          privateCloud={privateCloud}
        />
      ) : null}
    </>
  );
}

function PrivateCloudReadiness({
  account,
  named,
  privateCloud,
}: {
  readonly account: string;
  readonly named: Readonly<{ profile: string; device: string }>;
  readonly privateCloud: NativePrivateCloud;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const profile = use(MailAssistanceProfileContext);
  const check = useMemo(
    () => createPrivateCloudReadiness(privateCloud),
    [privateCloud],
  );
  const enabled = useMailAssistanceLifetime(check.discard, privateCloudEnabled);
  const committed = useRef<typeof check>(undefined);
  useLayoutEffect(() => {
    committed.current = check;
    return () => {
      committed.current = undefined;
      check.discard();
    };
  }, [check]);
  const input = JSON.stringify([account, profile]);
  const state = useSyncExternalStore(check.subscribe, () =>
    check.getSnapshot(input),
  );
  const action = t(
    state.kind === 'checked' ? 'privateCloud.checkAgain' : 'privateCloud.check',
  );
  const subtitle =
    state.kind === 'checked'
      ? t(`privateCloud.${state.readiness}`, named)
      : t(
          state.kind === 'checking'
            ? 'privateCloud.checking'
            : 'privateCloud.notChecked',
        );
  return (
    <SettingsRow
      title={t('privateCloud.readiness')}
      subtitle={subtitle}
      subtitleTone={
        state.kind === 'checked' && state.readiness !== 'ready'
          ? 'warning'
          : undefined
      }>
      {state.kind === 'checking' ? (
        <ActivityIndicator
          size="small"
          color={colors.textSecondary}
        />
      ) : (
        <View style={styles.action}>
          <Action
            label={action}
            // Begins with the visible title, so Voice Control finds it by what it shows.
            accessibilityLabel={t('privateCloud.readinessLabel', {
              ...named,
              action,
            })}
            onPress={() => {
              if (committed.current === check && enabled()) {
                void check.start(input);
              }
            }}
          />
        </View>
      )}
    </SettingsRow>
  );
}

// One Mail Profile's switch; the save state is shared by every Profile's choice.
function ProfileSwitch({
  account,
  label,
  profile,
  saveState,
  title,
}: {
  readonly account: string;
  readonly label: string;
  readonly profile: string;
  readonly saveState: 'idle' | 'saving' | 'failed';
  readonly title: string;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  const store = use(MailAssistanceContext);
  const enabled = useEnabled(account, profile);
  if (store === undefined) {
    return null;
  }
  return (
    <SettingsRow
      title={title}
      subtitle={t(
        (
          {
            idle: enabled ? 'mailAssistance.on' : 'mailAssistance.off',
            saving: 'mailAssistance.saving',
            failed: 'mailAssistance.saveFailed',
          } as const
        )[saveState],
      )}>
      <Switch
        accessibilityLabel={label}
        onValueChange={(on) => {
          void store.setEnabled(account, profile, on);
        }}
        trackColor={{ false: colors.fillTrack, true: colors.accentFill }}
        value={enabled}
      />
    </SettingsRow>
  );
}

function AssistanceAvailability({
  account,
  assistance,
}: {
  readonly account: string;
  readonly assistance: NativeAssistance;
}) {
  const { t } = useLocalization();
  const check = useMemo(
    () => createAssistanceAvailability(assistance),
    [assistance],
  );
  const enabled = useMailAssistanceLifetime(check.discard);
  const committed = useRef<typeof check>(undefined);
  useLayoutEffect(() => {
    committed.current = check;
    return () => {
      committed.current = undefined;
      check.discard();
    };
  }, [check]);
  const state = useSyncExternalStore(check.subscribe, () =>
    check.getSnapshot(account),
  );
  const availability = () => {
    if (state.kind === 'idle') {
      return undefined;
    }
    if (state.kind === 'unavailable') {
      return t(
        state.reason === 'model-not-ready'
          ? 'summary.model-not-ready'
          : `mailAssistance.${state.reason}`,
      );
    }
    return t(
      `mailAssistance.${state.kind === 'checking' || state.kind === 'available' ? state.kind : 'checkFailed'}`,
    );
  };
  return (
    <SettingsRow
      title={t('settings.availability')}
      subtitle={availability()}>
      <View style={styles.action}>
        <Action
          label={t('mailAssistance.checkAvailability')}
          onPress={() => {
            if (committed.current === check && enabled()) {
              void check.start(account);
            }
          }}
        />
      </View>
    </SettingsRow>
  );
}
