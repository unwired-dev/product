/// <reference types="vite/client" />

import type {
  EncryptedProductSyncPayloadListResponse,
  EncryptedProductSyncPayloadPage,
} from '@private-email/contracts/productSync';

import payloadChangedError from '@private-email/contracts/fixtures/productSync.payloadChanged.error.json' with { type: 'json' };
import {
  mailProfileCapabilityVersion,
  mailProfilesUpgradeRequiredErrorCode,
} from '@private-email/contracts/productSync';
import { convexTest } from 'convex-test';

import type { Id } from '../convex/_generated/dataModel.js';

import { api, internal } from '../convex/_generated/api.js';
import schema from '../convex/schema.js';
import {
  connectTrusted,
  deviceEncryptionPublicKey,
  recoveryProof,
  recoveryVerifier,
  replacementRecoveryProof,
  replacementRecoveryVerifier,
} from './devices.js';

const modules = import.meta.glob('../convex/**/*.ts');

const appleIdentity = {
  issuer: 'https://appleid.apple.com',
  subject: 'apple-user-001',
  tokenIdentifier: 'https://appleid.apple.com|apple-user-001',
};

const otherAppleIdentity = {
  issuer: 'https://appleid.apple.com',
  subject: 'apple-user-002',
  tokenIdentifier: 'https://appleid.apple.com|apple-user-002',
};

const encryptedPayload = {
  algorithm: 'AES-GCM-256' as const,
  ciphertextBase64: 'Y2lwaGVydGV4dA',
  keyVersion: 1,
  nonceBase64: 'bm9uY2U',
  schemaVersion: 1,
  tagBase64: 'dGFn',
};

const recoveryEnvelope = {
  ...encryptedPayload,
  ciphertextBase64: 'cmVjb3Zlcnk',
  schemaVersion: 3,
};

const firstPage = {
  cursor: null,
  numItems: 100,
};

function appleIdentityToken(issuedAt: number): string {
  const encode = (value: Readonly<Record<string, unknown>>) =>
    Buffer.from(JSON.stringify(value), 'utf8').toString('base64url');

  return `${encode({ alg: 'RS256', kid: 'apple-key-fixture' })}.${encode({
    aud: 'dev.unwired.mail',
    exp: issuedAt + 600,
    iat: issuedAt,
    iss: appleIdentity.issuer,
    sub: appleIdentity.subject,
  })}.signature`;
}

async function initializeProductSync(
  asUser: ReturnType<ReturnType<typeof convexTest>['withIdentity']>,
  proof: Readonly<{
    trustedDeviceCredential?: string;
    trustedDeviceId: Id<'trustedDevices'>;
  }>,
) {
  return asUser.mutation(api.productSync.initialize, {
    deviceEncryptionPublicKey: deviceEncryptionPublicKey('initializing-device'),
    recoveryVerifier,
    encryptedPayload: recoveryEnvelope,
    trustedDeviceCredential: proof.trustedDeviceCredential,
    trustedDeviceId: proof.trustedDeviceId,
  });
}

async function connectAppleDevice({ initialized = true } = {}) {
  const t = convexTest(schema, modules);
  const asUser = t.withIdentity(appleIdentity);
  const connect = await connectTrusted(t, asUser, {
    deviceIdentifier: 'device-001',
    platform: 'ios',
  });
  if (initialized) {
    await initializeProductSync(asUser, connect);
  }

  return { asUser, connect, t };
}

async function putPayload(
  asUser: Awaited<ReturnType<typeof connectAppleDevice>>['asUser'],
  trustedDeviceId: Id<'trustedDevices'>,
  payloadIdentifier: string,
) {
  return asUser.mutation(api.productSync.putEncryptedPayloadIfUnchanged, {
    encryptedPayload,
    expectedUpdatedAt: undefined,
    payloadIdentifier,
    trustedDeviceId,
  });
}

function requirePayloadPage(
  response: EncryptedProductSyncPayloadListResponse,
): EncryptedProductSyncPayloadPage {
  if (Array.isArray(response)) {
    throw new TypeError('Expected paginated encrypted payload response');
  }

  return response;
}

describe('productSync encrypted payloads', () => {
  it('stores and returns opaque encrypted payloads for the signed-in Product Account', async () => {
    expect.assertions(2);

    const { asUser, connect } = await connectAppleDevice();

    const stored = await putPayload(
      asUser,
      connect.trustedDeviceId,
      'payload-001',
    );
    const listed = await asUser.query(
      api.productSync.listEncryptedPayloadsForTrustedDevice,
      {
        paginationOpts: firstPage,
        trustedDeviceId: connect.trustedDeviceId,
      },
    );

    expect(stored).toMatchObject({
      encryptedPayload,
      payloadIdentifier: 'payload-001',
    });
    expect(listed).toMatchObject({
      isDone: true,
      page: [
        stored,
        {
          encryptedPayload: recoveryEnvelope,
          payloadIdentifier: 'product-account-recovery-v1',
        },
      ],
    });
  });

  it('rejects trusted-device reads from unauthenticated callers', async () => {
    expect.assertions(2);

    const { connect, t } = await connectAppleDevice();

    await expect(
      t.query(api.productSync.getEncryptedPayloadForTrustedDevice, {
        payloadIdentifier: 'payload-001',
        trustedDeviceId: connect.trustedDeviceId,
      }),
    ).rejects.toThrow('Authentication required');
    await expect(
      t.query(api.productSync.listEncryptedPayloadsForTrustedDevice, {
        paginationOpts: firstPage,
        trustedDeviceId: connect.trustedDeviceId,
      }),
    ).rejects.toThrow('Authentication required');
  });

  it('rejects malformed trusted-device read arguments', async () => {
    expect.assertions(2);

    const { asUser } = await connectAppleDevice();
    // oxlint-disable-next-line typescript/no-unsafe-type-assertion -- Malformed runtime input is intentional validation coverage.
    const malformedTrustedDeviceId = 1 as never;

    await expect(
      asUser.query(api.productSync.getEncryptedPayloadForTrustedDevice, {
        payloadIdentifier: 'payload-001',
        trustedDeviceId: malformedTrustedDeviceId,
      }),
    ).rejects.toThrow('Validator error');
    await expect(
      asUser.query(api.productSync.listEncryptedPayloadsForTrustedDevice, {
        paginationOpts: firstPage,
        trustedDeviceId: malformedTrustedDeviceId,
      }),
    ).rejects.toThrow('Validator error');
  });

  it('updates an encrypted payload only when its version is unchanged', async () => {
    expect.assertions(3);

    const { asUser, connect } = await connectAppleDevice();
    const first = await putPayload(
      asUser,
      connect.trustedDeviceId,
      'message-category-learning-signals',
    );
    const concurrent = await asUser.mutation(
      api.productSync.putEncryptedPayloadIfUnchanged,
      {
        encryptedPayload: {
          ...encryptedPayload,
          ciphertextBase64: 'Y29uY3VycmVudA',
        },
        expectedUpdatedAt: first.updatedAt,
        payloadIdentifier: 'message-category-learning-signals',
        trustedDeviceId: connect.trustedDeviceId,
      },
    );
    const staleAttempt = await asUser.mutation(
      api.productSync.putEncryptedPayloadIfUnchanged,
      {
        encryptedPayload: {
          ...encryptedPayload,
          ciphertextBase64: 'c3RhbGU',
        },
        expectedUpdatedAt: first.updatedAt,
        payloadIdentifier: 'message-category-learning-signals',
        trustedDeviceId: connect.trustedDeviceId,
      },
    );
    const updated = await asUser.mutation(
      api.productSync.putEncryptedPayloadIfUnchanged,
      {
        encryptedPayload: {
          ...encryptedPayload,
          ciphertextBase64: 'bWVyZ2Vk',
        },
        expectedUpdatedAt: concurrent.updatedAt,
        payloadIdentifier: 'message-category-learning-signals',
        trustedDeviceId: connect.trustedDeviceId,
      },
    );

    expect(concurrent.updatedAt).toBeGreaterThan(first.updatedAt);
    expect(staleAttempt).toStrictEqual(concurrent);
    expect(updated.encryptedPayload.ciphertextBase64).toBe('bWVyZ2Vk');
  });

  it('reports a coded conflict without recreating a payload deleted before its conditional write', async () => {
    expect.hasAssertions();
    const { asUser, connect } = await connectAppleDevice();
    const first = await putPayload(
      asUser,
      connect.trustedDeviceId,
      'draft-gone',
    );
    await asUser.mutation(api.productSync.putEncryptedPayloadsAtomically, {
      checks: [],
      deletes: [
        {
          payloadIdentifier: first.payloadIdentifier,
          expectedUpdatedAt: first.updatedAt,
        },
      ],
      writes: [],
      trustedDeviceId: connect.trustedDeviceId,
    });
    await expect(
      asUser.mutation(api.productSync.putEncryptedPayloadIfUnchanged, {
        encryptedPayload,
        expectedUpdatedAt: first.updatedAt,
        payloadIdentifier: first.payloadIdentifier,
        trustedDeviceId: connect.trustedDeviceId,
      }),
    ).rejects.toMatchObject({ data: payloadChangedError });
    await expect(
      asUser.query(api.productSync.getEncryptedPayloadForTrustedDevice, {
        payloadIdentifier: first.payloadIdentifier,
        trustedDeviceId: connect.trustedDeviceId,
      }),
    ).resolves.toBeNull();
  });

  it('checks that an unassigned mailbox is still unassigned when saving a default', async () => {
    expect.assertions(3);
    const { asUser, connect } = await connectAppleDevice();
    const proof = {
      trustedDeviceId: connect.trustedDeviceId,
      mailProfileCapability: mailProfileCapabilityVersion,
    };
    await asUser.mutation(api.productSync.declareMailProfileCapability, {
      capabilityVersion: mailProfileCapabilityVersion,
      trustedDeviceId: connect.trustedDeviceId,
    });
    const payloadIdentifier = 'profile-sending.default';
    const choose = (assignment: string) =>
      asUser.mutation(api.productSync.putEncryptedPayloadsAtomically, {
        ...proof,
        checks: [{ payloadIdentifier: assignment }],
        deletes: [],
        writes: [{ encryptedPayload, payloadIdentifier }],
      });
    await asUser.mutation(api.productSync.putEncryptedPayloadsAtomically, {
      ...proof,
      checks: [],
      deletes: [],
      writes: [
        { encryptedPayload, payloadIdentifier: 'mailbox-profile.assigned' },
      ],
    });
    await expect(choose('mailbox-profile.assigned')).resolves.toMatchObject({
      committed: false,
    });
    await expect(
      asUser.query(api.productSync.getEncryptedPayloadForTrustedDevice, {
        ...proof,
        payloadIdentifier,
      }),
    ).resolves.toBeNull();
    await expect(choose('mailbox-profile.absent')).resolves.toMatchObject({
      committed: true,
    });
  });

  it('commits multi-record writes and deletes only when every revision matches', async () => {
    expect.assertions(5);

    const { asUser, connect } = await connectAppleDevice();
    const first = await putPayload(
      asUser,
      connect.trustedDeviceId,
      'mail-profiles-primary',
    );
    const second = await putPayload(
      asUser,
      connect.trustedDeviceId,
      'profile-config-source',
    );
    const readBoth = async () =>
      Promise.all(
        [first, second].map(async ({ payloadIdentifier }) =>
          asUser.query(api.productSync.getEncryptedPayloadForTrustedDevice, {
            payloadIdentifier,
            trustedDeviceId: connect.trustedDeviceId,
          }),
        ),
      );
    const stale = await asUser.mutation(
      api.productSync.putEncryptedPayloadsAtomically,
      {
        checks: [],
        deletes: [
          {
            expectedUpdatedAt: second.updatedAt,
            payloadIdentifier: second.payloadIdentifier,
          },
        ],
        trustedDeviceId: connect.trustedDeviceId,
        writes: [
          {
            encryptedPayload: {
              ...encryptedPayload,
              ciphertextBase64: 'cHJvZmlsZS11cGRhdGU',
            },
            expectedUpdatedAt: first.updatedAt - 1,
            payloadIdentifier: first.payloadIdentifier,
          },
        ],
      },
    );
    const afterStale = await readBoth();
    const committed = await asUser.mutation(
      api.productSync.putEncryptedPayloadsAtomically,
      {
        checks: [],
        deletes: [
          {
            expectedUpdatedAt: second.updatedAt,
            payloadIdentifier: second.payloadIdentifier,
          },
        ],
        trustedDeviceId: connect.trustedDeviceId,
        writes: [
          {
            encryptedPayload: {
              ...encryptedPayload,
              ciphertextBase64: 'cHJvZmlsZS11cGRhdGU',
            },
            expectedUpdatedAt: first.updatedAt,
            payloadIdentifier: first.payloadIdentifier,
          },
        ],
      },
    );
    const afterCommit = await readBoth();

    expect(stale).toMatchObject({ committed: false });
    expect(afterStale.map((payload) => payload?.updatedAt)).toStrictEqual([
      first.updatedAt,
      second.updatedAt,
    ]);
    expect(committed).toMatchObject({ committed: true });
    expect(afterCommit[0]?.encryptedPayload.ciphertextBase64).toBe(
      'cHJvZmlsZS11cGRhdGU',
    );
    expect(afterCommit[1]).toBeNull();
  });

  it('rejects empty, oversized, duplicate, and reserved atomic mutations', async () => {
    expect.assertions(4);
    const { asUser, connect } = await connectAppleDevice();
    const cases = [
      {
        message: 'invalid record count',
        mutation: { checks: [], deletes: [], writes: [] },
      },
      {
        message: 'invalid record count',
        mutation: {
          checks: Array.from({ length: 101 }, (_, index) => ({
            expectedUpdatedAt: index,
            payloadIdentifier: `record:${index}`,
          })),
          deletes: [],
          writes: [],
        },
      },
      {
        message: 'duplicate records',
        mutation: {
          checks: [{ expectedUpdatedAt: 1, payloadIdentifier: 'duplicate' }],
          deletes: [{ expectedUpdatedAt: 1, payloadIdentifier: 'duplicate' }],
          writes: [],
        },
      },
      {
        message: 'Recovery material requires recent authentication',
        mutation: {
          checks: [
            {
              expectedUpdatedAt: 1,
              payloadIdentifier: 'product-account-recovery-v1',
            },
          ],
          deletes: [],
          writes: [],
        },
      },
    ];

    for (const { message, mutation } of cases) {
      await expect(
        asUser.mutation(api.productSync.putEncryptedPayloadsAtomically, {
          ...mutation,
          trustedDeviceId: connect.trustedDeviceId,
        }),
      ).rejects.toThrow(message);
    }
  });

  it('rejects an atomic write encrypted for the wrong key epoch', async () => {
    expect.assertions(1);
    const { asUser, connect } = await connectAppleDevice();

    await expect(
      asUser.mutation(api.productSync.putEncryptedPayloadsAtomically, {
        checks: [],
        deletes: [],
        trustedDeviceId: connect.trustedDeviceId,
        writes: [
          {
            encryptedPayload: { ...encryptedPayload, keyVersion: 2 },
            expectedUpdatedAt: undefined,
            payloadIdentifier: 'record:wrong-key-epoch',
          },
        ],
      }),
    ).rejects.toMatchObject({
      data: { code: 'PRODUCT_SYNC_KEY_ROTATION_REQUIRED' },
    });
  });

  it('rejects a conditional write or Recovery Key replacement encrypted for the wrong key epoch', async () => {
    expect.assertions(2);
    const { asUser, connect } = await connectAppleDevice();
    const recovery = await asUser.query(
      api.productSync.getEncryptedPayloadForTrustedDevice,
      {
        payloadIdentifier: 'product-account-recovery-v1',
        trustedDeviceId: connect.trustedDeviceId,
      },
    );
    const wrongEpoch = { ...encryptedPayload, keyVersion: 2 };

    await expect(
      asUser.mutation(api.productSync.putEncryptedPayloadIfUnchanged, {
        encryptedPayload: wrongEpoch,
        expectedUpdatedAt: undefined,
        payloadIdentifier: 'record:wrong-key-epoch',
        trustedDeviceId: connect.trustedDeviceId,
      }),
    ).rejects.toMatchObject({
      data: { code: 'PRODUCT_SYNC_KEY_ROTATION_REQUIRED' },
    });
    await expect(
      asUser.mutation(internal.productSync.replaceRecoveryMaterialIfUnchanged, {
        encryptedPayload: wrongEpoch,
        expectedUpdatedAt: recovery!.updatedAt,
        recoveryVerifier,
        trustedDeviceId: connect.trustedDeviceId,
      }),
    ).rejects.toMatchObject({
      data: { code: 'PRODUCT_SYNC_KEY_ROTATION_REQUIRED' },
    });
  });

  it('rejects reuse of a consumed atomic revision', async () => {
    expect.assertions(2);

    const { asUser, connect } = await connectAppleDevice();
    const first = await putPayload(
      asUser,
      connect.trustedDeviceId,
      'mail-profiles-primary',
    );
    const transaction = (ciphertextBase64: string) =>
      asUser.mutation(api.productSync.putEncryptedPayloadsAtomically, {
        checks: [],
        deletes: [],
        trustedDeviceId: connect.trustedDeviceId,
        writes: [
          {
            encryptedPayload: { ...encryptedPayload, ciphertextBase64 },
            expectedUpdatedAt: first.updatedAt,
            payloadIdentifier: first.payloadIdentifier,
          },
        ],
      });
    const results = await Promise.all([
      transaction('Y29uY3VycmVudC0x'),
      transaction('Y29uY3VycmVudC0y'),
    ]);
    const stored = await asUser.query(
      api.productSync.getEncryptedPayloadForTrustedDevice,
      {
        payloadIdentifier: first.payloadIdentifier,
        trustedDeviceId: connect.trustedDeviceId,
      },
    );

    expect(
      results
        .map(({ committed }) => committed)
        .toSorted((left, right) => Number(left) - Number(right)),
    ).toStrictEqual([false, true]);
    expect(['Y29uY3VycmVudC0x', 'Y29uY3VycmVudC0y']).toContain(
      stored?.encryptedPayload.ciphertextBase64,
    );
  });

  it('reserves Recovery Key material for the recent-auth mutation', async () => {
    expect.assertions(1);

    const { asUser, connect } = await connectAppleDevice();
    const args = {
      encryptedPayload,
      payloadIdentifier: 'product-account-recovery-v1',
      trustedDeviceId: connect.trustedDeviceId,
    };

    await expect(
      asUser.mutation(api.productSync.putEncryptedPayloadIfUnchanged, {
        ...args,
        expectedUpdatedAt: undefined,
      }),
    ).rejects.toThrow('Recovery material requires recent authentication');
  });

  it('rejects Recovery Key material without recent authentication', async () => {
    expect.assertions(2);

    const { asUser, connect } = await connectAppleDevice();
    const body = JSON.stringify({
      encryptedPayload,
      recoveryVerifier,
      trustedDeviceId: connect.trustedDeviceId,
    });
    const missingToken = await asUser.fetch('/product-sync/recovery-material', {
      body,
      headers: { 'content-type': 'application/json' },
      method: 'POST',
    });
    const [header, recentClaims, signature] = appleIdentityToken(
      Math.floor(Date.now() / 1000),
    ).split('.');
    const encodeClaims = (claims: unknown) =>
      Buffer.from(JSON.stringify(claims), 'utf8').toString('base64url');
    const rejectedTokens = [
      appleIdentityToken(Math.floor(Date.now() / 1000) - 301),
      `${header}.${Buffer.from('not-json').toString('base64url')}.${signature}`,
      `${header}.${encodeClaims([recentClaims])}.${signature}`,
      `${header}.${encodeClaims({
        iat: String(Math.floor(Date.now() / 1000)),
        iss: appleIdentity.issuer,
        sub: appleIdentity.subject,
      })}.${signature}`,
    ];
    const rejectedStatuses = await Promise.all(
      rejectedTokens.map(async (token) => {
        const response = await asUser.fetch('/product-sync/recovery-material', {
          body,
          headers: {
            authorization: `Bearer ${token}`,
            'content-type': 'application/json',
          },
          method: 'POST',
        });
        return response.status;
      }),
    );

    expect(missingToken.status).toBe(401);
    // Stale, non-JSON, non-object and non-numeric issued-at claims all fail closed.
    expect(rejectedStatuses).toStrictEqual([401, 401, 401, 401]);
  });

  it('accepts small Apple authentication clock skew', async () => {
    expect.assertions(1);

    const { asUser, connect } = await connectAppleDevice();
    const response = await asUser.fetch('/product-sync/recovery-material', {
      body: JSON.stringify({
        encryptedPayload,
        recoveryVerifier,
        trustedDeviceId: connect.trustedDeviceId,
      }),
      headers: {
        authorization: `Bearer ${appleIdentityToken(Math.floor(Date.now() / 1000) + 5)}`,
        'content-type': 'application/json',
      },
      method: 'POST',
    });

    expect(response.status).toBe(200);
  });

  it('rejects malformed Recovery Key material fields', async () => {
    expect.assertions(9);

    const { asUser } = await connectAppleDevice();
    const token = appleIdentityToken(Math.floor(Date.now() / 1000));
    const malformedBodies = [
      { trustedDeviceId: 'device' },
      {
        encryptedPayload: { ...encryptedPayload, algorithm: 'AES-128' },
        trustedDeviceId: 'device',
      },
      {
        encryptedPayload: { ...encryptedPayload, ciphertextBase64: 1 },
        trustedDeviceId: 'device',
      },
      {
        encryptedPayload: { ...encryptedPayload, keyVersion: '1' },
        trustedDeviceId: 'device',
      },
      {
        encryptedPayload: { ...encryptedPayload, nonceBase64: 1 },
        trustedDeviceId: 'device',
      },
      {
        encryptedPayload: { ...encryptedPayload, schemaVersion: '1' },
        trustedDeviceId: 'device',
      },
      {
        encryptedPayload: { ...encryptedPayload, tagBase64: 1 },
        trustedDeviceId: 'device',
      },
      { encryptedPayload, trustedDeviceId: 1 },
      { encryptedPayload, expectedUpdatedAt: 'now', trustedDeviceId: 'device' },
    ];

    for (const body of malformedBodies) {
      const response = await asUser.fetch('/product-sync/recovery-material', {
        body: JSON.stringify(body),
        headers: {
          authorization: `Bearer ${token}`,
          'content-type': 'application/json',
        },
        method: 'POST',
      });

      expect(response.status).toBe(400);
    }
  });

  it('returns a client error for an unknown trusted device', async () => {
    expect.assertions(1);

    const { asUser } = await connectAppleDevice();
    const response = await asUser.fetch('/product-sync/recovery-material', {
      body: JSON.stringify({
        encryptedPayload,
        recoveryVerifier,
        trustedDeviceId: 'not-a-convex-id',
      }),
      headers: {
        authorization: `Bearer ${appleIdentityToken(Math.floor(Date.now() / 1000))}`,
        'content-type': 'application/json',
      },
      method: 'POST',
    });

    expect(response.status).toBe(403);
  });

  it('returns a stable error when Recovery Key replacement observes revocation', async () => {
    expect.assertions(2);

    const { asUser, connect, t } = await connectAppleDevice();
    await t.run(async (ctx) => {
      await ctx.db.insert('revokedTrustedDevices', {
        deviceIdentifier: 'device-001',
        productAccountId: connect.productAccountId,
        productSyncKeyEpoch: 1,
        revokedAt: Date.now(),
        trustedDeviceId: connect.trustedDeviceId,
      });
      await ctx.db.delete('trustedDevices', connect.trustedDeviceId);
    });

    const response = await asUser.fetch('/product-sync/recovery-material', {
      body: JSON.stringify({
        encryptedPayload,
        recoveryVerifier,
        trustedDeviceId: connect.trustedDeviceId,
      }),
      headers: {
        authorization: `Bearer ${appleIdentityToken(Math.floor(Date.now() / 1000))}`,
        'content-type': 'application/json',
      },
      method: 'POST',
    });

    expect(response.status).toBe(403);
    await expect(response.json()).resolves.toStrictEqual({
      code: 'TRUSTED_DEVICE_REVOKED',
    });
  });

  it('requires the device credential for Recovery Key replacement after activation', async () => {
    expect.assertions(4);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const connect = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
      supportsDeviceCredentials: true,
    });
    const request = (trustedDeviceCredential?: string) =>
      asUser.fetch('/product-sync/recovery-material', {
        body: JSON.stringify({
          encryptedPayload,
          recoveryVerifier,
          trustedDeviceCredential,
          trustedDeviceId: connect.trustedDeviceId,
        }),
        headers: {
          authorization: `Bearer ${appleIdentityToken(Math.floor(Date.now() / 1000))}`,
          'content-type': 'application/json',
        },
        method: 'POST',
      });

    const missingProof = await request();
    expect(missingProof.status).toBe(403);
    await expect(missingProof.json()).resolves.toStrictEqual({
      code: 'TRUSTED_DEVICE_RECONNECT_REQUIRED',
    });

    const authenticated = await request(connect.trustedDeviceCredential);
    expect(authenticated.status).toBe(200);
    await expect(authenticated.json()).resolves.toMatchObject({
      encryptedPayload,
      payloadIdentifier: 'product-account-recovery-v1',
    });
  });

  it('publishes Recovery Key material and the initialized marker together through the legacy route', async () => {
    expect.assertions(3);

    const { asUser, connect, t } = await connectAppleDevice({
      initialized: false,
    });
    const response = await asUser.fetch('/product-sync/recovery-material', {
      body: JSON.stringify({
        encryptedPayload,
        recoveryVerifier,
        trustedDeviceId: connect.trustedDeviceId,
      }),
      headers: {
        authorization: `Bearer ${appleIdentityToken(Math.floor(Date.now() / 1000))}`,
        'content-type': 'application/json',
      },
      method: 'POST',
    });

    expect(response.status).toBe(200);
    await expect(response.json()).resolves.toMatchObject({
      encryptedPayload,
      payloadIdentifier: 'product-account-recovery-v1',
    });
    const account = await t.run(async (ctx) =>
      ctx.db.get('productAccounts', connect.productAccountId),
    );
    expect(account?.productSyncMaterialInitializedAt).toBeTypeOf('number');
  });

  it('paginates, caps, and preserves unpaginated encrypted payload listing across pages', async () => {
    expect.assertions(5);

    const { asUser, connect } = await connectAppleDevice();

    for (let index = 0; index < 105; index += 1) {
      await putPayload(
        asUser,
        connect.trustedDeviceId,
        `payload-${String(index).padStart(3, '0')}`,
      );
    }

    const pageOne = await asUser.query(
      api.productSync.listEncryptedPayloadsForTrustedDevice,
      {
        paginationOpts: firstPage,
        trustedDeviceId: connect.trustedDeviceId,
      },
    );
    const pageOneResponse = requirePayloadPage(pageOne);
    const pageTwo = await asUser.query(
      api.productSync.listEncryptedPayloadsForTrustedDevice,
      {
        paginationOpts: {
          cursor: pageOneResponse.continueCursor,
          numItems: 100,
        },
        trustedDeviceId: connect.trustedDeviceId,
      },
    );
    const pageTwoResponse = requirePayloadPage(pageTwo);
    const capped = await asUser.query(
      api.productSync.listEncryptedPayloadsForTrustedDevice,
      {
        paginationOpts: {
          cursor: null,
          numItems: 1000,
        },
        trustedDeviceId: connect.trustedDeviceId,
      },
    );
    const cappedResponse = requirePayloadPage(capped);
    const nonFinite = await Promise.all(
      [Number.NaN, Number.POSITIVE_INFINITY].map(async (numItems) =>
        asUser.query(api.productSync.listEncryptedPayloadsForTrustedDevice, {
          paginationOpts: { cursor: null, numItems },
          trustedDeviceId: connect.trustedDeviceId,
        }),
      ),
    );
    const unpaginated = await asUser.query(
      api.productSync.listEncryptedPayloadsForTrustedDevice,
      {
        trustedDeviceId: connect.trustedDeviceId,
      },
    );

    expect({
      isDone: pageOneResponse.isDone,
      length: pageOneResponse.page.length,
    }).toStrictEqual({ isDone: false, length: 100 });
    // The remaining 5 records plus the recovery envelope.
    expect({
      isDone: pageTwoResponse.isDone,
      length: pageTwoResponse.page.length,
    }).toStrictEqual({ isDone: true, length: 6 });
    expect({
      isDone: cappedResponse.isDone,
      length: cappedResponse.page.length,
    }).toStrictEqual({ isDone: false, length: 100 });
    // A NaN or infinite page size reads one server page.
    expect(
      nonFinite.map((page) => requirePayloadPage(page).page.length),
    ).toStrictEqual([100, 100]);
    expect(unpaginated).toHaveLength(100);
  });

  it('paginates only encrypted payloads matching an identifier prefix', async () => {
    expect.assertions(2);

    const { asUser, connect } = await connectAppleDevice();

    await putPayload(
      asUser,
      connect.trustedDeviceId,
      'message-category-learning-signal:001',
    );
    await putPayload(
      asUser,
      connect.trustedDeviceId,
      'message-category-learning-signal:002',
    );
    await putPayload(asUser, connect.trustedDeviceId, 'message-category:001');

    const listed = await asUser.query(
      api.productSync.listEncryptedPayloadsForTrustedDevice,
      {
        paginationOpts: firstPage,
        payloadIdentifierPrefix: 'message-category-learning-signal:',
        trustedDeviceId: connect.trustedDeviceId,
      },
    );
    const page = requirePayloadPage(listed);

    expect(page.isDone).toBe(true);
    expect(page.page.map((payload) => payload.payloadIdentifier)).toStrictEqual(
      [
        'message-category-learning-signal:001',
        'message-category-learning-signal:002',
      ],
    );
  });

  it('bounds encrypted payload listing by the caller’s row limit', async () => {
    expect.assertions(2);

    const { asUser, connect } = await connectAppleDevice();

    for (let index = 0; index < 3; index += 1) {
      await putPayload(asUser, connect.trustedDeviceId, `payload-${index}`);
    }

    const page = requirePayloadPage(
      await asUser.query(
        api.productSync.listEncryptedPayloadsForTrustedDevice,
        {
          paginationOpts: { ...firstPage, maximumRowsRead: 2 },
          payloadIdentifierPrefix: 'payload-',
          trustedDeviceId: connect.trustedDeviceId,
        },
      ),
    );

    expect(page.page.map((payload) => payload.payloadIdentifier)).toStrictEqual(
      ['payload-0', 'payload-1'],
    );
    expect(page).toMatchObject({
      isDone: false,
      pageStatus: 'SplitRequired',
      splitCursor: expect.any(String),
    });
  });

  it('returns the recovery envelope to a new device of its Product Account only', async () => {
    expect.assertions(3);

    const { asUser, t } = await connectAppleDevice();
    // Another installation of the account holds no keys yet; the Recovery Key opens the envelope there.
    const added = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-002',
      platform: 'macos',
    });
    const asOther = t.withIdentity(otherAppleIdentity);
    const outsider = await connectTrusted(t, asOther, {
      deviceIdentifier: 'device-003',
      platform: 'ios',
    });
    const read = (
      caller: typeof asUser,
      trustedDeviceId: Id<'trustedDevices'>,
    ) =>
      caller.query(api.productSync.getEncryptedPayloadForTrustedDevice, {
        payloadIdentifier: 'product-account-recovery-v1',
        trustedDeviceId,
      });

    await expect(read(asUser, added.trustedDeviceId)).resolves.toMatchObject({
      encryptedPayload: recoveryEnvelope,
    });
    await expect(read(asOther, outsider.trustedDeviceId)).resolves.toBeNull();
    await expect(read(asOther, added.trustedDeviceId)).rejects.toThrow(
      'Trusted device required',
    );
  });

  it('gets an encrypted payload by opaque payload identifier', async () => {
    expect.assertions(2);

    const { asUser, connect } = await connectAppleDevice();

    const stored = await putPayload(
      asUser,
      connect.trustedDeviceId,
      'payload-001',
    );
    const found = await asUser.query(
      api.productSync.getEncryptedPayloadForTrustedDevice,
      {
        payloadIdentifier: 'payload-001',
        trustedDeviceId: connect.trustedDeviceId,
      },
    );
    const missing = await asUser.query(
      api.productSync.getEncryptedPayloadForTrustedDevice,
      {
        payloadIdentifier: 'missing-payload',
        trustedDeviceId: connect.trustedDeviceId,
      },
    );

    expect(found).toStrictEqual(stored);
    expect(missing).toBeNull();
  });

  it('does not expose encrypted payloads across Product Accounts', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const asOtherUser = t.withIdentity(otherAppleIdentity);
    const connect = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    const otherConnect = await connectTrusted(t, asOtherUser, {
      deviceIdentifier: 'device-002',
      platform: 'ios',
    });
    await initializeProductSync(asUser, connect);
    await putPayload(asUser, connect.trustedDeviceId, 'payload-001');

    await expect(
      asOtherUser.query(api.productSync.getEncryptedPayloadForTrustedDevice, {
        payloadIdentifier: 'payload-001',
        trustedDeviceId: otherConnect.trustedDeviceId,
      }),
    ).resolves.toBeNull();
    await expect(
      asOtherUser.query(api.productSync.listEncryptedPayloadsForTrustedDevice, {
        paginationOpts: firstPage,
        trustedDeviceId: otherConnect.trustedDeviceId,
      }),
    ).resolves.toMatchObject({
      isDone: true,
      page: [],
    });
  });

  it('reads only the named encrypted payloads of the caller, at most 100 at once', async () => {
    expect.assertions(3);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const asOtherUser = t.withIdentity(otherAppleIdentity);
    const connect = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    const otherConnect = await connectTrusted(t, asOtherUser, {
      deviceIdentifier: 'device-002',
      platform: 'ios',
    });
    await initializeProductSync(asUser, connect);
    await initializeProductSync(asOtherUser, otherConnect);
    await putPayload(asUser, connect.trustedDeviceId, 'payload-001');
    await putPayload(asUser, connect.trustedDeviceId, 'payload-002');
    await putPayload(asOtherUser, otherConnect.trustedDeviceId, 'payload-003');
    const read = async (payloadIdentifiers: string[]) =>
      asUser.query(api.productSync.getEncryptedPayloadsForTrustedDevice, {
        payloadIdentifiers,
        trustedDeviceId: connect.trustedDeviceId,
      });

    await expect(read(['payload-002', 'payload-003'])).resolves.toMatchObject([
      { payloadIdentifier: 'payload-002' },
    ]);
    const names = Array.from({ length: 101 }, (_, index) => `payload-${index}`);
    await expect(read(names.slice(1))).resolves.toStrictEqual([]);
    await expect(read(names)).rejects.toThrow('too many identifiers');
  });

  it('rejects encrypted payload reads from a device after its access is removed', async () => {
    expect.assertions(3);

    const { asUser, connect } = await connectAppleDevice();
    await putPayload(asUser, connect.trustedDeviceId, 'payload-001');
    await asUser.mutation(api.productAccount.unregisterTrustedDevice, {
      deviceIdentifier: 'device-001',
      trustedDeviceId: connect.trustedDeviceId,
    });

    await expect(
      asUser.query(api.productSync.getEncryptedPayloadForTrustedDevice, {
        payloadIdentifier: 'payload-001',
        trustedDeviceId: connect.trustedDeviceId,
      }),
    ).rejects.toThrow('Trusted device required');
    await expect(
      asUser.query(api.productSync.getEncryptedPayloadsForTrustedDevice, {
        payloadIdentifiers: ['payload-001'],
        trustedDeviceId: connect.trustedDeviceId,
      }),
    ).rejects.toThrow('Trusted device required');
    await expect(
      asUser.query(api.productSync.listEncryptedPayloadsForTrustedDevice, {
        paginationOpts: firstPage,
        trustedDeviceId: connect.trustedDeviceId,
      }),
    ).rejects.toThrow('Trusted device required');
  });

  it('requires the device credential to read named encrypted payloads', async () => {
    expect.assertions(3);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const connect = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
      supportsDeviceCredentials: true,
    });
    const read = async (trustedDeviceCredential?: string) =>
      asUser.query(api.productSync.getEncryptedPayloadsForTrustedDevice, {
        payloadIdentifiers: ['payload-001'],
        trustedDeviceCredential,
        trustedDeviceId: connect.trustedDeviceId,
      });

    // The first use of the credential makes it required.
    await expect(
      asUser.fetch('/product-sync/recovery-material', {
        body: JSON.stringify({
          encryptedPayload,
          recoveryVerifier,
          trustedDeviceCredential: connect.trustedDeviceCredential,
          trustedDeviceId: connect.trustedDeviceId,
        }),
        headers: {
          authorization: `Bearer ${appleIdentityToken(Math.floor(Date.now() / 1000))}`,
          'content-type': 'application/json',
        },
        method: 'POST',
      }),
    ).resolves.toMatchObject({ status: 200 });
    await expect(read()).rejects.toMatchObject({
      data: { code: 'TRUSTED_DEVICE_RECONNECT_REQUIRED' },
    });
    await expect(read(connect.trustedDeviceCredential)).resolves.toStrictEqual(
      [],
    );
  });

  it('rejects encrypted payload reads and writes using another Product Account device', async () => {
    expect.assertions(3);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const asOtherUser = t.withIdentity(otherAppleIdentity);
    const connect = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    const otherConnect = await connectTrusted(t, asOtherUser, {
      deviceIdentifier: 'device-002',
      platform: 'ios',
    });
    await initializeProductSync(asUser, connect);
    await putPayload(asUser, connect.trustedDeviceId, 'payload-001');

    await expect(
      asUser.query(api.productSync.getEncryptedPayloadForTrustedDevice, {
        payloadIdentifier: 'payload-001',
        trustedDeviceId: otherConnect.trustedDeviceId,
      }),
    ).rejects.toThrow('Trusted device required');
    await expect(
      asUser.query(api.productSync.listEncryptedPayloadsForTrustedDevice, {
        paginationOpts: firstPage,
        trustedDeviceId: otherConnect.trustedDeviceId,
      }),
    ).rejects.toThrow('Trusted device required');
    await expect(
      asUser.mutation(api.productSync.putEncryptedPayloadIfUnchanged, {
        encryptedPayload,
        expectedUpdatedAt: undefined,
        payloadIdentifier: 'payload-001',
        trustedDeviceId: otherConnect.trustedDeviceId,
      }),
    ).rejects.toThrow('Trusted device required');
  });

  it('rejects Product Sync access before the Product Account exists', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const trustedDeviceId = await t.run(async (ctx) => {
      const now = Date.now();
      const productAccountId = await ctx.db.insert('productAccounts', {
        createdAt: now,
        lastSeenAt: now,
        tokenIdentifier: otherAppleIdentity.tokenIdentifier,
      });
      return ctx.db.insert('trustedDevices', {
        deviceIdentifier: 'device-001',
        lastSeenAt: now,
        platform: 'ios',
        productAccountId,
        registeredAt: now,
      });
    });

    await expect(
      t
        .withIdentity(appleIdentity)
        .query(api.productSync.listEncryptedPayloadsForTrustedDevice, {
          paginationOpts: firstPage,
          trustedDeviceId,
        }),
    ).rejects.toThrow('Product Account required');
  });
});

describe('productSync initialization', () => {
  const googleIdentity = {
    issuer: 'https://accounts.google.com',
    subject: 'google-user-001',
    tokenIdentifier: 'https://accounts.google.com|google-user-001',
  };

  async function connectDevice(
    t: ReturnType<typeof convexTest>,
    asUser: ReturnType<ReturnType<typeof convexTest>['withIdentity']>,
    deviceIdentifier: string,
  ) {
    const connection = await connectTrusted(t, asUser, {
      deviceIdentifier,
      platform: 'ios',
      supportsDeviceCredentials: true,
    });
    return {
      connection,
      proof: {
        trustedDeviceCredential: connection.trustedDeviceCredential,
        trustedDeviceId: connection.trustedDeviceId as Id<'trustedDevices'>,
      },
    };
  }

  /* oxlint-disable vitest/max-expects -- Each binding journey proves a key is bound once and never replaced. */
  it('creates key material once, binding only the winning device key, and lets only that device retry', async () => {
    expect.hasAssertions();

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(googleIdentity);
    const first = await connectDevice(t, asUser, 'installation-001');
    const second = await connectDevice(t, asUser, 'installation-002');
    const firstKey = deviceEncryptionPublicKey('installation-001');
    const listedKeys = async () => {
      const listed = await asUser.query(
        api.productAccount.listTrustedDevices,
        first.proof,
      );
      return Object.fromEntries(
        listed.map(({ deviceEncryptionPublicKey: key, id }) => [id, key]),
      );
    };
    const secondKey = deviceEncryptionPublicKey('installation-002');
    expect(first.connection).toMatchObject({
      productSyncMaterialInitialized: false,
    });
    // Signing in binds nothing.
    await expect(listedKeys()).resolves.toStrictEqual({
      [first.proof.trustedDeviceId]: undefined,
      [second.proof.trustedDeviceId]: secondKey,
    });

    await expect(
      asUser.mutation(api.productSync.initialize, {
        deviceEncryptionPublicKey: firstKey,
        recoveryVerifier,
        ...first.proof,
        encryptedPayload: recoveryEnvelope,
      }),
    ).resolves.toStrictEqual({ initialized: true });
    // A lost response retries with the same envelope and key; another key is never bound over it.
    await expect(
      asUser.mutation(api.productSync.initialize, {
        deviceEncryptionPublicKey: firstKey,
        recoveryVerifier,
        ...first.proof,
        encryptedPayload: recoveryEnvelope,
      }),
    ).resolves.toStrictEqual({ initialized: true });
    await expect(
      asUser.mutation(api.productSync.initialize, {
        deviceEncryptionPublicKey: deviceEncryptionPublicKey('substitute'),
        recoveryVerifier,
        ...first.proof,
        encryptedPayload: recoveryEnvelope,
      }),
    ).rejects.toMatchObject({ data: { code: 'DEVICE_ENCRYPTION_KEY_BOUND' } });
    // Another device's material is refused and binds nothing.
    await expect(
      asUser.mutation(api.productSync.initialize, {
        deviceEncryptionPublicKey: secondKey,
        recoveryVerifier,
        ...second.proof,
        encryptedPayload: { ...recoveryEnvelope, ciphertextBase64: 'b3RoZXI' },
      }),
    ).resolves.toStrictEqual({ initialized: false });
    // A later sign-in keeps the bound key.
    await asUser.mutation(api.productAccount.connect, {
      deviceIdentifier: 'installation-001',
      platform: 'ios',
      supportsDeviceCredentials: true,
      trustedDeviceCredential: first.proof.trustedDeviceCredential,
    });
    await expect(listedKeys()).resolves.toStrictEqual({
      [first.proof.trustedDeviceId]: firstKey,
      [second.proof.trustedDeviceId]: secondKey,
    });
  });

  it('compares a Recovery Key with the current verifier, whatever the envelope holds', async () => {
    expect.assertions(4);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(googleIdentity);
    const { proof } = await connectDevice(t, asUser, 'installation-001');
    const replaced = (verifier: string) =>
      asUser.query(api.productSync.isRecoveryKeyReplaced, {
        ...proof,
        recoveryVerifier: verifier,
      });

    // An account without a verifier cannot vouch for a replacement.
    await expect(replaced(recoveryVerifier)).resolves.toBe(false);
    await asUser.mutation(api.productSync.initialize, {
      deviceEncryptionPublicKey: deviceEncryptionPublicKey('installation-001'),
      recoveryVerifier,
      ...proof,
      encryptedPayload: recoveryEnvelope,
    });
    await expect(replaced(recoveryVerifier)).resolves.toBe(false);
    await expect(replaced(replacementRecoveryVerifier)).resolves.toBe(true);
    await t.run(async (ctx) => {
      for await (const { _id } of ctx.db.query(
        'encryptedProductSyncPayloads',
      )) {
        await ctx.db.patch('encryptedProductSyncPayloads', _id, {
          encryptedPayload: { ...recoveryEnvelope, tagBase64: 'ZGFtYWdlZA==' },
        });
      }
    });
    await expect(replaced(recoveryVerifier)).resolves.toBe(false);
  });

  it('answers for a Recovery Key only to a Trusted Device of its account', async () => {
    expect.assertions(4);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(googleIdentity);
    const { proof } = await connectDevice(t, asUser, 'installation-001');
    const asOther = t.withIdentity(appleIdentity);
    await connectDevice(t, asOther, 'installation-002');
    const args = { ...proof, recoveryVerifier };

    await expect(
      t.query(api.productSync.isRecoveryKeyReplaced, args),
    ).rejects.toThrow('Authentication required');
    await expect(
      asOther.query(api.productSync.isRecoveryKeyReplaced, args),
    ).rejects.toThrow('Trusted device required');
    await expect(
      asUser.query(api.productSync.isRecoveryKeyReplaced, {
        ...args,
        trustedDeviceCredential: 'f'.repeat(64),
      }),
    ).rejects.toMatchObject({
      data: { code: 'TRUSTED_DEVICE_RECONNECT_REQUIRED' },
    });
    await expect(
      asUser.query(api.productSync.isRecoveryKeyReplaced, {
        ...args,
        recoveryVerifier: 'not a verifier',
      }),
    ).rejects.toThrow('Recovery Key verifier is invalid');
  });

  it('answers for a Recovery Key neither to a removed device nor to one without a credential', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(googleIdentity);
    const { connection, proof } = await connectDevice(
      t,
      asUser,
      'installation-001',
    );
    const { productAccountId } = connection;
    const { trustedDeviceId } = proof;
    // The shared device check still accepts the ID alone on an account from before credentials.
    await t.run(async (ctx) => {
      await ctx.db.patch('trustedDevices', trustedDeviceId, {
        credentialDigest: undefined,
      });
      await ctx.db.patch('productAccounts', productAccountId, {
        deviceCredentialEnforcementActivatedAt: undefined,
      });
    });
    await expect(
      asUser.query(api.productSync.isRecoveryKeyReplaced, {
        recoveryVerifier,
        trustedDeviceId,
      }),
    ).rejects.toMatchObject({
      data: { code: 'TRUSTED_DEVICE_RECONNECT_REQUIRED' },
    });

    await t.run(async (ctx) => {
      await ctx.db.insert('revokedTrustedDevices', {
        deviceIdentifier: 'installation-001',
        productAccountId,
        productSyncKeyEpoch: 1,
        revokedAt: Date.now(),
        trustedDeviceId,
      });
      await ctx.db.delete('trustedDevices', trustedDeviceId);
    });
    await expect(
      asUser.query(api.productSync.isRecoveryKeyReplaced, {
        ...proof,
        recoveryVerifier,
      }),
    ).rejects.toMatchObject({ data: { code: 'TRUSTED_DEVICE_REVOKED' } });
  });

  it('binds a missing device key only with the current Recovery Key and never replaces one', async () => {
    expect.hasAssertions();

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(googleIdentity);
    const first = await connectDevice(t, asUser, 'installation-001');
    await asUser.mutation(api.productSync.initialize, {
      deviceEncryptionPublicKey: deviceEncryptionPublicKey('installation-001'),
      recoveryVerifier,
      ...first.proof,
      encryptedPayload: recoveryEnvelope,
    });
    // A Trusted Device that never bound a key, such as one whose key was lost.
    const unbound = await connectDevice(t, asUser, 'installation-002');
    await t.run(async (ctx) => {
      await ctx.db.patch('trustedDevices', unbound.proof.trustedDeviceId, {
        deviceEncryptionPublicKey: undefined,
        productSyncKeyEpoch: undefined,
      });
    });
    const newKey = deviceEncryptionPublicKey('installation-002-renewed');
    const bind = (
      proof: typeof first.proof,
      recoveryProof: string,
      key = newKey,
    ) =>
      asUser.mutation(api.productSync.bindDeviceEncryptionKey, {
        ...proof,
        deviceEncryptionPublicKey: key,
        recoveryProof,
      });
    const stored = async () =>
      t.run(async (ctx) =>
        ctx.db.get('trustedDevices', unbound.proof.trustedDeviceId),
      );

    await expect(
      bind(unbound.proof, replacementRecoveryProof),
    ).resolves.toStrictEqual({
      bound: false,
    });
    await expect(stored()).resolves.not.toHaveProperty(
      'deviceEncryptionPublicKey',
    );
    await expect(bind(unbound.proof, recoveryProof)).resolves.toStrictEqual({
      bound: true,
    });
    // It opened the current recovery envelope, so it holds the current epoch.
    await expect(stored()).resolves.toMatchObject({
      deviceEncryptionPublicKey: newKey,
      productSyncKeyEpoch: 1,
    });
    // A retry after a lost reply is idempotent; another key is never bound over it.
    await expect(bind(unbound.proof, recoveryProof)).resolves.toStrictEqual({
      bound: true,
    });
    await expect(
      bind(unbound.proof, recoveryProof, deviceEncryptionPublicKey('other')),
    ).rejects.toMatchObject({ data: { code: 'DEVICE_ENCRYPTION_KEY_BOUND' } });
    await expect(bind(first.proof, recoveryProof)).rejects.toMatchObject({
      data: { code: 'DEVICE_ENCRYPTION_KEY_BOUND' },
    });
    await expect(stored()).resolves.toMatchObject({
      deviceEncryptionPublicKey: newKey,
    });
  });

  /* oxlint-enable vitest/max-expects */

  it('shares the winning recovery envelope with later devices but keeps it out of record writes', async () => {
    expect.assertions(3);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(googleIdentity);
    const first = await connectDevice(t, asUser, 'installation-001');
    await asUser.mutation(api.productSync.initialize, {
      deviceEncryptionPublicKey: deviceEncryptionPublicKey(
        'initializing-device',
      ),
      recoveryVerifier,
      ...first.proof,
      encryptedPayload: recoveryEnvelope,
    });
    const second = await connectDevice(t, asUser, 'installation-002');
    expect(second.connection).toMatchObject({
      productSyncMaterialInitialized: true,
    });
    await expect(
      asUser.query(api.productSync.getEncryptedPayloadForTrustedDevice, {
        ...second.proof,
        payloadIdentifier: 'product-account-recovery-v1',
      }),
    ).resolves.toMatchObject({ encryptedPayload: recoveryEnvelope });
    // The recovery envelope stays reserved from ordinary record writes.
    await expect(
      asUser.mutation(api.productSync.putEncryptedPayloadIfUnchanged, {
        ...second.proof,
        encryptedPayload: recoveryEnvelope,
        payloadIdentifier: 'product-account-recovery-v1',
      }),
    ).rejects.toThrow('Recovery material requires recent authentication');
  });

  it('marks an existing recovery envelope initialized without replacing it', async () => {
    expect.assertions(3);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(googleIdentity);
    const device = await connectDevice(t, asUser, 'installation-001');
    await t.run(async (ctx) => {
      await ctx.db.insert('encryptedProductSyncPayloads', {
        encryptedPayload: recoveryEnvelope,
        payloadIdentifier: 'product-account-recovery-v1',
        productAccountId: device.connection.productAccountId,
        trustedDeviceId: device.connection.trustedDeviceId,
        updatedAt: 1,
        writtenAt: 1,
      });
    });

    await expect(
      asUser.mutation(api.productSync.initialize, {
        deviceEncryptionPublicKey: deviceEncryptionPublicKey(
          'initializing-device',
        ),
        recoveryVerifier,
        ...device.proof,
        encryptedPayload: recoveryEnvelope,
      }),
    ).resolves.toStrictEqual({ initialized: true });
    await expect(
      asUser.query(api.productSync.getEncryptedPayloadForTrustedDevice, {
        ...device.proof,
        payloadIdentifier: 'product-account-recovery-v1',
      }),
    ).resolves.toMatchObject({
      encryptedPayload: recoveryEnvelope,
      updatedAt: 1,
    });
    await expect(
      t.run(async (ctx) =>
        ctx.db.get('productAccounts', device.connection.productAccountId),
      ),
    ).resolves.toMatchObject({
      productSyncMaterialInitializedAt: expect.any(Number),
    });
  });

  it('rejects record writes until a recovery envelope is published', async () => {
    expect.assertions(4);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(googleIdentity);
    const device = await connectDevice(t, asUser, 'installation-001');

    await expect(
      asUser.mutation(api.productSync.putEncryptedPayloadIfUnchanged, {
        ...device.proof,
        encryptedPayload,
        payloadIdentifier: 'mailbox.prototype',
      }),
    ).rejects.toThrow('Product Sync is not initialized');
    await expect(
      asUser.mutation(api.productSync.putEncryptedPayloadsAtomically, {
        ...device.proof,
        checks: [],
        deletes: [],
        writes: [{ encryptedPayload, payloadIdentifier: 'mailbox.prototype' }],
      }),
    ).rejects.toThrow('Product Sync is not initialized');
    // The refused writes leave the account free to publish its first envelope.
    await expect(
      asUser.mutation(api.productSync.initialize, {
        deviceEncryptionPublicKey: deviceEncryptionPublicKey(
          'initializing-device',
        ),
        recoveryVerifier,
        ...device.proof,
        encryptedPayload: recoveryEnvelope,
      }),
    ).resolves.toStrictEqual({ initialized: true });
    await expect(
      asUser.mutation(api.productSync.putEncryptedPayloadIfUnchanged, {
        ...device.proof,
        encryptedPayload,
        payloadIdentifier: 'mailbox.prototype',
      }),
    ).resolves.toMatchObject({ payloadIdentifier: 'mailbox.prototype' });
  });

  it.each([
    ['an initialized marker', { productSyncMaterialInitializedAt: 1 }, []],
    ['records under earlier keys', {}, ['mailbox.prototype']],
  ])(
    'never silently replaces key material for an account left with %s but no recovery envelope',
    async (_name, accountPatch, recordIdentifiers) => {
      expect.assertions(3);

      const { asUser, connect, t } = await connectAppleDevice({
        initialized: false,
      });
      const proof = { trustedDeviceId: connect.trustedDeviceId };
      // Seeds the stuck state that earlier backends allowed.
      await t.run(async (ctx) => {
        await ctx.db.patch(
          'productAccounts',
          connect.productAccountId,
          accountPatch,
        );
        for (const payloadIdentifier of recordIdentifiers) {
          await ctx.db.insert('encryptedProductSyncPayloads', {
            encryptedPayload,
            payloadIdentifier,
            productAccountId: connect.productAccountId,
            trustedDeviceId: connect.trustedDeviceId,
            updatedAt: 1,
            writtenAt: 1,
          });
        }
      });

      await expect(
        asUser.mutation(api.productSync.initialize, {
          deviceEncryptionPublicKey: deviceEncryptionPublicKey(
            'initializing-device',
          ),
          recoveryVerifier,
          ...proof,
          encryptedPayload: recoveryEnvelope,
        }),
      ).resolves.toStrictEqual({ initialized: false });
      const legacyPublication = await asUser.fetch(
        '/product-sync/recovery-material',
        {
          body: JSON.stringify({
            ...proof,
            encryptedPayload: recoveryEnvelope,
            recoveryVerifier,
          }),
          headers: {
            authorization: `Bearer ${appleIdentityToken(Math.floor(Date.now() / 1000))}`,
            'content-type': 'application/json',
          },
          method: 'POST',
        },
      );
      expect(legacyPublication.status).toBe(409);
      await expect(
        asUser.query(api.productSync.getEncryptedPayloadForTrustedDevice, {
          ...proof,
          payloadIdentifier: 'product-account-recovery-v1',
        }),
      ).resolves.toBeNull();
    },
  );

  it('initializes only the Product Account of the presenting Trusted Device', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const owner = await connectDevice(
      t,
      t.withIdentity(googleIdentity),
      'installation-001',
    );
    const asOther = t.withIdentity(otherAppleIdentity);
    await connectDevice(t, asOther, 'installation-002');

    await expect(
      asOther.mutation(api.productSync.initialize, {
        deviceEncryptionPublicKey: deviceEncryptionPublicKey(
          'initializing-device',
        ),
        recoveryVerifier,
        ...owner.proof,
        encryptedPayload: recoveryEnvelope,
      }),
    ).rejects.toThrow('Trusted device required');
    await expect(
      t.withIdentity(googleIdentity).mutation(api.productSync.initialize, {
        deviceEncryptionPublicKey: deviceEncryptionPublicKey(
          'initializing-device',
        ),
        recoveryVerifier,
        trustedDeviceId: owner.proof.trustedDeviceId,
        encryptedPayload: recoveryEnvelope,
      }),
    ).rejects.toThrow('Reconnect this Trusted Device to continue.');
  });
});

describe('productSync Mail Profile capability fence', () => {
  /* oxlint-disable vitest/max-expects -- Each journey proves one side of the fence end to end. */
  const upgradeRequired = {
    data: { code: mailProfilesUpgradeRequiredErrorCode },
  };
  const capability = { mailProfileCapability: mailProfileCapabilityVersion };
  // A second Trusted Device of the account, running a client that may predate Mail Profiles.
  async function withSecondDevice() {
    const first = await connectAppleDevice();
    const second = await connectTrusted(first.t, first.asUser, {
      deviceIdentifier: 'device-002',
      platform: 'macos',
    });
    const writeProfile = (
      trustedDeviceId: Id<'trustedDevices'>,
      payloadIdentifier: string,
      presented: Readonly<{ mailProfileCapability?: number }> = capability,
    ) =>
      first.asUser.mutation(api.productSync.putEncryptedPayloadsAtomically, {
        ...presented,
        checks: [],
        deletes: [],
        trustedDeviceId,
        writes: [{ encryptedPayload, payloadIdentifier }],
      });
    const declare = (trustedDeviceId: Id<'trustedDevices'>) =>
      first.asUser.mutation(api.productSync.declareMailProfileCapability, {
        capabilityVersion: mailProfileCapabilityVersion,
        trustedDeviceId,
      });
    return { ...first, second, writeProfile, declare };
  }

  it('keeps the first Mail Profile record out until every Trusted Device declared the capability', async () => {
    expect.hasAssertions();
    const { asUser, connect, second, writeProfile, declare } =
      await withSecondDevice();

    await expect(declare(connect.trustedDeviceId)).resolves.toStrictEqual({
      fenced: true,
    });
    await expect(
      writeProfile(connect.trustedDeviceId, 'profile.work'),
    ).rejects.toMatchObject(upgradeRequired);
    // A capable writer still needs the capability itself, and a single write never carries one.
    await declare(second.trustedDeviceId);
    await expect(
      writeProfile(connect.trustedDeviceId, 'profile.work', {}),
    ).rejects.toMatchObject(upgradeRequired);
    await expect(
      asUser.mutation(api.productSync.putEncryptedPayloadIfUnchanged, {
        ...capability,
        encryptedPayload,
        payloadIdentifier: 'mailbox-profile.gmail',
        trustedDeviceId: connect.trustedDeviceId,
      }),
    ).rejects.toThrow('Mail Profile records require an atomic write');
    // Until then the older client kept syncing; nothing was stored.
    await expect(
      asUser.query(api.productSync.listEncryptedPayloadsForTrustedDevice, {
        payloadIdentifierPrefix: 'profile.',
        paginationOpts: firstPage,
        trustedDeviceId: second.trustedDeviceId,
      }),
    ).resolves.toMatchObject({ page: [] });

    await expect(declare(connect.trustedDeviceId)).resolves.toStrictEqual({
      fenced: false,
    });
    await expect(
      writeProfile(connect.trustedDeviceId, 'profile.work'),
    ).resolves.toMatchObject({ committed: true });
  });

  it.each(['profile.work', 'mailbox-profile.gmail'])(
    'fences pre-existing %s before any capable device declares',
    async (payloadIdentifier) => {
      expect.hasAssertions();
      const { t, asUser, connect, second, declare } = await withSecondDevice();
      // Records an earlier release wrote without enabling the fence.
      await t.run(async (ctx) => {
        await ctx.db.insert('encryptedProductSyncPayloads', {
          encryptedPayload,
          payloadIdentifier,
          productAccountId: connect.productAccountId,
          trustedDeviceId: connect.trustedDeviceId,
          updatedAt: 1,
          writtenAt: 1,
        });
      });
      const olderList = () =>
        asUser.query(api.productSync.listEncryptedPayloadsForTrustedDevice, {
          paginationOpts: firstPage,
          trustedDeviceId: second.trustedDeviceId,
        });

      await expect(olderList()).rejects.toMatchObject(upgradeRequired);
      await expect(
        putPayload(asUser, second.trustedDeviceId, 'mailbox.gmail'),
      ).rejects.toMatchObject(upgradeRequired);
      await expect(declare(connect.trustedDeviceId)).resolves.toStrictEqual({
        fenced: false,
      });
      await expect(olderList()).rejects.toMatchObject(upgradeRequired);
    },
  );

  it('reads a bounded Trusted Device roster before the first Mail Profile record', async () => {
    expect.hasAssertions();
    const { t, connect, writeProfile, declare } = await withSecondDevice();
    // An oversized roster that earlier backends could leave behind.
    await t.run(async (ctx) => {
      // With the two connected devices, one more than the 100 a Product Account may hold.
      for (let index = 0; index < 100; index += 1) {
        await ctx.db.insert('trustedDevices', {
          deviceIdentifier: `roster-${index}`,
          lastSeenAt: 1,
          mailProfileCapabilityVersion,
          platform: 'ios',
          productAccountId: connect.productAccountId,
          registeredAt: 1,
        });
      }
    });

    await expect(declare(connect.trustedDeviceId)).rejects.toThrow(
      'Trusted Device limit exceeded',
    );
    await expect(
      writeProfile(connect.trustedDeviceId, 'profile.work'),
    ).rejects.toThrow('Trusted Device limit exceeded');
  });

  it('refuses every Product Sync payload call without the capability once the account holds Mail Profile records', async () => {
    expect.hasAssertions();
    const { t, asUser, connect, second, writeProfile, declare } =
      await withSecondDevice();
    await declare(connect.trustedDeviceId);
    await declare(second.trustedDeviceId);
    await writeProfile(connect.trustedDeviceId, 'profile.work');
    // A device that joins later, or returns with an older client, presents no capability.
    const joined = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-003',
      platform: 'ios',
    });
    const proof = { trustedDeviceId: joined.trustedDeviceId };

    await expect(
      asUser.query(api.productSync.listEncryptedPayloadsForTrustedDevice, {
        ...proof,
        paginationOpts: firstPage,
      }),
    ).rejects.toMatchObject(upgradeRequired);
    await expect(
      asUser.query(api.productSync.getEncryptedPayloadForTrustedDevice, {
        ...proof,
        payloadIdentifier: 'profile.work',
      }),
    ).rejects.toMatchObject(upgradeRequired);
    await expect(
      asUser.query(api.productSync.getEncryptedPayloadsForTrustedDevice, {
        ...proof,
        payloadIdentifiers: ['profile.work'],
      }),
    ).rejects.toMatchObject(upgradeRequired);
    await expect(
      putPayload(asUser, second.trustedDeviceId, 'mailbox.gmail'),
    ).rejects.toMatchObject(upgradeRequired);
    await expect(
      writeProfile(second.trustedDeviceId, 'profile.home', {}),
    ).rejects.toMatchObject(upgradeRequired);
    await expect(
      asUser.query(api.productSync.listEncryptedPayloadsForTrustedDevice, {
        ...proof,
        mailProfileCapability: 0,
        paginationOpts: firstPage,
      }),
    ).rejects.toMatchObject(upgradeRequired);
    await expect(
      asUser.mutation(api.productSync.declareMailProfileCapability, {
        ...proof,
        capabilityVersion: 0,
      }),
    ).rejects.toMatchObject(upgradeRequired);

    // Upgraded clients keep reading, and undoing a move needs no other device to upgrade first.
    await expect(
      asUser.query(api.productSync.listEncryptedPayloadsForTrustedDevice, {
        ...proof,
        ...capability,
        payloadIdentifierPrefix: 'profile.',
        paginationOpts: firstPage,
      }),
    ).resolves.toMatchObject({ page: [{ payloadIdentifier: 'profile.work' }] });
    await expect(
      writeProfile(connect.trustedDeviceId, 'mailbox-profile.gmail'),
    ).resolves.toMatchObject({ committed: true });
  });
});
