/// <reference types="vite/client" />

/* oxlint-disable vitest/no-conditional-in-test -- Table cases exercise distinct removal protocols against the same no-takeover invariant. */

import { convexTest } from 'convex-test';
import { ConvexError } from 'convex/values';

import { api } from '../convex/_generated/api.js';
import schema from '../convex/schema.js';
import { connectTrusted, storeRevocation } from './devices.js';

const modules = import.meta.glob('../convex/**/*.ts');

const identity = (subject: string) => ({
  issuer: 'https://appleid.apple.com',
  subject,
  tokenIdentifier: `https://appleid.apple.com|${subject}`,
});

const claimIdentifier = `draft-delivery.${'0123456789abcdef'.repeat(2)}`;

// An account with an iPhone and a Mac, each holding a device credential.
async function twoDevices() {
  const t = convexTest(schema, modules);
  const asUser = t.withIdentity(identity('apple-user-001'));
  const phone = await connectTrusted(t, asUser, {
    deviceIdentifier: 'device-001',
    platform: 'ios',
    supportsDeviceCredentials: true,
  });
  const mac = await connectTrusted(t, asUser, {
    deviceIdentifier: 'device-002',
    platform: 'macos',
    supportsDeviceCredentials: true,
  });
  // No Product Sign-In: Sign in with Apple cannot renew one after a relaunch.
  const claim = (device: typeof phone, identifier = claimIdentifier) =>
    t.mutation(api.draftDelivery.claim, {
      claimIdentifier: identifier,
      productAccountId: device.productAccountId,
      trustedDeviceCredential: device.trustedDeviceCredential ?? '',
      trustedDeviceId: device.trustedDeviceId,
    });
  return { asUser, claim, mac, phone, t };
}

describe('claiming a Draft for delivery', () => {
  /* oxlint-disable vitest/max-expects -- One journey proves the claim's whole contract. */
  it('lets the first Trusted Device hold a claim with its credential alone, again after a lost reply, and refuses the others', async () => {
    expect.assertions(11);
    const { asUser, claim, mac, phone, t } = await twoDevices();
    const asOther = t.withIdentity(identity('apple-user-002'));
    const otherAccount = await connectTrusted(t, asOther, {
      deviceIdentifier: 'device-003',
      platform: 'ios',
      supportsDeviceCredentials: true,
    });

    // Concurrent claims are serialized: exactly one device holds the Draft.
    const claimed = await Promise.all([claim(phone), claim(mac)]);
    const holders = [phone, mac].filter(
      (_, index) => claimed[index]?.claimed === true,
    );
    expect(holders).toHaveLength(1);
    const [holder = phone] = holders;
    await expect(claim(holder)).resolves.toStrictEqual({ claimed: true });
    // Another account's identical identifier is a separate claim.
    await expect(claim(otherAccount)).resolves.toStrictEqual({
      claimed: true,
    });
    // The stored claim names only the opaque identifier, the device and the time.
    const stored = await t.run((ctx) =>
      ctx.db.query('draftDeliveryClaims').collect(),
    );
    expect(
      stored.map(
        ({
          claimIdentifier: identifier,
          productAccountId,
          trustedDeviceId,
        }) => ({
          claimIdentifier: identifier,
          productAccountId,
          trustedDeviceId,
        }),
      ),
    ).toStrictEqual([
      {
        claimIdentifier,
        productAccountId: holder.productAccountId,
        trustedDeviceId: holder.trustedDeviceId,
      },
      {
        claimIdentifier,
        productAccountId: otherAccount.productAccountId,
        trustedDeviceId: otherAccount.trustedDeviceId,
      },
    ]);
    await expect(claim(phone, 'Lunch with Sam')).rejects.toThrow(
      'Invalid delivery claim',
    );
    const reconnect = {
      data: { code: 'TRUSTED_DEVICE_RECONNECT_REQUIRED' },
    };
    // A device of another account cannot claim for this one, even with its own credential.
    await expect(
      claim({ ...otherAccount, productAccountId: phone.productAccountId }),
    ).rejects.toMatchObject(reconnect);
    // Another device's credential proves nothing for this one.
    await expect(
      claim({ ...phone, trustedDeviceCredential: mac.trustedDeviceCredential }),
    ).rejects.toMatchObject(reconnect);
    // A device that predates device credentials has no credential-only proof.
    const legacy = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-004',
      platform: 'ios',
    });
    await expect(
      claim({ ...legacy, trustedDeviceCredential: '0'.repeat(64) }),
    ).rejects.toMatchObject(reconnect);
    // A build from before #983 sends no account; its device record names it.
    await expect(
      t.mutation(api.draftDelivery.claim, {
        claimIdentifier,
        trustedDeviceCredential: holder.trustedDeviceCredential ?? '',
        trustedDeviceId: holder.trustedDeviceId,
      }),
    ).resolves.toStrictEqual({ claimed: true });
    // A Product Account being deleted claims nothing more.
    await t.run(async (ctx) => {
      await ctx.db.insert('productAccountDeletionTombstones', {
        deletedAt: Date.now(),
        productAccountId: phone.productAccountId,
        tokenIdentifier: identity('apple-user-001').tokenIdentifier,
      });
    });
    await expect(claim(phone)).rejects.toMatchObject({
      data: { code: 'PRODUCT_ACCOUNT_DELETED' },
    });
    await expect(
      t.run((ctx) => ctx.db.query('draftDeliveryClaims').collect()),
    ).resolves.toHaveLength(2);
  });

  it.each(['sign-out', 'revocation'] as const)(
    'retains a content-free claim against takeover after %s',
    async (removal) => {
      expect.hasAssertions();
      const { asUser, claim, mac, phone, t } = await twoDevices();
      await claim(phone);
      // oxlint-disable-next-line unicorn/prefer-ternary -- Keep the two removal operations readable.
      if (removal === 'sign-out') {
        await asUser.mutation(api.productAccount.unregisterTrustedDevice, {
          deviceIdentifier: 'device-001',
          trustedDeviceId: phone.trustedDeviceId,
          trustedDeviceCredential: phone.trustedDeviceCredential,
        });
      } else {
        await storeRevocation(t, phone.trustedDeviceId);
      }

      await expect(claim(phone)).rejects.toThrow(
        removal === 'sign-out'
          ? 'TRUSTED_DEVICE_RECONNECT_REQUIRED'
          : 'TRUSTED_DEVICE_REVOKED',
      );
      await expect(claim(mac)).resolves.toStrictEqual({ claimed: false });
      const claims = await t.run((ctx) =>
        ctx.db.query('draftDeliveryClaims').collect(),
      );
      expect(claims).toMatchObject([
        { claimIdentifier, trustedDeviceId: phone.trustedDeviceId },
      ]);
      expect(Object.keys(claims.at(0) ?? {}).toSorted()).toStrictEqual([
        '_creationTime',
        '_id',
        'claimIdentifier',
        'claimedAt',
        'productAccountId',
        'trustedDeviceId',
      ]);
    },
  );

  it('refuses a wrong credential alike for an active, revoked or absent device', async () => {
    expect.hasAssertions();
    const {
      asUser,
      claim,
      mac: revoked,
      phone: active,
      t,
    } = await twoDevices();
    const absent = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-003',
      platform: 'ios',
      supportsDeviceCredentials: true,
    });
    await storeRevocation(t, revoked.trustedDeviceId);
    await t.run(async (ctx) => {
      await ctx.db.delete('trustedDevices', absent.trustedDeviceId);
    });
    const refusal = async (promise: Promise<unknown>) => {
      try {
        await promise;
        return 'claimed';
      } catch (error) {
        return error instanceof ConvexError
          ? JSON.stringify(error.data)
          : String(error);
      }
    };
    for (const credential of ['f'.repeat(64), 'not a credential', '']) {
      const refusals = await Promise.all(
        [active, revoked, absent].map(async (device) =>
          refusal(claim({ ...device, trustedDeviceCredential: credential })),
        ),
      );
      expect(refusals).toStrictEqual(
        Array.from({ length: 3 }, () => refusals[0]),
      );
      expect(refusals[0]).toContain('TRUSTED_DEVICE_RECONNECT_REQUIRED');
    }
    // Only the revoked device's own credential learns of its revocation.
    await expect(claim(revoked)).rejects.toMatchObject({
      data: { code: 'TRUSTED_DEVICE_REVOKED' },
    });
    await expect(
      t.run((ctx) => ctx.db.query('draftDeliveryClaims').collect()),
    ).resolves.toHaveLength(0);
  });
});
