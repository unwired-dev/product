import type { Infer } from 'convex/values';
import type { JWK } from 'jose';

import {
  devicePushRegistrationResponseValidator,
  gmailPushVerificationResponseValidator,
} from '@private-email/contracts/pushRelay';
import { v } from 'convex/values';
import * as Clock from 'effect/Clock';
import * as Config from 'effect/Config';
import * as DateTime from 'effect/DateTime';
import * as Effect from 'effect/Effect';
import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';
import {
  createLocalJWKSet,
  decodeProtectedHeader,
  errors,
  jwtVerify,
} from 'jose';

import type { Doc, Id } from './_generated/dataModel.js';
import type { ActionCtx, MutationCtx, QueryCtx } from './_generated/server.js';
import type { CallFailed } from './effectRuntime.js';

import { internal } from './_generated/api.js';
import {
  action,
  internalMutation,
  internalQuery,
  mutation,
  query,
} from './_generated/server.js';
import { call, runConvexProgram } from './effectRuntime.js';
import {
  gmailIdentityBindingDigest,
  gmailRoutingDigests,
  opaqueGmailConnectionId,
} from './gmailRouting.js';
import {
  productAccountDeletionIsFenced,
  requireAuthenticatedTrustedDevice,
  trustedDeviceCredentialArgs,
} from './productAccountAuth.js';

const apnsEnvironmentValidator = v.union(
  v.literal('production'),
  v.literal('sandbox'),
);

const apnsRecipientValidator = v.object({
  apnsEnvironment: apnsEnvironmentValidator,
  apnsToken: v.string(),
  pushCleanupGeneration: v.number(),
  routeId: v.string(),
  trustedDeviceId: v.id('trustedDevices'),
});

const gmailOperationalConnectionStatusValidator = v.object({
  connectedAt: v.number(),
  lastVerifiedAt: v.number(),
  opaqueConnectionId: v.string(),
  trustedDeviceId: v.string(),
  updatedAt: v.number(),
});

type GmailOperationalConnectionStatus = Readonly<{
  connectedAt: number;
  lastVerifiedAt: number;
  opaqueConnectionId: string;
  trustedDeviceId: Id<'trustedDevices'>;
  updatedAt: number;
}>;

type ApnsRecipient = Readonly<{
  apnsEnvironment: Infer<typeof apnsEnvironmentValidator>;
  apnsToken: string;
  pushCleanupGeneration: number;
  routeId: string;
  trustedDeviceId: Id<'trustedDevices'>;
}>;

const gmailPushVerificationSignalLifetimeMs = 10 * 60 * 1000;
// APNs device tokens are hex; the relay keeps them lowercase and at most 256 digits.
const apnsTokenPattern = /^[0-9a-f]{1,256}$/u;
const devicePushRouteInactivityLifetimeMs = 30 * 24 * 60 * 60 * 1000;
const devicePushRouteReconciliationBatchSize = 10;
const devicePushTokenCleanupBatchSize = 10;
const gmailPushProofCleanupBatchSize = 10;
const gmailPushVerificationBatchSize = 10;
const gmailActiveRouteInspectionLimit = 100;
const gmailConnectionLimitPerTrustedDevice = 20;
const gmailLegacyRouteFallbackLimit = 100;
// One push wakes at most this many routes, and reads no more of a digest's.
const gmailRecipientLimit = 100;
const gmailLegacySignalMigrationLimit = 100;
const microsoftGraphConnectionLimitPerTrustedDevice = 20;
const microsoftGraphWakeupClaimLeaseMs = 5 * 60 * 1000;
const microsoftGraphWakeupMaximumAttempts = 5;
const microsoftGraphWakeupMaximumRetryDelayMs = 15 * 60 * 1000;
const microsoftGraphWakeupRetryBaseDelayMs = 60 * 1000;
const googleJWKSetUrl = 'https://www.googleapis.com/oauth2/v3/certs';
const googleSigningKeyFallbackLifetimeMs = 5 * 60 * 1000;
const googleSigningKeyMaximumLifetimeMs = 24 * 60 * 60 * 1000;
const googleSigningKeyFetchTimeoutMs = 10 * 1000;
const googleSigningKeyRefreshCooldownMs = 60 * 1000;

type CachedGoogleSigningKeys = Readonly<{
  expiresAt: number;
  fetchedAt: number;
  keys: ReadonlyMap<string, JWK>;
}>;

let cachedGoogleSigningKeys: CachedGoogleSigningKeys | null = null;

type VerifiedGoogleIdentity = Readonly<{
  emailAddress: string;
  providerAccountIdentifier: string;
}>;

// aud, exp and iss are checked during signature verification.
const decodeGoogleIdentityTokenClaims = Schema.decodeUnknownOption(
  Schema.Struct({
    email: Schema.NonEmptyString,
    email_verified: Schema.Literals([true, 'true']),
    sub: Schema.NonEmptyString,
  }),
);

const decodeGmailPushTokenClaims = Schema.decodeUnknownOption(
  Schema.Struct({
    email: Schema.NonEmptyString,
    email_verified: Schema.Literals([true, 'true']),
  }),
);

const decodeGoogleSigningKeySet = Schema.decodeUnknownOption(
  Schema.Struct({ keys: Schema.Array(Schema.Unknown) }),
);

// Google publishes RS256 signature keys; the accepted key is passed to Web Crypto unchanged.
const isGoogleSigningKey = Schema.is(
  Schema.Struct({
    alg: Schema.Literal('RS256'),
    kid: Schema.NonEmptyString,
    kty: Schema.Literal('RSA'),
    use: Schema.optionalKey(Schema.Literals(['', 'sig'])),
  }),
);

// The Gmail request or its mailbox ownership proof is refused.
class GmailRequestRejected extends Schema.TaggedError<
  GmailRequestRejected,
  { readonly brand: unique symbol }
>()('GmailRequestRejected', {
  message: Schema.Literals([
    'Gmail mailbox ownership proof is not configured',
    'Gmail mailbox ownership proof rejected',
    'Gmail mailbox ownership proof required',
    'Opaque Gmail connection id required',
  ]),
}) {}

// Google's signing keys could not be fetched or read, or the signature could not be
// checked; handlers rethrow the cause.
class GoogleVerificationFailed extends Schema.TaggedError<
  GoogleVerificationFailed,
  { readonly brand: unique symbol }
>()('GoogleVerificationFailed', { cause: Schema.Defect() }) {}

type GmailProofFailure = GmailRequestRejected | GoogleVerificationFailed;

function proofRejected(): GmailRequestRejected {
  return new GmailRequestRejected({
    message: 'Gmail mailbox ownership proof rejected',
  });
}

function thrownGmailError(
  error: CallFailed | GmailRequestRejected | GoogleVerificationFailed,
): unknown {
  return error._tag === 'GmailRequestRejected'
    ? new Error(error.message)
    : error.cause;
}

function googleCacheMaxAge(cacheControl: string): string | undefined {
  return /(?:^|,)\s*max-age=(?<seconds>\d+)/u.exec(cacheControl)?.groups
    ?.seconds;
}

function googleSigningKeyLifetimeMs(response: Response): number {
  const cacheControl = response.headers.get('cache-control') ?? '';
  const maxAge = googleCacheMaxAge(cacheControl);
  const fallbackSeconds = googleSigningKeyFallbackLifetimeMs / 1000;
  const secondsByCacheability = new Map<boolean, number>([
    [true, fallbackSeconds],
    [false, Number(maxAge ?? fallbackSeconds)],
  ]);
  return Math.min(
    (secondsByCacheability.get(/\bno-(?:cache|store)\b/u.test(cacheControl)) ??
      fallbackSeconds) * 1000,
    googleSigningKeyMaximumLifetimeMs,
  );
}

function googleSigningKeys(
  value: unknown,
): Effect.Effect<ReadonlyMap<string, JWK>, GmailRequestRejected> {
  return Effect.fromOption(decodeGoogleSigningKeySet(value)).pipe(
    Effect.mapError(proofRejected),
    Effect.flatMap(({ keys: candidates }) => {
      const keys = new Map(
        candidates
          .filter(isGoogleSigningKey)
          .map((key): readonly [string, JWK] => [key.kid, key]),
      );
      return keys.size === 0
        ? Effect.fail(proofRejected())
        : Effect.succeed(keys);
    }),
  );
}

// The deadline covers the key set body as well as the response headers.
async function fetchGoogleKeySet(
  signal: AbortSignal,
): Promise<Readonly<{ body?: unknown; response: Response }>> {
  const response = await fetch(googleJWKSetUrl, { signal });
  if (!response.ok) {
    return { response };
  }
  const body: unknown = await response.json();
  return { body, response };
}

// A timed-out key fetch fails with the error fetch reports for an aborted timeout.
const fetchGoogleSigningKeys = Effect.gen(function* () {
  const { body, response } = yield* Effect.tryPromise({
    try: fetchGoogleKeySet,
    catch: (cause) => new GoogleVerificationFailed({ cause }),
  }).pipe(
    Effect.timeoutOrElse({
      duration: googleSigningKeyFetchTimeoutMs,
      orElse: () =>
        Effect.fail(
          new GoogleVerificationFailed({
            cause: new DOMException(
              'The operation was aborted due to timeout',
              'TimeoutError',
            ),
          }),
        ),
    }),
  );
  if (!response.ok) {
    return yield* proofRejected();
  }
  const fetchedAt = yield* Clock.currentTimeMillis;
  const keys = yield* googleSigningKeys(body);
  const refreshed: CachedGoogleSigningKeys = {
    expiresAt: fetchedAt + googleSigningKeyLifetimeMs(response),
    fetchedAt,
    keys,
  };
  return refreshed;
});

// Signing keys are cached for the isolate until Google's cache lifetime ends. An
// unknown key id refreshes them at most once a minute, so the public Gmail push
// endpoint cannot make every forged token fetch Google's keys.
const googleSigningKey = Effect.fnUntraced(function* (keyId: string) {
  const now = yield* Clock.currentTimeMillis;
  const cached = cachedGoogleSigningKeys;
  if (cached !== null && cached.expiresAt > now) {
    const cachedKey = cached.keys.get(keyId);
    if (cachedKey !== undefined) {
      return cachedKey;
    }
    if (now - cached.fetchedAt < googleSigningKeyRefreshCooldownMs) {
      return yield* proofRejected();
    }
  }
  const refreshed = yield* fetchGoogleSigningKeys;
  cachedGoogleSigningKeys = refreshed;
  const key = refreshed.keys.get(keyId);
  if (key === undefined) {
    return yield* proofRejected();
  }
  return key;
});

// Checks the token's Google signature, issuer, audience and expiry.
const verifiedGoogleTokenPayload = Effect.fnUntraced(function* (
  token: string,
  audience: string,
) {
  const { kid: keyId } = yield* Effect.try({
    try: () => decodeProtectedHeader(token),
    catch: proofRejected,
  });
  if (keyId === undefined) {
    return yield* proofRejected();
  }
  const signingKey = yield* googleSigningKey(keyId);
  const now = yield* DateTime.now;
  const { payload } = yield* Effect.tryPromise({
    try: async () =>
      jwtVerify(token, createLocalJWKSet({ keys: [signingKey] }), {
        algorithms: ['RS256'],
        audience,
        currentDate: DateTime.toDate(now),
        issuer: ['accounts.google.com', 'https://accounts.google.com'],
        requiredClaims: ['exp'],
      }),
    catch: (cause) =>
      cause instanceof errors.JOSEError
        ? proofRejected()
        : new GoogleVerificationFailed({ cause }),
  });
  return payload;
});

const verifyGoogleIdentityToken = Effect.fnUntraced(function* (
  identityToken: string,
): Effect.fn.Return<VerifiedGoogleIdentity, GmailProofFailure> {
  const clientId = yield* Config.NonEmptyString('GMAIL_OAUTH_CLIENT_ID').pipe(
    Effect.mapError(
      () =>
        new GmailRequestRejected({
          message: 'Gmail mailbox ownership proof is not configured',
        }),
    ),
  );
  if (identityToken.length === 0) {
    return yield* new GmailRequestRejected({
      message: 'Gmail mailbox ownership proof required',
    });
  }
  const payload = yield* verifiedGoogleTokenPayload(identityToken, clientId);
  const claims = yield* Effect.fromOption(
    decodeGoogleIdentityTokenClaims(payload),
  ).pipe(Effect.mapError(proofRejected));
  return {
    emailAddress: claims.email,
    providerAccountIdentifier: claims.sub,
  };
});

// Pub/Sub signs each authenticated push with an OIDC token naming the
// subscription's service account. A missing setting or failed check refuses it.
export async function gmailPushTokenVerified(token: string): Promise<boolean> {
  return runConvexProgram(
    Effect.gen(function* () {
      const settings = yield* Config.all({
        audience: Config.NonEmptyString('GMAIL_PUSH_AUDIENCE'),
        serviceAccount: Config.NonEmptyString('GMAIL_PUSH_SERVICE_ACCOUNT'),
      }).pipe(Effect.option);
      if (Option.isNone(settings)) {
        return false;
      }
      const payload = yield* verifiedGoogleTokenPayload(
        token,
        settings.value.audience,
      );
      return Option.exists(
        decodeGmailPushTokenClaims(payload),
        ({ email }) => email === settings.value.serviceAccount,
      );
    }).pipe(
      Effect.catchTag('GmailRequestRejected', () => Effect.succeed(false)),
    ),
    (failure) => failure.cause,
  );
}

function gmailHistoryIdAtOrAfter(
  candidateHistoryId: string,
  requestedHistoryId: string,
): boolean {
  if (candidateHistoryId === requestedHistoryId) {
    return true;
  }
  try {
    return BigInt(candidateHistoryId) >= BigInt(requestedHistoryId);
  } catch {
    return false;
  }
}

async function legacyGmailRecipient(
  ctx: QueryCtx | MutationCtx,
  connection: Doc<'mailProviderConnections'>,
  routingDigest: string,
): Promise<ApnsRecipient | null> {
  if (connection.emailAddress === undefined) {
    return null;
  }
  const legacyRoutingDigests = await gmailRoutingDigests(
    connection.emailAddress,
  );
  if (
    !legacyRoutingDigests.some(
      (candidate) => candidate.digest === routingDigest,
    )
  ) {
    return null;
  }
  return apnsRecipientForDevice(ctx, {
    routeId: connection._id,
    ownershipVerifiedAt: connection.pushOwnershipVerifiedAt ?? 0,
    pushVerifiedAt: connection.pushVerifiedAt ?? 0,
    trustedDeviceId: connection.trustedDeviceId,
  });
}

// fallow-ignore-next-line complexity
async function gmailRecipients(
  ctx: QueryCtx | MutationCtx,
  routingDigest: string,
  emailAddress?: string,
): Promise<ApnsRecipient[]> {
  const connections = await ctx.db
    .query('mailProviderConnections')
    .withIndex('by_gmailRoutingDigest_and_pushVerifiedAt', (q) =>
      q.eq('gmailRoutingDigest', routingDigest).gt('pushVerifiedAt', undefined),
    )
    .order('desc')
    .take(gmailRecipientLimit);
  const recipients: ApnsRecipient[] = [];

  for (const connection of connections) {
    const recipient = (await productAccountDeletionIsFenced(
      ctx,
      connection.productAccountId,
    ))
      ? null
      : await apnsRecipientForDevice(ctx, {
          routeId: connection._id,
          ownershipVerifiedAt: connection.pushOwnershipVerifiedAt ?? 0,
          pushVerifiedAt: connection.pushVerifiedAt ?? 0,
          trustedDeviceId: connection.trustedDeviceId,
        });
    if (recipient !== null) {
      recipients.push(recipient);
    }
  }

  if (emailAddress !== undefined && recipients.length < gmailRecipientLimit) {
    const legacyConnections = ctx.db
      .query('mailProviderConnections')
      .withIndex('by_provider_email_gmailDigest_pushVerifiedAt', (q) =>
        q
          .eq('provider', 'gmail')
          .eq('emailAddress', emailAddress)
          .eq('gmailRoutingDigest', undefined)
          .gt('pushVerifiedAt', undefined),
      );
    let inspectedLegacyConnections = 0;
    for await (const connection of legacyConnections) {
      inspectedLegacyConnections += 1;
      if (inspectedLegacyConnections > gmailLegacyRouteFallbackLimit) {
        break;
      }
      const recipient = (await productAccountDeletionIsFenced(
        ctx,
        connection.productAccountId,
      ))
        ? null
        : await legacyGmailRecipient(ctx, connection, routingDigest);
      if (recipient !== null) {
        recipients.push(recipient);
      }
      if (recipients.length >= gmailRecipientLimit) {
        break;
      }
    }
  }

  return recipients;
}

async function apnsRecipientForDevice(
  ctx: QueryCtx | MutationCtx,
  request: Readonly<{
    ownershipVerifiedAt: number;
    routeId: Id<'mailProviderConnections'>;
    pushVerifiedAt: number;
    trustedDeviceId: Id<'trustedDevices'>;
  }>,
): Promise<ApnsRecipient | null> {
  const device = await ctx.db.get('trustedDevices', request.trustedDeviceId);
  if (!hasActiveApnsRoute(device)) {
    return null;
  }
  const proofTimestamp = Math.min(
    request.ownershipVerifiedAt,
    request.pushVerifiedAt,
  );
  if (proofTimestamp <= (device.gmailPushProofsInvalidatedAt ?? 0)) {
    return null;
  }
  return apnsRecipient(device, request.routeId);
}

function apnsRecipient(
  device: Readonly<
    Doc<'trustedDevices'> & {
      apnsEnvironment: Infer<typeof apnsEnvironmentValidator>;
      apnsToken: string;
    }
  >,
  routeId: Id<'mailProviderConnections'>,
): ApnsRecipient {
  return {
    apnsEnvironment: device.apnsEnvironment,
    apnsToken: device.apnsToken,
    pushCleanupGeneration: device.pushCleanupGeneration ?? 0,
    routeId,
    trustedDeviceId: device._id,
  };
}

function hasActiveApnsRoute(
  device: Doc<'trustedDevices'> | null,
): device is Doc<'trustedDevices'> & {
  apnsEnvironment: Infer<typeof apnsEnvironmentValidator>;
  apnsToken: string;
} {
  return (
    device?.apnsEnvironment !== undefined && device.apnsToken !== undefined
  );
}

function isOtherVerifiedGmailRoute(
  connection: Doc<'mailProviderConnections'>,
  trustedDeviceId: Id<'trustedDevices'>,
): boolean {
  return (
    connection.pushOwnershipVerifiedAt !== undefined &&
    connection.pushVerifiedAt !== undefined &&
    connection.trustedDeviceId !== trustedDeviceId
  );
}

async function isActiveOtherGmailRoute(
  ctx: QueryCtx,
  connection: Doc<'mailProviderConnections'>,
  trustedDeviceId: Id<'trustedDevices'>,
): Promise<boolean> {
  if (!isOtherVerifiedGmailRoute(connection, trustedDeviceId)) {
    return false;
  }
  const device = await ctx.db.get('trustedDevices', connection.trustedDeviceId);
  return (
    hasActiveApnsRoute(device) &&
    (connection.pushVerifiedAt ?? 0) >
      (device.gmailPushProofsInvalidatedAt ?? 0) &&
    (connection.pushOwnershipVerifiedAt ?? 0) >
      (device.gmailPushProofsInvalidatedAt ?? 0)
  );
}

// The query must distinguish another device's currently routable Gmail proof.
// fallow-ignore-next-line complexity
async function hasOtherActiveGmailRoute(
  ctx: QueryCtx,
  request: Readonly<{
    emailAddress?: string;
    routingDigests: readonly string[];
    trustedDeviceId: Id<'trustedDevices'>;
  }>,
): Promise<boolean> {
  let inspectedConnections = 0;
  for (const routingDigest of request.routingDigests) {
    const connections = [
      ctx.db
        .query('mailProviderConnections')
        .withIndex('by_gmailRoutingDigest_and_pushVerifiedAt', (q) =>
          q.eq('gmailRoutingDigest', routingDigest),
        ),
      ctx.db
        .query('mailProviderConnections')
        .withIndex('by_gmailPreviousRoutingDigest_and_pushVerifiedAt', (q) =>
          q.eq('gmailPreviousRoutingDigest', routingDigest),
        ),
    ];
    for (const matchingConnections of connections) {
      for await (const connection of matchingConnections) {
        inspectedConnections += 1;
        if (
          await isActiveOtherGmailRoute(
            ctx,
            connection,
            request.trustedDeviceId,
          )
        ) {
          return true;
        }
        if (inspectedConnections >= gmailActiveRouteInspectionLimit) {
          // Retaining the provider watch is safer than stopping it when the
          // bounded proof search cannot establish that this is the last route.
          return true;
        }
      }
    }
  }
  if (request.emailAddress !== undefined) {
    const legacyConnections = ctx.db
      .query('mailProviderConnections')
      .withIndex('by_provider_email_gmailDigest_pushVerifiedAt', (q) =>
        q
          .eq('provider', 'gmail')
          .eq('emailAddress', request.emailAddress)
          .eq('gmailRoutingDigest', undefined)
          .gt('pushVerifiedAt', undefined),
      );
    for await (const connection of legacyConnections) {
      inspectedConnections += 1;
      if (
        await isActiveOtherGmailRoute(ctx, connection, request.trustedDeviceId)
      ) {
        return true;
      }
      if (inspectedConnections >= gmailActiveRouteInspectionLimit) {
        // Retaining the provider watch is safer than stopping it when the
        // bounded proof search cannot establish that this is the last route.
        return true;
      }
    }
  }
  return false;
}

function gmailConnectionsForDevice(
  ctx: QueryCtx | MutationCtx,
  productAccountId: Id<'productAccounts'>,
  trustedDeviceId: Id<'trustedDevices'>,
) {
  return ctx.db
    .query('mailProviderConnections')
    .withIndex('by_productId_provider_deviceId_providerAccountId', (q) =>
      q
        .eq('productAccountId', productAccountId)
        .eq('provider', 'gmail')
        .eq('trustedDeviceId', trustedDeviceId),
    );
}

async function gmailConnection(
  ctx: QueryCtx | MutationCtx,
  request: Readonly<{
    opaqueConnectionId: string;
    productAccountId: Id<'productAccounts'>;
    trustedDeviceId: Id<'trustedDevices'>;
  }>,
): Promise<Doc<'mailProviderConnections'> | null> {
  return ctx.db
    .query('mailProviderConnections')
    .withIndex('by_productId_provider_deviceId_connectionId', (q) =>
      q
        .eq('productAccountId', request.productAccountId)
        .eq('provider', 'gmail')
        .eq('trustedDeviceId', request.trustedDeviceId)
        .eq('opaqueConnectionId', request.opaqueConnectionId),
    )
    .unique();
}

async function legacyGmailConnection(
  ctx: QueryCtx | MutationCtx,
  request: Readonly<{
    opaqueConnectionId: string;
    productAccountId: Id<'productAccounts'>;
    trustedDeviceId?: Id<'trustedDevices'>;
  }>,
): Promise<Doc<'mailProviderConnections'> | null> {
  const connections =
    request.trustedDeviceId === undefined
      ? ctx.db
          .query('mailProviderConnections')
          .withIndex('by_productAccountId_and_provider_and_emailAddress', (q) =>
            q
              .eq('productAccountId', request.productAccountId)
              .eq('provider', 'gmail'),
          )
      : gmailConnectionsForDevice(
          ctx,
          request.productAccountId,
          request.trustedDeviceId,
        );
  for await (const candidate of connections) {
    if (
      candidate.opaqueConnectionId === undefined &&
      candidate.providerAccountIdentifier !== undefined
    ) {
      const opaqueConnectionId = await opaqueGmailConnectionId(
        request.productAccountId,
        candidate.providerAccountIdentifier,
      );
      if (opaqueConnectionId === request.opaqueConnectionId) {
        return candidate;
      }
    }
  }
  return null;
}

async function requiredGmailWatchOpaqueConnectionId(
  productAccountId: Id<'productAccounts'>,
  request: Readonly<{
    opaqueConnectionId: string | undefined;
    providerAccountIdentifier: string | undefined;
  }>,
): Promise<string> {
  if (request.opaqueConnectionId !== undefined) {
    return request.opaqueConnectionId;
  }
  if (request.providerAccountIdentifier === undefined) {
    throw new Error('Gmail connection required');
  }
  return opaqueGmailConnectionId(
    productAccountId,
    request.providerAccountIdentifier,
  );
}

async function requiredGmailWatchConnection(
  ctx: QueryCtx,
  request: Readonly<{
    opaqueConnectionId: string;
    productAccountId: Id<'productAccounts'>;
    trustedDeviceId: Id<'trustedDevices'>;
  }>,
): Promise<Doc<'mailProviderConnections'>> {
  const connection =
    (await gmailConnection(ctx, request)) ??
    (await legacyGmailConnection(ctx, request));
  if (connection === null) {
    throw new Error('Gmail connection required');
  }
  return connection;
}

async function gmailWatchRoutingDigests(
  connection: Doc<'mailProviderConnections'>,
): Promise<string[]> {
  if (connection.gmailRoutingDigest === undefined) {
    const legacyRoutings = await gmailRoutingDigests(
      connection.emailAddress ?? '',
    );
    return legacyRoutings.map((routing) => routing.digest);
  }
  return [
    connection.gmailRoutingDigest,
    ...(connection.gmailPreviousRoutingDigest === undefined
      ? []
      : [connection.gmailPreviousRoutingDigest]),
  ];
}

async function hasRemainingLegacyGmailConnection(
  ctx: MutationCtx,
  request: Readonly<{
    opaqueConnectionId: string;
    productAccountId: Id<'productAccounts'>;
  }>,
): Promise<boolean> {
  const connections = await ctx.db
    .query('mailProviderConnections')
    .withIndex('by_productAccountId_and_provider_and_emailAddress', (q) =>
      q
        .eq('productAccountId', request.productAccountId)
        .eq('provider', 'gmail'),
    )
    .take(gmailLegacyRouteFallbackLimit + 1);
  const legacyOpaqueConnectionIds = await Promise.all(
    connections
      .slice(0, gmailLegacyRouteFallbackLimit)
      .flatMap((candidate) =>
        candidate.opaqueConnectionId === undefined &&
        candidate.providerAccountIdentifier !== undefined
          ? [
              opaqueGmailConnectionId(
                request.productAccountId,
                candidate.providerAccountIdentifier,
              ),
            ]
          : [],
      ),
  );
  // Retaining the binding is safer than deleting it when the bounded proof
  // cannot establish that the removed route was the last legacy copy.
  return (
    connections.length > gmailLegacyRouteFallbackLimit ||
    legacyOpaqueConnectionIds.includes(request.opaqueConnectionId)
  );
}

function hasMatchingVerificationSignal(
  signals: ReadonlyArray<Doc<'gmailPushVerificationSignals'>>,
  request: Readonly<{ historyId: string; invalidatedAt: number; now: number }>,
): boolean {
  return signals.some(
    (candidate) =>
      candidate.receivedAt > request.invalidatedAt &&
      request.now - candidate.receivedAt <=
        gmailPushVerificationSignalLifetimeMs &&
      gmailHistoryIdAtOrAfter(candidate.historyId, request.historyId),
  );
}

function nextVerifiedHistoryId(
  connection: Doc<'mailProviderConnections'>,
  historyId: string,
): string {
  if (connection.pushVerifiedHistoryId === undefined) {
    return historyId;
  }
  return gmailHistoryIdAtOrAfter(historyId, connection.pushVerifiedHistoryId)
    ? historyId
    : connection.pushVerifiedHistoryId;
}

function gmailVerificationPatch(
  connection: Doc<'mailProviderConnections'>,
  request: Readonly<{ historyId: string; now: number; verified: boolean }>,
) {
  if (request.verified) {
    return {
      pushVerificationHistoryId: undefined,
      pushVerificationOwnershipVerifiedAt: undefined,
      pushVerificationRequestedAt: undefined,
      pushOwnershipVerifiedAt: request.now,
      pushVerifiedHistoryId: nextVerifiedHistoryId(
        connection,
        request.historyId,
      ),
      pushVerifiedAt: request.now,
    };
  }
  return {
    pushVerificationHistoryId: request.historyId,
    pushVerificationOwnershipVerifiedAt: request.now,
    pushVerificationRequestedAt: request.now,
    pushOwnershipVerifiedAt: connection.pushOwnershipVerifiedAt,
    pushVerifiedHistoryId: connection.pushVerifiedHistoryId,
    pushVerifiedAt: connection.pushVerifiedAt,
  };
}

function gmailPushProofUpdatedAt(
  device: Doc<'trustedDevices'>,
  connection: Doc<'mailProviderConnections'>,
  now: number,
): number {
  return Math.max(
    now,
    (device.gmailPushProofsInvalidatedAt ?? 0) + 1,
    connection.pushVerifiedAt ?? 0,
  );
}

async function recordGmailVerificationSignal(
  ctx: MutationCtx,
  signal: Readonly<{ historyId: string; now: number; routingDigest: string }>,
): Promise<void> {
  const existingSignal = await ctx.db
    .query('gmailPushVerificationSignals')
    .withIndex('by_routingDigest_and_historyId', (q) =>
      q
        .eq('routingDigest', signal.routingDigest)
        .eq('historyId', signal.historyId),
    )
    .unique();
  const signalId =
    existingSignal === null
      ? await ctx.db.insert('gmailPushVerificationSignals', {
          historyId: signal.historyId,
          receivedAt: signal.now,
          routingDigest: signal.routingDigest,
        })
      : existingSignal._id;
  if (existingSignal !== null) {
    await ctx.db.patch('gmailPushVerificationSignals', signalId, {
      receivedAt: signal.now,
    });
  }
  await ctx.scheduler.runAfter(
    gmailPushVerificationSignalLifetimeMs,
    internal.pushRelay.expireGmailVerificationSignal,
    {
      receivedAt: signal.now,
      signalId,
    },
  );
}

// Each guard validates an independent Gmail proof requirement.
// fallow-ignore-next-line complexity
function pendingVerificationMatches(
  connection: Doc<'mailProviderConnections'>,
  request: Readonly<{ historyId: string; invalidatedAt: number; now: number }>,
): boolean {
  if (connection.pushVerificationHistoryId === undefined) {
    return false;
  }
  if (connection.pushVerificationRequestedAt === undefined) {
    return false;
  }
  if (connection.pushVerificationOwnershipVerifiedAt === undefined) {
    return false;
  }
  return (
    connection.pushVerificationRequestedAt > request.invalidatedAt &&
    connection.pushVerificationOwnershipVerifiedAt > request.invalidatedAt &&
    gmailHistoryIdAtOrAfter(
      request.historyId,
      connection.pushVerificationHistoryId,
    ) &&
    request.now - connection.pushVerificationRequestedAt <=
      gmailPushVerificationSignalLifetimeMs
  );
}

// Pending proofs must be checked independently for every matching Gmail connection.
// fallow-ignore-next-line complexity
async function verifyPendingGmailConnections(
  ctx: MutationCtx,
  request: Readonly<{
    cursor?: string | null;
    historyId: string;
    now: number;
    routingDigest: string;
  }>,
): Promise<ApnsRecipient[]> {
  const page = await ctx.db
    .query('mailProviderConnections')
    .withIndex('by_gmailRoutingDigest_and_pushVerificationRequestedAt', (q) =>
      q
        .eq('gmailRoutingDigest', request.routingDigest)
        .gte(
          'pushVerificationRequestedAt',
          request.now - gmailPushVerificationSignalLifetimeMs,
        ),
    )
    .order('desc')
    .paginate({
      cursor: request.cursor ?? null,
      numItems: gmailPushVerificationBatchSize,
    });
  const recipients: ApnsRecipient[] = [];
  for (const connection of page.page) {
    const device = await ctx.db.get(
      'trustedDevices',
      connection.trustedDeviceId,
    );
    if (
      device !== null &&
      pendingVerificationMatches(connection, {
        historyId: request.historyId,
        invalidatedAt: device.gmailPushProofsInvalidatedAt ?? 0,
        now: request.now,
      })
    ) {
      const proofUpdatedAt = gmailPushProofUpdatedAt(
        device,
        connection,
        request.now,
      );
      await ctx.db.patch('mailProviderConnections', connection._id, {
        pushVerificationHistoryId: undefined,
        pushVerificationOwnershipVerifiedAt: undefined,
        pushVerificationRequestedAt: undefined,
        pushOwnershipVerifiedAt: proofUpdatedAt,
        pushVerifiedHistoryId: connection.pushVerificationHistoryId,
        pushVerifiedAt: proofUpdatedAt,
      });
      const recipient = await apnsRecipientForDevice(ctx, {
        routeId: connection._id,
        ownershipVerifiedAt: proofUpdatedAt,
        pushVerifiedAt: proofUpdatedAt,
        trustedDeviceId: connection.trustedDeviceId,
      });
      if (recipient !== null) {
        recipients.push(recipient);
      }
    }
  }
  if (!page.isDone) {
    await ctx.scheduler.runAfter(
      0,
      internal.pushRelay.continuePendingGmailConnectionVerification,
      {
        cursor: page.continueCursor,
        historyId: request.historyId,
        now: request.now,
        routingDigest: request.routingDigest,
      },
    );
  }
  return recipients;
}

async function scheduleGmailWakeups(
  ctx: MutationCtx,
  historyId: string,
  recipients: readonly ApnsRecipient[],
): Promise<void> {
  if (recipients.length === 0) {
    return;
  }
  await ctx.scheduler.runAfter(0, internal.apns.deliverQueuedGmailWakeups, {
    historyId,
    recipients: [...recipients],
  });
}

async function clearGmailPushProofs(
  ctx: MutationCtx,
  request: Readonly<{
    cleanupStartedAt: number;
    cursor?: string | null;
    productAccountId: Id<'productAccounts'>;
    trustedDeviceId: Id<'trustedDevices'>;
  }>,
): Promise<void> {
  const page = await gmailConnectionsForDevice(
    ctx,
    request.productAccountId,
    request.trustedDeviceId,
  ).paginate({
    cursor: request.cursor ?? null,
    numItems: gmailPushProofCleanupBatchSize,
  });
  await Promise.all(
    page.page.map((connection) =>
      clearGmailPushProof(ctx, connection, request.cleanupStartedAt),
    ),
  );
  if (!page.isDone) {
    await ctx.scheduler.runAfter(
      0,
      internal.pushRelay.continueGmailPushProofCleanup,
      {
        cleanupStartedAt: request.cleanupStartedAt,
        cursor: page.continueCursor,
        productAccountId: request.productAccountId,
        trustedDeviceId: request.trustedDeviceId,
      },
    );
  }
}

async function clearGmailPushProof(
  ctx: MutationCtx,
  connection: Doc<'mailProviderConnections'>,
  cleanupStartedAt: number,
): Promise<void> {
  const clearPendingProof = shouldClearGmailPushProof(
    connection.pushVerificationRequestedAt,
    cleanupStartedAt,
  );
  const clearVerifiedProof = shouldClearGmailPushProof(
    connection.pushVerifiedAt,
    cleanupStartedAt,
  );
  if (!clearPendingProof && !clearVerifiedProof) {
    return;
  }
  await ctx.db.patch(
    'mailProviderConnections',
    connection._id,
    gmailPushProofPatch(clearPendingProof, clearVerifiedProof),
  );
}

function shouldClearGmailPushProof(
  proofUpdatedAt: number | undefined,
  cleanupStartedAt: number,
): boolean {
  return proofUpdatedAt === undefined || proofUpdatedAt <= cleanupStartedAt;
}

function gmailPushProofPatch(
  clearPendingProof: boolean,
  clearVerifiedProof: boolean,
) {
  return {
    ...(clearPendingProof
      ? {
          pushVerificationHistoryId: undefined,
          pushVerificationOwnershipVerifiedAt: undefined,
          pushVerificationRequestedAt: undefined,
        }
      : {}),
    ...(clearVerifiedProof
      ? {
          pushOwnershipVerifiedAt: undefined,
          pushVerifiedHistoryId: undefined,
          pushVerifiedAt: undefined,
        }
      : {}),
  };
}

async function devicePushRouteHeartbeat(
  ctx: MutationCtx,
  trustedDeviceId: Id<'trustedDevices'>,
): Promise<Doc<'devicePushRouteHeartbeats'> | null> {
  return ctx.db
    .query('devicePushRouteHeartbeats')
    .withIndex('by_trustedDeviceId', (q) =>
      q.eq('trustedDeviceId', trustedDeviceId),
    )
    .unique();
}

async function refreshDevicePushRouteHeartbeat(
  ctx: MutationCtx,
  trustedDeviceId: Id<'trustedDevices'>,
  refreshedAt: number,
): Promise<void> {
  const heartbeat = await devicePushRouteHeartbeat(ctx, trustedDeviceId);
  if (heartbeat === null) {
    await ctx.db.insert('devicePushRouteHeartbeats', {
      refreshedAt,
      trustedDeviceId,
    });
    return;
  }
  await ctx.db.patch('devicePushRouteHeartbeats', heartbeat._id, {
    refreshedAt,
  });
}

async function clearDevicePushRoute(
  ctx: MutationCtx,
  device: Doc<'trustedDevices'>,
  request?: Readonly<{
    lastSeenAt?: number;
    preservePushCleanupGeneration?: boolean;
  }>,
): Promise<void> {
  const cleanupStartedAt = Date.now();
  await deleteDevicePushRouteHeartbeat(ctx, device._id);
  await ctx.db.patch(
    'trustedDevices',
    device._id,
    clearedDevicePushRoutePatch(device, request, cleanupStartedAt),
  );
  await ctx.scheduler.runAfter(
    0,
    internal.pushRelay.continueGmailPushProofCleanup,
    {
      cleanupStartedAt,
      productAccountId: device.productAccountId,
      trustedDeviceId: device._id,
    },
  );
}

function clearedDevicePushRoutePatch(
  device: Doc<'trustedDevices'>,
  request:
    | Readonly<{
        lastSeenAt?: number;
        preservePushCleanupGeneration?: boolean;
      }>
    | undefined,
  cleanupStartedAt: number,
) {
  return {
    apnsEnvironment: undefined,
    apnsToken: undefined,
    apnsTokenRegisteredAt: undefined,
    gmailPushProofsInvalidatedAt: cleanupStartedAt,
    lastSeenAt: request?.lastSeenAt ?? device.lastSeenAt,
    pushCleanupGeneration: nextPushCleanupGeneration(device, request),
  };
}

function nextPushCleanupGeneration(
  device: Doc<'trustedDevices'>,
  request: Readonly<{ preservePushCleanupGeneration?: boolean }> | undefined,
): number | undefined {
  if (request?.preservePushCleanupGeneration) {
    return device.pushCleanupGeneration;
  }
  return (device.pushCleanupGeneration ?? 0) + 1;
}

async function deleteDevicePushRouteHeartbeat(
  ctx: MutationCtx,
  trustedDeviceId: Id<'trustedDevices'>,
): Promise<void> {
  const heartbeat = await devicePushRouteHeartbeat(ctx, trustedDeviceId);
  if (heartbeat !== null) {
    await ctx.db.delete('devicePushRouteHeartbeats', heartbeat._id);
  }
}

function pushCleanupGenerationForRegistration(
  device: Doc<'trustedDevices'>,
  args: Readonly<{
    apnsEnvironment: Infer<typeof apnsEnvironmentValidator>;
    apnsToken: string;
  }>,
): number {
  const currentGeneration = device.pushCleanupGeneration ?? 0;
  return device.apnsEnvironment === args.apnsEnvironment &&
    device.apnsToken === args.apnsToken
    ? currentGeneration
    : currentGeneration + 1;
}

async function registeredTrustedDevice(
  ctx: MutationCtx,
  trustedDeviceId: Id<'trustedDevices'>,
  trustedDeviceCredential: string | undefined,
): Promise<Doc<'trustedDevices'>> {
  await requireAuthenticatedTrustedDevice(
    ctx,
    trustedDeviceId,
    trustedDeviceCredential,
  );
  const device = await ctx.db.get('trustedDevices', trustedDeviceId);
  if (device === null) {
    throw new Error('Trusted device required');
  }
  return device;
}

async function clearReusedApnsToken(
  ctx: MutationCtx,
  request: Readonly<{
    apnsToken: string;
    cleanupStartedAt: number;
    pushCleanupGeneration: number;
    trustedDeviceId: Id<'trustedDevices'>;
  }>,
): Promise<void> {
  const devices = await ctx.db
    .query('trustedDevices')
    .withIndex('by_apnsToken_and_apnsTokenRegisteredAt', (q) =>
      q.eq('apnsToken', request.apnsToken),
    )
    .take(devicePushTokenCleanupBatchSize);
  await Promise.all(
    devices
      .filter((device) => device._id !== request.trustedDeviceId)
      .filter(
        (device) =>
          (device.apnsTokenRegisteredAt ?? 0) <= request.cleanupStartedAt,
      )
      .map((device) => clearDevicePushRoute(ctx, device)),
  );
  if (devices.length === devicePushTokenCleanupBatchSize) {
    await ctx.scheduler.runAfter(
      0,
      internal.pushRelay.continueReusedApnsTokenCleanup,
      {
        apnsToken: request.apnsToken,
        cleanupStartedAt: request.cleanupStartedAt,
        pushCleanupGeneration: request.pushCleanupGeneration,
        trustedDeviceId: request.trustedDeviceId,
      },
    );
  }
}

export const registerDevice = mutation({
  args: {
    ...trustedDeviceCredentialArgs,
    apnsEnvironment: apnsEnvironmentValidator,
    apnsToken: v.string(),
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: async (ctx, request) => {
    const args = { ...request, apnsToken: request.apnsToken.toLowerCase() };
    if (!apnsTokenPattern.test(args.apnsToken)) {
      throw new Error('APNs token must be 1 to 256 hexadecimal digits');
    }

    const device = await registeredTrustedDevice(
      ctx,
      args.trustedDeviceId,
      args.trustedDeviceCredential,
    );
    const now = Date.now();
    const pushCleanupGeneration = pushCleanupGenerationForRegistration(
      device,
      args,
    );
    await clearReusedApnsToken(ctx, {
      ...args,
      cleanupStartedAt: now,
      pushCleanupGeneration,
    });
    await ctx.db.patch('trustedDevices', args.trustedDeviceId, {
      apnsEnvironment: args.apnsEnvironment,
      apnsToken: args.apnsToken,
      apnsTokenRegisteredAt: now,
      lastSeenAt: now,
      pushCleanupGeneration,
    });
    await refreshDevicePushRouteHeartbeat(ctx, args.trustedDeviceId, now);

    return { registered: true };
  },
  returns: devicePushRegistrationResponseValidator,
});

export const unregisterDevice = mutation({
  args: {
    ...trustedDeviceCredentialArgs,
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: async (ctx, args) => {
    await requireAuthenticatedTrustedDevice(
      ctx,
      args.trustedDeviceId,
      args.trustedDeviceCredential,
    );
    const device = await ctx.db.get('trustedDevices', args.trustedDeviceId);
    if (device === null) {
      throw new Error('Trusted device required');
    }
    await clearDevicePushRoute(ctx, device, {
      lastSeenAt: Date.now(),
      preservePushCleanupGeneration: true,
    });

    return { registered: false };
  },
  returns: devicePushRegistrationResponseValidator,
});

export const registerGmailConnection = action({
  args: {
    ...trustedDeviceCredentialArgs,
    gmailIdentityToken: v.string(),
    opaqueConnectionId: v.string(),
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: async (ctx, args): Promise<GmailOperationalConnectionStatus> =>
    runConvexProgram(
      Effect.gen(function* () {
        yield* call(async () =>
          ctx.runQuery(internal.pushRelay.authenticateGmailWatch, {
            trustedDeviceCredential: args.trustedDeviceCredential,
            trustedDeviceId: args.trustedDeviceId,
          }),
        );
        if (args.opaqueConnectionId.length === 0) {
          return yield* new GmailRequestRejected({
            message: 'Opaque Gmail connection id required',
          });
        }
        const identity = yield* verifyGoogleIdentityToken(
          args.gmailIdentityToken,
        );
        const [routing, previousRouting] = yield* call(async () =>
          gmailRoutingDigests(identity.emailAddress),
        );
        if (routing === undefined) {
          return yield* proofRejected();
        }
        while (
          yield* call(async (): Promise<boolean> =>
            ctx.runMutation(
              internal.pushRelay.clearLegacyGmailSignalsForRegistration,
              {
                emailAddress: identity.emailAddress,
                providerAccountIdentifier: identity.providerAccountIdentifier,
                trustedDeviceCredential: args.trustedDeviceCredential,
                trustedDeviceId: args.trustedDeviceId,
              },
            ),
          )
        ) {
          // Each bounded mutation commits progress before the next batch.
        }
        return yield* call(
          async (): Promise<GmailOperationalConnectionStatus> =>
            ctx.runMutation(
              internal.pushRelay.registerGmailConnectionForIdentity,
              {
                emailAddress: identity.emailAddress,
                gmailPreviousRoutingDigest: previousRouting?.digest,
                gmailRoutingDigest: routing.digest,
                gmailRoutingKeyVersion: routing.keyVersion,
                opaqueConnectionId: args.opaqueConnectionId,
                providerAccountIdentifier: identity.providerAccountIdentifier,
                trustedDeviceCredential: args.trustedDeviceCredential,
                trustedDeviceId: args.trustedDeviceId,
              },
            ),
        );
      }),
      thrownGmailError,
    ),
  returns: gmailOperationalConnectionStatusValidator,
});

export const clearLegacyGmailSignalsForRegistration = internalMutation({
  args: {
    ...trustedDeviceCredentialArgs,
    emailAddress: v.string(),
    providerAccountIdentifier: v.string(),
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: async (ctx, args) => {
    const account = await requireAuthenticatedTrustedDevice(
      ctx,
      args.trustedDeviceId,
      args.trustedDeviceCredential,
    );
    const legacyConnection = await ctx.db
      .query('mailProviderConnections')
      .withIndex('by_productId_provider_deviceId_providerAccountId', (q) =>
        q
          .eq('productAccountId', account.productAccountId)
          .eq('provider', 'gmail')
          .eq('trustedDeviceId', args.trustedDeviceId)
          .eq('providerAccountIdentifier', args.providerAccountIdentifier),
      )
      .unique();
    if (
      legacyConnection !== null &&
      legacyConnection.emailAddress !== args.emailAddress
    ) {
      throw new Error('Gmail mailbox ownership proof rejected');
    }
    const legacySignals = await ctx.db
      .query('gmailPushVerificationSignals')
      .withIndex('by_emailAddress_and_historyId', (q) =>
        q.eq('emailAddress', args.emailAddress),
      )
      .take(gmailLegacySignalMigrationLimit + 1);
    await Promise.all(
      legacySignals
        .slice(0, gmailLegacySignalMigrationLimit)
        .map((signal) =>
          ctx.db.delete('gmailPushVerificationSignals', signal._id),
        ),
    );
    return legacySignals.length > gmailLegacySignalMigrationLimit;
  },
  returns: v.boolean(),
});

export const registerGmailConnectionForIdentity = internalMutation({
  args: {
    ...trustedDeviceCredentialArgs,
    emailAddress: v.string(),
    gmailPreviousRoutingDigest: v.optional(v.string()),
    gmailRoutingDigest: v.string(),
    gmailRoutingKeyVersion: v.number(),
    opaqueConnectionId: v.string(),
    providerAccountIdentifier: v.string(),
    trustedDeviceId: v.id('trustedDevices'),
  },
  // Registration keeps identity binding and legacy route adoption atomic.
  // fallow-ignore-next-line complexity
  handler: async (ctx, args) => {
    const account = await requireAuthenticatedTrustedDevice(
      ctx,
      args.trustedDeviceId,
      args.trustedDeviceCredential,
    );
    const identityBindingDigest = await gmailIdentityBindingDigest(
      account.productAccountId,
      args.providerAccountIdentifier,
    );
    const currentConnection = await gmailConnection(ctx, {
      opaqueConnectionId: args.opaqueConnectionId,
      productAccountId: account.productAccountId,
      trustedDeviceId: args.trustedDeviceId,
    });
    const legacyConnection = await ctx.db
      .query('mailProviderConnections')
      .withIndex('by_productId_provider_deviceId_providerAccountId', (q) =>
        q
          .eq('productAccountId', account.productAccountId)
          .eq('provider', 'gmail')
          .eq('trustedDeviceId', args.trustedDeviceId)
          .eq('providerAccountIdentifier', args.providerAccountIdentifier),
      )
      .unique();
    if (
      legacyConnection !== null &&
      legacyConnection.emailAddress !== args.emailAddress
    ) {
      throw new Error('Gmail mailbox ownership proof rejected');
    }

    const now = Date.now();
    const identityBinding = await ctx.db
      .query('gmailOpaqueIdentityBindings')
      .withIndex('by_productAccountId_and_opaqueConnectionId', (q) =>
        q
          .eq('productAccountId', account.productAccountId)
          .eq('opaqueConnectionId', args.opaqueConnectionId),
      )
      .unique();
    if (
      identityBinding !== null &&
      identityBinding.identityBindingDigest !== identityBindingDigest
    ) {
      throw new Error('Gmail mailbox ownership proof rejected');
    }
    if (identityBinding === null) {
      await ctx.db.insert('gmailOpaqueIdentityBindings', {
        identityBindingDigest,
        opaqueConnectionId: args.opaqueConnectionId,
        productAccountId: account.productAccountId,
        updatedAt: now,
      });
    }
    const existingConnection = currentConnection ?? legacyConnection;
    if (existingConnection === null) {
      const deviceConnections = await gmailConnectionsForDevice(
        ctx,
        account.productAccountId,
        args.trustedDeviceId,
      ).take(gmailConnectionLimitPerTrustedDevice + 1);
      if (deviceConnections.length >= gmailConnectionLimitPerTrustedDevice) {
        throw new Error('Gmail connection limit reached');
      }
      await ctx.db.insert('mailProviderConnections', {
        connectedAt: now,
        gmailPreviousRoutingDigest: args.gmailPreviousRoutingDigest,
        gmailRoutingDigest: args.gmailRoutingDigest,
        gmailRoutingKeyVersion: args.gmailRoutingKeyVersion,
        lastVerifiedAt: now,
        opaqueConnectionId: args.opaqueConnectionId,
        productAccountId: account.productAccountId,
        provider: 'gmail',
        trustedDeviceId: args.trustedDeviceId,
        updatedAt: now,
      });
    } else {
      await ctx.db.patch('mailProviderConnections', existingConnection._id, {
        emailAddress: undefined,
        gmailPreviousRoutingDigest: args.gmailPreviousRoutingDigest,
        gmailRoutingDigest: args.gmailRoutingDigest,
        gmailRoutingKeyVersion: args.gmailRoutingKeyVersion,
        lastVerifiedAt: now,
        opaqueConnectionId: args.opaqueConnectionId,
        providerAccountIdentifier: undefined,
        updatedAt: now,
      });
      if (
        legacyConnection !== null &&
        legacyConnection._id !== existingConnection._id
      ) {
        await ctx.db.delete('mailProviderConnections', legacyConnection._id);
      }
    }

    return {
      connectedAt: existingConnection?.connectedAt ?? now,
      lastVerifiedAt: now,
      opaqueConnectionId: args.opaqueConnectionId,
      trustedDeviceId: args.trustedDeviceId,
      updatedAt: now,
    };
  },
  returns: gmailOperationalConnectionStatusValidator,
});

export const removeGmailConnection = mutation({
  args: {
    ...trustedDeviceCredentialArgs,
    opaqueConnectionId: v.string(),
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: async (ctx, args) => {
    const account = await requireAuthenticatedTrustedDevice(
      ctx,
      args.trustedDeviceId,
      args.trustedDeviceCredential,
    );
    const currentConnection = await gmailConnection(ctx, {
      opaqueConnectionId: args.opaqueConnectionId,
      productAccountId: account.productAccountId,
      trustedDeviceId: args.trustedDeviceId,
    });
    const connection =
      currentConnection ??
      (await legacyGmailConnection(ctx, {
        opaqueConnectionId: args.opaqueConnectionId,
        productAccountId: account.productAccountId,
        trustedDeviceId: args.trustedDeviceId,
      }));
    if (connection !== null) {
      await ctx.db.delete('mailProviderConnections', connection._id);
      const remainingOpaqueConnection = await ctx.db
        .query('mailProviderConnections')
        .withIndex(
          'by_productAccountId_and_provider_and_opaqueConnectionId',
          (q) =>
            q
              .eq('productAccountId', account.productAccountId)
              .eq('provider', 'gmail')
              .eq('opaqueConnectionId', args.opaqueConnectionId),
        )
        .first();
      const hasRemainingLegacyConnection =
        await hasRemainingLegacyGmailConnection(ctx, {
          opaqueConnectionId: args.opaqueConnectionId,
          productAccountId: account.productAccountId,
        });
      if (remainingOpaqueConnection === null && !hasRemainingLegacyConnection) {
        const identityBinding = await ctx.db
          .query('gmailOpaqueIdentityBindings')
          .withIndex('by_productAccountId_and_opaqueConnectionId', (q) =>
            q
              .eq('productAccountId', account.productAccountId)
              .eq('opaqueConnectionId', args.opaqueConnectionId),
          )
          .unique();
        if (identityBinding !== null) {
          await ctx.db.delete(
            'gmailOpaqueIdentityBindings',
            identityBinding._id,
          );
        }
      }
    }
    const deviceConnections = await gmailConnectionsForDevice(
      ctx,
      account.productAccountId,
      args.trustedDeviceId,
    ).take(gmailConnectionLimitPerTrustedDevice + 1);
    return {
      hasRemainingGmailConnections: deviceConnections.length > 0,
      removed: connection !== null,
    };
  },
  returns: v.object({
    hasRemainingGmailConnections: v.boolean(),
    removed: v.boolean(),
  }),
});

export const shouldStopGmailWatch = query({
  args: {
    ...trustedDeviceCredentialArgs,
    opaqueConnectionId: v.optional(v.string()),
    providerAccountIdentifier: v.optional(v.string()),
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: async (ctx, args) => {
    const account = await requireAuthenticatedTrustedDevice(
      ctx,
      args.trustedDeviceId,
      args.trustedDeviceCredential,
    );
    const opaqueConnectionId = await requiredGmailWatchOpaqueConnectionId(
      account.productAccountId,
      {
        opaqueConnectionId: args.opaqueConnectionId,
        providerAccountIdentifier: args.providerAccountIdentifier,
      },
    );
    const connection = await requiredGmailWatchConnection(ctx, {
      opaqueConnectionId,
      productAccountId: account.productAccountId,
      trustedDeviceId: args.trustedDeviceId,
    });
    const routingDigests = await gmailWatchRoutingDigests(connection);
    return !(await hasOtherActiveGmailRoute(ctx, {
      ...(connection.emailAddress === undefined
        ? {}
        : { emailAddress: connection.emailAddress }),
      routingDigests,
      trustedDeviceId: args.trustedDeviceId,
    }));
  },
  returns: v.boolean(),
});

export const verifyGmailWatch = action({
  args: {
    ...trustedDeviceCredentialArgs,
    gmailIdentityToken: v.string(),
    historyId: v.string(),
    opaqueConnectionId: v.optional(v.string()),
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: async (
    ctx,
    args,
  ): Promise<Infer<typeof gmailPushVerificationResponseValidator>> =>
    runConvexProgram(
      Effect.gen(function* () {
        yield* call(async () =>
          ctx.runQuery(internal.pushRelay.authenticateGmailWatch, {
            trustedDeviceCredential: args.trustedDeviceCredential,
            trustedDeviceId: args.trustedDeviceId,
          }),
        );
        const identity = yield* verifyGoogleIdentityToken(
          args.gmailIdentityToken,
        );
        const routings = yield* call(async () =>
          gmailRoutingDigests(identity.emailAddress),
        );
        const [currentRouting] = routings;
        if (currentRouting === undefined) {
          return yield* proofRejected();
        }
        return yield* call(
          async (): Promise<
            Infer<typeof gmailPushVerificationResponseValidator>
          > =>
            ctx.runMutation(internal.pushRelay.verifyGmailWatchForIdentity, {
              acceptedRoutingDigests: routings.map((routing) => routing.digest),
              currentRoutingDigest: currentRouting.digest,
              currentRoutingKeyVersion: currentRouting.keyVersion,
              emailAddress: identity.emailAddress,
              historyId: args.historyId,
              opaqueConnectionId: args.opaqueConnectionId,
              providerAccountIdentifier: identity.providerAccountIdentifier,
              trustedDeviceCredential: args.trustedDeviceCredential,
              trustedDeviceId: args.trustedDeviceId,
            }),
        );
      }),
      thrownGmailError,
    ),
  returns: gmailPushVerificationResponseValidator,
});

export const authenticateGmailWatch = internalQuery({
  args: {
    ...trustedDeviceCredentialArgs,
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: async (ctx, args) => {
    await requireAuthenticatedTrustedDevice(
      ctx,
      args.trustedDeviceId,
      args.trustedDeviceCredential,
    );
    return null;
  },
  returns: v.null(),
});

export const verifyGmailWatchForIdentity = internalMutation({
  args: {
    ...trustedDeviceCredentialArgs,
    acceptedRoutingDigests: v.array(v.string()),
    currentRoutingDigest: v.string(),
    currentRoutingKeyVersion: v.number(),
    emailAddress: v.string(),
    historyId: v.string(),
    opaqueConnectionId: v.optional(v.string()),
    providerAccountIdentifier: v.string(),
    trustedDeviceId: v.id('trustedDevices'),
  },
  // The mutation has distinct authentication, freshness, and signal-verification guards.
  /* oxlint-disable complexity -- Verification keeps migration and proof updates atomic. */
  // fallow-ignore-next-line complexity
  handler: async (ctx, args) => {
    if (args.historyId.length === 0) {
      throw new Error('Gmail history id required');
    }

    const account = await requireAuthenticatedTrustedDevice(
      ctx,
      args.trustedDeviceId,
      args.trustedDeviceCredential,
    );
    const opaqueConnectionId =
      args.opaqueConnectionId ??
      (await opaqueGmailConnectionId(
        account.productAccountId,
        args.providerAccountIdentifier,
      ));
    const preservesLegacyIdentity = args.opaqueConnectionId === undefined;
    const opaqueConnection = await gmailConnection(ctx, {
      opaqueConnectionId,
      productAccountId: account.productAccountId,
      trustedDeviceId: args.trustedDeviceId,
    });
    const legacyConnection =
      opaqueConnection === null
        ? await ctx.db
            .query('mailProviderConnections')
            .withIndex(
              'by_productId_provider_deviceId_providerAccountId',
              (q) =>
                q
                  .eq('productAccountId', account.productAccountId)
                  .eq('provider', 'gmail')
                  .eq('trustedDeviceId', args.trustedDeviceId)
                  .eq(
                    'providerAccountIdentifier',
                    args.providerAccountIdentifier,
                  ),
            )
            .unique()
        : null;
    if (
      legacyConnection !== null &&
      legacyConnection.emailAddress !== args.emailAddress
    ) {
      throw new Error('Gmail mailbox ownership proof rejected');
    }
    const connection = opaqueConnection ?? legacyConnection;
    if (connection === null) {
      throw new Error('Gmail mailbox ownership proof rejected');
    }
    if (
      opaqueConnection !== null &&
      (connection.gmailRoutingDigest === undefined ||
        !args.acceptedRoutingDigests.includes(connection.gmailRoutingDigest))
    ) {
      throw new Error('Gmail mailbox ownership proof rejected');
    }
    const identityBindingDigest = await gmailIdentityBindingDigest(
      account.productAccountId,
      args.providerAccountIdentifier,
    );
    const identityBinding = await ctx.db
      .query('gmailOpaqueIdentityBindings')
      .withIndex('by_productAccountId_and_opaqueConnectionId', (q) =>
        q
          .eq('productAccountId', account.productAccountId)
          .eq('opaqueConnectionId', opaqueConnectionId),
      )
      .unique();
    if (
      identityBinding !== null &&
      identityBinding.identityBindingDigest !== identityBindingDigest
    ) {
      throw new Error('Gmail mailbox ownership proof rejected');
    }
    const bindingUpdatedAt = Date.now();
    if (identityBinding === null) {
      await ctx.db.insert('gmailOpaqueIdentityBindings', {
        identityBindingDigest,
        opaqueConnectionId,
        productAccountId: account.productAccountId,
        updatedAt: bindingUpdatedAt,
      });
    }
    const device = await ctx.db.get('trustedDevices', args.trustedDeviceId);
    if (device === null) {
      throw new Error('Trusted device required');
    }
    const routeId = connection._id;
    if (
      connection.pushVerifiedHistoryId === args.historyId &&
      (connection.pushVerifiedAt ?? 0) >
        (device.gmailPushProofsInvalidatedAt ?? 0) &&
      (connection.pushOwnershipVerifiedAt ?? 0) >
        (device.gmailPushProofsInvalidatedAt ?? 0)
    ) {
      await ctx.db.patch('mailProviderConnections', routeId, {
        ...(preservesLegacyIdentity ? {} : { emailAddress: undefined }),
        gmailPreviousRoutingDigest: args.acceptedRoutingDigests.at(1),
        gmailRoutingDigest: args.currentRoutingDigest,
        gmailRoutingKeyVersion: args.currentRoutingKeyVersion,
        lastVerifiedAt: Date.now(),
        opaqueConnectionId,
        ...(preservesLegacyIdentity
          ? {}
          : { providerAccountIdentifier: undefined }),
        updatedAt: Date.now(),
      });
      return { routeId, verified: true };
    }

    const signals = await ctx.db
      .query('gmailPushVerificationSignals')
      .withIndex('by_routingDigest_and_receivedAt', (q) =>
        q.eq('routingDigest', args.currentRoutingDigest),
      )
      .order('desc')
      .take(100);
    const now = gmailPushProofUpdatedAt(device, connection, Date.now());
    const verified = hasMatchingVerificationSignal(signals, {
      historyId: args.historyId,
      invalidatedAt: device.gmailPushProofsInvalidatedAt ?? 0,
      now,
    });
    await ctx.db.patch('mailProviderConnections', connection._id, {
      ...(preservesLegacyIdentity ? {} : { emailAddress: undefined }),
      ...gmailVerificationPatch(connection, {
        historyId: args.historyId,
        now,
        verified,
      }),
      gmailPreviousRoutingDigest: args.acceptedRoutingDigests.at(1),
      gmailRoutingDigest: args.currentRoutingDigest,
      gmailRoutingKeyVersion: args.currentRoutingKeyVersion,
      lastVerifiedAt: now,
      opaqueConnectionId,
      ...(preservesLegacyIdentity
        ? {}
        : { providerAccountIdentifier: undefined }),
    });
    return { routeId, verified };
  },
  /* oxlint-enable complexity */
  returns: gmailPushVerificationResponseValidator,
});

export const resolveGmailRecipients = internalQuery({
  args: {
    emailAddress: v.optional(v.string()),
    routingDigest: v.string(),
  },
  handler: async (ctx, args) =>
    gmailRecipients(ctx, args.routingDigest, args.emailAddress),
  returns: v.array(apnsRecipientValidator),
});

export const revalidateGmailRecipients = internalQuery({
  args: { recipients: v.array(apnsRecipientValidator) },
  handler: async (ctx, args) => {
    const candidates = await Promise.all(
      args.recipients.map(
        // fallow-ignore-next-line complexity -- Revalidation rejects every stale, fenced, or changed recipient field.
        async (recipient) => {
          const routeId = ctx.db.normalizeId(
            'mailProviderConnections',
            recipient.routeId,
          );
          if (routeId === null) {
            return null;
          }
          const connection = await ctx.db.get(
            'mailProviderConnections',
            routeId,
          );
          if (
            connection === null ||
            connection.trustedDeviceId !== recipient.trustedDeviceId
          ) {
            return null;
          }
          if (
            await productAccountDeletionIsFenced(
              ctx,
              connection.productAccountId,
            )
          ) {
            return null;
          }
          const current = await apnsRecipientForDevice(ctx, {
            ownershipVerifiedAt: connection.pushOwnershipVerifiedAt ?? 0,
            pushVerifiedAt: connection.pushVerifiedAt ?? 0,
            routeId,
            trustedDeviceId: connection.trustedDeviceId,
          });
          return current !== null &&
            current.apnsEnvironment === recipient.apnsEnvironment &&
            current.apnsToken === recipient.apnsToken &&
            current.pushCleanupGeneration === recipient.pushCleanupGeneration
            ? current
            : null;
        },
      ),
    );
    return candidates.filter((candidate) => candidate !== null);
  },
  returns: v.array(apnsRecipientValidator),
});

// Gmail push delivery runs in the HTTP action's runtime, so it calls this directly.
export async function enqueueGmailWakeupsFromMetadata(
  ctx: Pick<ActionCtx, 'runMutation'>,
  metadata: Readonly<{ emailAddress: string; historyId: string }>,
): Promise<void> {
  const routings = await gmailRoutingDigests(metadata.emailAddress);
  await Promise.all(
    routings.map(async (routing, index) =>
      ctx.runMutation(internal.pushRelay.enqueueGmailWakeups, {
        ...(index === 0 ? { emailAddress: metadata.emailAddress } : {}),
        historyId: metadata.historyId,
        routingDigest: routing.digest,
      }),
    ),
  );
}

export const enqueueGmailWakeups = internalMutation({
  args: {
    emailAddress: v.optional(v.string()),
    historyId: v.string(),
    routingDigest: v.string(),
  },
  handler: async (ctx, args) => {
    const now = Date.now();
    await recordGmailVerificationSignal(ctx, {
      historyId: args.historyId,
      now,
      routingDigest: args.routingDigest,
    });
    await verifyPendingGmailConnections(ctx, {
      historyId: args.historyId,
      now,
      routingDigest: args.routingDigest,
    });

    const recipients = await gmailRecipients(
      ctx,
      args.routingDigest,
      args.emailAddress,
    );
    await scheduleGmailWakeups(ctx, args.historyId, recipients);

    return { recipientCount: recipients.length };
  },
  returns: v.object({ recipientCount: v.number() }),
});

export const continuePendingGmailConnectionVerification = internalMutation({
  args: {
    cursor: v.union(v.string(), v.null()),
    historyId: v.string(),
    now: v.number(),
    routingDigest: v.string(),
  },
  handler: async (ctx, args) => {
    const recipients = await verifyPendingGmailConnections(ctx, args);
    await scheduleGmailWakeups(ctx, args.historyId, recipients);
    return { recipientCount: recipients.length };
  },
  returns: v.object({ recipientCount: v.number() }),
});

export const expireGmailVerificationSignal = internalMutation({
  args: {
    receivedAt: v.number(),
    signalId: v.id('gmailPushVerificationSignals'),
  },
  handler: async (ctx, args) => {
    const signal = await ctx.db.get(
      'gmailPushVerificationSignals',
      args.signalId,
    );
    if (signal?.receivedAt === args.receivedAt) {
      await ctx.db.delete('gmailPushVerificationSignals', args.signalId);
    }
    return null;
  },
  returns: v.null(),
});

export const continueGmailPushProofCleanup = internalMutation({
  args: {
    cleanupStartedAt: v.number(),
    cursor: v.optional(v.string()),
    productAccountId: v.id('productAccounts'),
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: async (ctx, args) => {
    await clearGmailPushProofs(ctx, args);
    return null;
  },
  returns: v.null(),
});

export const continueReusedApnsTokenCleanup = internalMutation({
  args: {
    apnsToken: v.string(),
    cleanupStartedAt: v.number(),
    pushCleanupGeneration: v.number(),
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: async (ctx, args) => {
    const tokenOwners = await ctx.db
      .query('trustedDevices')
      .withIndex('by_apnsToken_and_apnsTokenRegisteredAt', (q) =>
        q
          .eq('apnsToken', args.apnsToken)
          .gte('apnsTokenRegisteredAt', args.cleanupStartedAt),
      )
      .order('desc')
      .take(2);
    if (
      tokenOwners.some(
        (owner) =>
          owner._id !== args.trustedDeviceId &&
          owner.pushCleanupGeneration !== undefined &&
          (owner.apnsTokenRegisteredAt ?? 0) >= args.cleanupStartedAt,
      )
    ) {
      return null;
    }
    await clearReusedApnsToken(ctx, args);
    return null;
  },
  returns: v.null(),
});

export const reconcileStaleDevicePushRoutes = internalMutation({
  args: {
    cursor: v.optional(v.string()),
    staleBefore: v.optional(v.number()),
  },
  handler: async (ctx, args) => {
    const staleBefore =
      args.staleBefore ?? Date.now() - devicePushRouteInactivityLifetimeMs;
    const page = await ctx.db
      .query('trustedDevices')
      .withIndex('by_apnsToken_and_apnsTokenRegisteredAt', (q) =>
        q.gt('apnsToken', ''),
      )
      .paginate({
        cursor: args.cursor ?? null,
        numItems: devicePushRouteReconciliationBatchSize,
      });
    const heartbeats = await Promise.all(
      page.page.map((device) => devicePushRouteHeartbeat(ctx, device._id)),
    );
    const staleDeviceIds = new Set(
      page.page
        .filter(
          (device, index) =>
            (heartbeats[index]?.refreshedAt ?? device.lastSeenAt) < staleBefore,
        )
        .map((device) => device._id),
    );
    await Promise.all(
      page.page.map(async (device, index) => {
        if (staleDeviceIds.has(device._id)) {
          await clearDevicePushRoute(ctx, device);
          return;
        }
        if (heartbeats[index] === null) {
          await refreshDevicePushRouteHeartbeat(
            ctx,
            device._id,
            device.lastSeenAt,
          );
        }
      }),
    );
    if (!page.isDone) {
      await ctx.scheduler.runAfter(
        0,
        internal.pushRelay.reconcileStaleDevicePushRoutes,
        { cursor: page.continueCursor, staleBefore },
      );
    }

    return { clearedRouteCount: staleDeviceIds.size };
  },
  returns: v.object({ clearedRouteCount: v.number() }),
});

export const clearStaleDevice = internalMutation({
  args: {
    apnsToken: v.string(),
    pushCleanupGeneration: v.number(),
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: async (ctx, args) => {
    const device = await ctx.db.get('trustedDevices', args.trustedDeviceId);
    if (isCurrentPushRoute(device, args)) {
      await clearDevicePushRoute(ctx, device);
    }
    return null;
  },
  returns: v.null(),
});

const microsoftGraphRouteResponseValidator = v.object({
  routeId: v.string(),
});

async function microsoftGraphWakeupState(
  ctx: QueryCtx | MutationCtx,
  routeId: Id<'mailProviderConnections'>,
): Promise<Doc<'microsoftGraphWakeupStates'> | null> {
  return ctx.db
    .query('microsoftGraphWakeupStates')
    .withIndex('by_routeId', (q) => q.eq('routeId', routeId))
    .unique();
}

async function deleteMicrosoftGraphWakeupState(
  ctx: MutationCtx,
  routeId: Id<'mailProviderConnections'>,
): Promise<void> {
  const state = await microsoftGraphWakeupState(ctx, routeId);
  if (state !== null) {
    await ctx.db.delete('microsoftGraphWakeupStates', state._id);
  }
}

type PrepareMicrosoftGraphRouteArgs = Readonly<{
  clientStateDigest: string;
  opaqueConnectionId: string;
  trustedDeviceCredential?: string;
  trustedDeviceId: Id<'trustedDevices'>;
}>;

type ConfirmMicrosoftGraphRouteArgs = Readonly<{
  clientStateDigest?: string;
  expiresAt: number;
  routeId: Id<'mailProviderConnections'>;
  subscriptionId: string;
  trustedDeviceCredential?: string;
  trustedDeviceId: Id<'trustedDevices'>;
}>;

type MicrosoftGraphWakeupArgs = Readonly<{
  clientStateDigest: string;
  routeId: string;
  subscriptionId: string;
}>;

function requireMicrosoftGraphRouteIdentifiers(
  args: PrepareMicrosoftGraphRouteArgs,
): void {
  if (
    args.clientStateDigest.length === 0 ||
    args.opaqueConnectionId.length === 0
  ) {
    throw new Error('Microsoft Graph route identifiers required');
  }
}

async function existingMicrosoftGraphRoute(
  ctx: MutationCtx,
  productAccountId: Id<'productAccounts'>,
  args: PrepareMicrosoftGraphRouteArgs,
): Promise<Doc<'mailProviderConnections'> | null> {
  return ctx.db
    .query('mailProviderConnections')
    .withIndex('by_productId_provider_deviceId_connectionId', (q) =>
      q
        .eq('productAccountId', productAccountId)
        .eq('provider', 'microsoft-graph')
        .eq('trustedDeviceId', args.trustedDeviceId)
        .eq('opaqueConnectionId', args.opaqueConnectionId),
    )
    .unique();
}

type MicrosoftGraphRouteContext = Readonly<{
  existing: Doc<'mailProviderConnections'> | null;
  productAccountId: Id<'productAccounts'>;
  trustedDeviceId: Id<'trustedDevices'>;
}>;

async function requireMicrosoftGraphConnectionCapacity(
  ctx: MutationCtx,
  routeContext: MicrosoftGraphRouteContext,
): Promise<void> {
  if (routeContext.existing !== null) {
    return;
  }
  const deviceConnections = await ctx.db
    .query('mailProviderConnections')
    .withIndex('by_productId_provider_deviceId_providerAccountId', (q) =>
      q
        .eq('productAccountId', routeContext.productAccountId)
        .eq('provider', 'microsoft-graph')
        .eq('trustedDeviceId', routeContext.trustedDeviceId),
    )
    .take(microsoftGraphConnectionLimitPerTrustedDevice + 1);
  if (
    deviceConnections.length >= microsoftGraphConnectionLimitPerTrustedDevice
  ) {
    throw new Error('Microsoft Graph connection limit reached');
  }
}

type SaveMicrosoftGraphRouteOptions = Readonly<{
  existing: Doc<'mailProviderConnections'> | null;
  now: number;
  productAccountId: Id<'productAccounts'>;
}>;

function hasActiveMicrosoftGraphSubscription(
  route: Doc<'mailProviderConnections'>,
  now: number,
): boolean {
  return (
    route.microsoftSubscriptionId !== undefined &&
    (route.microsoftSubscriptionExpiresAt ?? 0) > now
  );
}

async function saveMicrosoftGraphRoute(
  ctx: MutationCtx,
  args: PrepareMicrosoftGraphRouteArgs,
  options: SaveMicrosoftGraphRouteOptions,
): Promise<Id<'mailProviderConnections'>> {
  if (options.existing === null) {
    return ctx.db.insert('mailProviderConnections', {
      connectedAt: options.now,
      lastVerifiedAt: options.now,
      microsoftClientStateDigest: args.clientStateDigest,
      opaqueConnectionId: args.opaqueConnectionId,
      productAccountId: options.productAccountId,
      provider: 'microsoft-graph',
      trustedDeviceId: args.trustedDeviceId,
      updatedAt: options.now,
    });
  }
  const routeId = options.existing._id;
  if (hasActiveMicrosoftGraphSubscription(options.existing, options.now)) {
    await ctx.db.patch('mailProviderConnections', routeId, {
      lastVerifiedAt: options.now,
      microsoftPendingClientStateDigest: args.clientStateDigest,
      updatedAt: options.now,
    });
    return routeId;
  }
  await deleteMicrosoftGraphWakeupState(ctx, routeId);
  await ctx.db.patch('mailProviderConnections', routeId, {
    lastVerifiedAt: options.now,
    microsoftClientStateDigest: args.clientStateDigest,
    microsoftPendingClientStateDigest: undefined,
    microsoftSubscriptionExpiresAt: undefined,
    microsoftSubscriptionId: undefined,
    updatedAt: options.now,
  });
  return routeId;
}

async function prepareMicrosoftGraphRouteForDevice(
  ctx: MutationCtx,
  args: PrepareMicrosoftGraphRouteArgs,
): Promise<{ routeId: Id<'mailProviderConnections'> }> {
  const account = await requireAuthenticatedTrustedDevice(
    ctx,
    args.trustedDeviceId,
    args.trustedDeviceCredential,
  );
  requireMicrosoftGraphRouteIdentifiers(args);
  const existing = await existingMicrosoftGraphRoute(
    ctx,
    account.productAccountId,
    args,
  );
  await requireMicrosoftGraphConnectionCapacity(ctx, {
    existing,
    productAccountId: account.productAccountId,
    trustedDeviceId: args.trustedDeviceId,
  });
  const now = Date.now();
  const routeId = await saveMicrosoftGraphRoute(ctx, args, {
    existing,
    now,
    productAccountId: account.productAccountId,
  });
  await refreshDevicePushRouteHeartbeat(ctx, args.trustedDeviceId, now);
  return { routeId };
}

export const prepareMicrosoftGraphRoute = mutation({
  args: {
    ...trustedDeviceCredentialArgs,
    clientStateDigest: v.string(),
    opaqueConnectionId: v.string(),
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: prepareMicrosoftGraphRouteForDevice,
  returns: microsoftGraphRouteResponseValidator,
});

function requireMicrosoftGraphRoute(
  route: Doc<'mailProviderConnections'> | null,
): asserts route is Doc<'mailProviderConnections'> {
  if (route === null || route.provider !== 'microsoft-graph') {
    throw new Error('Microsoft Graph route rejected');
  }
}

function requireMicrosoftGraphRouteOwnership(
  route: Doc<'mailProviderConnections'>,
  productAccountId: Id<'productAccounts'>,
  trustedDeviceId: Id<'trustedDevices'>,
): void {
  if (
    route.productAccountId !== productAccountId ||
    route.trustedDeviceId !== trustedDeviceId
  ) {
    throw new Error('Microsoft Graph route rejected');
  }
}

function hasMatchingMicrosoftGraphConfirmation(
  route: Doc<'mailProviderConnections'>,
  args: ConfirmMicrosoftGraphRouteArgs,
): boolean {
  if (route.microsoftClientStateDigest === undefined) {
    return false;
  }
  return args.clientStateDigest === undefined
    ? route.microsoftSubscriptionId === args.subscriptionId
    : route.microsoftClientStateDigest === args.clientStateDigest ||
        route.microsoftPendingClientStateDigest === args.clientStateDigest;
}

function requireValidMicrosoftGraphConfirmation(
  route: Doc<'mailProviderConnections'>,
  args: ConfirmMicrosoftGraphRouteArgs,
): void {
  if (args.subscriptionId.length === 0 || args.expiresAt <= Date.now()) {
    throw new Error('Microsoft Graph route rejected');
  }
  if (!hasMatchingMicrosoftGraphConfirmation(route, args)) {
    throw new Error('Microsoft Graph route rejected');
  }
}

type MicrosoftGraphTrustedDeviceAuthentication = Readonly<{
  credential?: string;
  id: Id<'trustedDevices'>;
}>;

async function ownedMicrosoftGraphRoute(
  ctx: MutationCtx,
  routeId: Id<'mailProviderConnections'>,
  trustedDevice: MicrosoftGraphTrustedDeviceAuthentication,
): Promise<Doc<'mailProviderConnections'>> {
  const account = await requireAuthenticatedTrustedDevice(
    ctx,
    trustedDevice.id,
    trustedDevice.credential,
  );
  const route = await ctx.db.get('mailProviderConnections', routeId);
  requireMicrosoftGraphRoute(route);
  requireMicrosoftGraphRouteOwnership(
    route,
    account.productAccountId,
    trustedDevice.id,
  );
  return route;
}

function confirmedMicrosoftGraphClientState(
  route: Doc<'mailProviderConnections'>,
  args: ConfirmMicrosoftGraphRouteArgs,
): Readonly<{
  clientStateDigest: string | undefined;
  confirmsPendingReplacement: boolean;
  pendingClientStateDigest: string | undefined;
}> {
  const confirmsPendingReplacement =
    args.clientStateDigest !== undefined &&
    route.microsoftPendingClientStateDigest === args.clientStateDigest;
  if (!confirmsPendingReplacement) {
    return {
      clientStateDigest: route.microsoftClientStateDigest,
      confirmsPendingReplacement,
      pendingClientStateDigest: route.microsoftPendingClientStateDigest,
    };
  }
  return {
    clientStateDigest: args.clientStateDigest,
    confirmsPendingReplacement,
    pendingClientStateDigest: undefined,
  };
}

type ConfirmedMicrosoftGraphWakeupArgs = Readonly<{
  activateMismatchedWakeup: boolean;
  clientStateDigest: string | undefined;
  now: number;
  routeId: Id<'mailProviderConnections'>;
  subscriptionId: string | undefined;
}>;

function matchesMicrosoftGraphWakeupSubscription(
  wakeup: Doc<'microsoftGraphWakeupStates'>,
  args: Pick<
    ConfirmedMicrosoftGraphWakeupArgs,
    'clientStateDigest' | 'subscriptionId'
  >,
): boolean {
  return (
    wakeup.clientStateDigest === args.clientStateDigest &&
    wakeup.subscriptionId === args.subscriptionId
  );
}

async function activateConfirmedMicrosoftGraphWakeup(
  ctx: MutationCtx,
  args: ConfirmedMicrosoftGraphWakeupArgs,
): Promise<void> {
  const stagedWakeup = await microsoftGraphWakeupState(ctx, args.routeId);
  if (stagedWakeup === null) {
    return;
  }
  if (
    matchesMicrosoftGraphWakeupSubscription(stagedWakeup, args) ||
    args.activateMismatchedWakeup
  ) {
    await ctx.db.patch('microsoftGraphWakeupStates', stagedWakeup._id, {
      clientStateDigest: args.clientStateDigest,
      pendingAt: args.now,
      scheduledAt: args.now,
      subscriptionId: args.subscriptionId,
    });
    await ctx.scheduler.runAfter(0, internal.apns.deliverMicrosoftGraphWakeup, {
      routeId: args.routeId,
      scheduledAt: args.now,
    });
  }
}

async function confirmMicrosoftGraphRouteForDevice(
  ctx: MutationCtx,
  args: ConfirmMicrosoftGraphRouteArgs,
): Promise<{ routeId: Id<'mailProviderConnections'> }> {
  const route = await ownedMicrosoftGraphRoute(ctx, args.routeId, {
    credential: args.trustedDeviceCredential,
    id: args.trustedDeviceId,
  });
  requireValidMicrosoftGraphConfirmation(route, args);
  const now = Date.now();
  const confirmedState = confirmedMicrosoftGraphClientState(route, args);
  await ctx.db.patch('mailProviderConnections', args.routeId, {
    lastVerifiedAt: now,
    microsoftClientStateDigest: confirmedState.clientStateDigest,
    microsoftPendingClientStateDigest: confirmedState.pendingClientStateDigest,
    microsoftSubscriptionExpiresAt: args.expiresAt,
    microsoftSubscriptionId: args.subscriptionId,
    updatedAt: now,
  });
  await activateConfirmedMicrosoftGraphWakeup(ctx, {
    activateMismatchedWakeup: confirmedState.confirmsPendingReplacement,
    clientStateDigest: confirmedState.clientStateDigest,
    now,
    routeId: args.routeId,
    subscriptionId: args.subscriptionId,
  });
  await refreshDevicePushRouteHeartbeat(ctx, args.trustedDeviceId, now);
  return { routeId: args.routeId };
}

export const confirmMicrosoftGraphRoute = mutation({
  args: {
    ...trustedDeviceCredentialArgs,
    clientStateDigest: v.optional(v.string()),
    expiresAt: v.number(),
    routeId: v.id('mailProviderConnections'),
    subscriptionId: v.string(),
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: confirmMicrosoftGraphRouteForDevice,
  returns: microsoftGraphRouteResponseValidator,
});

export const rollbackMicrosoftGraphRoute = mutation({
  args: {
    ...trustedDeviceCredentialArgs,
    clientStateDigest: v.string(),
    routeId: v.id('mailProviderConnections'),
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: async (ctx, args) => {
    const route = await ownedMicrosoftGraphRoute(ctx, args.routeId, {
      credential: args.trustedDeviceCredential,
      id: args.trustedDeviceId,
    });
    if (route.microsoftPendingClientStateDigest === args.clientStateDigest) {
      const now = Date.now();
      await ctx.db.patch('mailProviderConnections', args.routeId, {
        microsoftPendingClientStateDigest: undefined,
        updatedAt: now,
      });
      const wakeup = await microsoftGraphWakeupState(ctx, args.routeId);
      if (wakeup?.clientStateDigest === args.clientStateDigest) {
        // The staged wakeup may have replaced one for the subscription that stays active.
        await activateConfirmedMicrosoftGraphWakeup(ctx, {
          activateMismatchedWakeup: true,
          clientStateDigest: route.microsoftClientStateDigest,
          now,
          routeId: args.routeId,
          subscriptionId: route.microsoftSubscriptionId,
        });
      }
      return { rolledBack: true };
    }
    if (
      route.microsoftClientStateDigest === args.clientStateDigest &&
      route.microsoftSubscriptionId === undefined
    ) {
      await deleteMicrosoftGraphWakeupState(ctx, args.routeId);
      await ctx.db.delete('mailProviderConnections', args.routeId);
      return { rolledBack: true };
    }
    return { rolledBack: false };
  },
  returns: v.object({ rolledBack: v.boolean() }),
});

export const removeMicrosoftGraphRoute = mutation({
  args: {
    ...trustedDeviceCredentialArgs,
    opaqueConnectionId: v.string(),
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: async (ctx, args) => {
    const account = await requireAuthenticatedTrustedDevice(
      ctx,
      args.trustedDeviceId,
      args.trustedDeviceCredential,
    );
    const route = await ctx.db
      .query('mailProviderConnections')
      .withIndex('by_productId_provider_deviceId_connectionId', (q) =>
        q
          .eq('productAccountId', account.productAccountId)
          .eq('provider', 'microsoft-graph')
          .eq('trustedDeviceId', args.trustedDeviceId)
          .eq('opaqueConnectionId', args.opaqueConnectionId),
      )
      .unique();
    if (route !== null) {
      await deleteMicrosoftGraphWakeupState(ctx, route._id);
      await ctx.db.delete('mailProviderConnections', route._id);
    }
    return { removed: route !== null };
  },
  returns: v.object({ removed: v.boolean() }),
});

function isActiveMicrosoftGraphRoute(
  route: Doc<'mailProviderConnections'> | null,
  now: number,
): route is Doc<'mailProviderConnections'> {
  return (
    route !== null &&
    route.provider === 'microsoft-graph' &&
    (route.microsoftSubscriptionExpiresAt ?? 0) > now
  );
}

function matchesMicrosoftGraphSubscription(
  route: Doc<'mailProviderConnections'>,
  args: MicrosoftGraphWakeupArgs,
): boolean {
  return (
    route.microsoftClientStateDigest === args.clientStateDigest &&
    route.microsoftSubscriptionId === args.subscriptionId
  );
}

function isInitialMicrosoftGraphSubscription(
  route: Doc<'mailProviderConnections'>,
  clientStateDigest: string,
): boolean {
  return (
    route.microsoftSubscriptionId === undefined &&
    route.microsoftClientStateDigest === clientStateDigest
  );
}

function canStageMicrosoftGraphSubscription(
  route: Doc<'mailProviderConnections'> | null,
  clientStateDigest: string,
): route is Doc<'mailProviderConnections'> {
  return (
    route?.provider === 'microsoft-graph' &&
    (isInitialMicrosoftGraphSubscription(route, clientStateDigest) ||
      route.microsoftPendingClientStateDigest === clientStateDigest)
  );
}

function acceptsMicrosoftGraphWakeup(
  route: Doc<'mailProviderConnections'> | null,
  args: MicrosoftGraphWakeupArgs,
  now: number,
): boolean {
  const matchesActiveSubscription =
    isActiveMicrosoftGraphRoute(route, now) &&
    matchesMicrosoftGraphSubscription(route, args);
  return (
    matchesActiveSubscription ||
    canStageMicrosoftGraphSubscription(route, args.clientStateDigest)
  );
}

// fallow-ignore-next-line complexity -- Wakeup acceptance keeps subscription and account-deletion fences in one transaction.
async function acceptedMicrosoftGraphWakeupRoute(
  ctx: MutationCtx,
  args: MicrosoftGraphWakeupArgs,
  now: number,
): Promise<Id<'mailProviderConnections'> | null> {
  const routeId = ctx.db.normalizeId('mailProviderConnections', args.routeId);
  if (routeId === null) {
    return null;
  }
  const route = await ctx.db.get('mailProviderConnections', routeId);
  if (
    route === null ||
    !acceptsMicrosoftGraphWakeup(route, args, now) ||
    (await productAccountDeletionIsFenced(ctx, route.productAccountId))
  ) {
    return null;
  }
  return routeId;
}

async function enqueueMicrosoftGraphWakeupForRoute(
  ctx: MutationCtx,
  args: MicrosoftGraphWakeupArgs,
): Promise<{ accepted: boolean }> {
  const now = Date.now();
  const routeId = await acceptedMicrosoftGraphWakeupRoute(ctx, args, now);
  if (routeId === null) {
    return { accepted: false };
  }
  const existing = await microsoftGraphWakeupState(ctx, routeId);
  const wakeup = {
    attemptCount: 0,
    clientStateDigest: args.clientStateDigest,
    pendingAt: now,
    subscriptionId: args.subscriptionId,
  };
  if (
    existing !== null &&
    matchesMicrosoftGraphWakeupSubscription(existing, args)
  ) {
    await ctx.db.patch('microsoftGraphWakeupStates', existing._id, wakeup);
    return { accepted: true };
  }
  // A wakeup staged for another subscription may have no delivery left to reuse.
  if (existing !== null) {
    await ctx.db.delete('microsoftGraphWakeupStates', existing._id);
  }
  await ctx.db.insert('microsoftGraphWakeupStates', {
    ...wakeup,
    routeId,
    scheduledAt: now,
  });
  await ctx.scheduler.runAfter(
    1000,
    internal.apns.deliverMicrosoftGraphWakeup,
    { routeId, scheduledAt: now },
  );
  return { accepted: true };
}

export const maxMicrosoftGraphNotificationsPerRequest = 100;

// One webhook request's notifications for its route, in one transaction.
export const enqueueMicrosoftGraphWakeups = internalMutation({
  args: {
    notifications: v.array(
      v.object({ clientStateDigest: v.string(), subscriptionId: v.string() }),
    ),
    routeId: v.string(),
  },
  handler: async (ctx, { notifications, routeId }) => {
    if (notifications.length > maxMicrosoftGraphNotificationsPerRequest) {
      throw new Error('Too many Microsoft Graph notifications');
    }
    let accepted = 0;
    for (const notification of notifications) {
      const result = await enqueueMicrosoftGraphWakeupForRoute(ctx, {
        ...notification,
        routeId,
      });
      accepted += result.accepted ? 1 : 0;
    }
    return { accepted };
  },
  returns: v.object({ accepted: v.number() }),
});

type MicrosoftGraphWakeupScheduleArgs = Readonly<{
  routeId: Id<'mailProviderConnections'>;
  scheduledAt: number;
}>;

function isMatchingMicrosoftGraphWakeupState(
  state: Doc<'microsoftGraphWakeupStates'> | null,
  scheduledAt: number,
): state is Doc<'microsoftGraphWakeupStates'> {
  return state !== null && state.scheduledAt === scheduledAt;
}

function matchesActiveMicrosoftGraphWakeup(
  state: Doc<'microsoftGraphWakeupStates'>,
  route: Doc<'mailProviderConnections'>,
): boolean {
  return (
    state.clientStateDigest === undefined ||
    (state.clientStateDigest === route.microsoftClientStateDigest &&
      state.subscriptionId === route.microsoftSubscriptionId)
  );
}

type ActiveMicrosoftGraphWakeupArgs = Readonly<{
  route: Doc<'mailProviderConnections'>;
  schedule: MicrosoftGraphWakeupScheduleArgs;
  state: Doc<'microsoftGraphWakeupStates'>;
}>;

async function claimActiveMicrosoftGraphWakeup(
  ctx: MutationCtx,
  args: ActiveMicrosoftGraphWakeupArgs,
): Promise<ApnsRecipient | null> {
  const device = await ctx.db.get('trustedDevices', args.route.trustedDeviceId);
  const attemptCount = microsoftGraphWakeupAttemptCount(args.state);
  if (
    !hasActiveApnsRoute(device) ||
    attemptCount >= microsoftGraphWakeupMaximumAttempts
  ) {
    await ctx.db.delete('microsoftGraphWakeupStates', args.state._id);
    return null;
  }
  // Each claim counts as an attempt, so a delivery that never completes ends with its lease.
  await ctx.db.patch('microsoftGraphWakeupStates', args.state._id, {
    attemptCount: attemptCount + 1,
  });
  await ctx.scheduler.runAfter(
    microsoftGraphWakeupClaimLeaseMs,
    internal.apns.deliverMicrosoftGraphWakeup,
    args.schedule,
  );
  return apnsRecipient(device, args.schedule.routeId);
}

function isClaimableMicrosoftGraphWakeup(
  route: Doc<'mailProviderConnections'> | null,
  state: Doc<'microsoftGraphWakeupStates'>,
  now: number,
): route is Doc<'mailProviderConnections'> {
  return (
    isActiveMicrosoftGraphRoute(route, now) &&
    matchesActiveMicrosoftGraphWakeup(state, route)
  );
}

function shouldStageMicrosoftGraphWakeup(
  route: Doc<'mailProviderConnections'> | null,
  state: Doc<'microsoftGraphWakeupStates'>,
): boolean {
  return (
    state.clientStateDigest !== undefined &&
    canStageMicrosoftGraphSubscription(route, state.clientStateDigest)
  );
}

// fallow-ignore-next-line complexity -- Wakeup claims atomically validate schedule, subscription, device, and deletion state.
async function claimMicrosoftGraphWakeupForRoute(
  ctx: MutationCtx,
  args: MicrosoftGraphWakeupScheduleArgs,
): Promise<ApnsRecipient | null> {
  const route = await ctx.db.get('mailProviderConnections', args.routeId);
  const state = await microsoftGraphWakeupState(ctx, args.routeId);
  if (!isMatchingMicrosoftGraphWakeupState(state, args.scheduledAt)) {
    return null;
  }
  if (
    route !== null &&
    (await productAccountDeletionIsFenced(ctx, route.productAccountId))
  ) {
    await ctx.db.delete('microsoftGraphWakeupStates', state._id);
    return null;
  }
  if (isClaimableMicrosoftGraphWakeup(route, state, Date.now())) {
    return claimActiveMicrosoftGraphWakeup(ctx, {
      route,
      schedule: args,
      state,
    });
  }
  if (shouldStageMicrosoftGraphWakeup(route, state)) {
    return null;
  }
  await ctx.db.delete('microsoftGraphWakeupStates', state._id);
  return null;
}

export const claimMicrosoftGraphWakeup = internalMutation({
  args: {
    routeId: v.id('mailProviderConnections'),
    scheduledAt: v.number(),
  },
  handler: claimMicrosoftGraphWakeupForRoute,
  returns: v.union(apnsRecipientValidator, v.null()),
});

type CompleteMicrosoftGraphWakeupArgs = MicrosoftGraphWakeupScheduleArgs &
  Readonly<{ delivered: boolean; terminalFailure?: boolean }>;

async function microsoftGraphRouteDevice(
  ctx: MutationCtx,
  route: Doc<'mailProviderConnections'> | null,
): Promise<Doc<'trustedDevices'> | null> {
  if (route?.provider !== 'microsoft-graph') {
    return null;
  }
  return ctx.db.get('trustedDevices', route.trustedDeviceId);
}

type MicrosoftGraphWakeupCompletionContext = Readonly<{
  device: Doc<'trustedDevices'> | null;
  route: Doc<'mailProviderConnections'> | null;
  state: Doc<'microsoftGraphWakeupStates'>;
}>;

function microsoftGraphWakeupAttemptCount(
  state: Doc<'microsoftGraphWakeupStates'>,
): number {
  return state.attemptCount ?? 0;
}

function microsoftGraphWakeupPendingAt(
  state: Doc<'microsoftGraphWakeupStates'>,
): number {
  return state.pendingAt ?? state.scheduledAt;
}

function hasUsableMicrosoftGraphWakeupRoute(
  context: MicrosoftGraphWakeupCompletionContext,
): boolean {
  if (!isActiveMicrosoftGraphRoute(context.route, Date.now())) {
    return false;
  }
  return hasActiveApnsRoute(context.device);
}

function shouldDiscardMicrosoftGraphWakeup(
  context: MicrosoftGraphWakeupCompletionContext,
  args: CompleteMicrosoftGraphWakeupArgs,
): boolean {
  if (args.terminalFailure === true) {
    return true;
  }
  if (!hasUsableMicrosoftGraphWakeupRoute(context)) {
    return true;
  }
  if (args.delivered) {
    return microsoftGraphWakeupPendingAt(context.state) <= args.scheduledAt;
  }
  return (
    microsoftGraphWakeupAttemptCount(context.state) >=
    microsoftGraphWakeupMaximumAttempts
  );
}

function microsoftGraphWakeupRetryDelay(attemptCount: number): number {
  return Math.min(
    microsoftGraphWakeupRetryBaseDelayMs * 2 ** Math.max(0, attemptCount - 1),
    microsoftGraphWakeupMaximumRetryDelayMs,
  );
}

function nextMicrosoftGraphWakeupAttemptCount(
  state: Doc<'microsoftGraphWakeupStates'>,
  delivered: boolean,
): number {
  // A newer notification may reset the count during the attempt, which still counts.
  return delivered ? 0 : Math.max(1, microsoftGraphWakeupAttemptCount(state));
}

function nextMicrosoftGraphWakeupDelay(
  delivered: boolean,
  attemptCount: number,
): number {
  return delivered ? 0 : microsoftGraphWakeupRetryDelay(attemptCount);
}

async function scheduleMicrosoftGraphWakeupRetry(
  ctx: MutationCtx,
  state: Doc<'microsoftGraphWakeupStates'>,
  args: CompleteMicrosoftGraphWakeupArgs,
): Promise<void> {
  const attemptCount = nextMicrosoftGraphWakeupAttemptCount(
    state,
    args.delivered,
  );
  const delay = nextMicrosoftGraphWakeupDelay(args.delivered, attemptCount);
  const retryScheduledAt = Math.max(Date.now(), args.scheduledAt + delay);
  await ctx.db.patch('microsoftGraphWakeupStates', state._id, {
    attemptCount,
    scheduledAt: retryScheduledAt,
  });
  await ctx.scheduler.runAfter(
    delay,
    internal.apns.deliverMicrosoftGraphWakeup,
    { routeId: args.routeId, scheduledAt: retryScheduledAt },
  );
}

async function completeMicrosoftGraphWakeupForRoute(
  ctx: MutationCtx,
  args: CompleteMicrosoftGraphWakeupArgs,
): Promise<null> {
  const state = await microsoftGraphWakeupState(ctx, args.routeId);
  if (state?.scheduledAt !== args.scheduledAt) {
    return null;
  }
  const route = await ctx.db.get('mailProviderConnections', args.routeId);
  const device = await microsoftGraphRouteDevice(ctx, route);
  if (shouldDiscardMicrosoftGraphWakeup({ device, route, state }, args)) {
    await ctx.db.delete('microsoftGraphWakeupStates', state._id);
    return null;
  }
  await scheduleMicrosoftGraphWakeupRetry(ctx, state, args);
  return null;
}

export const completeMicrosoftGraphWakeup = internalMutation({
  args: {
    delivered: v.boolean(),
    routeId: v.id('mailProviderConnections'),
    scheduledAt: v.number(),
    terminalFailure: v.optional(v.boolean()),
  },
  handler: completeMicrosoftGraphWakeupForRoute,
  returns: v.null(),
});

function isCurrentPushRoute(
  device: Doc<'trustedDevices'> | null,
  request: Readonly<{
    apnsToken: string;
    pushCleanupGeneration: number;
  }>,
): device is Doc<'trustedDevices'> {
  return (
    device?.apnsToken === request.apnsToken &&
    (device.pushCleanupGeneration ?? 0) === request.pushCleanupGeneration
  );
}
