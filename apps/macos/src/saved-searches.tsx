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
  useSyncExternalStore,
} from 'react';

import { askForText, askInSheet } from './design.tsx';
import { useLocalization } from './localization.ts';
import { useProfile } from './mailbox.tsx';
import { savedSearches } from './registration.ts';

export type { SavedSearch } from '@private-email/mail-core/saved-searches';

type Store = Pick<typeof savedSearches, 'searches' | 'save' | 'remove'>;

// A Saved Search store that tells every window's sidebar when a save or removal through it ends,
// so each reads its Profile's Saved Searches again.
export function watchedSavedSearches(store: Store) {
  let changes = 0;
  const listeners = new Set<() => void>();
  // Resolves whether storage made the change, and tells the listeners either way.
  const changed = async (change: () => Promise<boolean>) => {
    let done = false;
    try {
      done = await change();
    } catch {
      // A storage call that rejects made no change.
    }
    changes += 1;
    for (const listener of listeners) {
      listener();
    }
    return done;
  };
  return {
    searches: store.searches,
    save: (profile: string, search: Omit<SavedSearch, 'profile'>) =>
      changed(() => store.save(profile, search)),
    remove: (profile: string, id: string) =>
      changed(() => store.remove(profile, id)),
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
    changes: () => changes,
  };
}

export const SavedSearchesContext = createContext(
  watchedSavedSearches(savedSearches),
);

// The window's Profile's Saved Searches, read again after each change. A read that fails keeps
// what was read last for the Profile.
export function useSavedSearches() {
  const store = use(SavedSearchesContext);
  const profile = useProfile();
  const changes = useSyncExternalStore(store.subscribe, store.changes);
  const [read, setRead] = useState<{
    profile: string;
    changes: number;
    searches: readonly SavedSearch[];
  }>();
  useEffect(() => {
    let current = true;
    const reading = async () => {
      const searches = await store.searches(profile);
      if (current && searches !== undefined) {
        setRead({ profile, changes, searches });
      }
    };
    void reading();
    return () => {
      current = false;
    };
  }, [store, profile, changes]);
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
  // Resolves the Saved Search stored, if any.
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
    if (name === undefined) {
      return undefined;
    }
    const search = { id: randomId(), name, query, view };
    if (await store.save(profile, search)) {
      return { ...search, profile };
    }
    if (anchor.current !== null) {
      refused(t('savedSearches.notSaved'), t('savedSearches.notSavedDetail'));
    }
    return undefined;
  };
  // Resolves the renamed Saved Search, if storage holds it.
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
    if (name === undefined) {
      return undefined;
    }
    const { profile: owner, ...kept } = search;
    if (await store.save(owner, { ...kept, name })) {
      return { ...search, name };
    }
    if (anchor.current !== null) {
      refused(
        t('savedSearches.notRenamed'),
        t('savedSearches.notRenamedDetail'),
      );
    }
    return undefined;
  };
  // Resolves whether storage no longer holds it.
  const remove = async (search: SavedSearch) => {
    const removed = await store.remove(search.profile, search.id);
    if (!removed && anchor.current !== null) {
      refused(
        t('savedSearches.notDeleted'),
        t('savedSearches.notDeletedDetail'),
      );
    }
    return removed;
  };
  return { save, rename, remove };
}
