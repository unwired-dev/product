import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';

import type { Registration } from './registration.ts';

import { MailViewSchema } from './profile-windows.ts';
import { createSyncedItems } from './synced-items.ts';

const NotBlank = Schema.String.check(
  Schema.makeFilter((text) => text.trim() !== ''),
);

// A Saved Search: its identifier, the Mail Profile that owns it, its name, its query as typed and
// the view it searches. The All Inboxes view searches every mailbox of the Profile.
const SavedSearchSchema = Schema.Struct({
  id: Schema.NonEmptyString,
  profile: Schema.NonEmptyString,
  name: NotBlank,
  query: NotBlank,
  view: MailViewSchema,
  // A conflict copy keeps this device's edit of a Saved Search another device changed first.
  conflict: Schema.optionalKey(Schema.Literal(true)),
});
export type SavedSearch = typeof SavedSearchSchema.Type;

// A field this model does not know fails rather than being dropped, so a view naming one never
// widens to All Inboxes.
const strict = { onExcessProperty: 'error' } as const;
const decodeSavedSearch = Schema.decodeUnknownOption(SavedSearchSchema);

// The signed-in Product Account's Saved Searches on this device: one document native code keeps
// encrypted for the account that wrote it, like its Mail Templates. Every call rejects with
// 'locked' while the device is locked.
export interface NativeSavedSearches {
  // Resolves `{ owner, revision, document }`; `document` is null when the account has none.
  readonly openSavedSearches: () => Promise<unknown>;
  // Replaces the document only from `expectedRevision` and resolves `{ owner, revision }`.
  readonly commitSavedSearches: (
    owner: string,
    expectedRevision: number,
    document: string,
  ) => Promise<unknown>;
}

// The account's Saved Searches in Private Sync, one record per Saved Search. Native code seals each
// record to the account and an opaque identifier derived from the search's, so Convex holds only
// ciphertext. Every call rejects with 'unavailable' while this device holds no keys or Product
// Sign-In session.
export interface NativeSavedSearchSync {
  // Resolves `{ owner, records: [{ id, version, updatedAt, search }], unreadable }`, `search` being
  // the JSON the record seals. `unreadable` names the searches of `known` whose record exists but
  // does not open here.
  readonly pullSavedSearches: (
    owner: string,
    known: readonly string[],
  ) => Promise<unknown>;
  // Writes Saved Search `id`'s record, sealing `search` (the search or its removal, as JSON), only
  // while it is still at `expectedUpdatedAt` (absent: while there is none). Resolves
  // `{ owner, committed, updatedAt? }`.
  readonly pushSavedSearch: (
    owner: string,
    record: Readonly<{
      id: string;
      version: number;
      search: string | null;
      expectedUpdatedAt?: number;
    }>,
  ) => Promise<unknown>;
}

// Each Mail Profile's Saved Searches, stored on this device without network access. With `sync`,
// they also synchronize through Private Sync: after each change and on `synchronize`.
export function createSavedSearches(
  storage: NativeSavedSearches,
  registration: Pick<Registration, 'getSnapshot'>,
  sync?: Readonly<{
    native: NativeSavedSearchSync;
    // Called when native code purged the account because this device was removed.
    removed?: () => void;
    // Adopts a key epoch another device's removal moved the account to.
    adoptKeyRotation?: () => Promise<unknown>;
  }>,
) {
  const items = createSyncedItems(
    {
      what: 'Saved Search',
      item: SavedSearchSchema,
      keys: { items: 'searches', item: 'search' },
      parseOptions: strict,
      storage: {
        open: () => storage.openSavedSearches(),
        commit: (owner, expectedRevision, document) =>
          storage.commitSavedSearches(owner, expectedRevision, document),
      },
    },
    registration,
    sync === undefined
      ? undefined
      : {
          ...sync,
          native: {
            pull: (owner, known) => sync.native.pullSavedSearches(owner, known),
            push: (owner, { content, ...record }) =>
              sync.native.pushSavedSearch(owner, {
                ...record,
                search: content,
              }),
          },
        },
  );
  return {
    // `profile`'s Saved Searches, each saying whether it has a change Private Sync does not hold
    // yet, or undefined while storage cannot read them.
    searches: items.items,
    // Adds a Saved Search to `profile`, or replaces its Saved Search with the same id. Resolves whether storage holds it; a blank name or query, or an id native code
    // could not publish, is never stored. A Saved Search as `searches` lists it saves as it is.
    save: (
      profile: string,
      {
        pending: _pending,
        ...search
      }: Omit<SavedSearch, 'profile'> & Readonly<{ pending?: boolean }>,
    ) =>
      Option.match(decodeSavedSearch({ ...search, profile }, strict), {
        onNone: () => Promise.resolve(false),
        onSome: (saved) => items.save(saved),
      }),
    // Renames `profile`'s Saved Search `id`. Resolves whether storage holds the new name; a blank
    // name, or a Saved Search removed meanwhile, is never stored.
    rename: (profile: string, id: string, name: string) =>
      name.trim() === ''
        ? Promise.resolve(false)
        : items.update(profile, id, (search) => ({ ...search, name })),
    // Removes `profile`'s Saved Search `id`, given `shown`, only while it is still the version shown,
    // so a removal never takes a version another device wrote meanwhile. Resolves whether storage
    // no longer holds it.
    remove: (profile: string, id: string, shown?: SavedSearch) =>
      items.remove(
        profile,
        id,
        (current) =>
          shown === undefined ||
          current === undefined ||
          (current.name === shown.name &&
            current.query === shown.query &&
            JSON.stringify(current.view) === JSON.stringify(shown.view)),
      ),
    // Merges Private Sync into this device's Saved Searches and publishes this device's changes;
    // resolves once no pass is running.
    synchronize: items.synchronize,
  };
}

type SavedSearchStore = Pick<
  ReturnType<typeof createSavedSearches>,
  'searches' | 'save' | 'rename' | 'remove' | 'synchronize'
>;

// A Saved Search store that tells every window when a change through it ends, so each reads its
// Profile's Saved Searches again.
export function watchedSavedSearches(store: SavedSearchStore) {
  const listeners = new Set<() => void>();
  // Resolves whether storage made the change, and tells the listeners either way.
  const changed = async (change: () => Promise<boolean>) => {
    let done = false;
    try {
      done = await change();
    } catch {
      // A storage call that rejects made no change.
    }
    for (const listener of listeners) {
      listener();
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
    remove: (profile: string, id: string, shown?: SavedSearch) =>
      changed(() => store.remove(profile, id, shown)),
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
  };
}
