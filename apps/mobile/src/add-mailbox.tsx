import type { ImapProvider } from '@private-email/mail-core/imap-setup';
import type { Registration } from '@private-email/mail-core/registration';

import { BottomSheet, Group, Host, RNHostView } from '@expo/ui/swift-ui';
import {
  presentationBackground,
  presentationSizing,
} from '@expo/ui/swift-ui/modifiers';
import {
  ipadListScale,
  spacing,
  typography,
} from '@private-email/mail-core/theme';
import { useState, useSyncExternalStore } from 'react';
import {
  ScrollView,
  StyleSheet,
  Text,
  useWindowDimensions,
  View,
} from 'react-native';

import type { SettingsButton, SettingsDetail } from './settings.tsx';

import { ImapForm } from './imap-setup.tsx';
import { useLocalization } from './localization.ts';
import { ProviderList, ProviderRow } from './onboarding.tsx';
import { PushButtonRow, settingsColumns } from './settings.tsx';
import { textStyles, useAppearance, usePalette } from './theme.ts';

// The Add a Mailbox frames' providers. Other IMAP Account also covers Fastmail.
const choices = [
  { key: 'gmail', symbol: 'envelope' },
  { key: 'icloud', symbol: 'icloud' },
  { key: 'microsoft', symbol: 'building.2' },
  { key: 'other', symbol: 'at' },
] as const;
type Choice = (typeof choices)[number]['key'];

// What the window keeps around the sheet: the status bar and the fitted sheet's own insets.
const windowMargin = 2 * spacing.xxxl;

const styles = StyleSheet.create({
  // iPhone's page sets its heading 150pt and its rows 24pt from the screen's edges.
  page: { gap: 10, paddingHorizontal: spacing.l - spacing.s, paddingTop: 26 },
  heading: { ...textStyles.largeTitle },
  description: { ...textStyles.body },
  providers: { marginTop: 18 },
  // iPad's 575pt sheet: 32pt inside, which the fitted sheet's own 10pt reaches above and below.
  sheet: {
    gap: 18,
    paddingHorizontal: 32,
    paddingTop: 22,
    paddingBottom: 19,
  },
  // The title, subtitle and list scroll when larger text outgrows the window, keeping the actions
  // in view.
  list: { flexGrow: 0, flexShrink: 1 },
  // The frames put the providers 19pt below the subtitle.
  listContent: { gap: 19 },
  title: { ...typography.ipadList.title2 },
  subtitle: { ...typography.ipadList.body },
  actions: {
    flexDirection: 'row',
    justifyContent: 'flex-end',
    alignSelf: 'flex-end',
    gap: spacing.s * ipadListScale,
  },
});

// Gmail lets the person choose the Google account, and Microsoft signs in; both in the browser.
const authorize = (store: Registration, choice: 'gmail' | 'microsoft') =>
  choice === 'gmail'
    ? store.addMailbox('gmail', true)
    : store.addMailbox('microsoft-graph');

function Providers({
  microsoft,
  busy,
  selected,
  onChoose,
}: {
  // Whether this build offers Microsoft mail.
  readonly microsoft: boolean;
  readonly busy: boolean;
  // iPad's chosen row, which Continue connects; iPhone's rows act at once.
  readonly selected?: Choice;
  readonly onChoose: (choice: Choice) => void;
}) {
  const { t } = useLocalization();
  const rows = choices.filter(({ key }) => microsoft || key !== 'microsoft');
  // The frames' details: Other IMAP Account's is shorter than the Mac's, and iPad's names
  // Microsoft's accounts.
  const device = settingsColumns ? ('ipad' as const) : ('iphone' as const);
  return (
    <ProviderList>
      {rows.map(({ key, symbol }, index) => (
        <ProviderRow
          key={key}
          detail={
            key === 'other' || key === 'microsoft'
              ? t(`onboarding.providers.${key}.detail`, { context: device })
              : t(`onboarding.providers.${key}.detail`)
          }
          disabled={busy}
          last={index === rows.length - 1}
          name={t(`onboarding.providers.${key}.name`)}
          onPress={() => {
            onChoose(key);
          }}
          {...(selected === undefined ? {} : { selected: selected === key })}
          symbol={symbol}
        />
      ))}
    </ProviderList>
  );
}

// iPhone's pushed Add a Mailbox page; an IMAP provider's form takes its place.
function AddMailboxPage({
  store,
  button,
  microsoft,
  onClose,
}: {
  readonly store: Registration;
  readonly button: SettingsButton;
  readonly microsoft: boolean;
  readonly onClose: () => void;
}) {
  const { t } = useLocalization();
  const colors = usePalette();
  const { busy } = useSyncExternalStore(store.subscribe, store.getSnapshot);
  const [imap, setImap] = useState<ImapProvider>();
  const choose = async (choice: Choice) => {
    if (choice === 'icloud' || choice === 'other') {
      setImap(choice);
      return;
    }
    await authorize(store, choice);
    onClose();
  };
  if (imap !== undefined) {
    return (
      <ImapForm
        button={button}
        onCancel={() => {
          setImap(undefined);
        }}
        onConnected={onClose}
        provider={imap}
        repair={undefined}
        settings
        store={store}
      />
    );
  }
  return (
    <View style={styles.page}>
      <Text
        accessibilityRole="header"
        style={[styles.heading, { color: colors.textPrimary }]}>
        {t('mailboxes.addTitle')}
      </Text>
      <Text style={[styles.description, { color: colors.textSecondary }]}>
        {t('mailboxes.addDescription', { profile: t('profiles.primary') })}
      </Text>
      <View style={styles.providers}>
        <Providers
          busy={busy}
          microsoft={microsoft}
          onChoose={(choice) => {
            void choose(choice);
          }}
        />
      </View>
    </View>
  );
}

// Add a Mailbox on iPhone, the page Settings pushes over Email Accounts. A new mailbox joins the
// Default Profile.
export type AddMailboxDetail = Readonly<{
  open: () => void;
  close: () => void;
  shown: SettingsDetail | undefined;
}>;

export function useAddMailboxDetail({
  store,
  button,
  microsoft,
}: {
  readonly store: Registration;
  readonly button: SettingsButton;
  readonly microsoft: boolean;
}): AddMailboxDetail {
  const { t } = useLocalization();
  const [open, setOpen] = useState(false);
  const close = () => {
    setOpen(false);
  };
  return {
    open: () => {
      setOpen(true);
    },
    close,
    shown: open
      ? {
          id: 'add-mailbox',
          title: t('mailboxes.addTitle'),
          heading: true,
          backOnly: true,
          onBack: close,
          content: (
            <AddMailboxPage
              button={button}
              microsoft={microsoft}
              onClose={close}
              store={store}
            />
          ),
        }
      : undefined,
  };
}

// iPad's centred Add a Mailbox sheet: the chosen provider, then Continue. Gmail and Microsoft sign
// in from the sheet; an IMAP provider's form opens in Email Accounts. Each opening starts at Gmail.
export function AddMailboxSheet({
  open,
  store,
  button,
  microsoft,
  onClose,
  onImap,
}: {
  readonly open: boolean;
  readonly store: Registration;
  readonly button: SettingsButton;
  readonly microsoft: boolean;
  readonly onClose: () => void;
  readonly onImap: (provider: ImapProvider) => void;
}) {
  const { t } = useLocalization();
  const colors = usePalette();
  const appearance = useAppearance();
  const window = useWindowDimensions();
  const { busy } = useSyncExternalStore(store.subscribe, store.getSnapshot);
  const [choice, setChoice] = useState<Choice>('gmail');
  const [wasOpen, setWasOpen] = useState(open);
  if (open !== wasOpen) {
    setWasOpen(open);
    if (open) {
      setChoice('gmail');
    }
  }
  const cancel = t('common.cancel');
  const proceed = t('mailboxes.continue');
  return (
    <Host matchContents>
      <BottomSheet
        isPresented={open}
        onIsPresentedChange={(presented) => {
          if (!presented) {
            onClose();
          }
        }}>
        <Group
          modifiers={[
            presentationSizing('fitted'),
            // As the other centred sheets, Dark draws the glass panel surface.
            ...(appearance === 'dark'
              ? [presentationBackground(colors.surfacePanel)]
              : []),
          ]}>
          <RNHostView matchContents>
            <View
              testID="add-mailbox"
              style={[
                styles.sheet,
                // The frames' 575pt, narrower in a narrow window; never taller than the window.
                {
                  width: Math.min(575, window.width - 2 * spacing.l),
                  maxHeight: window.height - windowMargin,
                },
              ]}>
              <ScrollView
                style={styles.list}
                contentContainerStyle={styles.listContent}>
                <Text
                  accessibilityRole="header"
                  style={[styles.title, { color: colors.textPrimary }]}>
                  {t('mailboxes.addTo', { profile: t('profiles.primary') })}
                </Text>
                <Text
                  style={[styles.subtitle, { color: colors.textSecondary }]}>
                  {t('mailboxes.addChoose')}
                </Text>
                <Providers
                  busy={busy}
                  microsoft={microsoft}
                  onChoose={setChoice}
                  selected={choice}
                />
              </ScrollView>
              <PushButtonRow
                style={styles.actions}
                buttons={`${cancel} ${proceed}`}>
                {button(cancel, async () => {
                  onClose();
                })}
                {button(
                  proceed,
                  async () => {
                    if (choice === 'icloud' || choice === 'other') {
                      onClose();
                      onImap(choice);
                      return;
                    }
                    await authorize(store, choice);
                    onClose();
                  },
                  { prominent: true },
                )}
              </PushButtonRow>
            </View>
          </RNHostView>
        </Group>
      </BottomSheet>
    </Host>
  );
}
