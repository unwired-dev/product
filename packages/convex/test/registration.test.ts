/// <reference types="vite/client" />
import { convexTest } from 'convex-test';

import { api } from '../convex/_generated/api.js';
import schema from '../convex/schema.js';
import { connectTrusted } from './devices.js';

const modules = import.meta.glob('../convex/**/*.ts');

describe('product registration', () => {
  it('keeps same-address Google and Apple identities isolated and resumes Google setup without mailbox or sync-key claims or a stored address', async () => {
    expect.hasAssertions();
    const t = convexTest(schema, modules);
    const google = t.withIdentity({
      issuer: 'https://accounts.google.com',
      subject: 'google-001',
      email: 'same@example.invalid',
    });
    const apple = t.withIdentity({
      issuer: 'https://appleid.apple.com',
      subject: 'apple-001',
      email: 'same@example.invalid',
    });
    const otherGoogle = t.withIdentity({
      issuer: 'https://accounts.google.com',
      subject: 'google-002',
      email: 'same@example.invalid',
    });
    const args = {
      deviceIdentifier: 'installation-001',
      platform: 'ios',
      supportsDeviceCredentials: true,
    };
    const first = await connectTrusted(t, google, args);
    const second = await connectTrusted(t, apple, args);
    const third = await connectTrusted(t, otherGoogle, args);
    expect(
      new Set([
        first.productAccountId,
        second.productAccountId,
        third.productAccountId,
      ]).size,
    ).toBe(3);
    expect(first).toMatchObject({
      accountCreated: true,
      productSyncMaterialInitialized: false,
    });
    const resumed = await connectTrusted(t, google, {
      ...args,
      trustedDeviceCredential: first.trustedDeviceCredential,
    });
    expect(resumed).toMatchObject({
      accountCreated: false,
      productAccountId: first.productAccountId,
      trustedDeviceId: first.trustedDeviceId,
      trustedDeviceCredential: first.trustedDeviceCredential,
      productSyncMaterialInitialized: false,
    });
    await expect(
      apple.query(api.productAccount.listTrustedDevices, {
        trustedDeviceId: first.trustedDeviceId,
        trustedDeviceCredential: first.trustedDeviceCredential,
      }),
    ).rejects.toThrow('Trusted device required');
    const connections = await t.run((ctx) =>
      ctx.db.query('mailProviderConnections').collect(),
    );
    expect(connections).toStrictEqual([]);
    const stored = await t.run(async (ctx) => [
      ...(await ctx.db.query('productAccounts').collect()),
      ...(await ctx.db.query('trustedDevices').collect()),
      ...(await ctx.db.query('mailProviderConnections').collect()),
    ]);
    // oxlint-disable-next-line vitest/max-expects -- One journey proves the whole registration contract.
    expect(JSON.stringify(stored)).not.toContain('same@example.invalid');
  });
});
