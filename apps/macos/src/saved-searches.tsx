import type { SavedSearch } from '@private-email/mail-core/saved-searches';
import type { View } from 'react-native';

import { randomId } from '@private-email/mail-core/mail-templates';
import {
  createContext,
  use,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
} from 'react';
import { AppState } from 'react-native';

import { askForText, askInSheet } from './design.tsx';
import { useLocalization } from './localization.ts';
import { useProfile } from './mailbox.tsx';
import { savedSearches } from './registration.ts';

export type { SavedSearch } from '@private-email/mail-core/saved-searches';

type Store = Pick<
  typeof savedSearches,
  'searches' | 'save' | 'rename' | 'remove' | 'synchronize'
>;

// A Saved Search store that tells every window when a change through it ends, and again when the
// Private Sync pass the change starts ends, which can move the change to a conflict copy, so each
// reads its Profile's Saved Searches again.
export function watchedSavedSearches(store: Store) {
  const listeners = new Set<() => void>();
  const tell = () => {
    for (const listener of listeners) {
      listener();
    }
  };
  const synchronized = async () => {
    await store.synchronize();
    tell();
  };
  // Resolves whether storage made the change, and tells the listeners either way.
  const changed = async (change: () => Promise<boolean>) => {
    let done = false;
    try {
      done = await change();
    } catch {
      // A storage call that rejects made no change.
    }
    tell();
    if (done) {
      void synchronized();
    }
    return done;
  };
  return {
    searches: store.searches,
    synchronize: store.synchronize,
    save: (profile: string, search: Omit<SavedSearch, 'profile'>) =>
      changed(() => store.save(profile, search)),
    rename: (profile: string, id: string, name: string) =>
      changed(() => store.rename(profile, id, name)),
    remove: (profile: string, id: string) =>
      changed(() => store.remove(profile, id)),
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
  };
}

export const SavedSearchesContext = createContext(
  watchedSavedSearches(savedSearches),
);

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

// Save Search…, Rename… and Delete Search, each asking in a sheet on `anchor`'s window and saying
// so when storage refuses the change. A sheet still open when the caller unmounts closes.
export function useSavedSearchActions(
  anchor: Readonly<{ current: View | null }>,
) {
  const store = use(SavedSearchesContext);
  const profile = useProfile();
  const { t } = useLocalization();
  const asked = useRef<{ readonly retire: () => void }>(undefined);
  useLayoutEffect(
    () => () => {
      asked.current?.retire();
      asked.current = undefined;
    },
    [],
  );
  const refused = (title: string, detail: string) => {
    asked.current = askInSheet(anchor.current, {
      title,
      detail,
      buttons: [t('common.ok')],
    });
  };
  // The name entered in a sheet, or undefined when it was cancelled or left blank.
  const named = async (
    question: Parameters<typeof askForText>[1],
    notChanged: string,
  ) => {
    asked.current?.retire();
    const naming = askForText(anchor.current, question);
    asked.current = naming;
    const choice = await naming.answer;
    if (choice?.index !== 0 || anchor.current === null) {
      return undefined;
    }
    const name = choice.text.trim();
    if (name === '') {
      refused(notChanged, t('savedSearches.needsName'));
      return undefined;
    }
    return name;
  };
  // Says so when storage refused a change and the asking view is still shown.
  const report = (done: boolean, title: string, detail: string) => {
    if (!done && anchor.current !== null) {
      refused(title, detail);
    }
  };
  const save = async (query: string, view: SavedSearch['view']) => {
    const name = await named(
      {
        title: t('savedSearches.nameTitle'),
        detail: t('savedSearches.nameDetail', { query }),
        buttons: [t('savedSearches.saveButton'), t('common.cancel')],
        field: t('savedSearches.name'),
      },
      t('savedSearches.notSaved'),
    );
    if (name !== undefined) {
      report(
        await store.save(profile, { id: randomId(), name, query, view }),
        t('savedSearches.notSaved'),
        t('savedSearches.notSavedDetail'),
      );
    }
  };
  const rename = async (search: SavedSearch) => {
    const name = await named(
      {
        title: t('savedSearches.renameTitle'),
        detail: t('savedSearches.renameDetail', { name: search.name }),
        buttons: [t('savedSearches.renameButton'), t('common.cancel')],
        field: t('savedSearches.name'),
        text: search.name,
      },
      t('savedSearches.notRenamed'),
    );
    if (name !== undefined) {
      report(
        await store.rename(search.profile, search.id, name),
        t('savedSearches.notRenamed'),
        t('savedSearches.notRenamedDetail'),
      );
    }
  };
  const remove = async (search: SavedSearch) => {
    report(
      await store.remove(search.profile, search.id),
      t('savedSearches.notDeleted'),
      t('savedSearches.notDeletedDetail'),
    );
  };
  return { save, rename, remove };
}
