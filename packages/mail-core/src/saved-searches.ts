import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';
import * as Semaphore from 'effect/Semaphore';

import type { Registration } from './registration.ts';

import { runLogged } from './diagnostics.ts';
import {
  DraftStorageFailure,
  malformed,
  native,
  ownerMismatch,
} from './draft-native.ts';
import { ownerOf } from './drafts.ts';
import { MailViewSchema } from './profile-windows.ts';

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
});
export type SavedSearch = typeof SavedSearchSchema.Type;

const DocumentSchema = Schema.fromJsonString(
  Schema.Struct({ searches: Schema.Array(SavedSearchSchema) }),
);
// A field this model does not know fails rather than being dropped, so a view naming one never
// widens to All Inboxes.
const strict = { onExcessProperty: 'error' } as const;
const decodeSavedSearch = Schema.decodeUnknownOption(SavedSearchSchema);
// An unknown field's name comes from the decrypted document, so it never reaches the log.
const unreadable = (cause: Schema.SchemaError) =>
  new DraftStorageFailure({
    kind: 'failed',
    cause,
    diagnostic: 'invalid Saved Search document',
  });
const OpenedSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  revision: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  document: Schema.NullOr(Schema.String),
});
const CommittedSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  revision: Schema.Int.check(Schema.isGreaterThanOrEqualTo(1)),
});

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

// Locked storage is expected while the device is locked; any other failure is logged.
const report = (
  error: Readonly<Pick<DraftStorageFailure, 'kind' | 'diagnostic'>>,
) =>
  error.kind === 'locked'
    ? Effect.void
    : Effect.logError('Saved Search storage failed:', error.diagnostic);

// Another Profile's Saved Search is never replaced or removed.
const ownedElsewhere = (
  searches: readonly SavedSearch[],
  profile: string,
  id: string,
) => searches.some((search) => search.id === id && search.profile !== profile);

// Each Mail Profile's Saved Searches, stored on this device without network access. They are not
// synchronized yet.
export function createSavedSearches(
  storage: NativeSavedSearches,
  registration: Pick<Registration, 'getSnapshot'>,
) {
  const semaphore = Semaphore.makeUnsafe(1);
  const signedIn = () => ownerOf(registration.getSnapshot().snapshot);
  // The Saved Searches of `account`, the Product Account signed in when the action was called, so
  // an action that waited, or whose read finished, while another account signed in reads and
  // writes nothing of it.
  const opened = (account: string | undefined) =>
    Effect.gen(function* () {
      const { owner, revision, document } = yield* native(
        storage.openSavedSearches,
        OpenedSchema,
      );
      if (owner !== account || signedIn() !== account) {
        return yield* ownerMismatch();
      }
      const { searches } =
        document === null
          ? { searches: [] }
          : yield* Schema.decodeEffect(DocumentSchema)(document, strict).pipe(
              Effect.mapError(unreadable),
            );
      return { owner, revision, searches };
    });

  // Stores what `change` makes of the stored searches. It refuses with undefined, and returning
  // them unchanged writes nothing. Resolves whether storage holds the result.
  const changing = (
    change: (
      searches: readonly SavedSearch[],
    ) => readonly SavedSearch[] | undefined,
  ) => {
    const account = signedIn();
    return runLogged(
      Effect.gen(function* () {
        const { owner, revision, searches } = yield* opened(account);
        const next = change(searches);
        if (next === undefined) {
          return false;
        }
        if (next === searches) {
          return true;
        }
        const document = yield* Schema.encodeEffect(DocumentSchema)({
          searches: next,
        }).pipe(Effect.mapError(malformed));
        const committed = yield* native(
          () => storage.commitSavedSearches(owner, revision, document),
          CommittedSchema,
        );
        if (committed.owner !== owner) {
          return yield* ownerMismatch();
        }
        return true;
      }).pipe(
        semaphore.withPermit,
        // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
        Effect.catchTag('DraftStorageFailure', (error) =>
          report(error).pipe(Effect.as(false)),
        ),
      ),
    );
  };

  return {
    // `profile`'s Saved Searches, or undefined while storage cannot read them.
    searches: (profile: string) =>
      runLogged(
        opened(signedIn()).pipe(
          Effect.map(({ searches }) =>
            searches.filter((search) => search.profile === profile),
          ),
          // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
          Effect.catchTag('DraftStorageFailure', (error) =>
            report(error).pipe(Effect.as(undefined)),
          ),
        ),
      ),
    // Adds a Saved Search to `profile`, or replaces its Saved Search with the same id. Resolves whether storage holds it; a blank name or query is never stored.
    save: (profile: string, search: Omit<SavedSearch, 'profile'>) =>
      Option.match(decodeSavedSearch({ ...search, profile }, strict), {
        onNone: () => Promise.resolve(false),
        onSome: (saved) =>
          changing((searches) => {
            if (ownedElsewhere(searches, profile, saved.id)) {
              return undefined;
            }
            return searches.some(({ id }) => id === saved.id)
              ? searches.map((each) => (each.id === saved.id ? saved : each))
              : [...searches, saved];
          }),
      }),
    // Renames `profile`'s Saved Search `id`. Resolves whether storage holds the new name; a blank
    // name, or a Saved Search removed meanwhile, is never stored.
    rename: (profile: string, id: string, name: string) =>
      name.trim() === ''
        ? Promise.resolve(false)
        : changing((searches) => {
            const renamed = searches.find(
              (search) => search.id === id && search.profile === profile,
            );
            return renamed === undefined
              ? undefined
              : searches.map((each) =>
                  each === renamed ? { ...renamed, name } : each,
                );
          }),
    // Removes `profile`'s Saved Search `id`. Resolves whether storage no longer holds it.
    remove: (profile: string, id: string) =>
      changing((searches) => {
        if (ownedElsewhere(searches, profile, id)) {
          return undefined;
        }
        return searches.some((search) => search.id === id)
          ? searches.filter((search) => search.id !== id)
          : searches;
      }),
  };
}
