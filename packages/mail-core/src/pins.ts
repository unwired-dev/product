import * as Arr from 'effect/Array';
import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Order from 'effect/Order';
import * as Schema from 'effect/Schema';
import * as Semaphore from 'effect/Semaphore';

import type { Registration } from './registration.ts';

import { runLogged } from './diagnostics.ts';
import { malformed, native, ownerMismatch } from './draft-native.ts';
import {
  preferencePasses,
  PushedSchema,
  reportPreference,
} from './draft-sync.ts';
import { ownerOf } from './drafts.ts';
import { createSubscribable } from './subscribable.ts';

// A Pin: the Mailbox Connection, the Thread's identity in it and when it was pinned, in
// milliseconds since the epoch. The Thread is the provider's conversation, or one message that has
// none. A Pin never changes a provider flag or star.
const PinSchema = Schema.Struct({
  connection: Schema.NonEmptyString,
  thread: Schema.NonEmptyString,
  pinnedAt: Schema.Finite,
});
export type Pin = typeof PinSchema.Type;

// A Thread a connection stopped pinning and when, kept so a device that synchronizes later takes
// the Unpin rather than bringing the Pin back.
const UnpinnedSchema = Schema.Struct({
  connection: Schema.NonEmptyString,
  thread: Schema.NonEmptyString,
  unpinnedAt: Schema.Finite,
});
type Unpinned = typeof UnpinnedSchema.Type;

type Stored = Readonly<{
  pins: readonly Pin[];
  unpinned: readonly Unpinned[];
}>;
const DocumentSchema = Schema.fromJsonString(
  Schema.Struct({
    pins: Schema.Array(PinSchema),
    unpinned: Schema.optionalKey(Schema.Array(UnpinnedSchema)),
  }),
);
const OpenedSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  revision: Schema.Int.check(Schema.isGreaterThanOrEqualTo(0)),
  document: Schema.NullOr(DocumentSchema),
});
const CommittedSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  revision: Schema.Int.check(Schema.isGreaterThanOrEqualTo(1)),
});

// One Thread's latest Pin or Unpin in a connection and when it was made, as Private Sync holds it.
// A Pin's time is its date.
const ChangeSchema = Schema.Struct({
  thread: Schema.NonEmptyString,
  pinned: Schema.Boolean,
  at: Schema.Finite,
});
type Change = typeof ChangeSchema.Type;
// What a connection's record seals: each of its Threads' latest change.
const RecordJsonSchema = Schema.fromJsonString(
  Schema.Struct({
    connection: Schema.NonEmptyString,
    changes: Schema.Array(ChangeSchema),
  }),
);
const decodeRecord = Schema.decodeUnknownOption(RecordJsonSchema);
const PulledSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  records: Schema.Array(
    Schema.Struct({
      id: Schema.NonEmptyString,
      version: Schema.Int.check(Schema.isGreaterThanOrEqualTo(1)),
      updatedAt: Schema.Finite,
      // Decoded one by one, so a record this device cannot read changes nothing.
      pins: Schema.NullOr(Schema.String),
    }),
  ),
  unreadable: Schema.Array(Schema.NonEmptyString),
});
// Native code accepts a Private Sync record identifier of at most 200 characters.
const publishable = (connection: string) => connection.length <= 200;

// The signed-in Product Account's Pins on this device: one document native code keeps encrypted
// for the account that wrote it, like its Mail Templates. Every call rejects with 'locked' while
// the device is locked.
export interface NativePins {
  // Resolves `{ owner, revision, document }`; `document` is null when the account has none.
  readonly openPins: () => Promise<unknown>;
  // Replaces the document only from `expectedRevision` and resolves `{ owner, revision }`.
  readonly commitPins: (
    owner: string,
    expectedRevision: number,
    document: string,
  ) => Promise<unknown>;
}

// Each Mailbox Connection's Pins in Private Sync, one record per connection. Native code seals each
// record to the account and an opaque identifier derived from the connection's, so Convex holds
// only ciphertext. Every call rejects with 'unavailable' while this device holds no keys or Product
// Sign-In session.
export interface NativePinSync {
  // Resolves `{ owner, records: [{ id, version, updatedAt, pins }], unreadable }`, `pins` being the
  // JSON the record seals. `unreadable` names the connections of `known` whose record exists but
  // does not open here.
  readonly pullPins: (
    owner: string,
    known: readonly string[],
  ) => Promise<unknown>;
  // Writes connection `id`'s record, sealing `pins`, only while it is still at `expectedUpdatedAt`
  // (absent: while there is none). Resolves `{ owner, committed, updatedAt? }`.
  readonly pushPins: (
    owner: string,
    record: Readonly<{
      id: string;
      version: number;
      pins: string;
      expectedUpdatedAt?: number;
    }>,
  ) => Promise<unknown>;
}

const report = reportPreference('Pin');

// The Thread a message is pinned as: its provider conversation, or the message itself when it has
// none, as an IMAP message.
export const pinnedThread = (
  message: Readonly<{ id: string; threadId?: string }>,
) =>
  message.threadId === undefined || message.threadId === ''
    ? message.id
    : message.threadId;

const isPin =
  (connection: string, thread: string) =>
  (pin: Readonly<{ connection: string; thread: string }>) =>
    pin.connection === connection && pin.thread === thread;

// `connection`'s changes this device holds: a Pin for each pinned Thread and an Unpin for each
// Thread it stopped pinning.
const changesOf = (stored: Stored, connection: string): Change[] => [
  ...stored.pins
    .filter((pin) => pin.connection === connection)
    .map(({ thread, pinnedAt }) => ({ thread, pinned: true, at: pinnedAt })),
  ...stored.unpinned
    .filter((unpinned) => unpinned.connection === connection)
    .map(({ thread, unpinnedAt }) => ({
      thread,
      pinned: false,
      at: unpinnedAt,
    })),
];

// Each Thread's later change; at the same instant an Unpin wins, so devices converge whatever
// order they merge in.
const merged = (changes: readonly Change[]) => {
  const latest = new Map<string, Change>();
  for (const change of changes) {
    const kept = latest.get(change.thread);
    latest.set(
      change.thread,
      kept === undefined ||
        change.at > kept.at ||
        (change.at === kept.at && !change.pinned)
        ? change
        : kept,
    );
  }
  return Arr.sort(
    latest.values(),
    Order.mapInput(Order.String, ({ thread }: Change) => thread),
  );
};
const sameChanges = Schema.toEquivalence(Schema.Array(ChangeSchema));

// `stored` with `remote`, another device's changes of `connection`, merged in.
const adopt = (
  stored: Stored,
  connection: string,
  remote: readonly Change[],
): Stored => {
  const local = merged(changesOf(stored, connection));
  const next = merged([...local, ...remote]);
  if (sameChanges(local, next)) {
    return stored;
  }
  const latest = new Map(next.map((change) => [change.thread, change]));
  return {
    pins: [
      ...stored.pins.flatMap((pin) => {
        if (pin.connection !== connection) {
          return [pin];
        }
        const change = latest.get(pin.thread);
        if (change?.pinned !== true) {
          return [];
        }
        return [{ ...pin, pinnedAt: change.at }];
      }),
      ...next
        .filter(
          ({ thread, pinned }) =>
            pinned && !stored.pins.some(isPin(connection, thread)),
        )
        .map(({ thread, at }) => ({ connection, thread, pinnedAt: at })),
    ],
    unpinned: [
      ...stored.unpinned.filter(
        (unpinned) => unpinned.connection !== connection,
      ),
      ...next
        .filter(({ pinned }) => !pinned)
        .map(({ thread, at }) => ({ connection, thread, unpinnedAt: at })),
    ],
  };
};

// The records this device can read; one that does not decode, or names another connection, is
// unreadable and changes nothing.
const readable = (pulled: typeof PulledSchema.Type) => {
  const unreadable = new Set(pulled.unreadable);
  const records = pulled.records.flatMap(({ pins, ...record }) => {
    const sealed = Option.getOrUndefined(decodeRecord(pins ?? ''));
    if (sealed?.connection !== record.id) {
      unreadable.add(record.id);
      return [];
    }
    return [{ ...record, changes: merged(sealed.changes) }];
  });
  return { records, unreadable };
};

// The connections that have changes on this device.
const connectionsOf = (stored: Stored) => [
  ...new Set(
    [...stored.pins, ...stored.unpinned].map(({ connection }) => connection),
  ),
];

// `stored` with `connection`'s Thread `thread` unpinned now or after its Pin, even when the clock
// went back.
const unpinning = (
  stored: Stored,
  connection: string,
  thread: string,
): Stored => {
  const pin = stored.pins.find(isPin(connection, thread));
  return pin === undefined
    ? stored
    : {
        pins: stored.pins.filter((kept) => kept !== pin),
        unpinned: [
          ...stored.unpinned.filter((kept) => !isPin(connection, thread)(kept)),
          {
            connection,
            thread,
            unpinnedAt: Math.max(Date.now(), pin.pinnedAt + 1),
          },
        ],
      };
};

// `stored` with `connection`'s Thread `thread` pinned; one already pinned keeps its first date.
const pinning =
  (connection: string, thread: string) =>
  (stored: Stored): Stored => {
    if (stored.pins.some(isPin(connection, thread))) {
      return stored;
    }
    const unpinned = stored.unpinned.find(isPin(connection, thread));
    return {
      pins: [
        ...stored.pins,
        {
          connection,
          thread,
          // After the Unpin it ends, even when the clock went back.
          pinnedAt: Math.max(Date.now(), (unpinned?.unpinnedAt ?? 0) + 1),
        },
      ],
      unpinned: stored.unpinned.filter((kept) => kept !== unpinned),
    };
  };
const unpinningOf =
  (connection: string, thread: string) =>
  (stored: Stored): Stored =>
    unpinning(stored, connection, thread);

// Each pinned Thread, stored on this device without network access. With `sync`, Pins also
// synchronize through Private Sync: after each Pin or Unpin and on `synchronize`.
export function createPins(
  storage: NativePins,
  registration: Pick<Registration, 'getSnapshot'>,
  sync?: Readonly<{
    native: NativePinSync;
    // Called when native code purged the account because this device was removed.
    removed?: () => void;
    // Adopts a key epoch another device's removal moved the account to.
    adoptKeyRotation?: () => Promise<unknown>;
  }>,
) {
  const semaphore = Semaphore.makeUnsafe(1);
  // Holds each `changeEach`, so the next one waits for it.
  const batching = Semaphore.makeUnsafe(1);
  // Counts kept Pins and Unpins, so hosts read the Pins again after each, also one storage already
  // held: a host whose last read failed then recovers.
  const changes = createSubscribable(0);
  const changed = () => {
    changes.set(changes.getSnapshot() + 1);
  };
  const signedIn = () => ownerOf(registration.getSnapshot().snapshot);
  // The Pins of `account`, the Product Account signed in when the action was called, so an action
  // that waited, or whose read finished, while another account signed in reads and writes nothing
  // of it.
  const opened = (account: string | undefined) =>
    Effect.gen(function* () {
      const { owner, revision, document } = yield* native(
        storage.openPins,
        OpenedSchema,
      );
      if (owner !== account || signedIn() !== account) {
        return yield* ownerMismatch();
      }
      return { owner, revision, pins: [], unpinned: [], ...document };
    });

  // Replaces the stored Pins and Unpins from the revision `read` read.
  const commit = (
    { owner, revision }: Readonly<{ owner: string; revision: number }>,
    { pins, unpinned }: Stored,
  ) =>
    Effect.gen(function* () {
      const document = yield* Schema.encodeEffect(DocumentSchema)({
        pins,
        ...(unpinned.length === 0 ? {} : { unpinned }),
      }).pipe(Effect.mapError(malformed));
      const committed = yield* native(
        () => storage.commitPins(owner, revision, document),
        CommittedSchema,
      );
      if (committed.owner !== owner) {
        return yield* ownerMismatch();
      }
    });

  // Writes `connection`'s changes by compare-and-set from `record`, the one this pass read, when
  // they differ from it. Resolves whether another device's write won.
  const publish = Effect.fnUntraced(function* (
    remote: NativePinSync,
    account: string,
    {
      connection,
      changes: latest,
      record,
    }: Readonly<{
      connection: string;
      changes: readonly Change[];
      record:
        | Readonly<{
            version: number;
            updatedAt: number;
            changes: readonly Change[];
          }>
        | undefined;
    }>,
  ) {
    if (record !== undefined && sameChanges(record.changes, latest)) {
      return false;
    }
    const pins = yield* Schema.encodeEffect(RecordJsonSchema)({
      connection,
      changes: latest,
    }).pipe(Effect.mapError(malformed));
    const pushed = yield* native(
      () =>
        remote.pushPins(account, {
          id: connection,
          version: (record?.version ?? 0) + 1,
          pins,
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

  // One pass: merges every connection's record into this device's Pins, then writes by
  // compare-and-set each record the merge changed. A connection whose record does not open here
  // keeps its record. Resolves whether another device's write won meanwhile.
  const pass = Effect.fnUntraced(function* (remote: NativePinSync) {
    const account = signedIn();
    if (account === undefined) {
      return false;
    }
    const before = yield* opened(account);
    const pulled = yield* native(
      () => remote.pullPins(account, connectionsOf(before)),
      PulledSchema,
    );
    if (pulled.owner !== account) {
      return yield* ownerMismatch();
    }
    const { records, unreadable } = readable(pulled);
    const stored = yield* Effect.gen(function* () {
      const read = yield* opened(account);
      const next = records.reduce<Stored>(
        (document, { id, changes: remoteChanges }) =>
          adopt(document, id, remoteChanges),
        read,
      );
      if (next !== read) {
        yield* commit(read, next);
        changed();
      }
      return next;
    }).pipe(semaphore.withPermit);
    let conflicted = false;
    for (const connection of connectionsOf(stored).filter(
      (id) => !unreadable.has(id) && publishable(id),
    )) {
      conflicted =
        (yield* publish(remote, account, {
          connection,
          changes: merged(changesOf(stored, connection)),
          record: records.find(({ id }) => id === connection),
        })) || conflicted;
    }
    return conflicted;
  });

  const synchronize = preferencePasses('Pin', pass, sync);

  // Resolves whether storage holds what `change` makes of the stored Pins, and then publishes it;
  // returning them unchanged writes nothing. No connection or Thread is refused.
  const changing = async (
    connection: string,
    thread: string,
    change: (stored: Stored) => Stored,
  ) => {
    if (connection === '' || thread === '') {
      return false;
    }
    const account = signedIn();
    const stored = await runLogged(
      Effect.gen(function* () {
        const read = yield* opened(account);
        const next = change(read);
        if (next !== read) {
          yield* commit(read, next);
        }
        changed();
        return true;
      }).pipe(
        semaphore.withPermit,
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

  return {
    // Calls `listener` after each Pin or Unpin storage holds, also one Private Sync brought.
    subscribe: changes.subscribe,
    // The Pins of `connections`, such as a Mail Profile's, or undefined while storage cannot read
    // them.
    pins: (connections: readonly string[]) =>
      runLogged(
        opened(signedIn()).pipe(
          Effect.map(({ pins }) =>
            pins.filter((pin) => connections.includes(pin.connection)),
          ),
          // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
          Effect.catchTag('DraftStorageFailure', (error) =>
            report(error).pipe(Effect.as(undefined)),
          ),
        ),
      ),
    // Pins `connection`'s Thread `thread`; one already pinned keeps its first date.
    pin: (connection: string, thread: string) =>
      changing(connection, thread, pinning(connection, thread)),
    // Unpins `connection`'s Thread `thread` alone, keeping the Unpin for Private Sync.
    unpin: (connection: string, thread: string) =>
      changing(connection, thread, unpinningOf(connection, thread)),
    // Pins, or unpins when `pinned`, each of `threads` in turn for the Product Account signed in
    // now, after any earlier call finished. Resolves those storage refused and does not hold as
    // asked, with how many it did not already hold as asked; it stops, resolving undefined, when no
    // account is signed in or another one signs in meanwhile.
    changeEach: (
      threads: ReadonlyArray<Readonly<{ connection: string; thread: string }>>,
      pinned: boolean,
    ) => {
      const account = signedIn();
      const batch = Effect.promise(async () => {
        const refused: Array<(typeof threads)[number]> = [];
        let asked = 0;
        for (const each of threads) {
          // Checked in the same turn `changing` reads the account it writes.
          if (account === undefined || signedIn() !== account) {
            return undefined;
          }
          const { connection, thread } = each;
          const change = (pinned ? unpinningOf : pinning)(connection, thread);
          let held = false;
          const kept = await changing(connection, thread, (stored) => {
            const next = change(stored);
            held = next === stored;
            return next;
          });
          asked += held ? 0 : 1;
          if (!kept) {
            refused.push(each);
          }
        }
        // A Thread whose read failed may already be as asked: storage is read once more to tell, and
        // hosts read the Pins again when it is.
        const stored =
          refused.length === 0 || signedIn() !== account
            ? undefined
            : await runLogged(
                opened(account).pipe(Effect.orElseSucceed(() => undefined)),
              );
        if (signedIn() !== account) {
          return undefined;
        }
        const left =
          stored === undefined
            ? refused
            : refused.filter(
                ({ connection, thread }) =>
                  stored.pins.some(isPin(connection, thread)) === pinned,
              );
        if (left.length < refused.length) {
          changed();
        }
        return { refused: left, asked: asked - (refused.length - left.length) };
      });
      return runLogged(batch.pipe(batching.withPermit));
    },
    // Carries `connection`'s Pin of Thread `from` to `to`, keeping its date, also where `to` was
    // pinned again since, as an IMAP message's to the ID a move gave it; without `to`, the Pin is
    // removed. Private Sync carries it as an Unpin of `from` and a Pin of `to`.
    move: (connection: string, from: string, to: string | undefined) =>
      changing(connection, from, (stored) => {
        const moved = stored.pins.find(isPin(connection, from));
        if (moved === undefined) {
          return stored;
        }
        const left = unpinning(stored, connection, from);
        return to === undefined
          ? left
          : {
              pins: [
                ...left.pins.filter((pin) => !isPin(connection, to)(pin)),
                { ...moved, thread: to },
              ],
              unpinned: left.unpinned.filter(
                (kept) => !isPin(connection, to)(kept),
              ),
            };
      }),
    // Merges Private Sync into this device's Pins and publishes this device's changes; resolves
    // once no pass is running.
    synchronize,
  };
}
export type Pins = ReturnType<typeof createPins>;
