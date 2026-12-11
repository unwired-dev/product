import type * as SchemaAST from 'effect/SchemaAST';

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
import {
  preferencePasses,
  PushedSchema,
  reportPreference,
} from './draft-sync.ts';
import { ownerOf } from './drafts.ts';

// An item a Mail Profile owns, such as a Mail Template or a Saved Search. A conflict copy keeps
// this device's edit of an item another device changed first.
type Owned = Readonly<{ id: string; profile: string; conflict?: true }>;

// The signed-in Product Account's items of one kind on this device: one document native code keeps
// encrypted for the account that wrote it. Every call rejects with 'locked' while the device is
// locked.
interface NativeItems {
  // Resolves `{ owner, revision, document }`; `document` is null when the account has none.
  readonly open: () => Promise<unknown>;
  // Replaces the document only from `expectedRevision` and resolves `{ owner, revision }`.
  readonly commit: (
    owner: string,
    expectedRevision: number,
    document: string,
  ) => Promise<unknown>;
}

// The account's items in Private Sync, one record per item. Native code seals each record to the
// account and an opaque identifier derived from the item's, so Convex holds only ciphertext. Every
// call rejects with 'unavailable' while this device holds no keys or Product Sign-In session.
interface NativeItemSync {
  // Resolves `{ owner, records: [{ id, version, updatedAt, [field]: json }], unreadable }`, the
  // JSON being what the record seals. `unreadable` names the items of `known` whose record exists
  // but does not open here.
  readonly pull: (owner: string, known: readonly string[]) => Promise<unknown>;
  // Writes item `id`'s record, sealing `content` (the item or its removal, as JSON), only while it
  // is still at `expectedUpdatedAt` (absent: while there is none). Resolves
  // `{ owner, committed, updatedAt? }`.
  readonly push: (
    owner: string,
    record: Readonly<{
      id: string;
      version: number;
      content: string | null;
      expectedUpdatedAt?: number;
    }>,
  ) => Promise<unknown>;
}

// Native code accepts a Private Sync record identifier of at most 200 characters.
const publishable = (id: string) => id.length <= 200;

const byId = <T extends Readonly<{ id: string }>>(items: readonly T[] = []) =>
  new Map(items.map((item) => [item.id, item]));

// Another Profile's item is never replaced or removed.
const ownedElsewhere = (items: readonly Owned[], profile: string, id: string) =>
  items.some((item) => item.id === id && item.profile !== profile);

// A random identifier of 24 lowercase letters and digits, as Draft assets are named: for one
// write, or a new item.
export const randomId = () => {
  let id = '';
  while (id.length < 24) {
    id += Math.random().toString(36).slice(2);
  }
  return id.slice(0, 24);
};

// The first conflict copy identifier for `id` that no item or record uses, short enough for native
// code to publish.
const copyId = (id: string, used: ReadonlySet<string>) => {
  const base = id.replace(/-conflict-\d+$/u, '').slice(0, 100);
  let index = 1;
  while (used.has(`${base}-conflict-${index}`)) {
    index += 1;
  }
  return `${base}-conflict-${index}`;
};

const Version = Schema.Int.check(Schema.isGreaterThanOrEqualTo(1));
const SentSchema = Schema.Struct({
  id: Schema.NonEmptyString,
  version: Version,
  write: Schema.NonEmptyString,
});
type Sent = typeof SentSchema.Type;
const OpenedSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  revision: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  document: Schema.NullOr(Schema.String),
});
const CommittedSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  revision: Schema.Int.check(Schema.isGreaterThanOrEqualTo(1)),
});

// Each Mail Profile's items of one kind, stored on this device without network access. With
// `sync`, they also synchronize through Private Sync: after each change and on `synchronize`.
// `keys` names the stored document's list of items and the field each record seals an item under;
// `parseOptions` decodes stored and synchronized items.
// fallow-ignore-next-line complexity -- One store: its document, merge rules and publishing.
export function createSyncedItems<Item extends Owned, Encoded>(
  {
    what,
    item: ItemSchema,
    keys,
    parseOptions,
    storage,
  }: Readonly<{
    what: string;
    item: Schema.Codec<Item, Encoded>;
    keys: Readonly<{ items: string; item: string }>;
    parseOptions?: SchemaAST.ParseOptions;
    storage: NativeItems;
  }>,
  registration: Pick<Registration, 'getSnapshot'>,
  sync?: Readonly<{
    native: NativeItemSync;
    // Called when native code purged the account because this device was removed.
    removed?: () => void;
    // Adopts a key epoch another device's removal moved the account to.
    adoptKeyRotation?: () => Promise<unknown>;
  }>,
) {
  const NullableItem = Schema.NullOr(ItemSchema);
  // An item's Private Sync record as this device last read or wrote it: the record's write count,
  // its Convex revision, the item, null once removed, and the random identifier of the write that
  // made it.
  const SyncedSchema = Schema.Struct({
    id: Schema.NonEmptyString,
    version: Version,
    updatedAt: Schema.Finite,
    item: NullableItem,
    write: Schema.NonEmptyString,
  }).pipe(Schema.encodeKeys({ item: keys.item }));
  type Synced = typeof SyncedSchema.Type;
  const StoredDocumentSchema = Schema.Struct({
    items: Schema.Array(ItemSchema),
    // Each item's base: an item that differs from it has a change to publish.
    synced: Schema.optionalKey(Schema.Array(SyncedSchema)),
    // Each write sent and not yet known to have landed or lost, so reading one back after a lost
    // reply is no conflict.
    sent: Schema.optionalKey(Schema.Array(SentSchema)),
  }).pipe(Schema.encodeKeys({ items: keys.items }));
  type Items = typeof StoredDocumentSchema.Type;
  const DocumentSchema = Schema.fromJsonString(StoredDocumentSchema);
  const PulledSchema = Schema.Struct({
    owner: Schema.NonEmptyString,
    records: Schema.Array(
      Schema.Struct({
        id: Schema.NonEmptyString,
        version: Version,
        updatedAt: Schema.Finite,
        // Decoded one by one, so a record this device cannot read changes nothing.
        content: Schema.NullOr(Schema.String),
      }).pipe(Schema.encodeKeys({ content: keys.item })),
    ),
    unreadable: Schema.Array(Schema.NonEmptyString),
  });
  // What a record seals: the item, null once removed, and its write's identifier, so this device
  // tells its own writes from another device's identical one.
  const RecordJsonSchema = Schema.fromJsonString(
    Schema.Struct({ item: NullableItem, write: Schema.NonEmptyString }).pipe(
      Schema.encodeKeys({ item: keys.item }),
    ),
  );
  const decodeRecord = Schema.decodeUnknownOption(RecordJsonSchema);
  const sameItem = Schema.toEquivalence(NullableItem);
  const sameDocument = Schema.toEquivalence(StoredDocumentSchema);
  const report = reportPreference(what);
  // A field the document names comes from decrypted content, so it never reaches the log.
  const invalidDocument = (cause: Schema.SchemaError) =>
    new DraftStorageFailure({
      kind: 'failed',
      cause,
      diagnostic: `invalid ${what} document`,
    });

  // `items` with `stored` added, or in place of the item with its id; undefined while another
  // Profile owns that id.
  const withItem = (items: readonly Item[], stored: Item) => {
    if (ownedElsewhere(items, stored.profile, stored.id)) {
      return undefined;
    }
    return items.some(({ id }) => id === stored.id)
      ? items.map((each) => (each.id === stored.id ? stored : each))
      : [...items, stored];
  };

  // `items` without `profile`'s item `id`, the same array when there is none, or undefined while
  // another Profile owns it.
  const withoutItem = (items: readonly Item[], profile: string, id: string) => {
    if (ownedElsewhere(items, profile, id)) {
      return undefined;
    }
    return items.some((each) => each.id === id)
      ? items.filter((each) => each.id !== id)
      : items;
  };

  const withItems = (document: Items, items: readonly Item[] | undefined) => {
    if (items === undefined) {
      return undefined;
    }
    return items === document.items ? document : { ...document, items };
  };

  // Each item whose content differs from the record it was made from, with that record: a change,
  // or a removal, to publish.
  const pendingOf = ({ items, synced }: Items) => {
    const live = byId(items);
    const bases = byId(synced);
    return [...new Set([...live.keys(), ...bases.keys()])].flatMap((id) => {
      const item = live.get(id) ?? null;
      const base = bases.get(id);
      return sameItem(base?.item ?? null, item) ? [] : [{ id, item, base }];
    });
  };

  // The writes `sent` holds that may still land after `known`, a record of the same item.
  const unsettled = (sent: readonly Sent[], known: Readonly<Synced>) =>
    sent.filter(
      ({ id, version }) => id !== known.id || version > known.version,
    );

  // Takes one record newer than the one this device read. This device's own write read back, as
  // after a lost reply, changes no item; another device's identical write is not its own. An item
  // without a change to publish takes the record; a pending removal yields to an edit, a pending
  // edit outlives a removal, and a pending edit of an item another device changed first stays as a
  // conflict copy, the record keeping the id.
  // fallow-ignore-next-line complexity -- Each condition is one merge rule above.
  const adoptRecord = (
    {
      live,
      bases,
      sent,
      pulled,
    }: Readonly<{
      live: Map<string, Item>;
      bases: Map<string, Synced>;
      sent: Set<Sent>;
      pulled: ReadonlySet<string>;
    }>,
    record: Synced,
  ) => {
    const base = bases.get(record.id);
    const local = live.get(record.id) ?? null;
    const own = [...sent].some(
      ({ id, write }) => id === record.id && write === record.write,
    );
    bases.set(record.id, record);
    for (const each of sent) {
      if (each.id === record.id && each.version <= record.version) {
        sent.delete(each);
      }
    }
    if (own) {
      return;
    }
    if (local === null || sameItem(base?.item ?? null, local)) {
      if (record.item === null) {
        live.delete(record.id);
      } else {
        live.set(record.id, record.item);
      }
    } else if (record.item !== null && !sameItem(record.item, local)) {
      const id = copyId(
        record.id,
        new Set([...live.keys(), ...bases.keys(), ...pulled]),
      );
      live.set(record.id, record.item);
      live.set(id, { ...local, id, conflict: true as const });
    }
  };

  // Merges records another device wrote. A version authenticates one immutable record, so an older
  // or replayed one changes nothing.
  const adopt = (document: Items, records: readonly Synced[]) => {
    const live = byId(document.items);
    const bases = byId(document.synced);
    const sent = new Set(document.sent);
    const pulled = new Set(records.map(({ id }) => id));
    for (const record of records.filter(
      ({ id, version }) => version > (bases.get(id)?.version ?? 0),
    )) {
      adoptRecord({ live, bases, sent, pulled }, record);
    }
    const next = {
      items: [...live.values()],
      synced: [...bases.values()],
      sent: [...sent],
    };
    return sameDocument(document, next) ? document : next;
  };

  // The records this device can read; one that does not decode, or names another item, is
  // unreadable and changes nothing.
  const readable = (pulled: typeof PulledSchema.Type) => {
    const unreadable = new Set(pulled.unreadable);
    const records = pulled.records.flatMap(({ content, ...record }) => {
      const sealed = Option.getOrUndefined(
        decodeRecord(content ?? '', parseOptions),
      );
      if (
        sealed === undefined ||
        (sealed.item !== null && sealed.item.id !== record.id)
      ) {
        unreadable.add(record.id);
        return [];
      }
      return [{ ...record, ...sealed }];
    });
    return { records, unreadable };
  };

  // `document` knowing a committed write, unless it already knows one as new.
  const settled = (document: Items, written: Synced) => {
    const base = document.synced?.find(({ id }) => id === written.id);
    if (base !== undefined && base.version >= written.version) {
      return document;
    }
    return {
      ...document,
      synced: [
        ...(document.synced ?? []).filter(({ id }) => id !== written.id),
        written,
      ],
      sent: unsettled(document.sent ?? [], written),
    };
  };

  const semaphore = Semaphore.makeUnsafe(1);
  const signedIn = () => ownerOf(registration.getSnapshot().snapshot);
  // The items of `account`, the Product Account signed in when the action was called, so an action
  // that waited, or whose read finished, while another account signed in reads and writes nothing
  // of it.
  const opened = (account: string | undefined) =>
    Effect.gen(function* () {
      const { owner, revision, document } = yield* native(
        storage.open,
        OpenedSchema,
      );
      if (owner !== account || signedIn() !== account) {
        return yield* ownerMismatch();
      }
      return {
        owner,
        revision,
        document:
          document === null
            ? { items: [] }
            : yield* Schema.decodeEffect(DocumentSchema)(
                document,
                parseOptions,
              ).pipe(Effect.mapError(invalidDocument)),
      };
    });

  // Stores what `change` makes of `account`'s stored items and resolves it. It refuses with
  // undefined, and returning the document unchanged writes nothing.
  const changed = (
    account: string | undefined,
    change: (document: Items) => Items | undefined,
  ) =>
    Effect.gen(function* () {
      const { owner, revision, document } = yield* opened(account);
      const next = change(document);
      if (next === undefined || next === document) {
        return next;
      }
      const encoded = yield* Schema.encodeEffect(DocumentSchema)(next).pipe(
        Effect.mapError(malformed),
      );
      const committed = yield* native(
        () => storage.commit(owner, revision, encoded),
        CommittedSchema,
      );
      if (committed.owner !== owner) {
        return yield* ownerMismatch();
      }
      return next;
    }).pipe(semaphore.withPermit);

  // Resolves whether storage holds what `change` makes of the stored items.
  const changing = (change: (document: Items) => Items | undefined) =>
    runLogged(
      changed(signedIn(), change).pipe(
        Effect.map((next) => next !== undefined),
        // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
        Effect.catchTag('DraftStorageFailure', (error) =>
          report(error).pipe(Effect.as(false)),
        ),
      ),
    );

  // Publishes one change by compare-and-set from the record it was made from, remembering the
  // write first so reading it back after a lost reply is no conflict. Its version is above every
  // write of the item that may still land, so each write is told apart. Resolves whether another
  // device's write won.
  const publish = Effect.fnUntraced(function* (
    remote: NativeItemSync,
    account: string,
    {
      id,
      item,
      base,
      sent,
    }: Readonly<
      ReturnType<typeof pendingOf>[number] & { sent: readonly Sent[] }
    >,
  ) {
    const version =
      Math.max(
        base?.version ?? 0,
        ...sent.filter((each) => each.id === id).map((each) => each.version),
      ) + 1;
    const write = randomId();
    const content = yield* Schema.encodeEffect(RecordJsonSchema)({
      item,
      write,
    }).pipe(Effect.mapError(malformed));
    yield* changed(account, (stored) => ({
      ...stored,
      sent: [...(stored.sent ?? []), { id, version, write }],
    }));
    const pushed: typeof PushedSchema.Type = yield* native(
      () =>
        remote.push(account, {
          id,
          version,
          content,
          ...(base === undefined ? {} : { expectedUpdatedAt: base.updatedAt }),
        }),
      PushedSchema,
    );
    if (pushed.owner !== account) {
      return yield* ownerMismatch();
    }
    if (!pushed.committed) {
      return true;
    }
    const written = { id, version, updatedAt: pushed.updatedAt, item, write };
    yield* changed(account, (stored) => settled(stored, written));
    return false;
  });

  // One pass: adopts what other devices wrote, then publishes each change it can. A change to an
  // item whose record does not open here waits, and one stored before identifiers were bounded
  // stays on this device. Resolves whether another device's write won meanwhile.
  const pass = Effect.fnUntraced(function* (remote: NativeItemSync) {
    const account = signedIn();
    if (account === undefined) {
      return false;
    }
    const { document } = yield* opened(account);
    const pulled = yield* native(
      () =>
        remote.pull(
          account,
          (document.synced ?? []).map(({ id }) => id),
        ),
      PulledSchema,
    );
    if (pulled.owner !== account) {
      return yield* ownerMismatch();
    }
    const { records, unreadable } = readable(pulled);
    const adopted = yield* changed(account, (stored) => adopt(stored, records));
    const current = adopted ?? document;
    let conflicted = false;
    for (const change of pendingOf(current).filter(
      ({ id }) => !unreadable.has(id) && publishable(id),
    )) {
      conflicted =
        (yield* publish(remote, account, {
          ...change,
          sent: current.sent ?? [],
        })) || conflicted;
    }
    return conflicted;
  });

  const synchronize = preferencePasses(what, pass, sync);
  const changingThenPublishing = async (
    change: (document: Items) => Items | undefined,
  ) => {
    const stored = await changing(change);
    if (stored) {
      void synchronize();
    }
    return stored;
  };

  return {
    // `profile`'s items, each saying whether it has a change Private Sync does not hold yet, or
    // undefined while storage cannot read them.
    items: (profile: string) =>
      runLogged(
        opened(signedIn()).pipe(
          Effect.map(({ document }) => {
            const pending = new Set(pendingOf(document).map(({ id }) => id));
            return document.items
              .filter((each) => each.profile === profile)
              .map((each) => ({ ...each, pending: pending.has(each.id) }));
          }),
          // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
          Effect.catchTag('DraftStorageFailure', (error) =>
            report(error).pipe(Effect.as(undefined)),
          ),
        ),
      ),
    // Adds `stored` to its Profile, or replaces the Profile's item with its id, while `accepts` the
    // item stored under that id now. Resolves whether storage holds it; an item whose id native code
    // could not publish is never stored.
    save: (
      stored: Item,
      accepts: (current: Item | undefined) => boolean = () => true,
    ) =>
      publishable(stored.id)
        ? changingThenPublishing((document) =>
            accepts(document.items.find(({ id }) => id === stored.id))
              ? withItems(document, withItem(document.items, stored))
              : undefined,
          )
        : Promise.resolve(false),
    // Replaces `profile`'s item `id` with what `change` makes of it. Resolves whether storage holds
    // the result; nothing is stored while `profile` holds no item `id`.
    update: (profile: string, id: string, change: (current: Item) => Item) =>
      changingThenPublishing((document) => {
        const current = document.items.find(
          (each) => each.id === id && each.profile === profile,
        );
        return current === undefined
          ? undefined
          : withItems(document, withItem(document.items, change(current)));
      }),
    // Removes `profile`'s item `id` while `accepts` the item stored under that id now. Resolves
    // whether storage no longer holds it.
    remove: (
      profile: string,
      id: string,
      accepts: (current: Item | undefined) => boolean = () => true,
    ) =>
      changingThenPublishing((document) =>
        accepts(document.items.find((each) => each.id === id))
          ? withItems(document, withoutItem(document.items, profile, id))
          : undefined,
      ),
    // Merges Private Sync into this device's items and publishes this device's changes; resolves
    // once no pass is running.
    synchronize,
  };
}
