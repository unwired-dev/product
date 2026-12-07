import { v } from 'convex/values';

import type { Id } from './_generated/dataModel.js';
import type { MutationCtx } from './_generated/server.js';

import { mutation } from './_generated/server.js';
import {
  productAccountDeletedError,
  requireProductAccountNotDeleted,
  throwTrustedDeviceReconnectRequired,
  throwTrustedDeviceRevoked,
  trustedDeviceCredentialDigest,
} from './productAccountAuth.js';

// Native code derives the identifier from the Draft's identifier with the account's Product Sync
// keys, so the claim names no message, recipient or content.
const claimIdentifierPattern = /^draft-delivery\.[\da-f]{32}$/u;

// A claim its credential does not prove. Only a revoked device's own credential learns of its
// revocation; every other caller gets the same refusal, whether the device is active, revoked or
// absent.
async function refuseUnproven(
  ctx: MutationCtx,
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

// The claiming device's Product Account, proven by the Trusted Device's own credential without a
// Product Sign-In, while it is not being deleted. The credential is checked before anything about
// the device is revealed. A device without a credential digest, as one that predates device
// credentials, must reconnect. A build from before #983 names no account; its device record does.
async function requireDeviceCredential(
  ctx: MutationCtx,
  {
    productAccountId,
    trustedDeviceCredential,
    trustedDeviceId,
  }: Readonly<{
    productAccountId?: Id<'productAccounts'>;
    trustedDeviceCredential: string;
    trustedDeviceId: Id<'trustedDevices'>;
  }>,
): Promise<Id<'productAccounts'>> {
  const digest = /^[0-9a-f]{64}$/u.test(trustedDeviceCredential)
    ? await trustedDeviceCredentialDigest(trustedDeviceCredential)
    : undefined;
  const trustedDevice = await ctx.db.get('trustedDevices', trustedDeviceId);
  if (digest === undefined || trustedDevice?.credentialDigest !== digest) {
    return refuseUnproven(ctx, { productAccountId, trustedDeviceId }, digest);
  }
  const accountId = productAccountId ?? trustedDevice.productAccountId;
  if (trustedDevice.productAccountId !== accountId) {
    throw new Error('Trusted device required');
  }
  const account = await ctx.db.get('productAccounts', accountId);
  if (account === null) {
    throw productAccountDeletedError();
  }
  await requireProductAccountNotDeleted(ctx, account.tokenIdentifier);
  return accountId;
}

// Permission for one Trusted Device to hand a Draft to its mail provider. The first device to claim
// a Draft holds the claim for good, and asking again from it keeps it, so a device that lost the
// reply can learn its claim; every other device is refused. The device's own credential is the
// proof, without a Product Sign-In: Sign in with Apple cannot renew one after a relaunch, and a
// queued message must still send.
export const claim = mutation({
  args: {
    claimIdentifier: v.string(),
    productAccountId: v.optional(v.id('productAccounts')),
    trustedDeviceCredential: v.string(),
    trustedDeviceId: v.id('trustedDevices'),
  },
  handler: async (ctx, args) => {
    const { trustedDeviceId } = args;
    const productAccountId = await requireDeviceCredential(ctx, args);
    if (!claimIdentifierPattern.test(args.claimIdentifier)) {
      throw new Error('Invalid delivery claim');
    }
    const existing = await ctx.db
      .query('draftDeliveryClaims')
      .withIndex('by_productAccountId_and_claimIdentifier', (q) =>
        q
          .eq('productAccountId', productAccountId)
          .eq('claimIdentifier', args.claimIdentifier),
      )
      .unique();
    if (existing !== null) {
      return { claimed: existing.trustedDeviceId === trustedDeviceId };
    }
    await ctx.db.insert('draftDeliveryClaims', {
      claimIdentifier: args.claimIdentifier,
      claimedAt: Date.now(),
      productAccountId,
      trustedDeviceId,
    });
    return { claimed: true };
  },
  returns: v.object({ claimed: v.boolean() }),
});
