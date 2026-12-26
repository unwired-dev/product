import type { MarkRead } from '@private-email/mail-core/inbox-preferences';
import type { MailProfile } from '@private-email/mail-core/registration';

import { defaultProfile } from '@private-email/mail-core/registration';
import { createContext, use, useEffect, useSyncExternalStore } from 'react';

import { useLocalization } from './localization.ts';
import { readingPreferences } from './registration.ts';
import {
  PopUpChoice,
  settingsColumns,
  SettingsGroup,
  SettingsRow,
  useSavedChoice,
} from './settings.tsx';

// Each Mail Profile's reading preferences, which tests replace.
export const ReadingPreferencesContext = createContext(readingPreferences);
const choices: readonly MarkRead[] = [
  'immediately',
  'afterTwoSeconds',
  'manually',
];

// When opening a message of `profile` marks it read, which its other Trusted Devices share;
// undefined until the choice is read.
export function useMarkRead(profile: string) {
  const store = use(ReadingPreferencesContext);
  const choice = useSyncExternalStore(store.subscribe, () =>
    store.markRead(profile),
  );
  useEffect(() => {
    if (choice === undefined) {
      void store.load();
    }
  }, [choice, store]);
  return choice;
}

// Settings › Reading › Mark as Read: one pop-up per Mail Profile, the Primary Profile first.
export function MarkReadSettings({
  profiles,
}: {
  // The Mail Profiles besides the Default Profile.
  readonly profiles: readonly MailProfile[];
}) {
  const { t } = useLocalization();
  const store = use(ReadingPreferencesContext);
  const all = [
    { id: defaultProfile, name: t('profiles.primary') },
    ...profiles,
  ];
  const waiting = useSyncExternalStore(store.subscribe, () =>
    all.some(({ id }) => store.waiting(id)),
  );
  const footer = t('markRead.footer');
  return (
    <SettingsGroup
      title={t('message.markRead')}
      footer={waiting ? `${footer} ${t('markRead.waiting')}` : footer}>
      {all.map(({ id, name }) => (
        <ProfileChoice
          key={id}
          profile={id}
          name={name}
        />
      ))}
    </SettingsGroup>
  );
}

// One Mail Profile's Mark as Read pop-up, each choice with the line that explains it. A refused
// choice says so below its own pop-up, so saving another Profile's does not clear it.
function ProfileChoice({
  profile,
  name,
}: {
  readonly profile: string;
  readonly name: string;
}) {
  const { t } = useLocalization();
  const store = use(ReadingPreferencesContext);
  const selected = useMarkRead(profile) ?? 'immediately';
  const { save, unsaved } = useSavedChoice();
  return (
    <>
      <SettingsRow title={name}>
        <PopUpChoice
          label={t('markRead.profile', { name })}
          selected={selected}
          choices={choices}
          // iPhone's menu titles its choices in title case.
          title={(choice) =>
            choice === 'afterTwoSeconds' && !settingsColumns
              ? t('markRead.afterTwoSeconds', { context: 'iphone' })
              : t(`markRead.${choice}`)
          }
          subtitle={(choice) => t(`markRead.${choice}Detail`)}
          onChoose={(choice) => {
            void save(() => store.setMarkRead(profile, choice));
          }}
        />
      </SettingsRow>
      {unsaved}
    </>
  );
}
