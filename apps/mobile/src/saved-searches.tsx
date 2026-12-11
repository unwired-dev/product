import type { SavedSearch } from '@private-email/mail-core/saved-searches';

import { watchedSavedSearches } from '@private-email/mail-core/saved-searches';
import { syntheticSavedSearches } from '@private-email/mail-core/synthetic-registration';
import { createContext, use, useEffect, useState } from 'react';
import { Alert, AppState, Platform } from 'react-native';

import { useLocalization } from './localization.ts';
import { useProfile } from './mailbox.tsx';
import { savedSearches } from './registration.ts';

export type { SavedSearch } from '@private-email/mail-core/saved-searches';

const device = Platform.OS === 'ios' && Platform.isPad ? 'ipad' : 'iphone';

export const SavedSearchesContext = createContext(
  watchedSavedSearches(savedSearches),
);

// A registration Mock Mail Session's synthetic Saved Searches, saved once to the first Profile read
// without any.
let seeds = syntheticSavedSearches;

// fallow-ignore-start code-duplication -- The apps share no UI package; the Mac's windows read their Profile's Saved Searches the same way.
// The window's Profile's Saved Searches, read again after each change and after Private Sync, on
// opening and on returning to the app, brings other devices' changes. A read that fails keeps what
// was read last for the Profile.
export function useSavedSearches() {
  const store = use(SavedSearchesContext);
  const profile = useProfile();
  const [read, setRead] = useState<{
    profile: string;
    searches: readonly SavedSearch[];
  }>();
  useEffect(() => {
    let current = true;
    const reading = async () => {
      const searches = await store.searches(profile);
      if (seeds !== undefined && searches?.length === 0) {
        const seeding = seeds;
        seeds = undefined;
        for (const search of seeding) {
          void store.save(profile, search);
        }
      }
      if (current && searches !== undefined) {
        setRead({ profile, searches });
      }
    };
    const synchronized = async () => {
      await store.synchronize();
      await reading();
    };
    void reading();
    void synchronized();
    const stop = store.subscribe(() => {
      void reading();
    });
    const subscription = AppState.addEventListener('change', (state) => {
      if (state === 'active') {
        void synchronized();
      }
    });
    return () => {
      current = false;
      stop();
      subscription.remove();
    };
  }, [store, profile]);
  return read?.profile === profile ? read.searches : [];
}
// fallow-ignore-end code-duplication

// The Saved Search the list searches for, as chosen in Mailboxes, found among the Profile's Saved
// Searches as they are now so a rename reaches the list's heading; deleting it, or another Profile,
// ends it.
export function useOpenedSavedSearch() {
  const searches = useSavedSearches();
  const [opened, setOpened] =
    useState<Readonly<{ id: string; query: string }>>();
  const shown = searches.find((search) => search.id === opened?.id);
  if (opened !== undefined && shown === undefined) {
    setOpened(undefined);
  }
  return {
    searches,
    opened,
    shown,
    open: ({ id, query }: SavedSearch) => {
      setOpened({ id, query });
    },
    end: () => {
      setOpened(undefined);
    },
  };
}

// Says so in an alert when storage refused a change.
function report(done: boolean, title: string, detail: string) {
  if (!done) {
    Alert.alert(title, detail);
  }
}

// Rename…, which asks for the new name with the system text prompt, and Delete Search, each saying
// so in an alert when storage refuses the change.
export function useSavedSearchActions() {
  const store = use(SavedSearchesContext);
  const { t } = useLocalization();
  const rename = (search: SavedSearch) => {
    Alert.prompt(
      t('savedSearches.renameTitle'),
      t('savedSearches.renameDetail', { name: search.name }),
      [
        { text: t('common.cancel'), style: 'cancel' },
        {
          text: t('savedSearches.renameButton'),
          isPreferred: true,
          onPress: (entered?: string) => {
            const name = entered?.trim() ?? '';
            if (name === '') {
              report(
                false,
                t('savedSearches.notRenamed'),
                t('savedSearches.needsName'),
              );
              return;
            }
            void (async () => {
              report(
                await store.rename(search.profile, search.id, name),
                t('savedSearches.notRenamed'),
                t('savedSearches.notRenamedDetail', { context: device }),
              );
            })();
          },
        },
      ],
      'plain-text',
      search.name,
    );
  };
  const remove = async (search: SavedSearch) => {
    report(
      await store.remove(search.profile, search.id, search),
      t('savedSearches.notDeleted'),
      t('savedSearches.notDeletedDetail', { context: device }),
    );
  };
  return { rename, remove };
}
