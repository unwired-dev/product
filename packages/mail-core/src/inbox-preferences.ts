import * as Arr from 'effect/Array';
import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Order from 'effect/Order';
import * as Schema from 'effect/Schema';
import * as Semaphore from 'effect/Semaphore';

import type {
  FavoriteEntries,
  SectionFolders,
  Sections,
} from './mailbox-views.ts';
import type { Registration } from './registration.ts';

import { runLogged } from './diagnostics.ts';
import { malformed, native, ownerMismatch } from './draft-native.ts';
import {
  preferencePasses,
  PushedSchema,
  reportPreference,
} from './draft-sync.ts';
import { ownerOf } from './drafts.ts';
import {
  FavoriteEntriesSchema,
  SectionFoldersSchema,
} from './mailbox-views.ts';
import {
  defaultProfile,
  mailboxesOf,
  profilesOf,
  unavailableProfile,
} from './registration-snapshot.ts';

// How tightly a Thread list lays out its rows. Comfortable is the default.
export const ListDensitySchema = Schema.Literals(['comfortable', 'compact']);
export type ListDensity = typeof ListDensitySchema.Type;
const isListDensity = Schema.is(ListDensitySchema);
// How many preview lines a Mac Inbox row shows: none to three.
export const PreviewLinesSchema = Schema.Literals([0, 1, 2, 3]);
export type PreviewLines = typeof PreviewLinesSchema.Type;
const isPreviewLines = Schema.is(PreviewLinesSchema);
// When opening a message marks it read: Immediately (the default), once it has stayed open 2
// seconds, or never, leaving it unread until the person chooses Mark as Read.
export const MarkReadSchema = Schema.Literals([
  'immediately',
  'afterTwoSeconds',
  'manually',
]);
export type MarkRead = typeof MarkReadSchema.Type;
const isMarkRead = Schema.is(MarkReadSchema);
const isFavoriteEntries = Schema.is(FavoriteEntriesSchema);
const isSectionFolders = Schema.is(SectionFoldersSchema);
// The same empty Favorites and folders every read, so a React snapshot of none stays equal.
const noFavorites: FavoriteEntries = [];
const noFolders: SectionFolders = [];
const noSections: Sections = {};
// Each Mailbox Connection's section keeps whether it shows and its folders in fields of their own,
// so a device that hides one and another that reorders its folders keep both edits.
const shownField = (connection: string) => `sectionShown:${connection}`;
const foldersField = (connection: string) => `sectionFolders:${connection}`;
// Each address the Recent Recipient Suggestions leave out keeps a field of its own, by its lowercase
// address; false once it shows again, so a device that has not heard of that yet does not hide it.
const hiddenField = (address: string) =>
  `hiddenSuggestion:${address.toLowerCase()}`;
const noAddresses: ReadonlySet<string> = new Set();

// One preference's latest value and when it was chosen, in milliseconds since the epoch. A field
// this build does not know is kept and published as it was.
const ChosenSchema = Schema.Struct({ value: Schema.Json, at: Schema.Finite });
type Chosen = typeof ChosenSchema.Type;
// A Favorites or folder change made here also keeps, until Private Sync holds it, `base`: the value
// it was made from (null for none), and once a pass publishes it, `sent`: what it published. A
// change made here that no pass has published yet is `unpublished`. Private Sync holds none of them.
const FieldSchema = Schema.Struct({
  ...ChosenSchema.fields,
  base: Schema.optionalKey(Schema.NullOr(ChosenSchema)),
  sent: Schema.optionalKey(ChosenSchema),
  unpublished: Schema.optionalKey(Schema.Literal(true)),
});
type Field = typeof FieldSchema.Type;
type Fields = Readonly<Record<string, Field>>;
// `field` without what only this device keeps.
const plain = ({ value, at }: Chosen): Chosen => ({ value, at });
const same = (left: Chosen, right: Chosen) =>
  left.at === right.at &&
  JSON.stringify(left.value) === JSON.stringify(right.value);
// `fields` as Private Sync holds them.
const published = (fields: Fields): Fields =>
  Object.fromEntries(
    Object.entries(fields).map(([name, field]) => [name, plain(field)]),
  );
// Whether `fields` hold a change made here that no pass has published yet.
const unsent = (fields: Fields) =>
  Object.values(fields).some(
    (field) =>
      field.base !== undefined &&
      (field.sent === undefined || !same(field.sent, field)),
  );
// `fields` with each change made here marked as published.
const sending = (fields: Fields): Fields =>
  Object.fromEntries(
    Object.entries(fields).map(([name, field]) => [
      name,
      field.base === undefined ? field : { ...field, sent: plain(field) },
    ]),
  );
// A change made from `field`: from its value, or from what an unpublished change was made from.
const madeFrom = (field: Field | undefined) => {
  if (field === undefined) {
    return { base: null };
  }
  return {
    base: field.base === undefined ? plain(field) : field.base,
    ...(field.sent === undefined ? {} : { sent: field.sent }),
  };
};
// A Mail Profile's Inbox presentation preferences (ADR 0019's `mail-workflow-preferences:inbox`),
// as this device keeps them and as the Profile's record seals them.
const ProfilePreferencesSchema = Schema.Struct({
  profile: Schema.NonEmptyString,
  fields: Schema.Record(Schema.String, FieldSchema),
});
type ProfilePreferences = typeof ProfilePreferencesSchema.Type;
const DocumentSchema = Schema.fromJsonString(
  Schema.Struct({ profiles: Schema.Array(ProfilePreferencesSchema) }),
);
const RecordJsonSchema = Schema.fromJsonString(ProfilePreferencesSchema);
const decodeRecord = Schema.decodeUnknownOption(RecordJsonSchema);
const OpenedSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  revision: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  document: Schema.NullOr(DocumentSchema),
});
const CommittedSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  revision: Schema.Int.check(Schema.isGreaterThanOrEqualTo(1)),
});
const PulledSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  records: Schema.Array(
    Schema.Struct({
      id: Schema.NonEmptyString,
      version: Schema.Int.check(Schema.isGreaterThanOrEqualTo(1)),
      updatedAt: Schema.Finite,
      // Decoded one by one, so a record this device cannot read changes nothing.
      preferences: Schema.NullOr(Schema.String),
    }),
  ),
  unreadable: Schema.Array(Schema.NonEmptyString),
});
// Native code accepts a Private Sync record identifier of at most 200 characters.
const publishable = (profile: string) => profile.length <= 200;

// The Mailbox Connection sections `fields` keep; a connection they name is shown, with its folders
// in their own order, unless they say otherwise.
const sectionsOf = (fields: Fields): Sections => {
  const sections: Record<string, Sections[string]> = {};
  for (const [name, { value }] of Object.entries(fields)) {
    const [kind, connection] = name.split(/:(?<connection>.*)/su);
    if (connection !== undefined) {
      const section = sections[connection] ?? {
        shown: true,
        folders: noFolders,
      };
      if (kind === 'sectionShown' && typeof value === 'boolean') {
        sections[connection] = { ...section, shown: value };
      } else if (kind === 'sectionFolders' && isSectionFolders(value)) {
        sections[connection] = { ...section, folders: value };
      }
    }
  }
  return sections;
};

// The signed-in Product Account's Inbox preferences on this device: one document native code keeps
// encrypted for the account that wrote it, like its Blocked Senders. Every call rejects with
// 'locked' while the device is locked.
export interface NativeInboxPreferences {
  // Resolves `{ owner, revision, document }`; `document` is null when the account has none.
  readonly openInboxPreferences: () => Promise<unknown>;
  // Replaces the document only from `expectedRevision` and resolves `{ owner, revision }`.
  readonly commitInboxPreferences: (
    owner: string,
    expectedRevision: number,
    document: string,
  ) => Promise<unknown>;
}

// Each Mail Profile's Inbox preferences in Private Sync, one record per Profile. Native code seals
// each record to the account and an opaque identifier derived from the Profile's, so Convex holds
// only ciphertext. Every call rejects with 'unavailable' while this device holds no keys or
// Product Sign-In session.
export interface NativeInboxPreferenceSync {
  // Resolves `{ owner, records: [{ id, version, updatedAt, preferences }], unreadable }`,
  // `preferences` being the JSON the record seals. `unreadable` names the Profiles of `known` whose
  // record exists but does not open here.
  readonly pullInboxPreferences: (
    owner: string,
    known: readonly string[],
  ) => Promise<unknown>;
  // Writes Profile `id`'s record, sealing `preferences`, only while it is still at
  // `expectedUpdatedAt` (absent: while there is none). Resolves `{ owner, committed, updatedAt? }`.
  readonly pushInboxPreferences: (
    owner: string,
    record: Readonly<{
      id: string;
      version: number;
      preferences: string;
      expectedUpdatedAt?: number;
    }>,
  ) => Promise<unknown>;
}

// Each Mail Profile's reading preferences (ADR 0019's `mail-workflow-preferences:reading`), such as
// when opening a message marks it read: kept and synchronized as the Inbox preferences are, in
// their own encrypted file and Private Sync record.
export interface NativeReadingPreferences {
  readonly openReadingPreferences: NativeInboxPreferences['openInboxPreferences'];
  readonly commitReadingPreferences: NativeInboxPreferences['commitInboxPreferences'];
}
export interface NativeReadingPreferenceSync {
  readonly pullReadingPreferences: NativeInboxPreferenceSync['pullInboxPreferences'];
  readonly pushReadingPreferences: NativeInboxPreferenceSync['pushInboxPreferences'];
}

// Each Mail Profile's compose preferences (ADR 0019's `mail-workflow-preferences:compose`), such as
// the addresses its Recent Recipient Suggestions leave out: kept and synchronized as the Inbox
// preferences are, in their own encrypted file and Private Sync record.
export interface NativeComposePreferences {
  readonly openComposePreferences: NativeInboxPreferences['openInboxPreferences'];
  readonly commitComposePreferences: NativeInboxPreferences['commitInboxPreferences'];
}
export interface NativeComposePreferenceSync {
  readonly pullComposePreferences: NativeInboxPreferenceSync['pullInboxPreferences'];
  readonly pushComposePreferences: NativeInboxPreferenceSync['pushInboxPreferences'];
}

const report = reportPreference('Inbox preference');

// Each field's later value. At the same instant the greater JSON wins, so devices converge whatever
// order they merge in. A change made here from a value another device has since replaced gives way
// to that device's value, so a move made from an order it has since changed replaces nothing.
// Whether `field` from Private Sync replaces `kept`. A change made here gives way to any value
// other than the one it was made from.
const replaces = (field: Chosen, kept: Field | undefined) => {
  if (kept?.base === undefined) {
    return (
      kept === undefined ||
      field.at > kept.at ||
      (field.at === kept.at &&
        JSON.stringify(field.value) > JSON.stringify(kept.value))
    );
  }
  return (
    kept.base === null || (field.at >= kept.base.at && !same(field, kept.base))
  );
};
const merged = (local: Fields, remote: Fields): Fields => {
  const next: Record<string, Field> = { ...local };
  for (const [name, field] of Object.entries(remote)) {
    const kept = next[name];
    if (
      kept?.sent !== undefined &&
      kept.at > field.at &&
      same(kept.sent, field)
    ) {
      // Private Sync holds a change made here, which the later one here was made from.
      next[name] = { ...plain(kept), base: plain(field) };
    } else if (replaces(field, kept)) {
      next[name] = plain(field);
    }
  }
  return next;
};
const canonical = (fields: Fields) =>
  JSON.stringify(
    Arr.sort(Object.keys(fields), Order.String).map((name) => [
      name,
      fields[name],
    ]),
  );
const sameFields = (left: Fields, right: Fields) =>
  canonical(left) === canonical(right);

const fieldsOf = (profiles: readonly ProfilePreferences[], profile: string) =>
  profiles.find((kept) => kept.profile === profile)?.fields ?? {};

// `profiles` with `profile`'s fields replaced.
const withFields = (
  profiles: readonly ProfilePreferences[],
  profile: string,
  fields: Fields,
) => [
  ...profiles.filter((kept) => kept.profile !== profile),
  { profile, fields },
];

// The records this device can read; one that does not decode, or names another Profile, is
// unreadable and changes nothing.
const readable = (pulled: typeof PulledSchema.Type) => {
  const unreadable = new Set(pulled.unreadable);
  const records = pulled.records.flatMap(({ preferences, ...record }) => {
    const sealed = Option.getOrUndefined(decodeRecord(preferences ?? ''));
    if (sealed?.profile !== record.id) {
      unreadable.add(record.id);
      return [];
    }
    return [{ ...record, fields: sealed.fields }];
  });
  return { records, unreadable };
};

// Each Mail Profile's Inbox preferences, stored on this device without network access, such as its
// Thread-list density. With `sync`, they also synchronize through Private Sync: after each change
// and on `synchronize`.
export function createInboxPreferences(
  storage: NativeInboxPreferences,
  registration: Pick<Registration, 'getSnapshot'>,
  sync?: Readonly<{
    native: NativeInboxPreferenceSync;
    // Called when native code purged the account because this device was removed.
    removed?: () => void;
    // Adopts a key epoch another device's removal moved the account to.
    adoptKeyRotation?: () => Promise<unknown>;
  }>,
) {
  const semaphore = Semaphore.makeUnsafe(1);
  const listeners = new Set<() => void>();
  // Each Profile's sections as last read, kept while its fields stay, so a React snapshot stays equal.
  const sectionsRead = new WeakMap<Fields, Sections>();
  // Each Profile's hidden suggestions as last read, kept like its sections.
  const hiddenRead = new WeakMap<Fields, ReadonlySet<string>>();
  // The admitted Product Account, also once its last connection is removed, so that removal
  // forgets its sections at once.
  const signedIn = () => {
    const { snapshot } = registration.getSnapshot();
    return snapshot.kind === 'mailbox-needed' &&
      snapshot.removalPending === undefined
      ? snapshot.productAccountId
      : ownerOf(snapshot);
  };
  // The preferences last read or written, and the Product Account they belong to.
  let shown: Readonly<{
    account: string;
    profiles: readonly ProfilePreferences[];
  }> = { account: '', profiles: [] };
  // The Product Accounts whose last read storage failed, so which of their connections are muted is
  // unknown.
  const failed = new Set<string | undefined>();
  // Recipients of Drafts admitted to the Outbox, by account, Profile, lowercase address and when,
  // waiting for a pass that has pulled their Profile's latest choices to suggest them again.
  let restoring: ReadonlyArray<
    Readonly<{ account: string; profile: string; address: string; at: number }>
  > = [];
  // The Profiles the last pass asked Private Sync about for `account`, and those whose records it
  // could not read, once a pass merged what it pulled and no other device's write overtook it;
  // none since a pass failed or was overtaken.
  let pulled:
    | Readonly<{
        account: string;
        known: ReadonlySet<string>;
        unreadable: ReadonlySet<string>;
      }>
    | undefined = undefined;
  const notify = () => {
    for (const listener of listeners) {
      listener();
    }
  };
  // The sections of connections removed everywhere that storage does not hold forgotten yet: the
  // Product Account they were removed from, the Profiles it had then, and as of when.
  let forgetting: ReadonlyArray<
    Readonly<{
      account: string;
      connections: readonly string[];
      profiles: readonly string[];
      at: number;
    }>
  > = [];
  // `profiles`, as stored before any change since `forgotten` was queued, with the sections it
  // names forgotten in each Profile it names, even one only Private Sync holds them for yet, and in
  // each stored one that holds them: each
  // is chosen again as the default after the removal and the value it replaces, even one chosen
  // before the clock went back, so Private Sync does not bring an earlier choice back; one another
  // device chose since stands.
  const forget = (
    profiles: readonly ProfilePreferences[],
    forgotten: (typeof forgetting)[number],
  ) =>
    Arr.dedupe([
      ...forgotten.profiles,
      ...profiles
        .filter(({ fields }) =>
          forgotten.connections.some(
            (connection) =>
              Object.hasOwn(fields, shownField(connection)) ||
              Object.hasOwn(fields, foldersField(connection)),
          ),
        )
        .map(({ profile }) => profile),
    ]).reduce((next, profile) => {
      const fields = fieldsOf(next, profile);
      return withFields(next, profile, {
        ...fields,
        ...Object.fromEntries(
          forgotten.connections
            .flatMap((connection) => [
              [shownField(connection), true] as const,
              [foldersField(connection), noFolders] as const,
            ])
            .map(([name, value]) => [
              name,
              {
                value,
                at: Math.max(forgotten.at, fields[name]?.at ?? 0) + 1,
                ...(sync === undefined ? {} : { unpublished: true as const }),
              },
            ]),
        ),
      });
    }, profiles);
  const show = (account: string, profiles: readonly ProfilePreferences[]) => {
    shown = { account, profiles };
    failed.delete(account);
    notify();
  };

  // The preferences of `account`, the Product Account signed in when the action was called, so an
  // action that waited, or whose read finished, while another account signed in reads and writes
  // nothing of it.
  const opened = (account: string | undefined) =>
    Effect.gen(function* () {
      const { owner, revision, document } = yield* native(
        storage.openInboxPreferences,
        OpenedSchema,
      ).pipe(
        Effect.tapError(() =>
          Effect.sync(() => {
            failed.add(account);
            notify();
          }),
        ),
      );
      if (owner !== account || signedIn() !== account) {
        return yield* ownerMismatch();
      }
      return { owner, revision, profiles: document?.profiles ?? [] };
    });

  // Stores what `change` makes of the stored preferences, once the account's sections waiting to be
  // forgotten are, and shows them; returning the same array writes nothing.
  const changed = (
    account: string | undefined,
    change: (
      profiles: readonly ProfilePreferences[],
    ) => readonly ProfilePreferences[],
  ) =>
    Effect.gen(function* () {
      const { owner, revision, profiles } = yield* opened(account);
      const due = forgetting.filter((forgotten) => forgotten.account === owner);
      const next = change(due.reduce(forget, profiles));
      if (next !== profiles) {
        const document = yield* Schema.encodeEffect(DocumentSchema)({
          profiles: next,
        }).pipe(Effect.mapError(malformed));
        const committed = yield* native(
          () => storage.commitInboxPreferences(owner, revision, document),
          CommittedSchema,
        );
        if (committed.owner !== owner) {
          return yield* ownerMismatch();
        }
      }
      forgetting = forgetting.filter((forgotten) => !due.includes(forgotten));
      show(owner, next);
      return next;
    }).pipe(semaphore.withPermit);

  // Writes `profile`'s fields by compare-and-set from `record`, the one this pass read, when they
  // differ from it. Resolves whether another device's write won.
  const publish = Effect.fnUntraced(function* (
    remote: NativeInboxPreferenceSync,
    account: string,
    {
      profile,
      fields,
      record,
    }: Readonly<{
      profile: string;
      fields: Fields;
      record:
        | Readonly<{ version: number; updatedAt: number; fields: Fields }>
        | undefined;
    }>,
  ) {
    if (record !== undefined && sameFields(record.fields, published(fields))) {
      return false;
    }
    const preferences = yield* Schema.encodeEffect(RecordJsonSchema)({
      profile,
      fields: published(fields),
    }).pipe(Effect.mapError(malformed));
    const pushed = yield* native(
      () =>
        remote.pushInboxPreferences(account, {
          id: profile,
          version: (record?.version ?? 0) + 1,
          preferences,
          ...(record === undefined
            ? {}
            : { expectedUpdatedAt: record.updatedAt }),
        }),
      PushedSchema,
    );
    if (pushed.owner !== account) {
      return yield* ownerMismatch();
    }
    return !pushed.committed;
  });

  // `profiles` with each address hidden before a Draft to it was admitted, by `due`, shown again as of
  // that admission, so a hide made since stands. At admission, every hide stored here was made
  // before it even when stamped later, so it is replaced after its stamp, as `choose` does.
  const restored = (
    profiles: readonly ProfilePreferences[],
    due: typeof restoring,
    admitting = false,
  ) =>
    due.reduce((all, { profile, address, at }) => {
      const fields = fieldsOf(all, profile);
      const name = hiddenField(address);
      const field = fields[name];
      return field?.value === true && (admitting || field.at < at)
        ? withFields(all, profile, {
            ...fields,
            [name]: {
              value: false,
              at: Math.max(at, field.at + 1),
              ...(sync === undefined ? {} : { unpublished: true as const }),
            },
          })
        : all;
    }, profiles);

  // One pass: merges every Profile's record into this device's preferences, then writes by
  // compare-and-set each record the merge changed. A Profile whose record does not open here keeps
  // its record. Resolves whether another device's write won meanwhile.
  const pass = Effect.fnUntraced(function* (remote: NativeInboxPreferenceSync) {
    const account = signedIn();
    if (account === undefined) {
      return false;
    }
    const before = yield* opened(account);
    // Every Profile stored here, registered or holding a connection, so a record of one that does
    // not open is reported unreadable rather than absent.
    const { snapshot } = registration.getSnapshot();
    const known = new Set([
      ...before.profiles.map(({ profile }) => profile),
      ...profilesOf(snapshot).map(({ id }) => id),
      ...mailboxesOf(snapshot).map(({ profile }) => profile),
    ]);
    // Only the Drafts admitted before this pull: one admitted during it waits for the next pass.
    const due = restoring.filter((restore) => restore.account === account);
    const fetched = yield* native(
      () => remote.pullInboxPreferences(account, [...known]),
      PulledSchema,
    );
    if (fetched.owner !== account) {
      return yield* ownerMismatch();
    }
    const { records, unreadable } = readable(fetched);
    const sendable = (kept: ProfilePreferences) =>
      !unreadable.has(kept.profile) && publishable(kept.profile);
    // Marks what it publishes before publishing it, so a later pass knows it for this device's own.
    const stored = yield* changed(account, (profiles) => {
      const next = restored(
        records.reduce((all, { id, fields }) => {
          const local = fieldsOf(all, id);
          const adopted = merged(local, fields);
          return sameFields(local, adopted)
            ? all
            : withFields(all, id, adopted);
        }, profiles),
        due,
      );
      return next
        .filter((kept) => sendable(kept) && unsent(kept.fields))
        .reduce(
          (all, { profile, fields }) =>
            withFields(all, profile, sending(fields)),
          next,
        );
    });
    let conflicted = false;
    for (const { profile, fields } of stored.filter(sendable)) {
      conflicted =
        (yield* publish(remote, account, {
          profile,
          fields,
          record: records.find(({ id }) => id === profile),
        })) || conflicted;
    }
    pulled = conflicted ? undefined : { account, known, unreadable };
    // Kept when another device's write won, or for a Profile whose record did not open, until a
    // pass reads it.
    if (!conflicted) {
      restoring = restoring.filter(
        (restore) => !due.includes(restore) || unreadable.has(restore.profile),
      );
    }
    if (
      !conflicted &&
      stored.some(({ fields }) =>
        Object.values(fields).some(({ unpublished }) => unpublished === true),
      )
    ) {
      // Private Sync now holds what this pass published, unless a later change was made meanwhile.
      yield* changed(account, (profiles) =>
        stored.filter(sendable).reduce((all, { profile, fields }) => {
          const kept = fieldsOf(all, profile);
          const next = Object.fromEntries(
            Object.entries(kept).map(([name, field]) => {
              const sent = fields[name];
              if (
                field.unpublished === undefined ||
                sent === undefined ||
                !same(field, sent)
              ) {
                return [name, field];
              }
              const { unpublished: _, ...held } = field;
              return [name, held];
            }),
          );
          return sameFields(kept, next) ? all : withFields(all, profile, next);
        }, profiles),
      );
    }
    return conflicted;
  });

  const synchronize = preferencePasses(
    'Inbox preference',
    (remote: NativeInboxPreferenceSync) =>
      pass(remote).pipe(
        Effect.tapError(() =>
          Effect.sync(() => {
            pulled = undefined;
          }),
        ),
      ),
    sync,
  );

  // Sets field `name` of each of `profiles` to `value`, or to what `value` makes of the stored
  // value, after the value it replaces and any admission it follows even when the clock went back.
  // Resolves whether storage holds it, and then publishes it.
  const choose = async (
    profiles: readonly string[],
    name: string,
    value:
      | ListDensity
      | PreviewLines
      | MarkRead
      | boolean
      | ((stored: unknown) => FavoriteEntries | SectionFolders | undefined),
  ) => {
    const account = signedIn();
    const scopes = profiles.filter((profile) => profile !== '');
    if (scopes.length === 0) {
      return false;
    }
    const stored = await runLogged(
      changed(account, (kept) =>
        scopes.reduce((next, profile) => {
          const admitted = restoring
            .filter(
              (restore) =>
                restore.account === account &&
                restore.profile === profile &&
                hiddenField(restore.address) === name,
            )
            .map(({ at }) => at + 1);
          const fields = fieldsOf(next, profile);
          const field = fields[name];
          const chosen =
            typeof value === 'function' ? value(field?.value) : value;
          // The same value is chosen again when a queued admission would replace it.
          if (
            chosen === undefined ||
            (JSON.stringify(field?.value) === JSON.stringify(chosen) &&
              !admitted.some((after) => after > (field?.at ?? 0)))
          ) {
            return next;
          }
          return withFields(next, profile, {
            ...fields,
            [name]: {
              value: chosen,
              at: Math.max(Date.now(), (field?.at ?? 0) + 1, ...admitted),
              ...(typeof value === 'function' ? madeFrom(field) : {}),
              ...(sync === undefined ? {} : { unpublished: true as const }),
            },
          });
        }, kept),
      ).pipe(
        Effect.as(true),
        Effect.catchTag('DraftStorageFailure', (error) =>
          report(error).pipe(Effect.as(false)),
        ),
      ),
    );
    if (stored) {
      void synchronize();
    }
    return stored;
  };

  // Reads the signed-in account's preferences. Signed out, there are none.
  const load = async () => {
    const account = signedIn();
    if (account !== undefined) {
      await runLogged(
        changed(account, (profiles) => profiles).pipe(
          Effect.asVoid,
          Effect.catchTag('DraftStorageFailure', report),
        ),
      );
    }
  };

  return {
    // The Product Account that reads and choices now belong to, so a choice storage refused is tried
    // again only for the account it was made in.
    account: signedIn,
    subscribe: (listener: () => void) => {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
    // `profile`'s Thread-list density as last read: Comfortable until it is read, while storage
    // cannot read it, or when none was chosen.
    listDensity: (profile: string): ListDensity => {
      const value =
        shown.account === signedIn()
          ? fieldsOf(shown.profiles, profile).density?.value
          : undefined;
      return isListDensity(value) ? value : 'comfortable';
    },
    // Only an explicit choice of single messages turns grouping off.
    groupByThread: (profile: string) =>
      shown.account !== signedIn() ||
      fieldsOf(shown.profiles, profile).groupByThread?.value !== false,
    setGroupByThread: (profile: string, grouped: boolean) =>
      choose([profile], 'groupByThread', grouped),
    load,
    // Removes `connections` everywhere with `remove`, and forgets the section of each one removed
    // in every Profile, here and through Private Sync, so one added again shows, with its folders
    // in the server's order. As of the removal: a choice made since stands. Until storage holds
    // that, each read, choice and pass of the same account forgets it.
    forgetRemoved: async (
      connections: readonly string[],
      remove: () => Promise<void>,
    ) => {
      const account = signedIn();
      const before = registration.getSnapshot().snapshot;
      const at = Date.now();
      await remove();
      const after = registration.getSnapshot().snapshot;
      const gone = connections.filter(
        (connection) =>
          mailboxesOf(before).some(({ id }) => id === connection) &&
          !mailboxesOf(after).some(({ id }) => id === connection),
      );
      // A removal that ended signed out, or in another account, removed nothing of this one.
      if (
        account === undefined ||
        signedIn() !== account ||
        gone.length === 0
      ) {
        return;
      }
      forgetting = [
        ...forgetting,
        {
          account,
          connections: gone,
          // Each Profile known before or after, even one learned while removing or named only by
          // a connection, but not the placeholder for one this device cannot read.
          profiles: Arr.dedupe([
            defaultProfile,
            ...[before, after].flatMap((known) => [
              ...profilesOf(known).map(({ id }) => id),
              ...mailboxesOf(known)
                .map(({ profile }) => profile)
                .filter((profile) => profile !== unavailableProfile),
            ]),
          ]),
          at,
        },
      ];
      await load();
      void synchronize();
    },
    // `profile`'s preview length as last read; undefined until it is read, while storage cannot read
    // it, or when none was chosen.
    previewLines: (profile: string): PreviewLines | undefined => {
      const value =
        shown.account === signedIn()
          ? fieldsOf(shown.profiles, profile).previewLines?.value
          : undefined;
      return isPreviewLines(value) ? value : undefined;
    },
    // Chooses `profile`'s Thread-list density, after the choice it replaces even when the clock
    // went back. Resolves whether storage holds it, and then publishes it.
    setListDensity: (profile: string, density: ListDensity) =>
      choose([profile], 'density', density),
    // Chooses the preview length of each of `profiles` in one write, as `setListDensity` does.
    setPreviewLines: (profiles: readonly string[], lines: PreviewLines) =>
      choose(profiles, 'previewLines', lines),
    // `profile`'s Favorites rows in order, as last read; none until they are read, while storage
    // cannot read them, or when none were chosen.
    favorites: (profile: string): FavoriteEntries => {
      const value =
        shown.account === signedIn()
          ? fieldsOf(shown.profiles, profile).favorites?.value
          : undefined;
      return isFavoriteEntries(value) ? value : noFavorites;
    },
    // Chooses `profile`'s Favorites rows as `change` makes them from the stored ones, as
    // `setListDensity` does, so edits made before the last one is read keep each other. A `change`
    // that returns undefined writes nothing.
    changeFavorites: (
      profile: string,
      change: (entries: FavoriteEntries) => FavoriteEntries | undefined,
    ) =>
      choose([profile], 'favorites', (stored) =>
        change(isFavoriteEntries(stored) ? stored : noFavorites),
      ),
    // Whether storage failed the signed-in account's last read, so `sections` is undefined until a
    // read succeeds.
    unreadable: () => {
      const account = signedIn();
      return account !== undefined && failed.has(account);
    },
    // `profile`'s Mailbox Connection sections, as last read; undefined until they are read and since
    // storage last failed to read them, so a muted connection stays muted. Signed out, none is hidden.
    sections: (profile: string): Sections | undefined => {
      const account = signedIn();
      if (account === undefined) {
        return noSections;
      }
      if (failed.has(account) || shown.account !== account) {
        return undefined;
      }
      const fields = shown.profiles.find(
        (kept) => kept.profile === profile,
      )?.fields;
      if (fields === undefined) {
        return noSections;
      }
      const sections = sectionsRead.get(fields) ?? sectionsOf(fields);
      sectionsRead.set(fields, sections);
      return sections;
    },
    // Whether this device holds what Private Sync last had for `profile`: the last pass asked for
    // its record, pulled it or found none, and merged it unovertaken. Without Private Sync, the stored preferences are all.
    pulled: (profile: string) =>
      sync === undefined ||
      (pulled !== undefined &&
        pulled.account === signedIn() &&
        pulled.known.has(profile) &&
        !pulled.unreadable.has(profile)),
    // Shows or hides `connection`'s section of `profile`, as `setListDensity` chooses.
    showSection: (profile: string, connection: string, visible: boolean) =>
      choose([profile], shownField(connection), visible),
    // Chooses `connection`'s folders of `profile` as `change` makes them from the stored ones, as
    // `changeFavorites` does.
    changeFolders: (
      profile: string,
      connection: string,
      change: (folders: SectionFolders) => SectionFolders | undefined,
    ) =>
      choose([profile], foldersField(connection), (stored) =>
        change(isSectionFolders(stored) ? stored : noFolders),
      ),
    // When opening a message of `profile` marks it read: Immediately when none was chosen, when
    // signed out, or once storage failed to read the choice; undefined until the first read.
    markRead: (profile: string): MarkRead | undefined => {
      const account = signedIn();
      if (account === undefined || failed.has(account)) {
        return 'immediately';
      }
      if (shown.account !== account) {
        return undefined;
      }
      const value = fieldsOf(shown.profiles, profile).markRead?.value;
      return isMarkRead(value) ? value : 'immediately';
    },
    // Chooses when opening a message of `profile` marks it read, as `setListDensity` does.
    setMarkRead: (profile: string, choice: MarkRead) =>
      choose([profile], 'markRead', choice),
    // The lowercase addresses `profile`'s Recent Recipient Suggestions leave out, as last read;
    // none until they are read, while storage cannot read them, or when none was hidden.
    hiddenSuggestions: (profile: string): ReadonlySet<string> => {
      if (shown.account !== signedIn()) {
        return noAddresses;
      }
      const fields = fieldsOf(shown.profiles, profile);
      const hidden =
        hiddenRead.get(fields) ??
        new Set(
          Object.entries(fields).flatMap(([name, { value }]) =>
            name.startsWith(hiddenField('')) && value === true
              ? [name.slice(hiddenField('').length)]
              : [],
          ),
        );
      hiddenRead.set(fields, hidden);
      return hidden.size === 0 ? noAddresses : hidden;
    },
    // Leaves `address` out of `profile`'s Recent Recipient Suggestions, as `setListDensity` chooses,
    // after each Draft admitted here before it, so none suggests the address again.
    hideSuggestion: (profile: string, address: string) =>
      choose([profile], hiddenField(address), true),
    // Suggests again each of `addresses` that `profile` hid before a Draft to them was admitted to
    // the Outbox now, in one write that it then publishes; once a pass has pulled the Profile's
    // latest choices, so a hide another device made first is undone too and one made since stands.
    // Without a hide to undo, it writes nothing.
    restoreSuggestions: async (
      profile: string,
      addresses: readonly string[],
    ) => {
      const account = signedIn();
      if (account === undefined) {
        return;
      }
      const at = Date.now();
      const due = Arr.dedupe(
        addresses.map((address) => address.toLowerCase()),
      ).map((address) => ({ account, profile, address, at }));
      // Shown here at once, and again once a pass pulls a hide other devices made first.
      if (sync !== undefined) {
        restoring = [...restoring, ...due];
      }
      await runLogged(
        // In storage's order: every hide stored before this admission, and none stored after it.
        changed(account, (profiles) => restored(profiles, due, true)).pipe(
          Effect.asVoid,
          Effect.catchTag('DraftStorageFailure', report),
        ),
      );
      if (sync !== undefined) {
        await synchronize();
      }
    },
    // Whether a choice made here for `profile` waits for Private Sync to publish it.
    waiting: (profile: string) =>
      shown.account !== undefined &&
      shown.account === signedIn() &&
      Object.values(fieldsOf(shown.profiles, profile)).some(
        ({ unpublished }) => unpublished === true,
      ),
    // Merges Private Sync into this device's preferences and publishes this device's changes;
    // resolves once no pass is running.
    synchronize,
  };
}
export type InboxPreferences = ReturnType<typeof createInboxPreferences>;
