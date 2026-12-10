import type { Translate } from '@private-email/localization';
import type {
  MailboxConnection,
  ProfileColor,
  Registration,
  RegistrationScreen,
} from '@private-email/mail-core/registration';

import { profileMailboxes } from '@private-email/mail-core/mailboxes';
import { profileName } from '@private-email/mail-core/profile-windows';
import {
  defaultProfile,
  profilesOf,
} from '@private-email/mail-core/registration';
import { spacing } from '@private-email/mail-core/theme';
import { useState, useSyncExternalStore } from 'react';
import { StyleSheet, Text } from 'react-native';

import type { SettingsDestination } from './settings.tsx';

import { PopUp } from './composer-controls.tsx';
import { Toast } from './design.tsx';
import { useLocalization } from './localization.ts';
import { SettingsGroup, SettingsRow } from './settings.tsx';
import { textStyles, useConnectionPalette } from './theme.ts';

const styles = StyleSheet.create({
  // The dot sits a space before the pop-up's color name, as in the frames, over the
  // pop-up's own leading inset.
  dot: { ...textStyles.body, marginRight: -(spacing.xs + spacing.s) },
});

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

// Settings › Accounts: each Mail Profile's connections in their order, each with its Color.
export function ConnectionColors({
  destination,
  screen: { actions, mailboxes },
  store,
  choose,
}: ReturnType<typeof useConnectionColors> & {
  readonly destination: SettingsDestination;
  readonly screen: RegistrationScreen;
  readonly store: Registration;
}) {
  const { t } = useLocalization();
  const fills = useConnectionPalette();
  const { busy, snapshot } = useSyncExternalStore(
    store.subscribe,
    store.getSnapshot,
  );
  if (destination !== 'connections' || !actions.settings) {
    return null;
  }
  const profiles = profilesOf(snapshot);
  const owners = [defaultProfile, ...profiles.map(({ id }) => id)].filter(
    (profile) => profileMailboxes(mailboxes, profile).length > 0,
  );
  return owners.map((profile, index) => (
    <SettingsGroup
      key={profile}
      title={profileName(t, profile, profiles)}
      // As the frames draw it: a hairline above each row but the Profile's last.
      firstSeparator
      footer={
        index === owners.length - 1 ? t('connectionColors.footer') : undefined
      }>
      {profileMailboxes(mailboxes, profile).map((mailbox, row, rows) => {
        const provider = t(`mailProviders.${mailbox.provider}`);
        return (
          <SettingsRow
            key={mailbox.id}
            separated={row < rows.length - 1}
            mark={<Dot color={mailbox.color} />}
            title={provider}
            subtitle={mailbox.address}
            subtitleTone="detail"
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
                    choose(mailbox.id, color);
                  }
                },
              }))}
            />
          </SettingsRow>
        );
      })}
    </SettingsGroup>
  ));
}
