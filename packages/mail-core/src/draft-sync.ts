import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Result from 'effect/Result';
import * as Schema from 'effect/Schema';

import type { Draft, Synced, SyncedAsset } from './draft-model.ts';
import type { DraftStorageFailure } from './draft-native.ts';

import {
  rejectionCode,
  rejectionDiagnostic,
  runLogged,
} from './diagnostics.ts';
import {
  DraftSchema,
  ImportedSchema,
  SyncedSchema,
  sameContent,
  syncedAssets,
} from './draft-model.ts';
import { malformed, native, ownerMismatch } from './draft-native.ts';

// The Product Account's Drafts in End-to-End Encrypted Product Sync, one record per Draft. Native
// code seals every record and asset chunk to the account, its opaque identifier and key epoch, so
// Convex holds only ciphertext; JavaScript never handles key material. Every call rejects with
// 'unavailable' while this device holds no keys or Product Sign-In session.
export interface NativeDraftSync {
  // Resolves `{ owner, records: [{ id, version, updatedAt, draft }], unreadable }`, `draft` being
  // the Draft's JSON. Only records that open on this device and are sealed under their own Draft's
  // identifier are listed. `unreadable` names the Drafts of `known` whose record exists but does
  // not, so it is never mistaken for a deletion; such a record is never shown or replaced.
  readonly pullDrafts: (
    owner: string,
    known: readonly string[],
  ) => Promise<unknown>;
  // Writes Draft `id`'s record, or a sealed tombstone when `draft` is null, only while it is still at
  // `expectedUpdatedAt` (absent: while there is none). Resolves `{ owner, committed, updatedAt? }`.
  readonly pushDraft: (
    owner: string,
    record: Readonly<{
      id: string;
      version: number;
      draft: string | null;
      expectedUpdatedAt?: number;
    }>,
  ) => Promise<unknown>;
  // Seals a complete asset's verified bytes in chunks under its identifier and digest. Resolves
  // `{ owner }`; repeating it uploads nothing new.
  readonly uploadDraftAsset: (
    owner: string,
    asset: SyncedAsset,
  ) => Promise<unknown>;
  // Opens all cloud chunks, checks them against size and digest, and stores the verified bytes.
  // Resolves `{ owner, size, digest }`;
  // rejects with 'attachment-missing' when a chunk is missing or does not open.
  readonly downloadDraftAsset: (
    owner: string,
    asset: SyncedAsset,
  ) => Promise<unknown>;
}
const PulledSchema = Schema.Struct({
  owner: Schema.NonEmptyString,
  records: Schema.Array(
    Schema.Struct({
      id: Schema.NonEmptyString,
      version: Schema.Int.check(Schema.isGreaterThanOrEqualTo(1)),
      updatedAt: Schema.Finite,
      // Decoded one by one, so a record from a newer format stays read-only rather than failing all.
      draft: Schema.NullOr(Schema.String),
    }),
  ),
  unreadable: Schema.Array(Schema.NonEmptyString),
});
// A compare-and-set write's reply, also for Mail Templates.
export const PushedSchema = Schema.Union([
  Schema.Struct({
    owner: Schema.NonEmptyString,
    committed: Schema.Literal(false),
  }),
  Schema.Struct({
    owner: Schema.NonEmptyString,
    committed: Schema.Literal(true),
    updatedAt: Schema.Finite,
  }),
]);
const OwnedSchema = Schema.Struct({ owner: Schema.NonEmptyString });

const encodeDraft = (draft: Draft) =>
  Schema.encodeEffect(Schema.fromJsonString(DraftSchema))(draft).pipe(
    Effect.mapError(malformed),
  );
const decodeDraft = Schema.decodeUnknownOption(
  Schema.fromJsonString(DraftSchema),
);

export const notifyRemoval = (
  error: Readonly<Pick<DraftStorageFailure, 'cause'>>,
  removed: (() => void) | undefined,
) => {
  if (rejectionCode(error.cause) === 'mailbox-revoked') {
    removed?.();
  }
};

// For a synced Profile preference such as Mail Templates or Blocked Senders, named by `what`: locked
// storage is expected while the device is locked, and Private Sync is expected to be unavailable
// without keys or a session or after a removal moved the key epoch; anything else is logged.
export const reportPreference =
  (what: string) =>
  (
    error: Readonly<Pick<DraftStorageFailure, 'kind' | 'cause' | 'diagnostic'>>,
  ) =>
    error.kind === 'locked' ||
    ['unavailable', 'key-rotation-required'].includes(
      rejectionCode(error.cause) ?? '',
    )
      ? Effect.void
      : Effect.logError(`${what} storage failed:`, error.diagnostic);

// Runs one owner's synchronization passes and resolves once they settle; a defect rejects. Passes
// run one at a time, and a request during one runs another after it. A pass another device's
// write overtook runs again, at most `attemptLimit` times. A write refused at an older key epoch
// ends this workflow's run so Registration adopts the newer epoch through its own boundary; the
// request then passes again, or with `retryAfterAdoption` false leaves that to the next request.
const syncPasses = (
  pass: () => Effect.Effect<boolean | undefined, DraftStorageFailure>,
  report: (
    error: Readonly<Pick<DraftStorageFailure, 'kind' | 'cause' | 'diagnostic'>>,
  ) => Effect.Effect<void>,
  options: Readonly<{
    removed: (() => void) | undefined;
    adopt: () => Promise<unknown>;
    retryAfterAdoption: boolean;
  }>,
) => {
  const attemptLimit = 3;
  // Resolves the attempt to resume at once a newer key epoch is adopted.
  const attempts = Effect.fnUntraced(function* (from: number) {
    for (let attempt = from; attempt < attemptLimit; attempt += 1) {
      const outcome = yield* pass().pipe(
        Effect.map((conflicted) => (conflicted === true ? 'again' : 'done')),
        Effect.catchTag('DraftStorageFailure', (error) => {
          notifyRemoval(error, options.removed);
          return report(error).pipe(
            Effect.as(
              rejectionCode(error.cause) === 'key-rotation-required'
                ? 'adopt'
                : 'done',
            ),
          );
        }),
      );
      if (outcome === 'adopt') {
        return attempt + 1;
      }
      if (outcome === 'done') {
        return undefined;
      }
    }
    return undefined;
  });
  let requested = false;
  // Continues a request at `from`, then serves the requests made meanwhile.
  const workflow = Effect.fnUntraced(function* (from: number) {
    let resume = yield* attempts(from);
    while (resume === undefined && requested) {
      requested = false;
      resume = yield* attempts(0);
    }
    return resume;
  });
  let passing: Promise<void> | undefined = undefined;
  return async () => {
    requested = true;
    passing ??= (async () => {
      // A defect or interruption rejects the pass; the next request must still start a new one.
      try {
        let from = attemptLimit;
        for (;;) {
          const resume = await runLogged(workflow(from));
          // A request made while the run settled is seen here, before `passing` clears.
          if (resume === undefined && !requested) {
            break;
          }
          if (resume !== undefined) {
            await options.adopt();
          }
          from =
            resume !== undefined && options.retryAfterAdoption
              ? resume
              : attemptLimit;
        }
      } finally {
        passing = undefined;
      }
    })();
    await passing;
  };
};

// Synchronizes a synced Profile preference by `pass`, which resolves whether another device's
// write overtook it, through `syncPasses`. The result logs an unexpected defect rather than
// rejecting, so lifecycle and change requests need no handler.
export const preferencePasses = <Remote>(
  what: string,
  pass: (remote: Remote) => Effect.Effect<boolean, DraftStorageFailure>,
  sync:
    | Readonly<{
        native: Remote;
        removed?: () => void;
        adoptKeyRotation?: () => Promise<unknown>;
      }>
    | undefined,
) => {
  const passes =
    sync === undefined
      ? undefined
      : syncPasses(() => pass(sync.native), reportPreference(what), {
          removed: sync.removed,
          adopt: async () => sync.adoptKeyRotation?.(),
          retryAfterAdoption: true,
        });
  return async () => {
    if (passes === undefined) {
      return;
    }
    try {
      await passes();
    } catch (error) {
      await runLogged(
        Effect.logError(
          `${what} synchronization failed:`,
          rejectionDiagnostic(error),
        ),
      );
    }
  };
};

// Without keys or a session, Product Sync is expected to be unavailable, and a write sealed under an
// earlier key epoch is expected after a removal; the next pass retries.
const quietly = (
  error: Readonly<Pick<DraftStorageFailure, 'cause' | 'diagnostic'>>,
) =>
  ['unavailable', 'key-rotation-required'].includes(
    rejectionCode(error.cause) ?? '',
  )
    ? Effect.void
    : Effect.logError('Draft synchronization failed:', error.diagnostic);

export const equivalentSynced = Schema.toEquivalence(
  Schema.Array(SyncedSchema),
);
const sameRecord = Schema.toEquivalence(Schema.NullOr(DraftSchema));
export const matchesPending = (prior: Synced, published: Synced) =>
  prior.pending?.version === published.version &&
  sameRecord(prior.pending.draft, published.draft);
// An earlier store's late reply cannot replace a newer floor or another admitted write.
export const canRecord = (prior: Synced | undefined, written: Synced) => {
  if (prior?.updatedAt === undefined || written.version > prior.version) {
    return true;
  }
  if (written.version < prior.version) {
    return false;
  }
  return (
    prior.updatedAt === written.updatedAt &&
    sameRecord(prior.draft, written.draft) &&
    (prior.pending === undefined || equivalentSynced([prior], [written]))
  );
};
const acceptsVersion = (draft: Draft | null, version: number, prior: Synced) =>
  prior.updatedAt === undefined ||
  version > prior.version ||
  (version === prior.version && sameRecord(prior.draft, draft));
// The prior record may be read while another store's attempted update is still in flight.
const retainedPending = (prior: Synced | undefined, version: number) =>
  prior?.pending !== undefined && version === prior.version
    ? { pending: prior.pending }
    : {};
const readRecord = (
  {
    id,
    version,
    updatedAt,
    draft: json,
  }: (typeof PulledSchema.Type)['records'][number],
  prior: Synced | undefined,
): Synced | undefined => {
  const draft = json === null ? null : Option.getOrUndefined(decodeDraft(json));
  // A version authenticates one immutable record; equal versions cannot change content.
  if (
    draft === undefined ||
    (draft !== null && draft.id !== id) ||
    (prior !== undefined && !acceptsVersion(draft, version, prior))
  ) {
    return undefined;
  }
  return {
    id,
    draft,
    version,
    updatedAt,
    ...retainedPending(prior, version),
    ...(prior?.removedHere === true && version === prior.version
      ? { removedHere: true }
      : {}),
  };
};
export const syncedDrafts = (entries: readonly Synced[]) =>
  entries.flatMap(({ draft }) => (draft === null ? [] : [draft]));

export type Pulled = typeof PulledSchema.Type;

export const readRecords = (
  synced: readonly Synced[],
  { records, unreadable }: Pulled,
) => {
  const read = new Map(synced.map((entry) => [entry.id, entry]));
  const skipped = new Set(unreadable);
  const present = new Set(records.map(({ id }) => id));
  // Absence cannot erase a confirmed version floor or an intent whose write may still arrive.
  for (const { id, updatedAt } of synced) {
    if (!present.has(id) && updatedAt !== undefined) {
      skipped.add(id);
    }
  }
  const latest: Synced[] = [];
  for (const record of records) {
    const entry = readRecord(record, read.get(record.id));
    if (entry === undefined) {
      skipped.add(record.id);
    } else {
      latest.push(entry);
    }
  }
  // A record this pass cannot read keeps this device's base for it.
  latest.push(
    ...synced.filter(
      ({ id, updatedAt }) =>
        skipped.has(id) || (updatedAt === undefined && !present.has(id)),
    ),
  );
  return { latest, skipped };
};

const uploadAsset = Effect.fnUntraced(function* (
  account: string,
  remote: NativeDraftSync,
  asset: SyncedAsset,
) {
  const upload = yield* Effect.result(
    native(() => remote.uploadDraftAsset(account, asset), OwnedSchema),
  );
  if (Result.isSuccess(upload)) {
    if (upload.success.owner !== account) {
      return yield* ownerMismatch();
    }
    return;
  }
  if (rejectionCode(upload.failure.cause) === 'mailbox-revoked') {
    return yield* upload.failure;
  }
  // An offline copy may never have downloaded these retained cloud bytes.
  const fetched = yield* native(
    () => remote.downloadDraftAsset(account, asset),
    ImportedSchema,
  );
  if (
    fetched.owner !== account ||
    fetched.digest !== asset.digest ||
    fetched.size !== asset.size
  ) {
    return yield* ownerMismatch();
  }
});

const recovering = (draft: Draft | null, prior: Synced | undefined) =>
  draft !== null && prior?.pending !== undefined;
// Discard publishes directly; retained Drafts recover the admitted payload before newer edits.
const publicationDraft = (retained: Draft | null, prior: Synced | undefined) =>
  retained === null ? null : (prior?.pending?.draft ?? retained);

const pushing = Effect.fnUntraced(function* (
  remote: NativeDraftSync,
  {
    current,
    account,
    drafts,
    synced,
    skipped,
  }: SyncContext & Readonly<{ skipped: ReadonlySet<string> }>,
  local: LocalDraftSync,
) {
  let conflicted = false;
  const read = new Map(synced.map((entry) => [entry.id, entry]));
  const uploaded = syncedAssets(syncedDrafts(synced));
  const upload = Effect.fnUntraced(function* (draft: Draft) {
    for (const [key, asset] of syncedAssets([draft])) {
      if (!uploaded.has(key)) {
        yield* uploadAsset(account, remote, asset);
        uploaded.set(key, asset);
      }
    }
  });
  const stillHeld = (id: string, draft: Draft | null) => {
    const held = local.context();
    return (
      held?.current === current &&
      (draft === null ||
        sameContent(
          held.drafts.find((entry) => entry.id === id),
          draft,
        ))
    );
  };
  // Recheck after uploads, then retain the exact write through an uncertain reply or local save.
  const announce = Effect.fnUntraced(function* (
    entry: Readonly<{ id: string; draft: Draft | null; version: number }>,
    prior: Synced | undefined,
  ) {
    if (entry.draft === null) {
      return 'send' as const;
    }
    if (prior?.pending !== undefined) {
      return (yield* local.record(current, account, prior))
        ? ('send' as const)
        : ('stop' as const);
    }
    if (!stillHeld(entry.id, entry.draft)) {
      return 'skip' as const;
    }
    return (yield* local.record(
      current,
      account,
      prior?.updatedAt === undefined
        ? { ...entry, draft: entry.draft }
        : { ...prior, pending: { draft: entry.draft, version: entry.version } },
    ))
      ? ('send' as const)
      : ('stop' as const);
  });
  const settle = Effect.fnUntraced(function* (
    entry: Readonly<{ id: string; draft: Draft | null; version: number }>,
    prior: Synced | undefined,
    pushed: typeof PushedSchema.Type,
  ) {
    if (pushed.owner !== account) {
      return yield* ownerMismatch();
    }
    if (pushed.committed) {
      return yield* local.record(current, account, {
        ...entry,
        updatedAt: pushed.updatedAt,
        ...(entry.draft === null ? { removedHere: true } : {}),
      });
    }
    conflicted = true;
    if (prior?.updatedAt === undefined) {
      return true;
    }
    // A shared local store may have saved Discard while this request was in flight.
    // Rebase the live durable entry before deriving a remote conflict from stale content.
    const held = local.context()?.synced.find(({ id }) => id === entry.id);
    return held !== undefined && (yield* local.record(current, account, held));
  });
  const push = Effect.fnUntraced(function* (
    id: string,
    draft: Draft | null,
    prior: Synced | undefined,
  ) {
    // Settle the exact admitted write before admitting a different payload at the same CAS.
    // Newer local content stays separate and is reconciled by the following pull.
    const recovery = recovering(draft, prior);
    const version = (prior?.version ?? 0) + 1;
    const json = draft === null ? null : yield* encodeDraft(draft);
    const expectedUpdatedAt = prior?.updatedAt;
    const step = yield* announce({ id, draft, version }, prior);
    if (step !== 'send') {
      return step === 'skip';
    }
    // Recording can await storage while Discard or a newer edit changes the live Draft.
    if (recovery ? !local.live(current) : !stillHeld(id, draft)) {
      return true;
    }
    const pushed = yield* native(
      () =>
        remote.pushDraft(account, {
          id,
          version,
          draft: json,
          ...(expectedUpdatedAt === undefined ? {} : { expectedUpdatedAt }),
        }),
      PushedSchema,
    );
    return yield* settle({ id, draft, version }, prior, pushed);
  });
  const changed = drafts
    .filter((draft) => {
      const prior = read.get(draft.id);
      return (
        !skipped.has(draft.id) &&
        (prior?.pending !== undefined ||
          prior?.updatedAt === undefined ||
          !sameContent(prior.draft ?? undefined, draft))
      );
    })
    .map((draft) => ({ id: draft.id, draft, prior: read.get(draft.id) }));
  const kept = new Set(drafts.map(({ id }) => id));
  const removed = [...read.values()]
    .filter(
      ({ id, draft }) => draft !== null && !kept.has(id) && !skipped.has(id),
    )
    .map((prior) => ({ id: prior.id, draft: null, prior }));
  for (const { id, draft: retained, prior } of [...changed, ...removed]) {
    if (!local.live(current)) {
      return conflicted;
    }
    const draft = publicationDraft(retained, prior);
    if (draft !== null) {
      yield* upload(draft);
    }
    if (!local.live(current)) {
      return conflicted;
    }
    if (!(yield* push(id, draft, prior))) {
      return false;
    }
    if (recovering(draft, prior)) {
      return true;
    }
  }
  return conflicted;
});

export type DraftSyncOptions = Readonly<{
  native: NativeDraftSync;
  delay?: number;
  removed?: () => void;
  // A removal moved the account to a newer key epoch; the next pass seals its writes at it.
  adoptKeyRotation?: () => Promise<unknown>;
}>;

type SyncContext = Readonly<{
  current: number;
  account: string;
  drafts: readonly Draft[];
  synced: readonly Synced[];
}>;

type LocalDraftSync = Readonly<{
  context: () => SyncContext | undefined;
  live: (current: number) => boolean;
  adopt: (
    current: number,
    account: string,
    pulled: Pulled,
  ) => Effect.Effect<ReadonlySet<string> | undefined>;
  record: (
    current: number,
    account: string,
    written: Synced,
  ) => Effect.Effect<boolean>;
}>;

// Owns network passes and edit debounce; the store owns atomic local merges and durable bases.
export function createDraftSynchronizer(
  options: DraftSyncOptions | undefined,
  local: LocalDraftSync,
) {
  const synchronizing = Effect.fnUntraced(function* (remote: NativeDraftSync) {
    const context = local.context();
    if (context === undefined) {
      return;
    }
    const { current, account } = context;
    const known = context.synced.map(({ id }) => id);
    const pulled = yield* native(
      () => remote.pullDrafts(account, known),
      PulledSchema,
    );
    if (pulled.owner !== account) {
      return yield* ownerMismatch();
    }
    const skipped = yield* local.adopt(current, account, pulled);
    const latest = local.context();
    if (
      skipped === undefined ||
      latest === undefined ||
      latest.current !== current
    ) {
      return;
    }
    return yield* pushing(remote, { ...latest, skipped }, local);
  });

  const remote = options?.native;
  const passes =
    remote === undefined
      ? undefined
      : syncPasses(() => synchronizing(remote), quietly, {
          removed: options?.removed,
          // Store actions own their Effect run; the next request retries the refused write.
          adopt: async () => {
            // A synchronous defect rejects the request; only the adoption's rejection is logged.
            const adoption = options?.adoptKeyRotation?.();
            try {
              await adoption;
            } catch (error) {
              await runLogged(
                Effect.logError(
                  'Draft key rotation adoption failed:',
                  rejectionDiagnostic(error),
                ),
              );
            }
          },
          retryAfterAdoption: false,
        });
  const synchronize = async () => {
    await passes?.();
  };
  // Automatic passes log a rejection rather than leaving it unhandled.
  const background = async () => {
    try {
      await synchronize();
    } catch (error) {
      await runLogged(
        Effect.logError(
          'Draft synchronization failed:',
          rejectionDiagnostic(error),
        ),
      );
    }
  };
  let timer: ReturnType<typeof setTimeout> | undefined = undefined;
  // Edits synchronize once they pause, rather than once per keystroke.
  const schedule = () => {
    if (options !== undefined) {
      clearTimeout(timer);
      timer = setTimeout(() => {
        timer = undefined;
        void background();
      }, options.delay ?? 2000);
    }
  };
  return { synchronize, background, schedule };
}
