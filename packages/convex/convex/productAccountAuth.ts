import type { SignInProvider } from '@private-email/contracts/productAccount';

import { productSyncKeyRotationRequiredErrorCode } from '@private-email/contracts/productSync';
import { ConvexError, v } from 'convex/values';

import type { Doc, Id } from './_generated/dataModel.js';
import type { MutationCtx, QueryCtx } from './_generated/server.js';

export const productAccountDeletedCode = 'PRODUCT_ACCOUNT_DELETED';

export function productAccountDeletedError(): ConvexError<{
  code: typeof productAccountDeletedCode;
  message: string;
}> {
  return new ConvexError({
    code: productAccountDeletedCode,
    message: 'This Product Account was deleted.',
  });
}

const signInProviderIssuers: Readonly<Record<string, SignInProvider>> = {
  'https://accounts.google.com': 'google',
  'accounts.google.com': 'google',
  'https://appleid.apple.com': 'apple',
};

export function signInProviderForIssuer(
  issuer: string,
): SignInProvider | undefined {
  return Object.hasOwn(signInProviderIssuers, issuer)
    ? signInProviderIssuers[issuer]
    : undefined;
}

async function linkedSignIn(
  ctx: QueryCtx | MutationCtx,
  tokenIdentifier: string,
): Promise<Doc<'linkedSignIns'> | null> {
  return ctx.db
    .query('linkedSignIns')
    .withIndex('by_tokenIdentifier', (q) =>
      q.eq('tokenIdentifier', tokenIdentifier),
    )
    .unique();
}

// A verified issuer and subject reach only the account that created or explicitly linked them.
export async function productAccountForSignIn(
  ctx: QueryCtx | MutationCtx,
  tokenIdentifier: string,
): Promise<Doc<'productAccounts'> | null> {
  const owned = await ctx.db
    .query('productAccounts')
    .withIndex('by_tokenIdentifier', (q) =>
      q.eq('tokenIdentifier', tokenIdentifier),
    )
    .unique();
  if (owned !== null) {
    return owned;
  }
  const linked = await linkedSignIn(ctx, tokenIdentifier);
  return linked === null
    ? null
    : ctx.db.get('productAccounts', linked.productAccountId);
}

// Deletion state is keyed by the identity that created the Product Account.
export async function accountTokenIdentifier(
  ctx: QueryCtx | MutationCtx,
  tokenIdentifier: string,
): Promise<string> {
  const linked = await linkedSignIn(ctx, tokenIdentifier);
  const account =
    linked === null
      ? null
      : await ctx.db.get('productAccounts', linked.productAccountId);
  return account?.tokenIdentifier ?? tokenIdentifier;
}

// The original Sign-In Provider first, followed by any Linked Sign-In.
export async function signInProvidersForAccount(
  ctx: QueryCtx | MutationCtx,
  account: Readonly<Doc<'productAccounts'>>,
): Promise<SignInProvider[]> {
  // Prototype accounts predate Google sign-in and were created by Apple.
  const original =
    signInProviderForIssuer(account.tokenIdentifier.split('|', 1)[0] ?? '') ??
    'apple';
  const linked = await ctx.db
    .query('linkedSignIns')
    .withIndex('by_productAccountId_and_provider', (q) =>
      q.eq('productAccountId', account._id),
    )
    .take(2);
  return [
    original,
    ...linked
      .map(({ provider }) => provider)
      .filter((provider) => provider !== original),
  ];
}

export async function requireProductAccountNotDeleted(
  ctx: QueryCtx | MutationCtx,
  signInTokenIdentifier: string,
): Promise<void> {
  const tokenIdentifier = await accountTokenIdentifier(
    ctx,
    signInTokenIdentifier,
  );
  const [deletionRequest, tombstone] = await Promise.all([
    ctx.db
      .query('productAccountDeletionRequests')
      .withIndex('by_tokenIdentifier', (q) =>
        q.eq('tokenIdentifier', tokenIdentifier),
      )
      .unique(),
    ctx.db
      .query('productAccountDeletionTombstones')
      .withIndex('by_tokenIdentifier', (q) =>
        q.eq('tokenIdentifier', tokenIdentifier),
      )
      .unique(),
  ]);
  if (
    deletionRequest?.phase === 'deleting-data' ||
    deletionRequest?.revocationSucceededAt !== undefined ||
    tombstone !== null
  ) {
    throw productAccountDeletedError();
  }
}

// fallow-ignore-next-line complexity
export async function productAccountDeletionIsFenced(
  ctx: QueryCtx | MutationCtx,
  productAccountId: Id<'productAccounts'>,
): Promise<boolean> {
  const request = await ctx.db
    .query('productAccountDeletionRequests')
    .withIndex('by_productAccountId', (q) =>
      q.eq('productAccountId', productAccountId),
    )
    .unique();
  if (
    request?.phase === 'deleting-data' ||
    request?.revocationSucceededAt !== undefined
  ) {
    return true;
  }
  // A deleted account has one tombstone per original or linked sign-in.
  return (
    (await ctx.db
      .query('productAccountDeletionTombstones')
      .withIndex('by_productAccountId', (q) =>
        q.eq('productAccountId', productAccountId),
      )
      .first()) !== null
  );
}

export type AuthenticatedProductAccount = Readonly<{
  deviceCredentialEnforcementActivatedAt: number | undefined;
  mailProfilesEnabledAt: number | undefined;
  productAccountId: Id<'productAccounts'>;
  productSyncKeyEpoch: number | undefined;
  productSyncMaterialInitializedAt: number | undefined;
}>;

export const initialProductSyncKeyEpoch = 1;
export const trustedDeviceRevokedErrorCode = 'TRUSTED_DEVICE_REVOKED';
export const trustedDeviceReconnectRequiredErrorCode =
  'TRUSTED_DEVICE_RECONNECT_REQUIRED';
export const trustedDeviceCredentialArgs = {
  trustedDeviceCredential: v.optional(v.string()),
};
export const pendingDeviceUnavailableErrorCode = 'PENDING_DEVICE_UNAVAILABLE';
// Long enough to read an Enrollment Code from one screen and type it on another. A Pending Device
// ends with its code unless it asks again.
export const enrollmentLifetimeMilliseconds = 15 * 60 * 1000;
export const pendingDeviceProofArgs = {
  pendingDeviceCredential: v.string(),
  pendingDeviceId: v.id('pendingDevices'),
};

const secretByteCount = 32;

function bytesToHex(bytes: Readonly<Uint8Array>): string {
  return [...bytes].map((byte) => byte.toString(16).padStart(2, '0')).join('');
}

export function issueSecret(): string {
  return bytesToHex(crypto.getRandomValues(new Uint8Array(secretByteCount)));
}

export async function sha256Hex(value: string): Promise<string> {
  return bytesToHex(
    new Uint8Array(
      await crypto.subtle.digest('SHA-256', new TextEncoder().encode(value)),
    ),
  );
}

// A SHA-256 digest, as hex, of the value the Recovery Key derives for admitting a Pending Device.
export function isRecoveryVerifier(verifier: string): boolean {
  return /^[0-9a-f]{64}$/u.test(verifier);
}

export function requireRecoveryVerifier(verifier: string): void {
  if (!isRecoveryVerifier(verifier)) {
    throw new Error('Recovery Key verifier is invalid');
  }
}

// Standard base64 of a raw 32-byte X25519 public key or HPKE encapsulated key.
export const x25519KeyPattern = /^[A-Za-z0-9+/]{43}=$/u;
const base64Pattern = /^[A-Za-z0-9+/]+={0,2}$/u;
const sealedKeyRingMaximumLength = 64 * 1024;
const recoveryProofPattern = /^[0-9a-f]{64}$/u;

export function isSealedKeyRing(
  sealed: Readonly<{ ciphertextBase64: string; encapsulatedKeyBase64: string }>,
): boolean {
  return (
    x25519KeyPattern.test(sealed.encapsulatedKeyBase64) &&
    sealed.ciphertextBase64.length <= sealedKeyRingMaximumLength &&
    base64Pattern.test(sealed.ciphertextBase64)
  );
}

export function requireDeviceEncryptionPublicKey(publicKey: string): void {
  if (!x25519KeyPattern.test(publicKey)) {
    throw new Error('Device encryption public key is invalid');
  }
}

// Whether a value derived from the Recovery Key matches the account's current verifier.
export async function provesCurrentRecoveryKey(
  account: Readonly<{ productSyncRecoveryVerifier?: string }>,
  recoveryProof: string,
): Promise<boolean> {
  return (
    account.productSyncRecoveryVerifier !== undefined &&
    recoveryProofPattern.test(recoveryProof) &&
    (await sha256Hex(recoveryProof)) === account.productSyncRecoveryVerifier
  );
}

export function throwTrustedDeviceRevoked(): never {
  throw new ConvexError({ code: trustedDeviceRevokedErrorCode });
}

export function throwTrustedDeviceReconnectRequired(): never {
  throw new ConvexError({
    code: trustedDeviceReconnectRequiredErrorCode,
    message: 'Reconnect this Trusted Device to continue.',
  });
}

export async function requireProductAccount(
  ctx: QueryCtx | MutationCtx,
): Promise<AuthenticatedProductAccount> {
  const identity = await ctx.auth.getUserIdentity();
  if (!identity) {
    throw new Error('Authentication required');
  }
  await requireProductAccountNotDeleted(ctx, identity.tokenIdentifier);

  const account = await productAccountForSignIn(ctx, identity.tokenIdentifier);
  if (account === null) {
    throw new Error('Product Account required');
  }

  return {
    deviceCredentialEnforcementActivatedAt:
      account.deviceCredentialEnforcementActivatedAt,
    mailProfilesEnabledAt: account.mailProfilesEnabledAt,
    productAccountId: account._id,
    productSyncKeyEpoch: account.productSyncKeyEpoch,
    productSyncMaterialInitializedAt: account.productSyncMaterialInitializedAt,
  };
}

export const recoveryPayloadIdentifier = 'product-account-recovery-v1';

export async function findEncryptedPayload(
  ctx: QueryCtx | MutationCtx,
  productAccountId: Id<'productAccounts'>,
  payloadIdentifier: string,
): Promise<Doc<'encryptedProductSyncPayloads'> | null> {
  return ctx.db
    .query('encryptedProductSyncPayloads')
    .withIndex('by_productAccountId_and_payloadIdentifier', (q) =>
      q
        .eq('productAccountId', productAccountId)
        .eq('payloadIdentifier', payloadIdentifier),
    )
    .unique();
}

export function throwProductSyncKeyRotationRequired(): never {
  throw new ConvexError({
    code: productSyncKeyRotationRequiredErrorCode,
    message: 'Product Sync key rotation required',
  });
}

export function requireCurrentProductSyncKeyEpoch(
  account: AuthenticatedProductAccount,
  keyVersion: number,
): void {
  if (keyVersion !== newestProductSyncKeyEpoch(account)) {
    throwProductSyncKeyRotationRequired();
  }
}

async function requireTrustedDevice(
  ctx: QueryCtx | MutationCtx,
  productAccountId: Id<'productAccounts'>,
  trustedDeviceId: Id<'trustedDevices'>,
): Promise<Doc<'trustedDevices'>> {
  const trustedDevice = await ctx.db.get('trustedDevices', trustedDeviceId);
  if (trustedDevice === null) {
    const revokedDevice = await ctx.db
      .query('revokedTrustedDevices')
      .withIndex('by_productAccountId_and_trustedDeviceId', (q) =>
        q
          .eq('productAccountId', productAccountId)
          .eq('trustedDeviceId', trustedDeviceId),
      )
      .unique();
    if (revokedDevice !== null) {
      throwTrustedDeviceRevoked();
    }
    throw new Error('Trusted device required');
  }
  if (trustedDevice.productAccountId !== productAccountId) {
    throw new Error('Trusted device required');
  }
  return trustedDevice;
}

type TrustedDeviceProofAccount = Readonly<{
  deviceCredentialEnforcementActivatedAt: number | undefined;
  productAccountId: Id<'productAccounts'>;
}>;

type TrustedDeviceProof = Readonly<{
  trustedDeviceCredential?: string;
  trustedDeviceId: Id<'trustedDevices'>;
}>;

export async function requireTrustedDeviceProof(
  ctx: QueryCtx | MutationCtx,
  account: TrustedDeviceProofAccount,
  proof: TrustedDeviceProof,
): Promise<
  Readonly<{
    proof: 'credential' | 'legacy';
    trustedDevice: Doc<'trustedDevices'>;
  }>
> {
  const trustedDevice = await requireTrustedDevice(
    ctx,
    account.productAccountId,
    proof.trustedDeviceId,
  );
  if (trustedDevice.credentialDigest !== undefined) {
    if (
      proof.trustedDeviceCredential === undefined ||
      !/^[0-9a-f]{64}$/u.test(proof.trustedDeviceCredential) ||
      (await sha256Hex(proof.trustedDeviceCredential)) !==
        trustedDevice.credentialDigest
    ) {
      throwTrustedDeviceReconnectRequired();
    }
    return { proof: 'credential', trustedDevice };
  }
  if (account.deviceCredentialEnforcementActivatedAt !== undefined) {
    throwTrustedDeviceReconnectRequired();
  }
  const priorRevocation = await ctx.db
    .query('revokedTrustedDevices')
    .withIndex('by_productAccountId_and_deviceIdentifier', (q) =>
      q.eq('productAccountId', account.productAccountId),
    )
    .first();
  if (priorRevocation !== null) {
    throwTrustedDeviceReconnectRequired();
  }
  return { proof: 'legacy', trustedDevice };
}

export async function requireAuthenticatedTrustedDevice(
  ctx: QueryCtx | MutationCtx,
  trustedDeviceId: Id<'trustedDevices'>,
  trustedDeviceCredential?: string,
): Promise<
  AuthenticatedProductAccount &
    Readonly<{ trustedDevice: Doc<'trustedDevices'> }>
> {
  const account = await requireProductAccount(ctx);
  const { trustedDevice } = await requireTrustedDeviceProof(ctx, account, {
    trustedDeviceCredential,
    trustedDeviceId,
  });
  return { ...account, trustedDevice };
}

// A call its credential does not prove. Only a revoked device's own credential learns of its
// revocation; every other caller gets the same refusal, whether the device is active, revoked or
// absent.
async function refuseUnproven(
  ctx: QueryCtx | MutationCtx,
  {
    productAccountId,
    trustedDeviceId,
  }: Readonly<{
    productAccountId?: Id<'productAccounts'>;
    trustedDeviceId: Id<'trustedDevices'>;
  }>,
  digest: string | undefined,
): Promise<never> {
  if (digest !== undefined && productAccountId !== undefined) {
    const revocation = await ctx.db
      .query('revokedTrustedDevices')
      .withIndex('by_productAccountId_and_trustedDeviceId', (q) =>
        q
          .eq('productAccountId', productAccountId)
          .eq('trustedDeviceId', trustedDeviceId),
      )
      .unique();
    if (revocation?.credentialDigest === digest) {
      throwTrustedDeviceRevoked();
    }
  }
  return throwTrustedDeviceReconnectRequired();
}

// The calling device's Product Account, proven by the Trusted Device's own credential without a
// Product Sign-In, while it is not being deleted. Only the calls ADR 0062 names may accept it. The
// credential is checked before anything about the device is revealed. A device without a credential
// digest, as one that predates device credentials, must reconnect. A build from before #983 names no
// account; its device record does.
export async function requireDeviceCredential(
  ctx: QueryCtx | MutationCtx,
  {
    productAccountId,
    trustedDeviceCredential,
    trustedDeviceId,
  }: Readonly<{
    productAccountId?: Id<'productAccounts'>;
    trustedDeviceCredential: string;
    trustedDeviceId: Id<'trustedDevices'>;
  }>,
): Promise<
  Pick<
    AuthenticatedProductAccount,
    'mailProfilesEnabledAt' | 'productAccountId'
  >
> {
  const digest = /^[0-9a-f]{64}$/u.test(trustedDeviceCredential)
    ? await sha256Hex(trustedDeviceCredential)
    : undefined;
  const trustedDevice = await ctx.db.get('trustedDevices', trustedDeviceId);
  if (
    digest === undefined ||
    trustedDevice?.credentialDigest !== digest ||
    trustedDevice.productAccountId !==
      (productAccountId ?? trustedDevice.productAccountId)
  ) {
    return refuseUnproven(ctx, { productAccountId, trustedDeviceId }, digest);
  }
  const accountId = trustedDevice.productAccountId;
  const account = await ctx.db.get('productAccounts', accountId);
  if (account === null) {
    throw productAccountDeletedError();
  }
  await requireProductAccountNotDeleted(ctx, account.tokenIdentifier);
  return {
    mailProfilesEnabledAt: account.mailProfilesEnabledAt,
    productAccountId: accountId,
  };
}

// A missing, foreign, expired or wrongly proven Pending Device fails the same way; the device
// signs in again for a new record.
function throwPendingDeviceUnavailable(): never {
  throw new ConvexError({ code: pendingDeviceUnavailableErrorCode });
}

export function newestProductSyncKeyEpoch(
  account: Readonly<{ productSyncKeyEpoch?: number }>,
): number {
  return account.productSyncKeyEpoch ?? initialProductSyncKeyEpoch;
}

type PendingDeviceProof = Readonly<{
  pendingDeviceCredential: string;
  pendingDeviceId: Id<'pendingDevices'>;
}>;

// The Pending Device's own credential for its record in this Product Account.
export async function requirePendingDeviceProof(
  ctx: QueryCtx | MutationCtx,
  productAccountId: Id<'productAccounts'>,
  proof: PendingDeviceProof & Readonly<{ allowExpired?: boolean }>,
): Promise<Doc<'pendingDevices'>> {
  const pendingDevice = await ctx.db.get(
    'pendingDevices',
    proof.pendingDeviceId,
  );
  if (
    pendingDevice === null ||
    pendingDevice.productAccountId !== productAccountId ||
    (proof.allowExpired !== true && pendingDevice.expiresAt <= Date.now()) ||
    !/^[0-9a-f]{64}$/u.test(proof.pendingDeviceCredential) ||
    (await sha256Hex(proof.pendingDeviceCredential)) !==
      pendingDevice.credentialDigest
  ) {
    throwPendingDeviceUnavailable();
  }
  return pendingDevice;
}

// A Pending Device proves Product Sign-In and its own credential. It reaches only its own
// enrollment, and an expired one only to leave.
export async function requireAuthenticatedPendingDevice(
  ctx: MutationCtx,
  proof: PendingDeviceProof,
  options: Readonly<{ allowExpired?: boolean }> = {},
): Promise<
  Readonly<{
    account: AuthenticatedProductAccount;
    pendingDevice: Doc<'pendingDevices'>;
  }>
> {
  const account = await requireProductAccount(ctx);
  return {
    account,
    pendingDevice: await requirePendingDeviceProof(
      ctx,
      account.productAccountId,
      { ...proof, ...options },
    ),
  };
}
