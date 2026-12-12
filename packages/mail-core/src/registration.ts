import type { Translate } from '@private-email/localization';

import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Predicate from 'effect/Predicate';
import * as Schema from 'effect/Schema';
import * as Semaphore from 'effect/Semaphore';

import type { FoundServers, ImapSetup } from './imap-setup.ts';
import type {
  ChosenFolders,
  MailboxConnection,
  MailGrantProvider,
  PrivateSync,
  ProfileColor,
  ProfileStyle,
  RegistrationSnapshot,
  SignInProvider,
} from './registration-snapshot.ts';
import type {
  MailboxSettingsAccess,
  NativeRegistrationVault,
} from './registration-vault.ts';
import type { SemanticDocument } from './semantic-document.ts';

import {
  decodeDiagnostic,
  rejectionCode,
  rejectionDiagnostic,
  runLogged,
} from './diagnostics.ts';
import {
  DiscoveredServersSchema,
  discoveredFields,
  discoveryDomain,
} from './imap-setup.ts';
import { createRegistrationFlow } from './registration-flow.ts';
import {
  RegistrationSnapshotSchema,
  defaultProfile,
  mailboxesOf,
  trustedDevicesOf,
} from './registration-snapshot.ts';
import { SemanticDocumentSchema } from './semantic-document.ts';

// A malformed native capability cannot offer an authorization action.
export const microsoftMailAvailable = Schema.is(
  Schema.Struct({ microsoftMail: Schema.Literal(true) }),
);

// The Mail Profiles that own one of `mailboxes`, the default Profile first: the groups whose order
// Settings › Accounts arranges.
export const orderedProfiles = (
  profiles: ReadonlyArray<Readonly<{ id: string }>>,
  mailboxes: ReadonlyArray<Readonly<{ profile: string }>>,
) =>
  [defaultProfile, ...profiles.map(({ id }) => id)].filter((profile) =>
    mailboxes.some((mailbox) => mailbox.profile === profile),
  );

// Makes `change` for each of `profiles` in turn and returns those whose order the store refused.
export const refusedOrders = async (
  store: Readonly<{ getSnapshot: () => Readonly<{ orderFailure?: string }> }>,
  profiles: readonly string[],
  change: (profile: string) => Promise<unknown>,
) => {
  const refused: string[] = [];
  for (const profile of profiles) {
    await change(profile);
    if (store.getSnapshot().orderFailure === profile) {
      refused.push(profile);
    }
  }
  return refused;
};

// A Mailbox Connection's display Color in words, or No color without one.
export const connectionColorName = (
  t: Translate,
  color: ProfileColor | undefined,
) =>
  t(color === undefined ? 'connectionColors.none' : `profiles.colors.${color}`);

// Why the `chosen` Color was not saved for `connection`, which keeps its `current` one.
export const connectionColorFailure = (
  t: Translate,
  {
    chosen,
    current,
  }: Readonly<{
    chosen: ProfileColor | undefined;
    current: ProfileColor | undefined;
  }>,
  connection: string,
) =>
  t('connectionColors.saveFailed', {
    color: connectionColorName(t, chosen),
    connection,
    current: connectionColorName(t, current),
    ...(chosen === undefined && { context: 'cleared' }),
    ...(current === undefined && { context: 'uncolored' }),
  });

// The fill in `fills` of the display Color of `mailbox` among `connections`, if it has one.
export const connectionFill = (
  fills: Readonly<Record<ProfileColor, string>>,
  connections: ReadonlyArray<Pick<MailboxConnection, 'id' | 'color'>>,
  mailbox: string,
) => {
  const color = connections.find(({ id }) => id === mailbox)?.color;
  return color === undefined ? undefined : fills[color];
};

export {
  MailProviderSchema,
  PrivateSyncStateSchema,
  RegistrationSnapshotSchema,
  defaultProfile,
  mailboxesOf,
  profilesOf,
  trustedDevicesOf,
  unavailableProfile,
} from './registration-snapshot.ts';
export type {
  ChosenFolders,
  DeviceKind,
  MailboxConnection,
  MailGrantProvider,
  MailProfile,
  MailProvider,
  PrivateSync,
  ProfileColor,
  ProfileStyle,
  RegistrationSnapshot,
  SignInProvider,
  TrustedDevice,
} from './registration-snapshot.ts';

const sameSnapshot = Schema.toEquivalence(RegistrationSnapshotSchema);
const sameSignature = Schema.toEquivalence(
  Schema.UndefinedOr(SemanticDocumentSchema),
);

// Native hosts reject with the registration failure code; a cancelled session is not a failure.
const isCancelled = Schema.is(
  Schema.Struct({ code: Schema.Literal('cancelled') }),
);
const isLocked = Schema.is(Schema.Struct({ code: Schema.Literal('locked') }));
const isRemovalRefused = Schema.is(
  Schema.Struct({
    code: Schema.Literals(['removal-refused', 'stale-authentication']),
  }),
);

const LinkFailureSchema = Schema.Literals([
  'identity-owned',
  'stale-authentication',
]);
export type LinkFailure = typeof LinkFailureSchema.Type | 'offline' | 'failed';
const linkFailureCode = Schema.decodeUnknownOption(
  Schema.Struct({ code: LinkFailureSchema }),
);

const isRecoveryKeyMismatch = Schema.is(
  Schema.Struct({ code: Schema.Literal('recovery-key-mismatch') }),
);
export type RecoveryKeyFailure = 'mismatch' | 'failed';
export type RevocationFailure =
  | 'mismatch'
  | 'prepare-failed'
  | 'failed'
  | 'cancel-failed';

export type RecoveryFailure = 'rejected' | 'failed';

const isEnrollmentCodeInvalid = Schema.is(
  Schema.Struct({ code: Schema.Literal('enrollment-code-invalid') }),
);
const isEnrollmentUnavailable = Schema.is(
  Schema.Struct({ code: Schema.Literal('enrollment-unavailable') }),
);
export type EnrollmentFailure =
  | 'code-invalid'
  | 'unavailable'
  | 'failed'
  | 'decline-failed';

const ImapFailureSchema = Schema.Literals([
  'imap-refused',
  'imap-insecure',
  'smtp-refused',
  'smtp-insecure',
]);
export type ImapFailure = typeof ImapFailureSchema.Type | 'failed';
const imapFailureCode = Schema.decodeUnknownOption(
  Schema.Struct({ code: ImapFailureSchema }),
);

const ProfileFailureSchema = Schema.Literals([
  'upgrade-required',
  'profile-in-use',
  'profile-changed',
]);
// Why a Mail Profile change did not complete. A removal may have removed some mailboxes first.
export type ProfileFailure =
  | typeof ProfileFailureSchema.Type
  | 'offline'
  | 'failed';
const profileFailureCode = Schema.decodeUnknownOption(
  Schema.Struct({ code: ProfileFailureSchema }),
);

export type RegistrationState = Readonly<{
  snapshot: RegistrationSnapshot;
  busy: boolean;
  failed: boolean;
  // Saved registration cannot be read until the device is unlocked; the snapshot is not its status.
  locked?: true;
  // Launch has not read saved registration yet; the signed-out snapshot is not its status (#1070).
  restoring?: true;
  // A failed link leaves the Product Account and its sign-ins unchanged.
  linkFailure?: LinkFailure;
  // Why an IMAP mailbox could not be added beside others; nothing changed.
  imapFailure?: ImapFailure;
  profileFailure?: ProfileFailure;
  // The connection whose New Mail Notifications could not be changed; its policy is unchanged.
  notificationFailure?: string;
  // The IMAP connection whose Spam and Trash folders could not be chosen; its choice is unchanged.
  foldersFailure?: string;
  // The Mail Profile whose connections could not be arranged or reset; their order is unchanged.
  orderFailure?: string;
  // The connection whose display Color could not be changed; its Color is unchanged.
  colorFailure?: string;
  // The Mail Profile whose Default Sending Identity could not be changed; it is unchanged.
  sendingFailure?: string;
  // The connection whose signature could not be changed; it is unchanged.
  signatureFailure?: string;
  // Why removal failed, or could not be confirmed after saved state became unreadable.
  mailboxRemovalFailure?: MailboxRemovalFailure;
  recoveryKeyFailure?: RecoveryKeyFailure;
  // A failed Recovery Key unlock leaves this device and the account's keys unchanged.
  recoveryFailure?: RecoveryFailure;
  // A failed approval leaves this device and the requesting one unchanged.
  enrollmentFailure?: EnrollmentFailure;
  // A failed removal step keeps any prepared proposal; a mismatch sends nothing.
  revocationFailure?: RevocationFailure;
  // Removal may have applied before its reply or local cleanup failed; retry confirms it.
  removalFailure?: RemovalFailure;
}>;

// `offline`: Product Sync or the mail provider could not be reached.
export type MailboxRemovalFailure = 'offline' | 'failed' | 'unconfirmed';

export type AccountRemoval = 'sign-out' | 'deletion';
// Convex refused the deletion before removing anything, for example after a stale sign-in.
export type RemovalFailure = AccountRemoval | 'deletion-refused';

// A connected status, and the connections it listed, are only valid while verification succeeds.
const pending = (snapshot: RegistrationSnapshot): RegistrationSnapshot => {
  if (snapshot.kind !== 'connected') {
    return snapshot;
  }
  const { kind: _kind, mailboxes: _mailboxes, ...account } = snapshot;
  return { ...account, kind: 'mailbox-needed' };
};

const settled = (snapshot: RegistrationSnapshot): RegistrationState => ({
  snapshot,
  busy: false,
  failed: false,
});

// A retry keeps the locked state rather than revealing a snapshot it could not read, and an
// unanswered launch read keeps its placeholder.
const working = ({
  snapshot,
  locked,
  restoring,
}: RegistrationState): RegistrationState => ({
  snapshot,
  busy: true,
  failed: false,
  ...(locked && { locked }),
  ...(restoring && { restoring }),
});

// Returning from an authorization sheet, or a quiet check, must not erase unchanged setup feedback.
const keepsFeedback = (previous: RegistrationState, next: RegistrationState) =>
  !previous.restoring &&
  !previous.locked &&
  !next.locked &&
  !next.failed &&
  sameSnapshot(previous.snapshot, next.snapshot);

// Hosts receive an unreachable service as `unavailable`, with the flow's `offline` as its cause.
const isOffline = (cause: unknown): boolean =>
  rejectionCode(cause) === 'offline' ||
  (Predicate.hasProperty(cause, 'cause') && isOffline(cause.cause));

// A refused Mail Profile change keeps the latest snapshot read, with the reason.
const profileRefusal = (
  snapshot: RegistrationSnapshot,
  cause: unknown,
): RegistrationState => ({
  ...settled(snapshot),
  profileFailure: Option.match(profileFailureCode(cause), {
    onNone: () => (isOffline(cause) ? 'offline' : 'failed'),
    onSome: ({ code }) => code,
  }),
});

class RegistrationCancelled extends Schema.TaggedError<
  RegistrationCancelled,
  { readonly brand: unique symbol }
>()('RegistrationCancelled', {}) {}

// Protected device data is unavailable while the device is locked; it is an expected state.
class RegistrationLocked extends Schema.TaggedError<
  RegistrationLocked,
  { readonly brand: unique symbol }
>()('RegistrationLocked', {}) {}

// An entry that does not match the Recovery Key's final group is an expected state.
class RecoveryKeyMismatch extends Schema.TaggedError<
  RecoveryKeyMismatch,
  { readonly brand: unique symbol }
>()('RecoveryKeyMismatch', {}) {}

// The same mismatch while confirming the replacement Recovery Key of a prepared removal.
class RevocationKeyMismatch extends Schema.TaggedError<
  RevocationKeyMismatch,
  { readonly brand: unique symbol }
>()('RevocationKeyMismatch', {}) {}

// A Recovery Key that does not open this account's keys is an expected state. It carries the
// device's current status, which the sign-in renewed for the attempt may have changed.
class RecoveryKeyRejected extends Schema.TaggedError<
  RecoveryKeyRejected,
  { readonly brand: unique symbol }
>()('RecoveryKeyRejected', { snapshot: RegistrationSnapshotSchema }) {}

// A mistyped approval code is caught on this device before anything is sent.
class EnrollmentCodeInvalid extends Schema.TaggedError<
  EnrollmentCodeInvalid,
  { readonly brand: unique symbol }
>()('EnrollmentCodeInvalid', {}) {}

// A link the backend refused, for example an identity owned by another Product Account, leaves
// the Product Account and its sign-ins unchanged; it is an expected outcome.
class LinkRefused extends Schema.TaggedError<
  LinkRefused,
  { readonly brand: unique symbol }
>()('LinkRefused', {
  failure: LinkFailureSchema,
}) {}

class ProfileRefused extends Schema.TaggedError<
  ProfileRefused,
  { readonly brand: unique symbol }
>()('ProfileRefused', {
  failure: ProfileFailureSchema,
}) {}

// A connection's synchronized setting was not changed, reported on that connection's row.
class SettingRefused extends Schema.TaggedError<
  SettingRefused,
  { readonly brand: unique symbol }
>()('SettingRefused', {
  setting: Schema.Literals([
    'notificationFailure',
    'foldersFailure',
    'orderFailure',
    'colorFailure',
    'sendingFailure',
    'signatureFailure',
  ]),
  // The connection, or for its order or Default Sending Identity the Mail Profile, the setting
  // belongs to.
  connection: Schema.String,
  snapshot: RegistrationSnapshotSchema,
}) {}

class MailboxRemovalRefused extends Schema.TaggedError<
  MailboxRemovalRefused,
  { readonly brand: unique symbol }
>()('MailboxRemovalRefused', {
  failure: Schema.Literals(['offline', 'failed']),
  snapshot: RegistrationSnapshotSchema,
}) {}

// A refused deletion, with the account as it stands: the refusal may have settled an earlier
// unanswered deletion.
class DeletionRefused extends Schema.TaggedError<
  DeletionRefused,
  { readonly brand: unique symbol }
>()('DeletionRefused', { snapshot: RegistrationSnapshotSchema }) {}

class RegistrationFailed extends Schema.TaggedError<
  RegistrationFailed,
  { readonly brand: unique symbol }
>()(
  'RegistrationFailed',
  // The diagnostic is logged instead of the cause; see rejectionDiagnostic.
  { cause: Schema.Defect(), diagnostic: Schema.String },
) {}

const decodeSnapshot = Schema.decodeUnknownEffect(RegistrationSnapshotSchema);

const registrationError = (cause: unknown) => {
  if (isCancelled(cause)) {
    return new RegistrationCancelled();
  }
  if (isLocked(cause)) {
    return new RegistrationLocked();
  }
  if (isEnrollmentCodeInvalid(cause)) {
    return new EnrollmentCodeInvalid();
  }
  const profile = profileFailureCode(cause);
  if (Option.isSome(profile)) {
    return new ProfileRefused({ failure: profile.value.code });
  }
  return isRecoveryKeyMismatch(cause)
    ? new RecoveryKeyMismatch()
    : new RegistrationFailed({ cause, diagnostic: rejectionDiagnostic(cause) });
};

// Composes a registration program and decodes its snapshot.
const request = Effect.fnUntraced(function* (
  program: Effect.Effect<unknown, unknown>,
) {
  const value = yield* program.pipe(Effect.mapError(registrationError));
  return yield* decodeSnapshot(value).pipe(
    Effect.mapError(
      (error) =>
        new RegistrationFailed({
          cause: error,
          diagnostic: decodeDiagnostic(error),
        }),
    ),
  );
});

// A rejected Recovery Key arrives as a status with a notice; for example, it can show the new
// Enrollment Code that replaced an expired request while the key was checked.
const recoveryOutcome = (snapshot: RegistrationSnapshot) => {
  if (snapshot.kind === 'signed-out' || snapshot.recoveryNotice === undefined) {
    return Effect.succeed(snapshot);
  }
  const { recoveryNotice: _notice, ...current } = snapshot;
  return Effect.fail(new RecoveryKeyRejected({ snapshot: current }));
};

// A failed removal step names the step that didn't finish.
const revocationFailed =
  (failure: 'prepare-failed' | 'failed' | 'cancel-failed') =>
  (snapshot: RegistrationSnapshot): RegistrationState => ({
    ...settled(snapshot),
    revocationFailure: failure,
  });

// A request that expired, was cancelled or was already approved cannot be approved again; any
// other failure names the action that didn't finish.
const enrollmentFailed =
  (failure: 'failed' | 'decline-failed') =>
  (snapshot: RegistrationSnapshot, cause: unknown): RegistrationState => ({
    ...settled(snapshot),
    enrollmentFailure: isEnrollmentUnavailable(cause) ? 'unavailable' : failure,
  });

// Whether the snapshot shows the connection connected and not waiting for authorization.
const usable = (snapshot: RegistrationSnapshot, connection: string) =>
  snapshot.kind === 'connected' &&
  mailboxesOf(snapshot).some(
    ({ id, state }) => id === connection && state !== 'authorization',
  );

// `paused` lists the connections whose Inbox waits for a time Gmail named; nothing verifies them
// then.
export function createRegistration(
  vault: NativeRegistrationVault,
  paused?: () => readonly string[],
) {
  const native = createRegistrationFlow(vault, paused);
  const settingRefusal = (
    setting: SettingRefused['setting'],
    connection: string,
  ) =>
    request(native.snapshot()).pipe(
      Effect.flatMap((snapshot) =>
        Effect.fail(new SettingRefused({ setting, connection, snapshot })),
      ),
    );
  let state: RegistrationState = {
    snapshot: { kind: 'signed-out' },
    busy: true,
    failed: false,
    restoring: true,
  };
  let restored = false;
  // The verification queued for the activation currently being reported, if any.
  let activation: Promise<void> | null = null;
  // Accepted account changes replace this fence; a late mailbox failure cannot relabel removal.
  let accountIntent = { removing: false };
  // One operation runs at a time; foreground verification queues behind interactive work.
  // Only within this instance: the native operation gate queues native steps across instances
  // and JavaScript reloads.
  const semaphore = Semaphore.makeUnsafe(1);
  // A check for approval shows no progress, so an action asked for meanwhile queues behind it; a
  // second check is dropped.
  let checking = false;
  type MailboxLoading = 'automatic' | 'explicit';
  type Listener = (
    mailboxLoading?: MailboxLoading,
    repairedImap?: string,
  ) => void;
  const listeners = new Set<Listener>();
  const publish = (
    next: RegistrationState,
    mailboxLoading: MailboxLoading = 'automatic',
    repairedImap?: string,
  ) => {
    state = next;
    for (const listener of listeners) {
      listener(mailboxLoading, repairedImap);
    }
  };
  const execute = (
    operation: Effect.Effect<
      RegistrationSnapshot,
      | RegistrationCancelled
      | RegistrationLocked
      | RecoveryKeyMismatch
      | RevocationKeyMismatch
      | RecoveryKeyRejected
      | EnrollmentCodeInvalid
      | LinkRefused
      | ProfileRefused
      | SettingRefused
      | MailboxRemovalRefused
      | DeletionRefused
      | RegistrationFailed
    >,
    onFailure: (
      snapshot: RegistrationSnapshot,
      cause: unknown,
    ) => RegistrationState = (snapshot) => ({
      ...settled(snapshot),
      failed: true,
    }),
    {
      foreground = false,
      quiet = false,
      queued = false,
      accountChange,
      mailboxLoading = 'automatic',
      imapSetup,
    }: Readonly<{
      foreground?: boolean;
      // Shows no progress, and an unchanged status keeps the feedback already shown.
      quiet?: boolean;
      queued?: boolean;
      accountChange?: 'sign-in' | 'removal';
      mailboxLoading?: MailboxLoading;
      imapSetup?: ImapSetup;
    }> = {},
  ) =>
    runLogged(
      Effect.gen(function* () {
        if (accountChange !== undefined) {
          accountIntent = { removing: accountChange === 'removal' };
        }
        const previous = state;
        if (foreground) {
          publish({ ...state, busy: true }, mailboxLoading);
        } else if (!quiet) {
          publish(working(state));
        }
        let repairedImap: string | undefined = undefined;
        const next = yield* operation.pipe(
          Effect.map((snapshot) => {
            if (snapshot.kind === 'signed-out') {
              return settled(snapshot);
            }
            // oxlint-disable-next-line no-unused-vars -- Dropped from the published snapshot.
            const { imapConnected, profileCreated, ...shown } = snapshot;
            if (imapSetup !== undefined) {
              repairedImap = mailboxesOf(snapshot).find(
                (mailbox) =>
                  mailbox.provider === 'imap' &&
                  mailbox.state === 'connected' &&
                  mailbox.address === imapSetup.address &&
                  (imapConnected === undefined
                    ? mailbox.imap?.host === imapSetup.host.toLowerCase() &&
                      mailbox.imap.port === imapSetup.port &&
                      mailbox.imap.username === imapSetup.username
                    : mailbox.id === imapConnected),
              )?.id;
            }
            return settled(shown);
          }),
          Effect.catchTags({
            RegistrationCancelled: () =>
              Effect.sync(() => settled(state.snapshot)),
            RegistrationLocked: () =>
              Effect.sync((): RegistrationState => ({
                ...settled(state.snapshot),
                locked: true,
              })),
            RecoveryKeyMismatch: () =>
              Effect.sync((): RegistrationState => ({
                ...settled(state.snapshot),
                recoveryKeyFailure: 'mismatch',
              })),
            RevocationKeyMismatch: () =>
              Effect.sync((): RegistrationState => ({
                ...settled(state.snapshot),
                revocationFailure: 'mismatch',
              })),
            RecoveryKeyRejected: ({ snapshot }) =>
              Effect.sync((): RegistrationState => ({
                ...settled(snapshot),
                recoveryFailure: 'rejected',
              })),
            EnrollmentCodeInvalid: () =>
              Effect.sync((): RegistrationState => ({
                ...settled(state.snapshot),
                enrollmentFailure: 'code-invalid',
              })),
            LinkRefused: ({ failure }) =>
              Effect.sync((): RegistrationState => ({
                ...settled(state.snapshot),
                linkFailure: failure,
              })),
            ProfileRefused: ({ failure }) =>
              Effect.sync((): RegistrationState => ({
                ...settled(state.snapshot),
                profileFailure: failure,
              })),
            SettingRefused: ({ setting, connection, snapshot }) =>
              Effect.sync((): RegistrationState => ({
                ...settled(snapshot),
                [setting]: connection,
              })),
            MailboxRemovalRefused: ({ failure, snapshot }) =>
              Effect.sync((): RegistrationState => ({
                ...settled(snapshot),
                mailboxRemovalFailure: failure,
              })),
            DeletionRefused: ({ snapshot }) =>
              Effect.sync((): RegistrationState => ({
                ...settled(snapshot),
                removalFailure: 'deletion-refused',
              })),
            RegistrationFailed: (error) =>
              Effect.logError('Registration failed:', error.diagnostic).pipe(
                Effect.andThen(
                  Effect.sync(() => onFailure(state.snapshot, error.cause)),
                ),
              ),
          }),
        );
        publish(
          (foreground || quiet) && keepsFeedback(previous, next)
            ? { ...previous, busy: false }
            : next,
          mailboxLoading,
          repairedImap,
        );
      }).pipe(
        // An activation can arrive before a pending operation reports that storage was locked.
        (program) =>
          foreground || queued || (checking && !quiet)
            ? program.pipe(Semaphore.withPermits(semaphore, 1), Effect.asVoid)
            : program.pipe(
                Semaphore.withPermitsIfAvailable(semaphore, 1),
                Effect.asVoid,
              ),
      ),
    );
  // Editing completion and prompt submission may arrive during foreground verification.
  // Keep the intent until admitted, but never apply it to a replacement Product Account.
  const admitted = (operation: Parameters<typeof execute>[0]) => {
    const previous = state.snapshot;
    const owner =
      previous.kind === 'signed-out' ? undefined : previous.productAccountId;
    return Effect.suspend(() => {
      const current = state.snapshot;
      const currentOwner =
        current.kind === 'signed-out' ? undefined : current.productAccountId;
      return currentOwner === owner ? operation : Effect.succeed(current);
    });
  };
  // A refusal, such as another device's write first, is reported on the connection's row.
  const changeSetting = (
    setting: SettingRefused['setting'],
    connection: string,
    change: ReturnType<typeof request>,
  ) => {
    // Leaving the signature editor, dropping a reordered account, or retrying a connection's Color,
    // during foreground verification still stores the change.
    const queued =
      setting === 'signatureFailure' ||
      setting === 'orderFailure' ||
      setting === 'colorFailure';
    const operation = change.pipe(
      Effect.catchTags({
        ProfileRefused: () => settingRefusal(setting, connection),
        RegistrationFailed: (error) =>
          Effect.logError('Registration failed:', error.diagnostic).pipe(
            Effect.andThen(settingRefusal(setting, connection)),
          ),
      }),
    );
    return execute(
      queued ? admitted(operation) : operation,
      (snapshot) => ({ ...settled(snapshot), [setting]: connection }),
      { queued },
    );
  };
  // A change can be saved before a later step fails, such as the read that follows it, so the
  // registration is read again and reported as storage holds it.
  const changeProfile = (operation: Parameters<typeof execute>[0]) =>
    execute(
      admitted(
        operation.pipe(
          Effect.tapError(() =>
            request(native.snapshot()).pipe(
              Effect.tap((snapshot) =>
                Effect.sync(() => {
                  publish({ ...state, snapshot });
                }),
              ),
              Effect.ignore,
            ),
          ),
        ),
      ),
      profileRefusal,
      { queued: true },
    );
  const restoredAccount = (routed?: string) =>
    request(native.restore(routed)).pipe(
      Effect.map((snapshot) =>
        snapshot.kind === 'signed-out' &&
        snapshot.notice === undefined &&
        state.snapshot.kind === 'signed-out'
          ? state.snapshot
          : snapshot,
      ),
    );
  const restore = (
    foreground = false,
    mailboxLoading: MailboxLoading = 'automatic',
    routed?: string,
  ) =>
    execute(
      restoredAccount(routed),
      (snapshot) => ({ ...settled(pending(snapshot)), failed: true }),
      { foreground, mailboxLoading },
    );
  const resume = () => {
    if (activation === null) {
      activation = restore(true);
      queueMicrotask(() => {
        activation = null;
      });
    }
    return activation;
  };
  return {
    getSnapshot: () => state,
    subscribe: (listener: Listener) => {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
    restore: () => restore(),
    // The host restores once at startup, however many windows or screens it opens.
    restoreOnce: () => {
      if (restored) {
        return Promise.resolve();
      }
      restored = true;
      return restore();
    },
    // Every activation verifies the saved account and retries unavailable protected storage.
    // Each Mac window's gate reports the same activation synchronously; they share one restore.
    resume,
    // Mailbox work found this device removed and native code purged it. Only the purging call could
    // report why, so a restore that confirms the sign-out keeps that explanation.
    deviceRemoved: () => {
      const expected = accountIntent;
      return execute(
        restoredAccount().pipe(
          Effect.map((snapshot): RegistrationSnapshot =>
            snapshot.kind === 'signed-out' &&
            snapshot.notice === undefined &&
            expected === accountIntent &&
            (!expected.removing || state.snapshot.kind !== 'signed-out')
              ? { kind: 'signed-out', notice: 'revoked' }
              : snapshot,
          ),
        ),
        undefined,
        { foreground: true },
      );
    },
    // Cache-only retry verifies registration before attempting provider synchronization. A push
    // wake verifies only its `routed` connection with its provider.
    refreshInbox: async (
      load: () => Promise<void>,
      mailboxLoading: MailboxLoading = 'automatic',
      routed?: string,
    ) => {
      // Scoped wakes verify independently: a coalesced foreground restore could auto-load
      // unrelated newly revealed connections before the wake's route is checked.
      await (mailboxLoading === 'explicit'
        ? restore(true, mailboxLoading, routed)
        : resume());
      await load();
    },
    register: (provider: SignInProvider) =>
      execute(
        Effect.gen(function* () {
          // Product Sign-In never starts a mailbox authorization: the person chooses the first
          // mailbox's provider.
          const snapshot = yield* request(native.signIn(provider));
          publish({ snapshot, busy: true, failed: false });
          if (snapshot.kind !== 'mailbox-needed') {
            return snapshot;
          }
          // Saved mailboxes that all need authorization again are authorized again, starting with
          // the first one authorized through its provider's sign-in. An IMAP password is entered
          // again in its own setup.
          const granted = mailboxesOf(snapshot).find(
            ({ provider: mailboxProvider }) => mailboxProvider !== 'imap',
          );
          return granted === undefined
            ? snapshot
            : yield* request(native.authorizeMailbox(granted.id));
        }),
        undefined,
        { accountChange: 'sign-in' },
      ),
    addMailbox: (
      provider: MailGrantProvider = 'gmail',
      chooseAccount = false,
    ) => execute(request(native.addMailbox(provider, chooseAccount))),
    // Resolves true only once the connection's sign-in completed and the account is connected, not
    // when it was cancelled or failed.
    authorizeMailbox: async (connection: string) => {
      let authorized = false;
      await execute(
        request(native.authorizeMailbox(connection)).pipe(
          Effect.map((snapshot) => {
            authorized = usable(snapshot, connection);
            return snapshot;
          }),
        ),
      );
      return authorized;
    },
    // Resolves true only once a Microsoft or Gmail connection's own account granted the settings
    // access a settings feature needs. A cancelled, declined or failed request changes nothing and
    // shows no failure: the caller says what it could not do.
    authorizeMailboxSettings: async (
      connection: string,
      access: MailboxSettingsAccess,
    ) => {
      let authorized = false;
      await execute(
        request(native.authorizeMailboxSettings(connection, access)).pipe(
          Effect.map((snapshot) => {
            // Only the connection's own reachable mailbox can read or save its settings.
            authorized =
              snapshot.kind === 'connected' &&
              mailboxesOf(snapshot).some(
                (mailbox) =>
                  mailbox.id === connection && mailbox.state === 'connected',
              );
            return snapshot;
          }),
        ),
        settled,
      );
      return authorized;
    },
    connectImap: (setup: ImapSetup) =>
      execute(
        request(native.connectImap(setup)),
        (snapshot, cause) => ({
          ...settled(snapshot),
          imapFailure: Option.match(imapFailureCode(cause), {
            onNone: () => 'failed' as const,
            onSome: ({ code }) => code,
          }),
        }),
        { imapSetup: setup },
      ),
    // The endpoints an uncatalogued address's domain names in its SRV records, or undefined when it
    // names none or the lookup fails, which leaves the form to manual entry. It runs beside other
    // registration work and changes no state.
    discoverImap: (address: string): Promise<FoundServers | undefined> => {
      const domain = discoveryDomain(address);
      return domain === undefined
        ? Promise.resolve(undefined)
        : runLogged(
            Effect.tryPromise(() => vault.discoverImap(domain)).pipe(
              Effect.flatMap(
                Schema.decodeUnknownEffect(DiscoveredServersSchema),
              ),
              Effect.map((servers) =>
                servers === null
                  ? undefined
                  : discoveredFields(address, servers),
              ),
              Effect.orElseSucceed(() => undefined),
            ),
          );
    },
    removeMailbox: (connection: string) =>
      execute(
        // The removal can apply before its reply fails, so only a connection still saved failed.
        request(native.removeMailbox(connection)).pipe(
          Effect.catchTags({
            RegistrationFailed: (error) =>
              Effect.logError('Registration failed:', error.diagnostic).pipe(
                Effect.andThen(request(native.snapshot())),
                Effect.filterOrFail(
                  (snapshot) =>
                    !mailboxesOf(snapshot).some(({ id }) => id === connection),
                  (snapshot) =>
                    new MailboxRemovalRefused({
                      failure: isOffline(error.cause) ? 'offline' : 'failed',
                      snapshot,
                    }),
                ),
              ),
          }),
        ),
        (snapshot) => ({
          ...settled(snapshot),
          mailboxRemovalFailure: 'unconfirmed',
        }),
      ),
    // Resolves with the new Profile's identifier, or nothing when refused or retired.
    createProfile: async (
      name: string,
      style?: ProfileStyle,
    ): Promise<string | undefined> => {
      let created: string | undefined = undefined;
      await changeProfile(
        request(native.createProfile(name, style)).pipe(
          Effect.tap((snapshot) =>
            Effect.sync(() => {
              created =
                snapshot.kind === 'signed-out'
                  ? undefined
                  : snapshot.profileCreated;
            }),
          ),
        ),
      );
      return created;
    },
    renameProfile: (profile: string, name: string) =>
      changeProfile(request(native.renameProfile(profile, name))),
    restyleProfile: (profile: string, style: ProfileStyle) =>
      changeProfile(request(native.restyleProfile(profile, style))),
    // Removes the mailboxes the person confirmed removing with the Profile, each as Email Accounts
    // removes one, then the Profile. One this device already knows moved to another Profile stays;
    // an unobserved move does not revoke confirmation. One moved in unconfirmed refuses removal
    // with `profile-in-use`.
    removeProfile: (profile: string, confirmed: readonly string[] = []) =>
      changeProfile(
        Effect.gen(function* () {
          // A sign-in cancelled after mailboxes were removed would leave the Profile half removed.
          yield* request(native.ensureSession());
          for (const id of confirmed) {
            // Earlier steps can learn a move or finish despite losing their reply. Always use the
            // current saved snapshot and publish completed cleanup before the next fallible step.
            const snapshot = yield* request(native.snapshot());
            publish({ ...state, snapshot });
            if (
              profile !== defaultProfile &&
              mailboxesOf(snapshot).some(
                (mailbox) => mailbox.id === id && mailbox.profile === profile,
              )
            ) {
              const removed = yield* request(native.removeMailbox(id));
              publish({ ...state, snapshot: removed });
            }
          }
          return yield* request(native.removeProfile(profile));
        }),
      ),
    moveMailbox: (connection: string, profile: string) =>
      changeProfile(request(native.moveMailbox(connection, profile))),
    notifyMailbox: (connection: string, enabled: boolean) =>
      changeSetting(
        'notificationFailure',
        connection,
        request(native.notifyMailbox(connection, enabled)),
      ),
    // Chooses the folders an IMAP connection uses as Spam and Trash where its server marks none.
    // Resolves whether the connection now holds them.
    chooseFolders: async (connection: string, folders: ChosenFolders) => {
      await changeSetting(
        'foldersFailure',
        connection,
        request(native.chooseFolders(connection, folders)),
      );
      const saved = mailboxesOf(state.snapshot).find(
        ({ id }) => id === connection,
      )?.folders;
      return (
        state.foldersFailure !== connection &&
        saved !== undefined &&
        saved.junk === folders.junk &&
        saved.trash === folders.trash
      );
    },
    // Arranges every connection of one Mail Profile in `order`, unless it was made `from` an order
    // that has since changed.
    arrangeMailboxes: (
      profile: string,
      order: readonly string[],
      from?: readonly string[],
    ) =>
      changeSetting(
        'orderFailure',
        profile,
        request(native.arrangeMailboxes(profile, order, from)),
      ),
    // Returns one Mail Profile's connections to the order they were added.
    resetMailboxOrder: (profile: string) =>
      changeSetting(
        'orderFailure',
        profile,
        request(native.arrangeMailboxes(profile, [])),
      ),
    // Gives a connection a display Color, or none.
    colorMailbox: (connection: string, color: ProfileColor | undefined) =>
      changeSetting(
        'colorFailure',
        connection,
        request(native.colorMailbox(connection, color)),
      ),
    // Makes a connection's primary address its Mail Profile's Default Sending Identity, or with
    // no connection clears it.
    chooseSendingDefault: (profile: string, connection: string | undefined) =>
      changeSetting(
        'sendingFailure',
        profile,
        request(native.chooseSendingDefault(profile, connection)),
      ),
    // Gives a connection's primary address a signature, or with none clears it. Saves run in
    // order, and one that matches what the saves before it stored writes nothing.
    chooseSignature: (
      connection: string,
      signature: SemanticDocument | undefined,
    ) =>
      changeSetting(
        'signatureFailure',
        connection,
        Effect.suspend(() =>
          sameSignature(
            signature,
            mailboxesOf(state.snapshot).find(({ id }) => id === connection)
              ?.signature,
          )
            ? Effect.succeed(state.snapshot)
            : request(native.chooseSignature(connection, signature)),
        ),
      ),
    link: (provider: SignInProvider) =>
      execute(
        request(native.link(provider)).pipe(
          // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
          Effect.catchTag('RegistrationFailed', (error) =>
            Effect.fail(
              Option.match(linkFailureCode(error.cause), {
                onNone: () => error,
                onSome: ({ code }) => new LinkRefused({ failure: code }),
              }),
            ),
          ),
        ),
        (snapshot, cause) => ({
          ...settled(snapshot),
          linkFailure: isOffline(cause) ? 'offline' : 'failed',
        }),
      ),
    confirmRecoveryKey: (entry: string) =>
      execute(request(native.confirmRecoveryKey(entry)), (snapshot) => ({
        ...settled(snapshot),
        recoveryKeyFailure: 'failed',
      })),
    recoverWithRecoveryKey: (entry: string) =>
      execute(
        request(native.recoverWithRecoveryKey(entry)).pipe(
          Effect.flatMap(recoveryOutcome),
        ),
        (snapshot) => ({ ...settled(snapshot), recoveryFailure: 'failed' }),
      ),
    approveEnrollment: (requestId: string, code: string) =>
      execute(
        request(native.approveEnrollment(requestId, code)),
        enrollmentFailed('failed'),
      ),
    declineEnrollment: (requestId: string) =>
      execute(
        request(native.declineEnrollment(requestId)),
        enrollmentFailed('decline-failed'),
      ),
    revokeTrustedDevice: (trustedDeviceId: string) =>
      execute(
        request(native.revokeTrustedDevice(trustedDeviceId)),
        revocationFailed('prepare-failed'),
      ),
    confirmRevocation: (entry: string) =>
      execute(
        request(native.confirmRevocation(entry)).pipe(
          Effect.catchTag('RecoveryKeyMismatch', () =>
            Effect.fail(new RevocationKeyMismatch()),
          ),
        ),
        revocationFailed('failed'),
      ),
    cancelRevocation: () =>
      execute(
        request(native.cancelRevocation()),
        revocationFailed('cancel-failed'),
      ),
    // oxlint-disable-next-line node/no-sync -- The async private-sync program performs no synchronous Node I/O.
    refreshPrivateSync: () => execute(request(native.refreshPrivateSync())),
    // A Pending Device's own repeated check: a failure leaves the status as it was for the next.
    checkForApproval: () =>
      execute(
        Effect.sync(() => {
          checking = true;
        }).pipe(
          Effect.andThen(request(native.checkForApproval())),
          Effect.ensuring(
            Effect.sync(() => {
              checking = false;
            }),
          ),
        ),
        () => state,
        { quiet: true },
      ),
    // Background work learned of a newer key epoch; a failure leaves the status as it was.
    adoptKeyRotation: () =>
      execute(request(native.adoptKeyRotation()), settled, {
        foreground: true,
      }),
    signOut: () =>
      execute(
        request(native.signOut()),
        (snapshot) => ({
          ...settled(snapshot),
          removalFailure: 'sign-out',
        }),
        { accountChange: 'removal' },
      ),
    deleteProductAccount: () =>
      execute(
        request(native.deleteProductAccount()).pipe(
          // oxlint-disable-next-line promise/prefer-await-to-callbacks -- Effect's typed error channel.
          Effect.catchTag('RegistrationFailed', (error) =>
            isRemovalRefused(error.cause)
              ? request(native.snapshot()).pipe(
                  Effect.matchEffect({
                    onFailure: () => Effect.fail(error),
                    onSuccess: (snapshot) =>
                      Effect.logError(
                        'Registration failed:',
                        error.diagnostic,
                      ).pipe(
                        Effect.andThen(
                          Effect.fail(new DeletionRefused({ snapshot })),
                        ),
                      ),
                  }),
                )
              : Effect.fail(error),
          ),
        ),
        (snapshot, cause) => ({
          ...settled(snapshot),
          removalFailure: isRemovalRefused(cause)
            ? 'deletion-refused'
            : 'deletion',
        }),
        { accountChange: 'removal' },
      ),
  };
}

export type Registration = ReturnType<typeof createRegistration>;

// The name shown for a sign-in provider.
const providerName = (t: Translate, provider: SignInProvider) =>
  t(`providers.${provider}`);

function accountLine(
  t: Translate,
  snapshot: Readonly<{ signInProvider: SignInProvider; contactEmail?: string }>,
) {
  const provider = providerName(t, snapshot.signInProvider);
  return snapshot.contactEmail === undefined
    ? t('registration.account', { provider })
    : t('registration.accountWithEmail', {
        provider,
        email: snapshot.contactEmail,
      });
}

const otherSignInProvider = (provider: SignInProvider): SignInProvider =>
  provider === 'apple' ? 'google' : 'apple';

// Account settings: which identities open this Product Account.
function signInMethodsCopy(
  t: Translate,
  snapshot: Readonly<{
    signInProvider: SignInProvider;
    alternateSignIn?: SignInProvider;
  }>,
) {
  const current = providerName(t, snapshot.signInProvider);
  if (snapshot.alternateSignIn !== undefined) {
    return {
      description: t('signInMethods.linked', {
        current,
        other: providerName(t, snapshot.alternateSignIn),
      }),
      link: undefined,
    };
  }
  const other = otherSignInProvider(snapshot.signInProvider);
  return {
    description: t('signInMethods.only', {
      current,
      other: providerName(t, other),
    }),
    link: other,
  };
}

const linkFailureCopy = (
  t: Translate,
  failure: LinkFailure,
  provider: SignInProvider,
) => t(`linkFailure.${failure}`, { provider: providerName(t, provider) });

// An account whose sign-out or deletion has not finished; that replaces any other setup.
function removalPendingCopy(
  t: Translate,
  snapshot: Readonly<{
    removalPending?: AccountRemoval;
    signInProvider: SignInProvider;
    contactEmail?: string;
  }>,
) {
  if (snapshot.removalPending === undefined) {
    return undefined;
  }
  return {
    title: t(`registration.removalPending.${snapshot.removalPending}`),
    description: t(`accountRemoval.${snapshot.removalPending}`),
    account: accountLine(t, snapshot),
  };
}

// A retained account without a usable mailbox. Sign in with Apple identifies the Product Account
// only; it never grants mailbox access.
function mailboxNeededCopy(
  t: Translate,
  snapshot: Extract<RegistrationSnapshot, { kind: 'mailbox-needed' }>,
) {
  const { reason, signInProvider } = snapshot;
  return {
    title: t('registration.mailboxNeeded.title'),
    description: t(`registration.mailboxNeeded.${reason ?? signInProvider}`, {
      provider: providerName(t, signInProvider),
    }),
    account: accountLine(t, snapshot),
  };
}

// A device after the Product Account's first waits for a Trusted Device or the Recovery Key.
function devicePendingDescription(
  t: Translate,
  privateSync: PrivateSync | undefined,
) {
  if (privateSync === 'setup-pending') {
    return t('registration.devicePending.setup-pending');
  }
  return privateSync === 'enrollment-pending'
    ? t('registration.devicePending.approval')
    : t('registration.devicePending.retry');
}

const addressesIn = (
  snapshot: RegistrationSnapshot,
  state: MailboxConnection['state'],
) =>
  mailboxesOf(snapshot)
    .filter((mailbox) => mailbox.state === state)
    .map(({ address }) => address);

// fallow-ignore-next-line complexity -- One branch per registration state; the screen suite covers each.
function registrationCopy(t: Translate, snapshot: RegistrationSnapshot) {
  switch (snapshot.kind) {
    case 'signed-out': {
      const page = snapshot.notice ?? 'welcome';
      return {
        title: t(`registration.${page}.title`),
        description: t(`registration.${page}.description`),
        account: undefined,
      };
    }
    case 'mailbox-needed': {
      return removalPendingCopy(t, snapshot) ?? mailboxNeededCopy(t, snapshot);
    }
    case 'device-pending': {
      return (
        removalPendingCopy(t, snapshot) ?? {
          title: t('registration.devicePending.title'),
          description: devicePendingDescription(t, snapshot.privateSync),
          account: accountLine(t, snapshot),
        }
      );
    }
    case 'connected':
    case 'cached': {
      const addresses = addressesIn(snapshot, snapshot.kind);
      // Gmail-only accounts keep naming Gmail; any other provider makes it mail in general.
      const gmailOnly = mailboxesOf(snapshot).every(
        ({ provider }) => provider === 'gmail',
      );
      return {
        title: gmailOnly
          ? t(`registration.${snapshot.kind}.title`)
          : t(`registration.${snapshot.kind}.titleMail`),
        description: t(`registration.${snapshot.kind}.description`, {
          addresses: addresses.join(', '),
          count: addresses.length,
        }),
        account: accountLine(t, snapshot),
      };
    }
    default: {
      const exhaustive: never = snapshot;
      return exhaustive;
    }
  }
}

type PrivateSyncState = Readonly<{
  privateSync?: PrivateSync;
  recoveryKey?: string;
  privateSyncMailboxes?: string;
  privateSyncPending?: 'mailbox';
  enrollmentCode?: string;
  enrollmentNotice?: 'renewed' | 'rejected';
}>;

// Private product data on this device; mailbox credentials never take part in it.
function privateSyncCopy(t: Translate, snapshot: PrivateSyncState) {
  if (snapshot.privateSync === undefined) {
    return undefined;
  }
  const description = t(`privateSync.${snapshot.privateSync}.description`);
  return {
    title: t(`privateSync.${snapshot.privateSync}.title`),
    description:
      snapshot.privateSync === 'enrollment-pending' &&
      snapshot.enrollmentNotice !== undefined
        ? t('privateSync.withNotice', {
            description,
            notice: t(`privateSync.${snapshot.enrollmentNotice}`),
          })
        : description,
    mailboxes:
      snapshot.privateSyncMailboxes === undefined
        ? undefined
        : t('privateSync.mailboxes', {
            mailboxes: snapshot.privateSyncMailboxes.replaceAll('\n', ', '),
          }),
    pending:
      snapshot.privateSyncPending === undefined
        ? undefined
        : t('privateSync.pending'),
    // Each is present only in its own state.
    recoveryKey:
      snapshot.privateSync === 'recovery-key'
        ? snapshot.recoveryKey
        : undefined,
    enrollmentCode:
      snapshot.privateSync === 'enrollment-pending'
        ? snapshot.enrollmentCode
        : undefined,
  };
}

// Native confirmation ignores case and separators; keep only the four characters that count.
export const recoveryKeyEntry = (text: string) =>
  text.replaceAll(/[\s-]/gu, '').toUpperCase().slice(0, 4);

// Recovery Key entry is offered only where the account has keys that this device lacks.
const offersRecovery = (privateSync: PrivateSync | undefined) =>
  privateSync === 'enrollment-needed' || privateSync === 'enrollment-pending';

// Only a device holding the account keys approves another device or removes a Trusted Device.
const approvesDevices = (privateSync: PrivateSync | undefined) =>
  privateSync === 'ready' || privateSync === 'recovery-key';

// A retained account can be reopened with its own or its linked Sign-In Provider,
// which also finishes Product Sync setup that could not reach the backend.
function offersSignInAgain(snapshot: RegistrationSnapshot, failed: boolean) {
  if (snapshot.kind === 'signed-out' || snapshot.removalPending !== undefined) {
    return false;
  }
  // A Pending Device is admitted by approval or the Recovery Key, not by another sign-in.
  if (snapshot.kind === 'device-pending') {
    return failed;
  }
  return (
    snapshot.privateSync === 'setup-pending' ||
    snapshot.privateSyncPending !== undefined ||
    (snapshot.kind === 'mailbox-needed' &&
      (failed ||
        snapshot.reason === 'interrupted' ||
        snapshot.reason === 'unavailable'))
  );
}

// A sign-in the registration page offers; `offer` names its `registration.*` label.
export type SignInOffer = Readonly<{
  offer: 'signInWith' | 'signInAgain' | 'signInInstead';
  provider: SignInProvider;
}>;

// The registration page's actions in this state, in page order; hosts only render them.
function registrationActions(snapshot: RegistrationSnapshot, failed: boolean) {
  const account = snapshot.kind !== 'signed-out';
  const removing = account && snapshot.removalPending !== undefined;
  let signIn: readonly SignInOffer[] = [];
  if (!account) {
    signIn = [
      { offer: 'signInWith', provider: 'apple' },
      { offer: 'signInWith', provider: 'google' },
    ];
  } else if (offersSignInAgain(snapshot, failed)) {
    signIn = [
      { offer: 'signInAgain', provider: snapshot.signInProvider },
      // Offered even when this device has not seen the link; Convex decides.
      {
        offer: 'signInInstead',
        provider: otherSignInProvider(snapshot.signInProvider),
      },
    ];
  }
  return {
    // The first mailbox suggests the Google sign-in, or any Google account can be chosen.
    firstMailbox:
      snapshot.kind === 'mailbox-needed' &&
      !removing &&
      mailboxesOf(snapshot).length === 0,
    signIn,
    retry: failed,
    // Until a removal finishes, only the removal itself stays available.
    settings: account && !removing,
  } as const;
}

// A connected mailbox's Inbox can open unless a sign-out or deletion is unfinished.
export const canOpenInbox = (snapshot: RegistrationSnapshot) =>
  (snapshot.kind === 'connected' || snapshot.kind === 'cached') &&
  snapshot.removalPending === undefined;

// The account setup that needs the person before the Inbox, described so that newly appearing
// setup differs from setup already pending; empty when none: a Recovery Key to confirm, a device
// approval on either side, or a mailbox not yet saved to private sync. Recovery Key entry waits in
// Settings, unless an unanswered removal's replacement key must be confirmed before it.
const inboxSetup = (snapshot: RegistrationSnapshot) => {
  if (snapshot.kind !== 'connected' && snapshot.kind !== 'cached') {
    return '';
  }
  const privateSync =
    snapshot.privateSync === 'setup-pending' ||
    (offersRecovery(snapshot.privateSync) &&
      snapshot.revocationRecoveryKey !== undefined)
      ? snapshot.privateSync
      : undefined;
  return [
    snapshot.recoveryKey === undefined ? undefined : 'recovery-key',
    snapshot.enrollmentCode === undefined
      ? undefined
      : `enrollment-code:${snapshot.enrollmentCode}`,
    snapshot.enrollmentRequest,
    snapshot.privateSyncPending,
    privateSync,
  ]
    .filter((part) => part !== undefined)
    .join(' ');
};

// Launch lands on the Inbox unless account setup needs the person first.
export const opensInbox = (snapshot: RegistrationSnapshot) =>
  canOpenInbox(snapshot) && inboxSetup(snapshot) === '';

// The person's choice between the account page and a connected Inbox, made for one Product Account
// with the setup that was pending then.
export type InboxChoice = Readonly<{
  account: string;
  destination: 'inbox' | 'account';
  setup: string;
}>;

// The Product Account whose Inbox can open now, if any.
const openInboxAccount = (snapshot: RegistrationSnapshot) =>
  canOpenInbox(snapshot) && snapshot.kind !== 'signed-out'
    ? snapshot.productAccountId
    : undefined;

// A choice belongs to one open Inbox: sign-out, removal or another Product Account forgets it, and
// choosing the Inbox over pending setup does not hide setup that appears later.
const choiceApplies = (
  choice: InboxChoice,
  account: string | undefined,
  setup: string,
) =>
  choice.account === account &&
  (choice.destination === 'account' || setup === '' || setup === choice.setup);

// Where a host lands, and whether an earlier choice still applies.
function inboxLanding(
  snapshot: RegistrationSnapshot,
  choice: InboxChoice | undefined,
) {
  const account = openInboxAccount(snapshot);
  const setup = inboxSetup(snapshot);
  const valid = choice !== undefined && choiceApplies(choice, account, setup);
  // Without an open Inbox the account page shows; otherwise a valid choice, then pending setup.
  let destination: InboxChoice['destination'] = 'account';
  if (valid) {
    ({ destination } = choice);
  } else if (account !== undefined && setup === '') {
    destination = 'inbox';
  }
  return { account, setup, valid, destination } as const;
}

function identityOf(
  t: Translate,
  account: Exclude<RegistrationSnapshot, { kind: 'signed-out' }>,
  linkFailure: LinkFailure | undefined,
) {
  const methods = signInMethodsCopy(t, account);
  const { link } = methods;
  return {
    name: account.contactEmail,
    provider: t('registration.account', {
      provider: providerName(t, account.signInProvider),
    }),
    signInMethods: {
      description: methods.description,
      link:
        link === undefined
          ? undefined
          : {
              provider: link,
              label: t('signInMethods.link', {
                provider: providerName(t, link),
              }),
            },
      failure:
        linkFailure === undefined
          ? undefined
          : linkFailureCopy(
              t,
              linkFailure,
              otherSignInProvider(account.signInProvider),
            ),
    },
  };
}

// Hosts hand the mailboxes and choices to the Inbox's context; the same snapshot keeps the same
// values, so a busy or failure change alone does not re-render or reload the Inbox.
const landingValues = new WeakMap<
  RegistrationSnapshot,
  Readonly<{
    mailboxes: readonly MailboxConnection[];
    choices:
      | Readonly<Record<InboxChoice['destination'], InboxChoice>>
      | undefined;
  }>
>();

function landingValuesOf(snapshot: RegistrationSnapshot) {
  const known = landingValues.get(snapshot);
  if (known !== undefined) {
    return known;
  }
  const { account, setup } = inboxLanding(snapshot, undefined);
  const values = {
    mailboxes: mailboxesOf(snapshot),
    // What the host stores when the person picks a destination; only while an Inbox can open.
    choices:
      account === undefined
        ? undefined
        : ({
            inbox: { account, destination: 'inbox', setup },
            account: { account, destination: 'account', setup },
          } as const),
  };
  landingValues.set(snapshot, values);
  return values;
}

// Everything the registration gate shows in this state. Hosts keep one choice per window, store
// the returned `choice` back (an invalidated one becomes undefined) and only render the rest.
export function registrationScreen(
  t: Translate,
  state: RegistrationState,
  choice: InboxChoice | undefined,
) {
  const { snapshot, failed } = state;
  const landing = inboxLanding(snapshot, choice);
  const { mailboxes, choices } = landingValuesOf(snapshot);
  const actions = registrationActions(snapshot, failed);
  const signedIn = snapshot.kind === 'signed-out' ? undefined : snapshot;
  // Locked storage hides the snapshot, whatever it says; launch shows nothing until it is read.
  let destination: 'locked' | 'restoring' | InboxChoice['destination'] =
    landing.destination;
  if (state.locked === true) {
    destination = 'locked';
  } else if (state.restoring === true) {
    destination = 'restoring';
  }
  return {
    destination,
    choice: landing.valid ? choice : undefined,
    choices,
    // Account setup is waiting for the person before the Inbox.
    setupPending: landing.setup !== '',
    copy: registrationCopy(t, snapshot),
    actions: {
      ...actions,
      signIn: actions.signIn.map((offer) => ({
        ...offer,
        label: t(`registration.${offer.offer}`, {
          provider: providerName(t, offer.provider),
        }),
      })),
    },
    // The Product Account's identity: who signed in, and with which Sign-In Providers.
    identity:
      signedIn === undefined
        ? undefined
        : identityOf(t, signedIn, state.linkFailure),
    // Mailbox authorization, separate from the Product Account's identity.
    mailboxes,
    privateSync: {
      copy: signedIn === undefined ? undefined : privateSyncCopy(t, signedIn),
      offersRecovery: offersRecovery(signedIn?.privateSync),
      approvesDevices: approvesDevices(signedIn?.privateSync),
    },
  } as const;
}

export type RegistrationScreen = ReturnType<typeof registrationScreen>;

// A prepared removal waiting for its replacement Recovery Key to be confirmed, if any.
export function revocationProposal(
  t: Translate,
  account: Readonly<{
    trustedDevices?: string;
    revocationDevice?: string;
    revocationRecoveryKey?: string;
  }>,
) {
  const { revocationDevice: id, revocationRecoveryKey: recoveryKey } = account;
  if (id === undefined || recoveryKey === undefined) {
    return undefined;
  }
  const device = trustedDevicesOf(account).find((item) => item.id === id);
  return { name: device?.name ?? t('revocation.device'), recoveryKey };
}

export const revocationNotice = (
  t: Translate,
  account: Readonly<{
    trustedDevices?: string;
    revocationDevice?: string;
    revocationRecoveryKey?: string;
    revocationNotice?: 'removed' | 'renewed' | 'unconfirmed' | 'superseded';
  }>,
  failure: RevocationFailure | undefined,
) => {
  if (failure === 'failed') {
    return t('revocation.failed', {
      name: revocationProposal(t, account)?.name ?? t('revocation.device'),
    });
  }
  if (failure === 'prepare-failed' || failure === 'cancel-failed') {
    return t(`revocation.${failure}`);
  }
  return account.revocationNotice === undefined
    ? undefined
    : t(`revocation.${account.revocationNotice}`);
};
