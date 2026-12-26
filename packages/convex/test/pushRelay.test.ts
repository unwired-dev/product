/// <reference types="vite/client" />

import { createHash, createHmac, generateKeyPairSync, sign } from 'node:crypto';

import type { TestConvexForDataModel } from 'convex-test';

import { convexTest } from 'convex-test';
import * as Option from 'effect/Option';
import * as Schema from 'effect/Schema';

import type { DataModel, Doc, Id } from '../convex/_generated/dataModel.js';

import { api, internal } from '../convex/_generated/api.js';
import { decodeGmailPushEnvelope } from '../convex/gmailPushPayload.js';
import { opaqueGmailConnectionId } from '../convex/gmailRouting.js';
import schema from '../convex/schema.js';
import { apnsToken, connectTrusted } from './devices.js';

const parseJson = Schema.decodeSync(Schema.fromJsonString(Schema.Unknown));

type ObservedApnsRequest = Readonly<{
  authority: string;
  headers: Record<string, unknown>;
  payload: string;
}>;

const apnsMock = vi.hoisted(() => ({
  closedRequests: 0,
  connections: [] as string[],
  requests: [] as ObservedApnsRequest[],
  responseBody: '',
  sessions: [] as Array<{
    listenerCount: (eventName: string | symbol) => number;
  }>,
  status: 200,
  statusByToken: {} as Record<string, number>,
  stallResponseBody: false,
}));

// oxlint-disable-next-line vitest/prefer-import-in-mock -- A partial HTTP/2 transport fake intentionally cannot satisfy the full Node module type.
vi.mock('node:http2', async () => {
  const { EventEmitter } = await import('node:events');

  return {
    connect: (authority: URL | string) => {
      apnsMock.connections.push(String(authority));
      // oxlint-disable-next-line unicorn/prefer-event-target -- the production client is an EventEmitter.
      const session = Object.assign(new EventEmitter(), {
        close() {
          return undefined;
        },
        request: (headers: Record<string, unknown>) => {
          // oxlint-disable-next-line unicorn/prefer-event-target -- node:events.once requires EventEmitter semantics.
          const request = Object.assign(new EventEmitter(), {
            end(payload: string) {
              apnsMock.requests.push({
                authority: String(authority),
                headers,
                payload,
              });
              queueMicrotask(() => {
                const token = String(headers[':path']).split('/').at(-1) ?? '';
                request.emit('response', {
                  ':status': apnsMock.statusByToken[token] ?? apnsMock.status,
                });
                setTimeout(() => {
                  if (apnsMock.stallResponseBody) {
                    return;
                  }
                  if (apnsMock.responseBody.length > 0) {
                    request.emit('data', apnsMock.responseBody);
                  }
                  request.emit('end');
                }, 0);
              });
            },
            close() {
              apnsMock.closedRequests += 1;
              return undefined;
            },
            setEncoding(_encoding: string) {
              return undefined;
            },
          });
          return request;
        },
      });
      apnsMock.sessions.push(session);
      return session;
    },
  };
});

const modules = import.meta.glob('../convex/**/*.ts');

const appleIdentity = {
  issuer: 'https://appleid.apple.com',
  subject: 'apple-user-001',
  tokenIdentifier: 'https://appleid.apple.com|apple-user-001',
};

const {
  privateKey: googleIdentityPrivateKey,
  publicKey: googleIdentityPublicKey,
} = generateKeyPairSync('rsa', { modulusLength: 2048 });
const apnsPrivateKeyPem = generateKeyPairSync('ec', { namedCurve: 'P-256' })
  .privateKey.export({ format: 'pem', type: 'pkcs8' })
  .toString();
const googleIdentitySigningKey = {
  ...googleIdentityPublicKey.export({ format: 'jwk' }),
  alg: 'RS256',
  kid: 'google-test-key',
  use: 'sig',
};

function createGoogleIdentityToken(
  emailAddress: string,
  providerAccountIdentifier: string,
  overrides: Readonly<{
    claims?: Readonly<Record<string, unknown>>;
    keyId?: string;
  }> = {},
): string {
  const header = Buffer.from(
    JSON.stringify({
      alg: 'RS256',
      kid: overrides.keyId ?? 'google-test-key',
      typ: 'JWT',
    }),
  ).toString('base64url');
  const claims = Buffer.from(
    JSON.stringify({
      aud: 'gmail-client-id',
      email: emailAddress,
      email_verified: true,
      exp: 4_102_444_800,
      iss: 'https://accounts.google.com',
      sub: providerAccountIdentifier,
      ...overrides.claims,
    }),
  ).toString('base64url');
  const signingInput = `${header}.${claims}`;
  const signature = sign(
    'RSA-SHA256',
    Buffer.from(signingInput),
    googleIdentityPrivateKey,
  );
  return `${signingInput}.${signature.toString('base64url')}`;
}

const busyIdentityToken = createGoogleIdentityToken(
  'busy@example.com',
  'gmail-user-001',
);
const matchingIdentityToken = createGoogleIdentityToken(
  'matching@example.com',
  'gmail-user-001',
);
const matchingVictimEmailIdentityToken = createGoogleIdentityToken(
  'victim@example.com',
  'gmail-attacker',
);
const matchingVictimSubjectIdentityToken = createGoogleIdentityToken(
  'attacker@example.com',
  'client-asserted-id',
);

// Convex's default runtime exposes process.env as a get-only Proxy that cannot be
// enumerated or copied; Node's process.env can be both.
async function withDefaultRuntimeEnvironment<T>(
  run: () => Promise<T>,
): Promise<T> {
  // oxlint-disable-next-line node/no-process-env -- Emulates the default runtime's environment.
  const environment = process.env;
  // oxlint-disable-next-line node/no-process-env -- Emulates the default runtime's environment.
  process.env = new Proxy(
    {},
    {
      get: (_target, name) =>
        typeof name === 'string' ? environment[name] : undefined,
    },
  );
  try {
    return await run();
  } finally {
    // oxlint-disable-next-line node/no-process-env -- Restores Node's environment.
    process.env = environment;
  }
}

vi.stubEnv('GMAIL_OAUTH_CLIENT_ID', 'gmail-client-id');
vi.stubEnv('GMAIL_ROUTING_KEY', 'gmail-routing-test-key');
vi.stubEnv('GMAIL_IDENTITY_BINDING_KEY', 'gmail-identity-binding-test-key');
const googleSigningKeyFetch = vi.fn<() => Promise<Response>>(async () =>
  Response.json(
    { keys: [googleIdentitySigningKey] },
    { headers: { 'cache-control': 'public, max-age=3600' } },
  ),
);
vi.stubGlobal('fetch', googleSigningKeyFetch);

function opaqueConnectionId(providerAccountIdentifier: string): string {
  return `opaque:${providerAccountIdentifier}`;
}

function versionedRoutingDigest(
  emailAddress: string,
  key: string,
  version: number,
): string {
  return `${String(version)}:${createHmac('sha256', key)
    .update(`${String(version)}\0${emailAddress}`)
    .digest('base64url')}`;
}

function routingDigest(emailAddress: string): string {
  return versionedRoutingDigest(emailAddress, 'gmail-routing-test-key', 1);
}

const decodeIdentityClaims = Schema.decodeOption(
  Schema.fromJsonString(Schema.Struct({ sub: Schema.String })),
);

function opaqueConnectionIdFromIdentityToken(identityToken: string): string {
  const claimsSegment = identityToken.split('.').at(1);
  // Invalid proof inputs still need an opaque route argument for auth-first tests.
  return Option.match(
    decodeIdentityClaims(
      Buffer.from(claimsSegment ?? '', 'base64url').toString('utf8'),
    ),
    {
      onNone: () => 'opaque:untrusted',
      onSome: ({ sub }) => opaqueConnectionId(sub),
    },
  );
}

async function registerGmailConnection(
  client: TestConvexForDataModel<DataModel>,
  args: Readonly<{
    emailAddress: string;
    providerAccountIdentifier: string;
    trustedDeviceId: Id<'trustedDevices'>;
  }>,
) {
  return client.action(api.pushRelay.registerGmailConnection, {
    gmailIdentityToken: createGoogleIdentityToken(
      args.emailAddress,
      args.providerAccountIdentifier,
    ),
    opaqueConnectionId: opaqueConnectionId(args.providerAccountIdentifier),
    trustedDeviceId: args.trustedDeviceId,
  });
}

describe('gmail push relay', () => {
  it('counts legacy rows toward the per-device Gmail connection cap', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    await t.run(async (ctx) => {
      for (let index = 0; index < 2; index += 1) {
        await ctx.db.insert('mailProviderConnections', {
          connectedAt: index,
          emailAddress: `legacy-${String(index)}@example.com`,
          lastVerifiedAt: index,
          productAccountId: device.productAccountId,
          provider: 'gmail',
          providerAccountIdentifier: `legacy-${String(index)}`,
          trustedDeviceId: device.trustedDeviceId,
          updatedAt: index,
        });
      }
      for (let index = 0; index < 18; index += 1) {
        await ctx.db.insert('mailProviderConnections', {
          connectedAt: index + 2,
          gmailRoutingDigest: routingDigest(
            `current-${String(index)}@example.com`,
          ),
          gmailRoutingKeyVersion: 1,
          lastVerifiedAt: index + 2,
          opaqueConnectionId: `opaque:current-${String(index)}`,
          productAccountId: device.productAccountId,
          provider: 'gmail',
          trustedDeviceId: device.trustedDeviceId,
          updatedAt: index + 2,
        });
      }
    });

    await expect(
      registerGmailConnection(asUser, {
        emailAddress: 'new@example.com',
        providerAccountIdentifier: 'gmail-user-new',
        trustedDeviceId: device.trustedDeviceId,
      }),
    ).rejects.toThrow('Gmail connection limit reached');
  });

  it('authenticates the trusted device before fetching Google signing keys', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const connection = await connectTrusted(t, t.withIdentity(appleIdentity), {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    googleSigningKeyFetch.mockClear();

    await expect(
      t.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: 'untrusted-input',
        opaqueConnectionId:
          opaqueConnectionIdFromIdentityToken('untrusted-input'),
        historyId: '100',
        trustedDeviceId: connection.trustedDeviceId,
      }),
    ).rejects.toThrow('Authentication required');
    expect(googleSigningKeyFetch).not.toHaveBeenCalled();
  });

  it('derives the opaque connection id for legacy watch verification calls in the default runtime', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-legacy-watch-verification',
      platform: 'ios',
    });
    await t.run(async (ctx) => {
      const now = Date.now();
      await ctx.db.insert('mailProviderConnections', {
        connectedAt: now,
        emailAddress: 'legacy@example.com',
        lastVerifiedAt: now,
        productAccountId: device.productAccountId,
        provider: 'gmail',
        providerAccountIdentifier: 'gmail-user-legacy',
        trustedDeviceId: device.trustedDeviceId,
        updatedAt: now,
      });
    });

    await expect(
      withDefaultRuntimeEnvironment(async () =>
        asUser.action(api.pushRelay.verifyGmailWatch, {
          gmailIdentityToken: createGoogleIdentityToken(
            'legacy@example.com',
            'gmail-user-legacy',
          ),
          historyId: '100',
          trustedDeviceId: device.trustedDeviceId,
        }),
      ),
    ).resolves.toStrictEqual(expect.objectContaining({ verified: false }));
    await expect(
      t.run((ctx) =>
        ctx.db
          .query('mailProviderConnections')
          .withIndex('by_productId_provider_deviceId_providerAccountId', (q) =>
            q
              .eq('productAccountId', device.productAccountId)
              .eq('provider', 'gmail')
              .eq('trustedDeviceId', device.trustedDeviceId)
              .eq('providerAccountIdentifier', 'gmail-user-legacy'),
          )
          .unique(),
      ),
    ).resolves.toStrictEqual(
      expect.objectContaining({
        emailAddress: 'legacy@example.com',
        providerAccountIdentifier: 'gmail-user-legacy',
      }),
    );
  });

  it('stops a mailbox watch only after its last active device route', async () => {
    expect.assertions(3);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const firstDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    const secondDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-002',
      platform: 'macos',
    });
    for (const trustedDeviceId of [
      firstDevice.trustedDeviceId,
      secondDevice.trustedDeviceId,
    ]) {
      await registerGmailConnection(asUser, {
        emailAddress: 'matching@example.com',
        providerAccountIdentifier: 'gmail-user-001',
        trustedDeviceId,
      });
    }
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('second-apns-token'),
      trustedDeviceId: secondDevice.trustedDeviceId,
    });
    await t.run(async (ctx) => {
      const connection = await ctx.db
        .query('mailProviderConnections')
        .withIndex('by_productId_provider_deviceId_connectionId', (q) =>
          q
            .eq('productAccountId', secondDevice.productAccountId)
            .eq('provider', 'gmail')
            .eq('trustedDeviceId', secondDevice.trustedDeviceId)
            .eq('opaqueConnectionId', opaqueConnectionId('gmail-user-001')),
        )
        .unique();
      expect(connection).not.toBeNull();
      await ctx.db.patch('mailProviderConnections', connection!._id, {
        pushOwnershipVerifiedAt: Date.now(),
        pushVerifiedAt: Date.now(),
      });
    });

    await expect(
      asUser.query(api.pushRelay.shouldStopGmailWatch, {
        opaqueConnectionId: opaqueConnectionId('gmail-user-001'),
        trustedDeviceId: firstDevice.trustedDeviceId,
      }),
    ).resolves.toBe(false);
    await asUser.mutation(api.pushRelay.unregisterDevice, {
      trustedDeviceId: secondDevice.trustedDeviceId,
    });
    await expect(
      asUser.query(api.pushRelay.shouldStopGmailWatch, {
        opaqueConnectionId: opaqueConnectionId('gmail-user-001'),
        trustedDeviceId: firstDevice.trustedDeviceId,
      }),
    ).resolves.toBe(true);
  });

  it('stops a legacy mailbox watch after its last active device route', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-legacy-watch-stop',
      platform: 'ios',
    });
    await t.run(async (ctx) => {
      const now = Date.now();
      await ctx.db.insert('mailProviderConnections', {
        connectedAt: now,
        emailAddress: 'legacy-watch@example.com',
        lastVerifiedAt: now,
        productAccountId: device.productAccountId,
        provider: 'gmail',
        providerAccountIdentifier: 'legacy-watch-user',
        trustedDeviceId: device.trustedDeviceId,
        updatedAt: now,
      });
    });

    await expect(
      asUser.query(api.pushRelay.shouldStopGmailWatch, {
        providerAccountIdentifier: 'legacy-watch-user',
        trustedDeviceId: device.trustedDeviceId,
      }),
    ).resolves.toBe(true);
  });

  it('keeps a legacy mailbox watch while another legacy device route is active', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const firstDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-first-legacy-watch',
      platform: 'ios',
    });
    const secondDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-second-legacy-watch',
      platform: 'macos',
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('second-legacy-apns-token'),
      trustedDeviceId: secondDevice.trustedDeviceId,
    });
    await t.run(async (ctx) => {
      const now = Date.now();
      for (const [trustedDeviceId, providerAccountIdentifier] of [
        [firstDevice.trustedDeviceId, 'first-legacy-watch-user'],
        [secondDevice.trustedDeviceId, 'second-legacy-watch-user'],
      ] as const) {
        await ctx.db.insert('mailProviderConnections', {
          connectedAt: now,
          emailAddress: 'shared-legacy-watch@example.com',
          lastVerifiedAt: now,
          productAccountId: firstDevice.productAccountId,
          provider: 'gmail',
          providerAccountIdentifier,
          pushOwnershipVerifiedAt: now,
          pushVerifiedAt: now,
          trustedDeviceId,
          updatedAt: now,
        });
      }
    });

    await expect(
      asUser.query(api.pushRelay.shouldStopGmailWatch, {
        opaqueConnectionId: await opaqueGmailConnectionId(
          firstDevice.productAccountId,
          'first-legacy-watch-user',
        ),
        trustedDeviceId: firstDevice.trustedDeviceId,
      }),
    ).resolves.toBe(false);
  });

  it('keeps a mailbox watch while active routes use both rotation keys', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const firstDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    const secondDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-002',
      platform: 'macos',
    });
    for (const [trustedDeviceId, token] of [
      [firstDevice.trustedDeviceId, apnsToken('first-apns-token')],
      [secondDevice.trustedDeviceId, apnsToken('second-apns-token')],
    ] as const) {
      await registerGmailConnection(asUser, {
        emailAddress: 'matching@example.com',
        providerAccountIdentifier: 'gmail-user-001',
        trustedDeviceId,
      });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: token,
        trustedDeviceId,
      });
      await t.run(async (ctx) => {
        const connection = await ctx.db
          .query('mailProviderConnections')
          .withIndex('by_productId_provider_deviceId_connectionId', (q) =>
            q
              .eq('productAccountId', firstDevice.productAccountId)
              .eq('provider', 'gmail')
              .eq('trustedDeviceId', trustedDeviceId)
              .eq('opaqueConnectionId', opaqueConnectionId('gmail-user-001')),
          )
          .unique();
        const now = Date.now();
        await ctx.db.patch('mailProviderConnections', connection!._id, {
          pushOwnershipVerifiedAt: now,
          pushVerifiedAt: now,
          pushVerifiedHistoryId: '100',
        });
      });
    }

    vi.stubEnv('GMAIL_ROUTING_KEY', 'rotated-routing-test-key');
    vi.stubEnv('GMAIL_ROUTING_KEY_VERSION', '2');
    vi.stubEnv('GMAIL_ROUTING_PREVIOUS_KEY', 'gmail-routing-test-key');
    vi.stubEnv('GMAIL_ROUTING_PREVIOUS_KEY_VERSION', '1');
    try {
      await asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingIdentityToken,
        historyId: '100',
        opaqueConnectionId: opaqueConnectionId('gmail-user-001'),
        trustedDeviceId: secondDevice.trustedDeviceId,
      });
      await expect(
        asUser.query(api.pushRelay.shouldStopGmailWatch, {
          opaqueConnectionId: opaqueConnectionId('gmail-user-001'),
          trustedDeviceId: firstDevice.trustedDeviceId,
        }),
      ).resolves.toBe(false);
      await expect(
        asUser.query(api.pushRelay.shouldStopGmailWatch, {
          opaqueConnectionId: opaqueConnectionId('gmail-user-001'),
          trustedDeviceId: secondDevice.trustedDeviceId,
        }),
      ).resolves.toBe(false);
    } finally {
      vi.stubEnv('GMAIL_ROUTING_KEY', 'gmail-routing-test-key');
      vi.stubEnv('GMAIL_ROUTING_KEY_VERSION', '');
      vi.stubEnv('GMAIL_ROUTING_PREVIOUS_KEY', '');
      vi.stubEnv('GMAIL_ROUTING_PREVIOUS_KEY_VERSION', '');
    }
  });

  it('keeps a mailbox watch when another account has an active verified route', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const connection = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    await registerGmailConnection(asUser, {
      emailAddress: 'shared@example.com',
      providerAccountIdentifier: 'gmail-user-001',
      trustedDeviceId: connection.trustedDeviceId,
    });
    await t.run(async (ctx) => {
      const productAccountId = await ctx.db.insert('productAccounts', {
        createdAt: Date.now(),
        lastSeenAt: Date.now(),
        tokenIdentifier: 'other-account',
      });
      const trustedDeviceId = await ctx.db.insert('trustedDevices', {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('other-token'),
        deviceIdentifier: 'other-device',
        lastSeenAt: Date.now(),
        platform: 'ios',
        productAccountId,
        registeredAt: Date.now(),
      });
      await ctx.db.insert('mailProviderConnections', {
        connectedAt: Date.now(),
        emailAddress: 'shared@example.com',
        gmailRoutingDigest: routingDigest('shared@example.com'),
        gmailRoutingKeyVersion: 1,
        lastVerifiedAt: Date.now(),
        productAccountId,
        provider: 'gmail',
        providerAccountIdentifier: 'other-gmail-user',
        opaqueConnectionId: opaqueConnectionId('other-gmail-user'),
        pushOwnershipVerifiedAt: Date.now(),
        pushVerifiedAt: Date.now(),
        trustedDeviceId,
        updatedAt: Date.now(),
      });
    });

    await expect(
      asUser.query(api.pushRelay.shouldStopGmailWatch, {
        opaqueConnectionId: opaqueConnectionId('gmail-user-001'),
        trustedDeviceId: connection.trustedDeviceId,
      }),
    ).resolves.toBe(false);
  });

  it('stops a mailbox watch when the only other route is unverified', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const firstDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    const secondDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-002',
      platform: 'macos',
    });
    for (const trustedDeviceId of [
      firstDevice.trustedDeviceId,
      secondDevice.trustedDeviceId,
    ]) {
      await registerGmailConnection(asUser, {
        emailAddress: 'matching@example.com',
        providerAccountIdentifier: 'gmail-user-001',
        trustedDeviceId,
      });
    }
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('second-apns-token'),
      trustedDeviceId: secondDevice.trustedDeviceId,
    });
    await expect(
      asUser.query(api.pushRelay.shouldStopGmailWatch, {
        opaqueConnectionId: opaqueConnectionId('gmail-user-001'),
        trustedDeviceId: firstDevice.trustedDeviceId,
      }),
    ).resolves.toBe(true);
  });

  it('stops a mailbox watch when the only other proof was invalidated', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const firstDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    const secondDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-002',
      platform: 'macos',
    });
    for (const trustedDeviceId of [
      firstDevice.trustedDeviceId,
      secondDevice.trustedDeviceId,
    ]) {
      await registerGmailConnection(asUser, {
        emailAddress: 'matching@example.com',
        providerAccountIdentifier: 'gmail-user-001',
        trustedDeviceId,
      });
    }
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('second-apns-token'),
      trustedDeviceId: secondDevice.trustedDeviceId,
    });
    await t.run(async (ctx) => {
      const proofUpdatedAt = Date.now();
      const connection = await ctx.db
        .query('mailProviderConnections')
        .withIndex('by_productId_provider_deviceId_connectionId', (q) =>
          q
            .eq('productAccountId', secondDevice.productAccountId)
            .eq('provider', 'gmail')
            .eq('trustedDeviceId', secondDevice.trustedDeviceId)
            .eq('opaqueConnectionId', opaqueConnectionId('gmail-user-001')),
        )
        .unique();
      expect(connection).not.toBeNull();
      await ctx.db.patch('mailProviderConnections', connection!._id, {
        pushOwnershipVerifiedAt: proofUpdatedAt,
        pushVerifiedAt: proofUpdatedAt,
      });
      await ctx.db.patch('trustedDevices', secondDevice.trustedDeviceId, {
        gmailPushProofsInvalidatedAt: proofUpdatedAt,
      });
    });

    await expect(
      asUser.query(api.pushRelay.shouldStopGmailWatch, {
        opaqueConnectionId: opaqueConnectionId('gmail-user-001'),
        trustedDeviceId: firstDevice.trustedDeviceId,
      }),
    ).resolves.toBe(true);
  });

  it('checks account routes before applying the connection cap', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    await t.run(async (ctx) => {
      const otherProductAccountId = await ctx.db.insert('productAccounts', {
        createdAt: Date.now(),
        lastSeenAt: Date.now(),
        tokenIdentifier: 'other-account',
      });
      for (let index = 0; index < 100; index += 1) {
        const trustedDeviceId = await ctx.db.insert('trustedDevices', {
          deviceIdentifier: `other-device-${index}`,
          lastSeenAt: Date.now(),
          platform: 'ios',
          productAccountId: otherProductAccountId,
          registeredAt: Date.now(),
        });
        await ctx.db.insert('mailProviderConnections', {
          connectedAt: Date.now(),
          emailAddress: 'shared@example.com',
          gmailRoutingDigest: routingDigest('shared@example.com'),
          gmailRoutingKeyVersion: 1,
          lastVerifiedAt: Date.now(),
          productAccountId: otherProductAccountId,
          provider: 'gmail',
          providerAccountIdentifier: `other-gmail-${index}`,
          opaqueConnectionId: opaqueConnectionId(`other-gmail-${index}`),
          trustedDeviceId,
          updatedAt: Date.now(),
        });
      }
    });
    const asUser = t.withIdentity(appleIdentity);
    const firstDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    const secondDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-002',
      platform: 'macos',
    });
    for (const trustedDeviceId of [
      firstDevice.trustedDeviceId,
      secondDevice.trustedDeviceId,
    ]) {
      await registerGmailConnection(asUser, {
        emailAddress: 'shared@example.com',
        providerAccountIdentifier: 'gmail-user-001',
        trustedDeviceId,
      });
    }
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('second-apns-token'),
      trustedDeviceId: secondDevice.trustedDeviceId,
    });

    await t.run(async (ctx) => {
      const connection = await ctx.db
        .query('mailProviderConnections')
        .withIndex('by_productId_provider_deviceId_connectionId', (q) =>
          q
            .eq('productAccountId', secondDevice.productAccountId)
            .eq('provider', 'gmail')
            .eq('trustedDeviceId', secondDevice.trustedDeviceId)
            .eq('opaqueConnectionId', opaqueConnectionId('gmail-user-001')),
        )
        .unique();
      expect(connection).not.toBeNull();
      await ctx.db.patch('mailProviderConnections', connection!._id, {
        pushOwnershipVerifiedAt: Date.now(),
        pushVerifiedAt: Date.now(),
      });
    });

    await expect(
      asUser.query(api.pushRelay.shouldStopGmailWatch, {
        opaqueConnectionId: opaqueConnectionId('gmail-user-001'),
        trustedDeviceId: firstDevice.trustedDeviceId,
      }),
    ).resolves.toBe(false);
  });

  it('registers APNs routing data for an owned trusted device', async () => {
    expect.assertions(3);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const connection = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });

    const result = await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('apns-device-token'),
      trustedDeviceId: connection.trustedDeviceId,
    });

    expect(result).toStrictEqual({ registered: true });
    await expect(
      asUser.mutation(api.pushRelay.unregisterDevice, {
        trustedDeviceId: connection.trustedDeviceId,
      }),
    ).resolves.toStrictEqual({ registered: false });
    const otherUser = t.withIdentity({
      ...appleIdentity,
      subject: 'apple-user-002',
      tokenIdentifier: 'https://appleid.apple.com|apple-user-002',
    });
    await connectTrusted(t, otherUser, {
      deviceIdentifier: 'device-002',
      platform: 'ios',
    });
    await expect(
      otherUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'sandbox',
        apnsToken: apnsToken('other-apns-device-token'),
        trustedDeviceId: connection.trustedDeviceId,
      }),
    ).rejects.toThrow('Trusted device required');
  });

  it('accepts only hexadecimal APNs tokens and stores them lowercase', async () => {
    expect.assertions(8);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const connection = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    for (const malformed of [
      '',
      'abcd/../../3/device/ef01',
      'abcd ef01',
      'abcd?ef01',
      'abcd\r\nef01',
      'abcdefgh',
      'a'.repeat(257),
    ]) {
      await expect(
        asUser.mutation(api.pushRelay.registerDevice, {
          apnsEnvironment: 'sandbox',
          apnsToken: malformed,
          trustedDeviceId: connection.trustedDeviceId,
        }),
      ).rejects.toThrow('APNs token must be 1 to 256 hexadecimal digits');
    }
    const token = apnsToken('uppercase-device-token');
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: token.toUpperCase(),
      trustedDeviceId: connection.trustedDeviceId,
    });

    await expect(
      t.run(async (ctx) =>
        ctx.db.get('trustedDevices', connection.trustedDeviceId),
      ),
    ).resolves.toMatchObject({ apnsToken: token });
  });

  it('clears a reused APNs token from the previous device route', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const firstUser = t.withIdentity(appleIdentity);
    const firstConnection = await connectTrusted(t, firstUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    const secondUser = t.withIdentity({
      ...appleIdentity,
      subject: 'apple-user-002',
      tokenIdentifier: 'https://appleid.apple.com|apple-user-002',
    });
    const secondConnection = await connectTrusted(t, secondUser, {
      deviceIdentifier: 'device-002',
      platform: 'ios',
    });

    await firstUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('shared-apns-token'),
      trustedDeviceId: firstConnection.trustedDeviceId,
    });
    await secondUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('shared-apns-token'),
      trustedDeviceId: secondConnection.trustedDeviceId,
    });

    await expect(
      t.run((ctx) =>
        ctx.db.get('trustedDevices', firstConnection.trustedDeviceId),
      ),
    ).resolves.toStrictEqual(
      expect.not.objectContaining({
        apnsEnvironment: expect.anything(),
        apnsToken: expect.anything(),
      }),
    );
    await expect(
      t.run((ctx) =>
        ctx.db.get('trustedDevices', secondConnection.trustedDeviceId),
      ),
    ).resolves.toStrictEqual(
      expect.objectContaining({
        apnsEnvironment: 'production',
        apnsToken: apnsToken('shared-apns-token'),
      }),
    );
  });

  it('reconciles stale APNs routes without clearing a refreshed route', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const staleDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-stale',
      platform: 'ios',
    });
    const legacyStaleDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-legacy-stale',
      platform: 'ios',
    });
    const refreshedDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-refreshed',
      platform: 'ios',
    });
    await registerGmailConnection(asUser, {
      emailAddress: 'matching@example.com',
      providerAccountIdentifier: 'gmail-user-legacy-stale',
      trustedDeviceId: legacyStaleDevice.trustedDeviceId,
    });
    await registerGmailConnection(asUser, {
      emailAddress: 'matching@example.com',
      providerAccountIdentifier: 'gmail-user-stale',
      trustedDeviceId: staleDevice.trustedDeviceId,
    });
    await registerGmailConnection(asUser, {
      emailAddress: 'matching@example.com',
      providerAccountIdentifier: 'gmail-user-refreshed',
      trustedDeviceId: refreshedDevice.trustedDeviceId,
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('stale-apns-token'),
      trustedDeviceId: staleDevice.trustedDeviceId,
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('legacy-stale-apns-token'),
      trustedDeviceId: legacyStaleDevice.trustedDeviceId,
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('refreshed-apns-token'),
      trustedDeviceId: refreshedDevice.trustedDeviceId,
    });

    const staleBefore = Date.now() - 1000;
    await t.run(async (ctx) => {
      const staleHeartbeat = await ctx.db
        .query('devicePushRouteHeartbeats')
        .withIndex('by_trustedDeviceId', (q) =>
          q.eq('trustedDeviceId', staleDevice.trustedDeviceId),
        )
        .unique();
      const legacyStaleHeartbeat = await ctx.db
        .query('devicePushRouteHeartbeats')
        .withIndex('by_trustedDeviceId', (q) =>
          q.eq('trustedDeviceId', legacyStaleDevice.trustedDeviceId),
        )
        .unique();
      const refreshedHeartbeat = await ctx.db
        .query('devicePushRouteHeartbeats')
        .withIndex('by_trustedDeviceId', (q) =>
          q.eq('trustedDeviceId', refreshedDevice.trustedDeviceId),
        )
        .unique();
      await ctx.db.patch('devicePushRouteHeartbeats', staleHeartbeat!._id, {
        refreshedAt: staleBefore - 1,
      });
      await ctx.db.delete(
        'devicePushRouteHeartbeats',
        legacyStaleHeartbeat!._id,
      );
      await ctx.db.patch('trustedDevices', legacyStaleDevice.trustedDeviceId, {
        lastSeenAt: staleBefore - 1,
      });
      await ctx.db.patch('devicePushRouteHeartbeats', refreshedHeartbeat!._id, {
        refreshedAt: staleBefore + 1,
      });
      const connections = await ctx.db
        .query('mailProviderConnections')
        .withIndex('by_gmailRoutingDigest_and_pushVerifiedAt', (q) =>
          q.eq('gmailRoutingDigest', routingDigest('matching@example.com')),
        )
        .take(3);
      await Promise.all(
        connections.map((connection) =>
          ctx.db.patch('mailProviderConnections', connection._id, {
            pushOwnershipVerifiedAt: staleBefore,
            pushVerifiedAt: staleBefore,
          }),
        ),
      );
    });

    await expect(
      t.mutation(internal.pushRelay.reconcileStaleDevicePushRoutes, {
        staleBefore,
      }),
    ).resolves.toStrictEqual({ clearedRouteCount: 2 });
    await expect(
      t.query(internal.pushRelay.resolveGmailRecipients, {
        routingDigest: routingDigest('matching@example.com'),
      }),
    ).resolves.toStrictEqual([
      {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('refreshed-apns-token'),
        pushCleanupGeneration: expect.any(Number),
        routeId: expect.any(String),
        trustedDeviceId: refreshedDevice.trustedDeviceId,
      },
    ]);
  });

  it('keeps a re-registered route after a delayed stale-token clear', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('reused-apns-token'),
      trustedDeviceId: device.trustedDeviceId,
    });
    const originalRoute = await t.run((ctx) =>
      ctx.db.get('trustedDevices', device.trustedDeviceId),
    );
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('reused-apns-token'),
      trustedDeviceId: device.trustedDeviceId,
    });
    await t.mutation(internal.pushRelay.clearStaleDevice, {
      apnsToken: apnsToken('reused-apns-token'),
      pushCleanupGeneration: originalRoute!.pushCleanupGeneration!,
      trustedDeviceId: device.trustedDeviceId,
    });

    const refreshedRoute = await t.run((ctx) =>
      ctx.db.get('trustedDevices', device.trustedDeviceId),
    );
    expect(refreshedRoute).toStrictEqual(
      expect.objectContaining({
        apnsEnvironment: 'production',
        apnsToken: apnsToken('reused-apns-token'),
      }),
    );
  });

  it('drops a queued wakeup after its Gmail connection is removed', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-queued-removal',
      platform: 'ios',
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('queued-removal-token'),
      trustedDeviceId: device.trustedDeviceId,
    });
    const opaqueConnection = opaqueConnectionId('queued-removal-gmail');
    await t.run(async (ctx) => {
      const now = Date.now();
      await ctx.db.insert('mailProviderConnections', {
        connectedAt: now,
        gmailRoutingDigest: routingDigest('queued-removal@example.com'),
        gmailRoutingKeyVersion: 1,
        lastVerifiedAt: now,
        opaqueConnectionId: opaqueConnection,
        productAccountId: device.productAccountId,
        provider: 'gmail',
        pushOwnershipVerifiedAt: now,
        pushVerifiedAt: now,
        trustedDeviceId: device.trustedDeviceId,
        updatedAt: now,
      });
    });
    const queued = await t.query(internal.pushRelay.resolveGmailRecipients, {
      routingDigest: routingDigest('queued-removal@example.com'),
    });
    expect(queued).toHaveLength(1);

    await asUser.mutation(api.pushRelay.removeGmailConnection, {
      opaqueConnectionId: opaqueConnection,
      trustedDeviceId: device.trustedDeviceId,
    });

    await expect(
      t.query(internal.pushRelay.revalidateGmailRecipients, {
        recipients: queued,
      }),
    ).resolves.toStrictEqual([]);
  });

  it('routes verified legacy Gmail rows during backend rollout', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-legacy-route-fallback',
      platform: 'ios',
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('legacy-route-token'),
      trustedDeviceId: device.trustedDeviceId,
    });
    await t.run(async (ctx) => {
      const now = Date.now();
      await ctx.db.insert('mailProviderConnections', {
        connectedAt: now,
        emailAddress: 'legacy-route@example.com',
        lastVerifiedAt: now,
        productAccountId: device.productAccountId,
        provider: 'gmail',
        providerAccountIdentifier: 'legacy-route-user',
        pushOwnershipVerifiedAt: now,
        pushVerifiedAt: now,
        trustedDeviceId: device.trustedDeviceId,
        updatedAt: now,
      });
    });

    await expect(
      t.query(internal.pushRelay.resolveGmailRecipients, {
        emailAddress: 'legacy-route@example.com',
        routingDigest: routingDigest('legacy-route@example.com'),
      }),
    ).resolves.toStrictEqual([
      {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('legacy-route-token'),
        pushCleanupGeneration: expect.any(Number),
        routeId: expect.any(String),
        trustedDeviceId: device.trustedDeviceId,
      },
    ]);
  });

  it('removes a matching legacy Gmail connection by its opaque identifier', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-legacy-removal',
      platform: 'ios',
    });
    await t.run(async (ctx) => {
      const now = Date.now();
      await ctx.db.insert('mailProviderConnections', {
        connectedAt: now,
        emailAddress: 'legacy@example.com',
        lastVerifiedAt: now,
        productAccountId: device.productAccountId,
        provider: 'gmail',
        providerAccountIdentifier: 'legacy-gmail-user',
        trustedDeviceId: device.trustedDeviceId,
        updatedAt: now,
      });
    });

    await expect(
      asUser.mutation(api.pushRelay.removeGmailConnection, {
        opaqueConnectionId: await opaqueGmailConnectionId(
          device.productAccountId,
          'legacy-gmail-user',
        ),
        trustedDeviceId: device.trustedDeviceId,
      }),
    ).resolves.toStrictEqual({
      hasRemainingGmailConnections: false,
      removed: true,
    });
    await expect(
      t.run((ctx) =>
        ctx.db
          .query('mailProviderConnections')
          .withIndex('by_productId_provider_deviceId_providerAccountId', (q) =>
            q
              .eq('productAccountId', device.productAccountId)
              .eq('provider', 'gmail')
              .eq('trustedDeviceId', device.trustedDeviceId),
          )
          .collect(),
      ),
    ).resolves.toStrictEqual([]);
  });

  it('retains an identity binding while a matching legacy route remains', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const firstDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-current-binding',
      platform: 'ios',
    });
    const secondDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-legacy-binding',
      platform: 'macos',
    });
    const opaqueConnection = await opaqueGmailConnectionId(
      firstDevice.productAccountId,
      'shared-legacy-user',
    );
    await t.run(async (ctx) => {
      const now = Date.now();
      await ctx.db.insert('mailProviderConnections', {
        connectedAt: now,
        gmailRoutingDigest: routingDigest('shared-legacy@example.com'),
        gmailRoutingKeyVersion: 1,
        lastVerifiedAt: now,
        opaqueConnectionId: opaqueConnection,
        productAccountId: firstDevice.productAccountId,
        provider: 'gmail',
        trustedDeviceId: firstDevice.trustedDeviceId,
        updatedAt: now,
      });
      await ctx.db.insert('mailProviderConnections', {
        connectedAt: now,
        emailAddress: 'shared-legacy@example.com',
        lastVerifiedAt: now,
        productAccountId: secondDevice.productAccountId,
        provider: 'gmail',
        providerAccountIdentifier: 'shared-legacy-user',
        trustedDeviceId: secondDevice.trustedDeviceId,
        updatedAt: now,
      });
      await ctx.db.insert('gmailOpaqueIdentityBindings', {
        identityBindingDigest: 'identity:shared-legacy-user',
        opaqueConnectionId: opaqueConnection,
        productAccountId: firstDevice.productAccountId,
        updatedAt: now,
      });
    });

    await asUser.mutation(api.pushRelay.removeGmailConnection, {
      opaqueConnectionId: opaqueConnection,
      trustedDeviceId: firstDevice.trustedDeviceId,
    });

    await expect(
      t.run((ctx) =>
        ctx.db
          .query('gmailOpaqueIdentityBindings')
          .withIndex('by_productAccountId_and_opaqueConnectionId', (q) =>
            q
              .eq('productAccountId', firstDevice.productAccountId)
              .eq('opaqueConnectionId', opaqueConnection),
          )
          .unique(),
      ),
    ).resolves.not.toBeNull();
  });

  it('retains an identity binding when legacy cleanup reaches its inspection limit', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-bounded-legacy-binding',
      platform: 'ios',
    });
    const opaqueConnection = await opaqueGmailConnectionId(
      device.productAccountId,
      'removed-user',
    );
    await t.run(async (ctx) => {
      const now = Date.now();
      await ctx.db.insert('mailProviderConnections', {
        connectedAt: now,
        gmailRoutingDigest: routingDigest('removed@example.com'),
        gmailRoutingKeyVersion: 1,
        lastVerifiedAt: now,
        opaqueConnectionId: opaqueConnection,
        productAccountId: device.productAccountId,
        provider: 'gmail',
        trustedDeviceId: device.trustedDeviceId,
        updatedAt: now,
      });
      for (let index = 0; index <= 100; index += 1) {
        await ctx.db.insert('mailProviderConnections', {
          connectedAt: now,
          emailAddress: `legacy-${String(index)}@example.com`,
          lastVerifiedAt: now,
          productAccountId: device.productAccountId,
          provider: 'gmail',
          providerAccountIdentifier: `legacy-user-${String(index)}`,
          trustedDeviceId: device.trustedDeviceId,
          updatedAt: now,
        });
      }
      await ctx.db.insert('gmailOpaqueIdentityBindings', {
        identityBindingDigest: 'identity:removed-user',
        opaqueConnectionId: opaqueConnection,
        productAccountId: device.productAccountId,
        updatedAt: now,
      });
    });

    await expect(
      asUser.mutation(api.pushRelay.removeGmailConnection, {
        opaqueConnectionId: opaqueConnection,
        trustedDeviceId: device.trustedDeviceId,
      }),
    ).resolves.toMatchObject({ removed: true });
    await expect(
      t.run((ctx) =>
        ctx.db
          .query('gmailOpaqueIdentityBindings')
          .withIndex('by_productAccountId_and_opaqueConnectionId', (q) =>
            q
              .eq('productAccountId', device.productAccountId)
              .eq('opaqueConnectionId', opaqueConnection),
          )
          .unique(),
      ),
    ).resolves.not.toBeNull();
  });

  it('keeps the cleanup generation for a same-route registration heartbeat', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('heartbeat-apns-token'),
      trustedDeviceId: device.trustedDeviceId,
    });
    const originalRoute = await t.run((ctx) =>
      ctx.db.get('trustedDevices', device.trustedDeviceId),
    );
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('heartbeat-apns-token'),
      trustedDeviceId: device.trustedDeviceId,
    });
    await t.mutation(internal.pushRelay.clearStaleDevice, {
      apnsToken: apnsToken('heartbeat-apns-token'),
      pushCleanupGeneration: originalRoute!.pushCleanupGeneration!,
      trustedDeviceId: device.trustedDeviceId,
    });

    await expect(
      t.run((ctx) => ctx.db.get('trustedDevices', device.trustedDeviceId)),
    ).resolves.toStrictEqual(
      expect.not.objectContaining({ apnsToken: expect.anything() }),
    );
  });

  it('clears a legacy route after a stale-token delivery failure', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const deviceId = await t.run(async (ctx) => {
      const productAccountId = await ctx.db.insert('productAccounts', {
        createdAt: Date.now(),
        lastSeenAt: Date.now(),
        tokenIdentifier: 'legacy-device-account',
      });
      return ctx.db.insert('trustedDevices', {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('legacy-apns-token'),
        deviceIdentifier: 'legacy-device',
        lastSeenAt: Date.now(),
        platform: 'ios',
        productAccountId,
        registeredAt: Date.now(),
      });
    });

    await t.mutation(internal.pushRelay.clearStaleDevice, {
      apnsToken: apnsToken('legacy-apns-token'),
      pushCleanupGeneration: 0,
      trustedDeviceId: deviceId,
    });

    await expect(
      t.run((ctx) => ctx.db.get('trustedDevices', deviceId)),
    ).resolves.toStrictEqual(
      expect.not.objectContaining({ apnsToken: expect.anything() }),
    );
  });

  it('requires fresh Gmail push proof after device unregistration', async () => {
    expect.assertions(2);
    vi.useFakeTimers();
    try {
      const t = convexTest(schema, modules);
      const asUser = t.withIdentity(appleIdentity);
      const connection = await connectTrusted(t, asUser, {
        deviceIdentifier: 'device-001',
        platform: 'ios',
      });
      await registerGmailConnection(asUser, {
        emailAddress: 'matching@example.com',
        providerAccountIdentifier: 'gmail-user-001',
        trustedDeviceId: connection.trustedDeviceId,
      });
      await asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingIdentityToken,
        ),
        historyId: '100',
        trustedDeviceId: connection.trustedDeviceId,
      });
      await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
        routingDigest: routingDigest('matching@example.com'),
        historyId: '100',
      });
      await t.run(async (ctx) => {
        await ctx.db.insert('mailProviderConnections', {
          connectedAt: Date.now(),
          emailAddress: 'matching@example.com',
          gmailRoutingDigest: routingDigest('matching@example.com'),
          gmailRoutingKeyVersion: 1,
          lastVerifiedAt: Date.now(),
          productAccountId: connection.productAccountId,
          provider: 'gmail',
          providerAccountIdentifier: 'duplicate-gmail-user-001',
          opaqueConnectionId: opaqueConnectionId('duplicate-gmail-user-001'),
          pushVerificationHistoryId: '100',
          pushVerificationOwnershipVerifiedAt: Date.now(),
          pushVerificationRequestedAt: Date.now(),
          pushVerifiedHistoryId: '100',
          pushOwnershipVerifiedAt: Date.now(),
          pushVerifiedAt: Date.now(),
          trustedDeviceId: connection.trustedDeviceId,
          updatedAt: Date.now(),
        });
        for (let index = 0; index < 9; index += 1) {
          await ctx.db.insert('mailProviderConnections', {
            connectedAt: Date.now(),
            emailAddress: 'matching@example.com',
            gmailRoutingDigest: routingDigest('matching@example.com'),
            gmailRoutingKeyVersion: 1,
            lastVerifiedAt: Date.now(),
            productAccountId: connection.productAccountId,
            provider: 'gmail',
            providerAccountIdentifier: `duplicate-gmail-user-${index}`,
            opaqueConnectionId: opaqueConnectionId(
              `duplicate-gmail-user-${index}`,
            ),
            pushVerifiedHistoryId: '100',
            pushOwnershipVerifiedAt: Date.now(),
            pushVerifiedAt: Date.now(),
            trustedDeviceId: connection.trustedDeviceId,
            updatedAt: Date.now(),
          });
        }
      });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('first-apns-token'),
        trustedDeviceId: connection.trustedDeviceId,
      });

      await expect(
        asUser.mutation(api.pushRelay.unregisterDevice, {
          trustedDeviceId: connection.trustedDeviceId,
        }),
      ).resolves.toStrictEqual({ registered: false });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('second-apns-token'),
        trustedDeviceId: connection.trustedDeviceId,
      });
      await expect(
        t.query(internal.pushRelay.resolveGmailRecipients, {
          routingDigest: routingDigest('matching@example.com'),
        }),
      ).resolves.toStrictEqual([]);
      await t.finishAllScheduledFunctions(vi.runAllTimers);
    } finally {
      vi.useRealTimers();
    }
  });

  it('accepts a proof refreshed in the cleanup millisecond', async () => {
    expect.assertions(1);
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-01-01T00:00:00.000Z'));
      const t = convexTest(schema, modules);
      const asUser = t.withIdentity(appleIdentity);
      const connection = await connectTrusted(t, asUser, {
        deviceIdentifier: 'device-001',
        platform: 'ios',
      });
      await registerGmailConnection(asUser, {
        emailAddress: 'matching@example.com',
        providerAccountIdentifier: 'gmail-user-001',
        trustedDeviceId: connection.trustedDeviceId,
      });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('first-apns-token'),
        trustedDeviceId: connection.trustedDeviceId,
      });
      await asUser.mutation(api.pushRelay.unregisterDevice, {
        trustedDeviceId: connection.trustedDeviceId,
      });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('second-apns-token'),
        trustedDeviceId: connection.trustedDeviceId,
      });
      await asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingIdentityToken,
        ),
        historyId: '100',
        trustedDeviceId: connection.trustedDeviceId,
      });

      await expect(
        t.mutation(internal.pushRelay.enqueueGmailWakeups, {
          routingDigest: routingDigest('matching@example.com'),
          historyId: '100',
        }),
      ).resolves.toStrictEqual({ recipientCount: 1 });
    } finally {
      vi.useRealTimers();
    }
  });

  it('clears every Gmail push proof in bounded continuations', async () => {
    expect.assertions(1);
    vi.useFakeTimers();
    try {
      const t = convexTest(schema, modules);
      const asUser = t.withIdentity(appleIdentity);
      const device = await connectTrusted(t, asUser, {
        deviceIdentifier: 'device-001',
        platform: 'ios',
      });
      const verifiedAt = Date.now();
      await t.run(async (ctx) => {
        for (let index = 0; index < 11; index += 1) {
          await ctx.db.insert('mailProviderConnections', {
            connectedAt: verifiedAt,
            emailAddress: `matching-${index}@example.com`,
            gmailRoutingDigest: routingDigest(`matching-${index}@example.com`),
            gmailRoutingKeyVersion: 1,
            lastVerifiedAt: verifiedAt,
            productAccountId: device.productAccountId,
            provider: 'gmail',
            providerAccountIdentifier: `gmail-user-${index}`,
            opaqueConnectionId: opaqueConnectionId(`gmail-user-${index}`),
            pushVerifiedHistoryId: '100',
            pushOwnershipVerifiedAt: verifiedAt,
            pushVerifiedAt: verifiedAt,
            trustedDeviceId: device.trustedDeviceId,
            updatedAt: verifiedAt,
          });
        }
      });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('first-apns-token'),
        trustedDeviceId: device.trustedDeviceId,
      });

      await asUser.mutation(api.pushRelay.unregisterDevice, {
        trustedDeviceId: device.trustedDeviceId,
      });
      await t.finishAllScheduledFunctions(vi.runAllTimers);

      const proofsWereCleared = await t.run(async (ctx) => {
        const connections = await ctx.db
          .query('mailProviderConnections')
          .withIndex('by_productId_provider_deviceId_providerAccountId', (q) =>
            q
              .eq('productAccountId', device.productAccountId)
              .eq('provider', 'gmail')
              .eq('trustedDeviceId', device.trustedDeviceId),
          )
          .take(11);
        return connections.map((connection) => ({
          pushVerifiedAt: connection.pushVerifiedAt,
          pushVerifiedHistoryId: connection.pushVerifiedHistoryId,
        }));
      });
      expect(proofsWereCleared).toStrictEqual(
        Array.from({ length: 11 }, () => ({})),
      );
    } finally {
      vi.useRealTimers();
    }
  });

  it('preserves refreshed proofs while clearing stale paginated proofs', async () => {
    expect.assertions(1);
    vi.useFakeTimers();
    try {
      const t = convexTest(schema, modules);
      const asUser = t.withIdentity(appleIdentity);
      const device = await connectTrusted(t, asUser, {
        deviceIdentifier: 'device-001',
        platform: 'ios',
      });
      const originalVerifiedAt = Date.now();
      await t.run(async (ctx) => {
        for (let index = 0; index < 12; index += 1) {
          await ctx.db.insert('mailProviderConnections', {
            connectedAt: originalVerifiedAt,
            emailAddress: `matching-${index}@example.com`,
            gmailRoutingDigest: routingDigest(`matching-${index}@example.com`),
            gmailRoutingKeyVersion: 1,
            lastVerifiedAt: originalVerifiedAt,
            productAccountId: device.productAccountId,
            provider: 'gmail',
            providerAccountIdentifier: `gmail-user-${index}`,
            opaqueConnectionId: opaqueConnectionId(`gmail-user-${index}`),
            pushVerifiedHistoryId: '100',
            pushOwnershipVerifiedAt: originalVerifiedAt,
            pushVerifiedAt: originalVerifiedAt,
            trustedDeviceId: device.trustedDeviceId,
            updatedAt: originalVerifiedAt,
          });
        }
      });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('first-apns-token'),
        trustedDeviceId: device.trustedDeviceId,
      });
      await asUser.mutation(api.pushRelay.unregisterDevice, {
        trustedDeviceId: device.trustedDeviceId,
      });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('second-apns-token'),
        trustedDeviceId: device.trustedDeviceId,
      });
      // Each mutation's clock runs at or after its snapshot, so the cleanup can start after the
      // test clock. The refreshed proof follows the start the device recorded, as a new proof does.
      const refreshedVerifiedAt = await t.run(async (ctx) => {
        const trusted = await ctx.db.get(
          'trustedDevices',
          device.trustedDeviceId,
        );
        const refreshedAt = trusted!.gmailPushProofsInvalidatedAt! + 1;
        const connections = await ctx.db
          .query('mailProviderConnections')
          .withIndex('by_productId_provider_deviceId_providerAccountId', (q) =>
            q
              .eq('productAccountId', device.productAccountId)
              .eq('provider', 'gmail')
              .eq('trustedDeviceId', device.trustedDeviceId),
          )
          .take(12);
        await Promise.all(
          connections.slice(-1).map((connection) =>
            ctx.db.patch('mailProviderConnections', connection._id, {
              pushVerificationHistoryId: '101',
              pushVerificationOwnershipVerifiedAt: refreshedAt,
              pushVerificationRequestedAt: refreshedAt,
            }),
          ),
        );
        return refreshedAt;
      });

      await t.finishAllScheduledFunctions(vi.runAllTimers);

      const proofCleanupState = await t.run(async (ctx) => {
        const connections = await ctx.db
          .query('mailProviderConnections')
          .withIndex('by_productId_provider_deviceId_providerAccountId', (q) =>
            q
              .eq('productAccountId', device.productAccountId)
              .eq('provider', 'gmail')
              .eq('trustedDeviceId', device.trustedDeviceId),
          )
          .take(12);
        return connections.map((connection) => ({
          pushVerificationHistoryId: connection.pushVerificationHistoryId,
          pushVerificationRequestedAt: connection.pushVerificationRequestedAt,
          pushVerifiedHistoryId: connection.pushVerifiedHistoryId,
          pushVerifiedAt: connection.pushVerifiedAt,
        }));
      });
      expect(proofCleanupState).toStrictEqual([
        ...Array.from({ length: 11 }, () => ({})),
        {
          pushVerificationHistoryId: '101',
          pushVerificationRequestedAt: refreshedVerifiedAt,
        },
      ]);
    } finally {
      vi.useRealTimers();
    }
  });

  it('drains reused APNs token cleanup after the owner signs out', async () => {
    expect.assertions(1);
    vi.useFakeTimers();
    try {
      const t = convexTest(schema, modules);
      const asUser = t.withIdentity(appleIdentity);
      const currentDevice = await connectTrusted(t, asUser, {
        deviceIdentifier: 'current-device',
        platform: 'ios',
      });
      await t.run(async (ctx) => {
        for (let index = 0; index < 101; index += 1) {
          await ctx.db.insert('trustedDevices', {
            apnsEnvironment: 'sandbox',
            apnsToken: apnsToken('shared-apns-token'),
            deviceIdentifier: `old-device-${index}`,
            lastSeenAt: Date.now(),
            platform: 'ios',
            productAccountId: currentDevice.productAccountId,
            registeredAt: Date.now(),
          });
        }
      });

      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('shared-apns-token'),
        trustedDeviceId: currentDevice.trustedDeviceId,
      });
      await asUser.mutation(api.pushRelay.unregisterDevice, {
        trustedDeviceId: currentDevice.trustedDeviceId,
      });
      await connectTrusted(t, asUser, {
        deviceIdentifier: 'old-device-0',
        platform: 'ios',
      });
      await t.finishAllScheduledFunctions(vi.runAllTimers);

      const routes = await t.run((ctx) =>
        ctx.db
          .query('trustedDevices')
          .withIndex('by_apnsToken_and_apnsTokenRegisteredAt', (q) =>
            q.eq('apnsToken', apnsToken('shared-apns-token')),
          )
          .take(102),
      );
      expect(routes).toStrictEqual([]);
    } finally {
      vi.useRealTimers();
    }
  });

  it('drains reused APNs token cleanup after the owner rotates tokens', async () => {
    expect.assertions(1);
    vi.useFakeTimers();
    try {
      const t = convexTest(schema, modules);
      const asUser = t.withIdentity(appleIdentity);
      const currentDevice = await connectTrusted(t, asUser, {
        deviceIdentifier: 'current-device',
        platform: 'ios',
      });
      await t.run(async (ctx) => {
        for (let index = 0; index < 101; index += 1) {
          await ctx.db.insert('trustedDevices', {
            apnsEnvironment: 'sandbox',
            apnsToken: apnsToken('shared-apns-token'),
            deviceIdentifier: `old-device-${index}`,
            lastSeenAt: Date.now(),
            platform: 'ios',
            productAccountId: currentDevice.productAccountId,
            registeredAt: Date.now(),
          });
        }
      });

      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('shared-apns-token'),
        trustedDeviceId: currentDevice.trustedDeviceId,
      });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('rotated-apns-token'),
        trustedDeviceId: currentDevice.trustedDeviceId,
      });
      await t.finishAllScheduledFunctions(vi.runAllTimers);

      await expect(
        t.run((ctx) =>
          ctx.db
            .query('trustedDevices')
            .withIndex('by_apnsToken_and_apnsTokenRegisteredAt', (q) =>
              q.eq('apnsToken', apnsToken('shared-apns-token')),
            )
            .take(101),
        ),
      ).resolves.toStrictEqual([]);
    } finally {
      vi.useRealTimers();
    }
  });

  it('stops reused-token cleanup when another device takes ownership', async () => {
    expect.assertions(1);
    vi.useFakeTimers();
    try {
      const t = convexTest(schema, modules);
      const asUser = t.withIdentity(appleIdentity);
      const firstDevice = await connectTrusted(t, asUser, {
        deviceIdentifier: 'first-device',
        platform: 'ios',
      });
      const secondDevice = await connectTrusted(t, asUser, {
        deviceIdentifier: 'second-device',
        platform: 'ios',
      });
      await t.run(async (ctx) => {
        for (let index = 0; index < 10; index += 1) {
          await ctx.db.insert('trustedDevices', {
            apnsEnvironment: 'sandbox',
            apnsToken: apnsToken('shared-apns-token'),
            deviceIdentifier: `old-device-${index}`,
            lastSeenAt: Date.now(),
            platform: 'ios',
            productAccountId: firstDevice.productAccountId,
            registeredAt: Date.now(),
          });
        }
      });

      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('shared-apns-token'),
        trustedDeviceId: firstDevice.trustedDeviceId,
      });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('shared-apns-token'),
        trustedDeviceId: secondDevice.trustedDeviceId,
      });
      await t.finishAllScheduledFunctions(vi.runAllTimers);

      const routes = await t.run((ctx) =>
        ctx.db
          .query('trustedDevices')
          .withIndex('by_apnsToken_and_apnsTokenRegisteredAt', (q) =>
            q.eq('apnsToken', apnsToken('shared-apns-token')),
          )
          .take(12),
      );
      expect(routes.map((route) => route._id)).toStrictEqual([
        secondDevice.trustedDeviceId,
      ]);
    } finally {
      vi.useRealTimers();
    }
  });

  it('continues route reconciliation and backfills a fresh legacy route', async () => {
    expect.assertions(2);
    vi.useFakeTimers();
    try {
      const t = convexTest(schema, modules);
      const asUser = t.withIdentity(appleIdentity);
      const connectRoute = async (index: number) => {
        const device = await connectTrusted(t, asUser, {
          deviceIdentifier: `device-${index}`,
          platform: 'ios',
        });
        await asUser.mutation(api.pushRelay.registerDevice, {
          apnsEnvironment: 'sandbox',
          apnsToken: apnsToken(`route-token-${String(index).padStart(2, '0')}`),
          trustedDeviceId: device.trustedDeviceId,
        });
        return device;
      };
      for (let index = 0; index < 9; index += 1) {
        await connectRoute(index);
      }
      const freshLegacyDevice = await connectRoute(9);
      const staleSecondPageDevice = await connectRoute(10);
      const staleBefore = Date.now() - 1000;
      const freshLegacyLastSeenAt = await t.run(async (ctx) => {
        const freshLegacyHeartbeat = await ctx.db
          .query('devicePushRouteHeartbeats')
          .withIndex('by_trustedDeviceId', (q) =>
            q.eq('trustedDeviceId', freshLegacyDevice.trustedDeviceId),
          )
          .unique();
        const staleHeartbeat = await ctx.db
          .query('devicePushRouteHeartbeats')
          .withIndex('by_trustedDeviceId', (q) =>
            q.eq('trustedDeviceId', staleSecondPageDevice.trustedDeviceId),
          )
          .unique();
        const freshLegacyRoute = await ctx.db.get(
          'trustedDevices',
          freshLegacyDevice.trustedDeviceId,
        );
        await ctx.db.delete(
          'devicePushRouteHeartbeats',
          freshLegacyHeartbeat!._id,
        );
        await ctx.db.patch('devicePushRouteHeartbeats', staleHeartbeat!._id, {
          refreshedAt: staleBefore - 1,
        });
        return freshLegacyRoute!.lastSeenAt;
      });

      await t.mutation(internal.pushRelay.reconcileStaleDevicePushRoutes, {
        staleBefore,
      });
      await t.finishAllScheduledFunctions(vi.runAllTimers);

      const state = await t.run(async (ctx) => ({
        freshLegacyHeartbeat: await ctx.db
          .query('devicePushRouteHeartbeats')
          .withIndex('by_trustedDeviceId', (q) =>
            q.eq('trustedDeviceId', freshLegacyDevice.trustedDeviceId),
          )
          .unique(),
        staleRoute: await ctx.db.get(
          'trustedDevices',
          staleSecondPageDevice.trustedDeviceId,
        ),
      }));
      expect(state.freshLegacyHeartbeat).toStrictEqual(
        expect.objectContaining({ refreshedAt: freshLegacyLastSeenAt }),
      );
      expect(state.staleRoute).not.toHaveProperty('apnsToken');
    } finally {
      vi.useRealTimers();
    }
  });

  it('upgrades an already verified route during routing-key rotation', async () => {
    expect.assertions(3);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    await registerGmailConnection(asUser, {
      emailAddress: 'matching@example.com',
      providerAccountIdentifier: 'gmail-user-001',
      trustedDeviceId: device.trustedDeviceId,
    });
    await t.run(async (ctx) => {
      const connection = await ctx.db
        .query('mailProviderConnections')
        .withIndex('by_productId_provider_deviceId_connectionId', (q) =>
          q
            .eq('productAccountId', device.productAccountId)
            .eq('provider', 'gmail')
            .eq('trustedDeviceId', device.trustedDeviceId)
            .eq('opaqueConnectionId', opaqueConnectionId('gmail-user-001')),
        )
        .unique();
      const now = Date.now();
      await ctx.db.patch('mailProviderConnections', connection!._id, {
        pushOwnershipVerifiedAt: now,
        pushVerifiedAt: now,
        pushVerifiedHistoryId: 'verified-history',
      });
    });

    vi.stubEnv('GMAIL_ROUTING_KEY', 'rotated-routing-test-key');
    vi.stubEnv('GMAIL_ROUTING_KEY_VERSION', '2');
    vi.stubEnv('GMAIL_ROUTING_PREVIOUS_KEY', 'gmail-routing-test-key');
    vi.stubEnv('GMAIL_ROUTING_PREVIOUS_KEY_VERSION', '1');
    try {
      await expect(
        asUser.action(api.pushRelay.verifyGmailWatch, {
          gmailIdentityToken: matchingIdentityToken,
          historyId: 'verified-history',
          opaqueConnectionId: opaqueConnectionId('gmail-user-001'),
          trustedDeviceId: device.trustedDeviceId,
        }),
      ).resolves.toStrictEqual(expect.objectContaining({ verified: true }));
      const route = await t.run((ctx) =>
        ctx.db
          .query('mailProviderConnections')
          .withIndex('by_productId_provider_deviceId_connectionId', (q) =>
            q
              .eq('productAccountId', device.productAccountId)
              .eq('provider', 'gmail')
              .eq('trustedDeviceId', device.trustedDeviceId)
              .eq('opaqueConnectionId', opaqueConnectionId('gmail-user-001')),
          )
          .unique(),
      );
      expect(route?.gmailRoutingDigest).toBe(
        versionedRoutingDigest(
          'matching@example.com',
          'rotated-routing-test-key',
          2,
        ),
      );
      vi.stubEnv('GMAIL_ROUTING_PREVIOUS_KEY', '');
      vi.stubEnv('GMAIL_ROUTING_PREVIOUS_KEY_VERSION', '');
      const secondDevice = await connectTrusted(t, asUser, {
        deviceIdentifier: 'device-002',
        platform: 'ios',
      });
      await expect(
        registerGmailConnection(asUser, {
          emailAddress: 'matching@example.com',
          providerAccountIdentifier: 'gmail-user-001',
          trustedDeviceId: secondDevice.trustedDeviceId,
        }),
      ).resolves.toStrictEqual(
        expect.objectContaining({
          opaqueConnectionId: opaqueConnectionId('gmail-user-001'),
        }),
      );
    } finally {
      vi.stubEnv('GMAIL_ROUTING_KEY', 'gmail-routing-test-key');
      vi.stubEnv('GMAIL_ROUTING_KEY_VERSION', '');
      vi.stubEnv('GMAIL_ROUTING_PREVIOUS_KEY', '');
      vi.stubEnv('GMAIL_ROUTING_PREVIOUS_KEY_VERSION', '');
    }
  });

  it('keeps a dormant identity binding valid after routing-key rotation', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const firstDevice = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    await registerGmailConnection(asUser, {
      emailAddress: 'matching@example.com',
      providerAccountIdentifier: 'gmail-user-001',
      trustedDeviceId: firstDevice.trustedDeviceId,
    });

    vi.stubEnv('GMAIL_ROUTING_KEY', 'rotated-routing-test-key');
    vi.stubEnv('GMAIL_ROUTING_KEY_VERSION', '2');
    try {
      const secondDevice = await connectTrusted(t, asUser, {
        deviceIdentifier: 'device-002',
        platform: 'ios',
      });
      await expect(
        registerGmailConnection(asUser, {
          emailAddress: 'matching@example.com',
          providerAccountIdentifier: 'gmail-user-001',
          trustedDeviceId: secondDevice.trustedDeviceId,
        }),
      ).resolves.toStrictEqual(
        expect.objectContaining({
          opaqueConnectionId: opaqueConnectionId('gmail-user-001'),
        }),
      );
    } finally {
      vi.stubEnv('GMAIL_ROUTING_KEY', 'gmail-routing-test-key');
      vi.stubEnv('GMAIL_ROUTING_KEY_VERSION', '');
    }
  });

  it('associates minimal Gmail metadata only with matching connected devices', async () => {
    expect.assertions(5);

    const t = convexTest(schema, modules);
    const firstUser = t.withIdentity(appleIdentity);
    const secondUser = t.withIdentity({
      ...appleIdentity,
      subject: 'apple-user-002',
      tokenIdentifier: 'https://appleid.apple.com|apple-user-002',
    });
    const firstConnection = await connectTrusted(t, firstUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    const secondConnection = await connectTrusted(t, secondUser, {
      deviceIdentifier: 'device-002',
      platform: 'macos',
    });

    await registerGmailConnection(firstUser, {
      emailAddress: 'matching@example.com',
      providerAccountIdentifier: 'gmail-user-001',
      trustedDeviceId: firstConnection.trustedDeviceId,
    });
    await registerGmailConnection(secondUser, {
      emailAddress: 'other@example.com',
      providerAccountIdentifier: 'gmail-user-002',
      trustedDeviceId: secondConnection.trustedDeviceId,
    });
    await secondUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('other-apns-token'),
      trustedDeviceId: secondConnection.trustedDeviceId,
    });

    const recipients = await t.query(
      internal.pushRelay.resolveGmailRecipients,
      {
        routingDigest: routingDigest('matching@example.com'),
      },
    );

    expect(recipients).toStrictEqual([]);
    await expect(
      firstUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingIdentityToken,
        ),
        historyId: 'history-123',
        trustedDeviceId: firstConnection.trustedDeviceId,
      }),
    ).resolves.toStrictEqual(expect.objectContaining({ verified: false }));
    await expect(
      t.mutation(internal.pushRelay.enqueueGmailWakeups, {
        routingDigest: routingDigest('matching@example.com'),
        historyId: 'history-123',
      }),
    ).resolves.toStrictEqual({ recipientCount: 0 });
    await firstUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('matching-apns-token'),
      trustedDeviceId: firstConnection.trustedDeviceId,
    });

    const verifiedRecipients = await t.query(
      internal.pushRelay.resolveGmailRecipients,
      {
        routingDigest: routingDigest('matching@example.com'),
      },
    );

    expect(verifiedRecipients).toStrictEqual([
      {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('matching-apns-token'),
        pushCleanupGeneration: expect.any(Number),
        routeId: expect.any(String),
        trustedDeviceId: firstConnection.trustedDeviceId,
      },
    ]);
    expect(JSON.stringify(verifiedRecipients)).not.toMatch(
      /accessToken|refreshToken|messageBody|category|classification/iu,
    );
  });

  it('enqueues a legacy Gmail route once during routing-key rotation', async () => {
    expect.assertions(2);
    vi.useFakeTimers();

    const t = convexTest(schema, modules);
    const now = Date.now();
    await t.run(async (ctx) => {
      const productAccountId = await ctx.db.insert('productAccounts', {
        createdAt: now,
        lastSeenAt: now,
        tokenIdentifier: 'legacy-rotation-account',
      });
      const trustedDeviceId = await ctx.db.insert('trustedDevices', {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('legacy-rotation-token'),
        deviceIdentifier: 'legacy-rotation-device',
        lastSeenAt: now,
        platform: 'ios',
        productAccountId,
        registeredAt: now,
      });
      await ctx.db.insert('mailProviderConnections', {
        connectedAt: now,
        emailAddress: 'legacy-rotation@example.com',
        lastVerifiedAt: now,
        productAccountId,
        provider: 'gmail',
        providerAccountIdentifier: 'legacy-rotation-user',
        pushOwnershipVerifiedAt: now,
        pushVerifiedAt: now,
        trustedDeviceId,
        updatedAt: now,
      });
    });

    vi.stubEnv('GMAIL_ROUTING_KEY', 'rotated-routing-test-key');
    vi.stubEnv('GMAIL_ROUTING_KEY_VERSION', '2');
    vi.stubEnv('GMAIL_ROUTING_PREVIOUS_KEY', 'gmail-routing-test-key');
    vi.stubEnv('GMAIL_ROUTING_PREVIOUS_KEY_VERSION', '1');
    vi.stubEnv('GMAIL_PUSH_VERIFICATION_TOKEN', 'push-secret');
    try {
      const response = await t.fetch('/gmail/push?token=push-secret', {
        body: JSON.stringify({
          message: {
            data: btoa(
              JSON.stringify({
                emailAddress: 'legacy-rotation@example.com',
                historyId: 'history-rotation',
              }),
            ),
          },
        }),
        method: 'POST',
      });
      expect(response.status).toBe(204);

      const scheduled = await t.run(async (ctx) =>
        ctx.db.system.query('_scheduled_functions').collect(),
      );
      expect(
        scheduled
          .filter(({ name }) => name.includes('deliverQueuedGmailWakeups'))
          .flatMap(({ args }) => args),
      ).toStrictEqual([
        expect.objectContaining({
          historyId: 'history-rotation',
          recipients: [
            expect.objectContaining({
              apnsToken: apnsToken('legacy-rotation-token'),
            }),
          ],
        }),
      ]);
    } finally {
      vi.stubEnv('GMAIL_PUSH_VERIFICATION_TOKEN', '');
      vi.stubEnv('GMAIL_ROUTING_KEY', 'gmail-routing-test-key');
      vi.stubEnv('GMAIL_ROUTING_KEY_VERSION', '');
      vi.stubEnv('GMAIL_ROUTING_PREVIOUS_KEY', '');
      vi.stubEnv('GMAIL_ROUTING_PREVIOUS_KEY_VERSION', '');
      vi.clearAllTimers();
      vi.useRealTimers();
    }
  });

  it('keeps multiple Gmail verification signals until the matching device verifies', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const productConnection = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    await registerGmailConnection(asUser, {
      emailAddress: 'matching@example.com',
      providerAccountIdentifier: 'gmail-user-001',
      trustedDeviceId: productConnection.trustedDeviceId,
    });
    await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
      routingDigest: routingDigest('matching@example.com'),
      historyId: 'history-first',
    });
    await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
      routingDigest: routingDigest('matching@example.com'),
      historyId: 'history-second',
    });

    await expect(
      asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingIdentityToken,
        ),
        historyId: 'history-first',
        trustedDeviceId: productConnection.trustedDeviceId,
      }),
    ).resolves.toStrictEqual(expect.objectContaining({ verified: true }));
    await expect(
      asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingIdentityToken,
        ),
        historyId: 'history-first',
        trustedDeviceId: productConnection.trustedDeviceId,
      }),
    ).resolves.toStrictEqual(expect.objectContaining({ verified: true }));
  });

  it('keeps a newer Gmail proof timestamp when a delayed signal verifies', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const productConnection = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    await registerGmailConnection(asUser, {
      emailAddress: 'matching@example.com',
      providerAccountIdentifier: 'gmail-user-001',
      trustedDeviceId: productConnection.trustedDeviceId,
    });
    const newerProofAt = Date.now() + 1000;
    await t.run(async (ctx) => {
      const connection = await ctx.db
        .query('mailProviderConnections')
        .withIndex('by_productId_provider_deviceId_providerAccountId', (q) =>
          q
            .eq('productAccountId', productConnection.productAccountId)
            .eq('provider', 'gmail')
            .eq('trustedDeviceId', productConnection.trustedDeviceId),
        )
        .unique();
      expect(connection).not.toBeNull();
      await ctx.db.patch('mailProviderConnections', connection!._id, {
        pushVerificationHistoryId: '100',
        pushVerificationOwnershipVerifiedAt: Date.now(),
        pushVerificationRequestedAt: Date.now(),
        pushOwnershipVerifiedAt: newerProofAt,
        pushVerifiedAt: newerProofAt,
      });
    });

    await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
      routingDigest: routingDigest('matching@example.com'),
      historyId: '100',
    });

    await expect(
      t.run(async (ctx) => {
        const connection = await ctx.db
          .query('mailProviderConnections')
          .withIndex('by_productId_provider_deviceId_providerAccountId', (q) =>
            q
              .eq('productAccountId', productConnection.productAccountId)
              .eq('provider', 'gmail')
              .eq('trustedDeviceId', productConnection.trustedDeviceId),
          )
          .unique();
        return connection?.pushVerifiedAt;
      }),
    ).resolves.toBe(newerProofAt);
  });

  it('requires a Gmail signal received after proof invalidation', async () => {
    expect.assertions(2);
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-01-01T00:00:00.000Z'));
      const t = convexTest(schema, modules);
      const asUser = t.withIdentity(appleIdentity);
      const productConnection = await connectTrusted(t, asUser, {
        deviceIdentifier: 'device-001',
        platform: 'ios',
      });
      await registerGmailConnection(asUser, {
        emailAddress: 'matching@example.com',
        providerAccountIdentifier: 'gmail-user-001',
        trustedDeviceId: productConnection.trustedDeviceId,
      });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('matching-apns-token'),
        trustedDeviceId: productConnection.trustedDeviceId,
      });
      await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
        routingDigest: routingDigest('matching@example.com'),
        historyId: '100',
      });
      await asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingIdentityToken,
        ),
        historyId: '100',
        trustedDeviceId: productConnection.trustedDeviceId,
      });
      vi.advanceTimersByTime(1);
      await t.run(async (ctx) => {
        await ctx.db.patch(
          'trustedDevices',
          productConnection.trustedDeviceId,
          {
            gmailPushProofsInvalidatedAt: Date.now(),
          },
        );
      });

      await expect(
        asUser.action(api.pushRelay.verifyGmailWatch, {
          gmailIdentityToken: matchingIdentityToken,
          opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
            matchingIdentityToken,
          ),
          historyId: '100',
          trustedDeviceId: productConnection.trustedDeviceId,
        }),
      ).resolves.toStrictEqual(expect.objectContaining({ verified: false }));
      await expect(
        t.mutation(internal.pushRelay.enqueueGmailWakeups, {
          routingDigest: routingDigest('matching@example.com'),
          historyId: '100',
        }),
      ).resolves.toStrictEqual({ recipientCount: 1 });
    } finally {
      vi.useRealTimers();
    }
  });

  it('does not refresh a pending Gmail proof requested before invalidation', async () => {
    expect.assertions(1);
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-01-01T00:00:00.000Z'));
      const t = convexTest(schema, modules);
      const asUser = t.withIdentity(appleIdentity);
      const productConnection = await connectTrusted(t, asUser, {
        deviceIdentifier: 'device-001',
        platform: 'ios',
      });
      await registerGmailConnection(asUser, {
        emailAddress: 'matching@example.com',
        providerAccountIdentifier: 'gmail-user-001',
        trustedDeviceId: productConnection.trustedDeviceId,
      });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('matching-apns-token'),
        trustedDeviceId: productConnection.trustedDeviceId,
      });
      await asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingIdentityToken,
        ),
        historyId: '100',
        trustedDeviceId: productConnection.trustedDeviceId,
      });
      vi.advanceTimersByTime(1);
      await t.run(async (ctx) => {
        const connection = await ctx.db
          .query('mailProviderConnections')
          .withIndex('by_productId_provider_deviceId_providerAccountId', (q) =>
            q
              .eq('productAccountId', productConnection.productAccountId)
              .eq('provider', 'gmail')
              .eq('trustedDeviceId', productConnection.trustedDeviceId),
          )
          .unique();
        await ctx.db.patch(
          'trustedDevices',
          productConnection.trustedDeviceId,
          {
            gmailPushProofsInvalidatedAt: Date.now(),
          },
        );
        await ctx.db.patch('mailProviderConnections', connection!._id, {
          pushVerificationHistoryId: '100',
          pushVerificationOwnershipVerifiedAt: Date.now() - 1,
          pushVerificationRequestedAt: Date.now() - 1,
          pushOwnershipVerifiedAt: undefined,
          pushVerifiedAt: undefined,
        });
      });

      await expect(
        t.mutation(internal.pushRelay.enqueueGmailWakeups, {
          routingDigest: routingDigest('matching@example.com'),
          historyId: '100',
        }),
      ).resolves.toStrictEqual({ recipientCount: 0 });
    } finally {
      vi.useRealTimers();
    }
  });

  it('keeps a Gmail verification signal available for another device', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const firstUser = t.withIdentity(appleIdentity);
    const secondUser = t.withIdentity({
      ...appleIdentity,
      subject: 'apple-user-002',
      tokenIdentifier: 'https://appleid.apple.com|apple-user-002',
    });
    const firstConnection = await connectTrusted(t, firstUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    const secondConnection = await connectTrusted(t, secondUser, {
      deviceIdentifier: 'device-002',
      platform: 'ios',
    });
    await registerGmailConnection(firstUser, {
      emailAddress: 'matching@example.com',
      providerAccountIdentifier: 'gmail-user-001',
      trustedDeviceId: firstConnection.trustedDeviceId,
    });
    await registerGmailConnection(secondUser, {
      emailAddress: 'matching@example.com',
      providerAccountIdentifier: 'gmail-user-001',
      trustedDeviceId: secondConnection.trustedDeviceId,
    });
    await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
      routingDigest: routingDigest('matching@example.com'),
      historyId: 'history-shared',
    });

    await expect(
      firstUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingIdentityToken,
        ),
        historyId: 'history-shared',
        trustedDeviceId: firstConnection.trustedDeviceId,
      }),
    ).resolves.toStrictEqual(expect.objectContaining({ verified: true }));
    await expect(
      secondUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingIdentityToken,
        ),
        historyId: 'history-shared',
        trustedDeviceId: secondConnection.trustedDeviceId,
      }),
    ).resolves.toStrictEqual(expect.objectContaining({ verified: true }));
  });

  it('searches the newest Gmail verification signals first', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const productConnection = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    await registerGmailConnection(asUser, {
      emailAddress: 'busy@example.com',
      providerAccountIdentifier: 'gmail-user-001',
      trustedDeviceId: productConnection.trustedDeviceId,
    });
    await t.run(async (ctx) => {
      for (let index = 0; index < 100; index += 1) {
        await ctx.db.insert('gmailPushVerificationSignals', {
          emailAddress: 'busy@example.com',
          historyId: String(index),
          receivedAt: Date.now(),
        });
      }
    });
    await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
      routingDigest: routingDigest('busy@example.com'),
      historyId: '200',
    });

    await expect(
      asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: busyIdentityToken,
        opaqueConnectionId:
          opaqueConnectionIdFromIdentityToken(busyIdentityToken),
        historyId: '150',
        trustedDeviceId: productConnection.trustedDeviceId,
      }),
    ).resolves.toStrictEqual(expect.objectContaining({ verified: true }));
  });

  it('finds the latest Gmail verification signal behind lexically larger history ids', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const productConnection = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    await registerGmailConnection(asUser, {
      emailAddress: 'busy@example.com',
      providerAccountIdentifier: 'gmail-user-001',
      trustedDeviceId: productConnection.trustedDeviceId,
    });
    await t.run(async (ctx) => {
      for (let index = 0; index < 100; index += 1) {
        await ctx.db.insert('gmailPushVerificationSignals', {
          historyId: String(900 + index),
          receivedAt: Date.now() - 1000,
          routingDigest: routingDigest('busy@example.com'),
        });
      }
    });
    await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
      routingDigest: routingDigest('busy@example.com'),
      historyId: '1000',
    });

    await expect(
      asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: busyIdentityToken,
        opaqueConnectionId:
          opaqueConnectionIdFromIdentityToken(busyIdentityToken),
        historyId: '1000',
        trustedDeviceId: productConnection.trustedDeviceId,
      }),
    ).resolves.toStrictEqual(expect.objectContaining({ verified: true }));
  });

  it('expires verification signals without another Gmail push', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const signalId = await t.run((ctx) =>
      ctx.db.insert('gmailPushVerificationSignals', {
        emailAddress: 'quiet@example.com',
        historyId: '100',
        receivedAt: 100,
      }),
    );
    await t.run((ctx) =>
      ctx.db.patch('gmailPushVerificationSignals', signalId, {
        receivedAt: 200,
      }),
    );

    await t.mutation(internal.pushRelay.expireGmailVerificationSignal, {
      receivedAt: 100,
      signalId,
    });
    await expect(
      t.run((ctx) => ctx.db.get('gmailPushVerificationSignals', signalId)),
    ).resolves.not.toBeNull();

    await t.mutation(internal.pushRelay.expireGmailVerificationSignal, {
      receivedAt: 200,
      signalId,
    });
    await expect(
      t.run((ctx) => ctx.db.get('gmailPushVerificationSignals', signalId)),
    ).resolves.toBeNull();
  });

  it('applies the Gmail recipient cap after filtering inactive routes', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const verifiedDeviceId = await t.run(async (ctx) => {
      const productAccountId = await ctx.db.insert('productAccounts', {
        createdAt: Date.now(),
        lastSeenAt: Date.now(),
        tokenIdentifier: 'verified-account',
      });
      for (let index = 0; index < 100; index += 1) {
        const trustedDeviceId = await ctx.db.insert('trustedDevices', {
          deviceIdentifier: `inactive-device-${index}`,
          lastSeenAt: Date.now(),
          platform: 'ios',
          productAccountId,
          registeredAt: Date.now(),
        });
        await ctx.db.insert('mailProviderConnections', {
          connectedAt: Date.now(),
          emailAddress: 'crowded@example.com',
          gmailRoutingDigest: routingDigest('crowded@example.com'),
          gmailRoutingKeyVersion: 1,
          lastVerifiedAt: Date.now(),
          productAccountId,
          provider: 'gmail',
          providerAccountIdentifier: `inactive-${index}`,
          opaqueConnectionId: opaqueConnectionId(`inactive-${index}`),
          pushOwnershipVerifiedAt: Date.now(),
          pushVerifiedAt: Date.now(),
          trustedDeviceId,
          updatedAt: Date.now(),
        });
      }
      const trustedDeviceId = await ctx.db.insert('trustedDevices', {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('verified-token'),
        deviceIdentifier: 'verified-device',
        lastSeenAt: Date.now(),
        platform: 'ios',
        productAccountId,
        registeredAt: Date.now(),
      });
      await ctx.db.insert('mailProviderConnections', {
        connectedAt: Date.now(),
        emailAddress: 'crowded@example.com',
        gmailRoutingDigest: routingDigest('crowded@example.com'),
        gmailRoutingKeyVersion: 1,
        lastVerifiedAt: Date.now(),
        productAccountId,
        provider: 'gmail',
        providerAccountIdentifier: 'verified',
        opaqueConnectionId: opaqueConnectionId('verified'),
        pushOwnershipVerifiedAt: Date.now(),
        pushVerifiedAt: Date.now(),
        trustedDeviceId,
        updatedAt: Date.now(),
      });
      return trustedDeviceId;
    });

    await expect(
      t.query(internal.pushRelay.resolveGmailRecipients, {
        routingDigest: routingDigest('crowded@example.com'),
      }),
    ).resolves.toStrictEqual([
      {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('verified-token'),
        pushCleanupGeneration: expect.any(Number),
        routeId: expect.any(String),
        trustedDeviceId: verifiedDeviceId,
      },
    ]);
  });

  it('filters pending Gmail watch proofs before applying the cap', async () => {
    expect.assertions(1);
    vi.useFakeTimers();

    try {
      const now = Date.now();
      const t = convexTest(schema, modules);
      const pendingDeviceId = await t.run(async (ctx) => {
        const productAccountId = await ctx.db.insert('productAccounts', {
          createdAt: now,
          lastSeenAt: now,
          tokenIdentifier: 'pending-account',
        });
        for (let index = 0; index < 100; index += 1) {
          const trustedDeviceId = await ctx.db.insert('trustedDevices', {
            deviceIdentifier: `non-pending-device-${index}`,
            lastSeenAt: now,
            platform: 'ios',
            productAccountId,
            registeredAt: now,
          });
          await ctx.db.insert('mailProviderConnections', {
            connectedAt: now,
            emailAddress: 'crowded-pending@example.com',
            gmailRoutingDigest: routingDigest('crowded-pending@example.com'),
            gmailRoutingKeyVersion: 1,
            lastVerifiedAt: now,
            productAccountId,
            provider: 'gmail',
            providerAccountIdentifier: `non-pending-${index}`,
            opaqueConnectionId: opaqueConnectionId(`non-pending-${index}`),
            trustedDeviceId,
            updatedAt: now,
          });
        }
        const trustedDeviceId = await ctx.db.insert('trustedDevices', {
          deviceIdentifier: 'pending-device',
          lastSeenAt: now,
          platform: 'ios',
          productAccountId,
          registeredAt: now,
        });
        await ctx.db.insert('mailProviderConnections', {
          connectedAt: now,
          emailAddress: 'crowded-pending@example.com',
          gmailRoutingDigest: routingDigest('crowded-pending@example.com'),
          gmailRoutingKeyVersion: 1,
          lastVerifiedAt: now,
          productAccountId,
          provider: 'gmail',
          providerAccountIdentifier: 'pending',
          opaqueConnectionId: opaqueConnectionId('pending'),
          pushVerificationHistoryId: '100',
          pushVerificationOwnershipVerifiedAt: now,
          pushVerificationRequestedAt: now,
          trustedDeviceId,
          updatedAt: now,
        });
        return trustedDeviceId;
      });

      await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
        routingDigest: routingDigest('crowded-pending@example.com'),
        historyId: '101',
      });
      await t.run(async (ctx) => {
        await ctx.db.patch('trustedDevices', pendingDeviceId, {
          apnsEnvironment: 'production',
          apnsToken: apnsToken('pending-token'),
        });
      });
      await expect(
        t.query(internal.pushRelay.resolveGmailRecipients, {
          routingDigest: routingDigest('crowded-pending@example.com'),
        }),
      ).resolves.toStrictEqual([
        {
          apnsEnvironment: 'production',
          apnsToken: apnsToken('pending-token'),
          pushCleanupGeneration: expect.any(Number),
          routeId: expect.any(String),
          trustedDeviceId: pendingDeviceId,
        },
      ]);
      await t.finishAllScheduledFunctions(vi.runAllTimers);
    } finally {
      vi.useRealTimers();
    }
  });

  it('checks the newest pending Gmail watch proofs before applying the cap', async () => {
    expect.assertions(1);
    vi.useFakeTimers();

    try {
      const now = Date.now();
      const t = convexTest(schema, modules);
      const pendingDeviceId = await t.run(async (ctx) => {
        const productAccountId = await ctx.db.insert('productAccounts', {
          createdAt: now,
          lastSeenAt: now,
          tokenIdentifier: 'newest-pending-account',
        });
        for (let index = 0; index < 100; index += 1) {
          const trustedDeviceId = await ctx.db.insert('trustedDevices', {
            deviceIdentifier: `older-pending-device-${index}`,
            lastSeenAt: now,
            platform: 'ios',
            productAccountId,
            registeredAt: now,
          });
          await ctx.db.insert('mailProviderConnections', {
            connectedAt: now,
            emailAddress: 'many-pending@example.com',
            gmailRoutingDigest: routingDigest('many-pending@example.com'),
            gmailRoutingKeyVersion: 1,
            lastVerifiedAt: now,
            productAccountId,
            provider: 'gmail',
            providerAccountIdentifier: `older-pending-${index}`,
            opaqueConnectionId: opaqueConnectionId(`older-pending-${index}`),
            pushVerificationHistoryId: `${300 + index}`,
            pushVerificationOwnershipVerifiedAt: now - 100 + index,
            pushVerificationRequestedAt: now - 100 + index,
            trustedDeviceId,
            updatedAt: now,
          });
        }
        const trustedDeviceId = await ctx.db.insert('trustedDevices', {
          deviceIdentifier: 'newest-pending-device',
          lastSeenAt: now,
          platform: 'ios',
          productAccountId,
          registeredAt: now,
        });
        await ctx.db.insert('mailProviderConnections', {
          connectedAt: now,
          emailAddress: 'many-pending@example.com',
          gmailRoutingDigest: routingDigest('many-pending@example.com'),
          gmailRoutingKeyVersion: 1,
          lastVerifiedAt: now,
          productAccountId,
          provider: 'gmail',
          providerAccountIdentifier: 'newest-pending',
          opaqueConnectionId: opaqueConnectionId('newest-pending'),
          pushVerificationHistoryId: '200',
          pushVerificationOwnershipVerifiedAt: now,
          pushVerificationRequestedAt: now,
          trustedDeviceId,
          updatedAt: now,
        });
        return trustedDeviceId;
      });

      await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
        routingDigest: routingDigest('many-pending@example.com'),
        historyId: '200',
      });
      await t.run(async (ctx) => {
        await ctx.db.patch('trustedDevices', pendingDeviceId, {
          apnsEnvironment: 'production',
          apnsToken: apnsToken('newest-pending-token'),
        });
      });

      await expect(
        t.query(internal.pushRelay.resolveGmailRecipients, {
          routingDigest: routingDigest('many-pending@example.com'),
        }),
      ).resolves.toStrictEqual([
        {
          apnsEnvironment: 'production',
          apnsToken: apnsToken('newest-pending-token'),
          pushCleanupGeneration: expect.any(Number),
          routeId: expect.any(String),
          trustedDeviceId: pendingDeviceId,
        },
      ]);
      await t.finishAllScheduledFunctions(vi.runAllTimers);
    } finally {
      vi.useRealTimers();
    }
  });

  it('verifies every pending Gmail watch proof in bounded continuations', async () => {
    expect.assertions(1);
    vi.useFakeTimers();

    try {
      const now = Date.now();
      const t = convexTest(schema, modules);
      const connectionIds = await t.run(async (ctx) => {
        const productAccountId = await ctx.db.insert('productAccounts', {
          createdAt: now,
          lastSeenAt: now,
          tokenIdentifier: 'batched-pending-account',
        });
        return Promise.all(
          Array.from({ length: 11 }, async (_, index) => {
            const trustedDeviceId = await ctx.db.insert('trustedDevices', {
              deviceIdentifier: `batched-pending-device-${index}`,
              lastSeenAt: now,
              platform: 'ios',
              productAccountId,
              registeredAt: now,
            });
            return ctx.db.insert('mailProviderConnections', {
              connectedAt: now,
              emailAddress: 'batched-pending@example.com',
              gmailRoutingDigest: routingDigest('batched-pending@example.com'),
              gmailRoutingKeyVersion: 1,
              lastVerifiedAt: now,
              productAccountId,
              provider: 'gmail',
              providerAccountIdentifier: `batched-pending-${index}`,
              opaqueConnectionId: opaqueConnectionId(
                `batched-pending-${index}`,
              ),
              pushVerificationHistoryId: '100',
              pushVerificationOwnershipVerifiedAt: now,
              pushVerificationRequestedAt: now,
              trustedDeviceId,
              updatedAt: now,
            });
          }),
        );
      });

      await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
        routingDigest: routingDigest('batched-pending@example.com'),
        historyId: '101',
      });
      await t.finishAllScheduledFunctions(vi.runAllTimers);

      await expect(
        t.run(async (ctx) =>
          Promise.all(
            connectionIds.map(async (connectionId) => {
              const connection = await ctx.db.get(
                'mailProviderConnections',
                connectionId,
              );
              return connection!.pushVerifiedHistoryId;
            }),
          ),
        ),
      ).resolves.toStrictEqual(Array.from({ length: 11 }, () => '100'));
    } finally {
      vi.useRealTimers();
    }
  });

  it('schedules a wakeup for a route verified by a continuation', async () => {
    expect.assertions(1);
    vi.useFakeTimers();

    try {
      const now = Date.now();
      const t = convexTest(schema, modules);
      await t.run(async (ctx) => {
        const productAccountId = await ctx.db.insert('productAccounts', {
          createdAt: now,
          lastSeenAt: now,
          tokenIdentifier: 'continued-pending-account',
        });
        const trustedDeviceId = await ctx.db.insert('trustedDevices', {
          apnsEnvironment: 'production',
          apnsToken: apnsToken('continued-pending-token'),
          deviceIdentifier: 'continued-pending-device',
          lastSeenAt: now,
          platform: 'ios',
          productAccountId,
          registeredAt: now,
        });
        await ctx.db.insert('mailProviderConnections', {
          connectedAt: now,
          emailAddress: 'continued-pending@example.com',
          gmailRoutingDigest: routingDigest('continued-pending@example.com'),
          gmailRoutingKeyVersion: 1,
          lastVerifiedAt: now,
          opaqueConnectionId: opaqueConnectionId('continued-pending'),
          productAccountId,
          provider: 'gmail',
          providerAccountIdentifier: 'continued-pending',
          pushVerificationHistoryId: '100',
          pushVerificationOwnershipVerifiedAt: now,
          pushVerificationRequestedAt: now,
          trustedDeviceId,
          updatedAt: now,
        });
      });

      await expect(
        t.mutation(
          internal.pushRelay.continuePendingGmailConnectionVerification,
          {
            cursor: null,
            historyId: '101',
            now,
            routingDigest: routingDigest('continued-pending@example.com'),
          },
        ),
      ).resolves.toStrictEqual({ recipientCount: 1 });
    } finally {
      vi.useRealTimers();
    }
  });

  it('verifies a pending Gmail route without paging through verified or expired ones', async () => {
    expect.assertions(2);
    vi.useFakeTimers();

    try {
      const now = Date.now();
      const digest = routingDigest('pending-among-verified@example.com');
      const t = convexTest(schema, modules);
      const pendingConnectionId = await t.run(async (ctx) => {
        const productAccountId = await ctx.db.insert('productAccounts', {
          createdAt: now,
          lastSeenAt: now,
          tokenIdentifier: 'pending-among-verified-account',
        });
        const insertRoute = async (
          index: number,
          proof: Partial<Doc<'mailProviderConnections'>>,
        ) =>
          ctx.db.insert('mailProviderConnections', {
            connectedAt: now,
            emailAddress: 'pending-among-verified@example.com',
            gmailRoutingDigest: digest,
            gmailRoutingKeyVersion: 1,
            lastVerifiedAt: now,
            opaqueConnectionId: opaqueConnectionId(
              `pending-among-verified-${index}`,
            ),
            productAccountId,
            provider: 'gmail',
            providerAccountIdentifier: `pending-among-verified-${index}`,
            trustedDeviceId: await ctx.db.insert('trustedDevices', {
              deviceIdentifier: `pending-among-verified-device-${index}`,
              lastSeenAt: now,
              platform: 'ios',
              productAccountId,
              registeredAt: now,
            }),
            updatedAt: now,
            ...proof,
          });
        await Promise.all(
          Array.from({ length: 11 }, async (_, index) =>
            insertRoute(index, {
              pushOwnershipVerifiedAt: now - 1,
              pushVerifiedAt: now - 1,
              pushVerifiedHistoryId: '90',
            }),
          ),
        );
        // Requests older than the 10-minute signal lifetime are not read either.
        await Promise.all(
          Array.from({ length: 11 }, async (_, index) =>
            insertRoute(index + 12, {
              pushVerificationHistoryId: '100',
              pushVerificationOwnershipVerifiedAt: now - 10 * 60 * 1000 - 1,
              pushVerificationRequestedAt: now - 10 * 60 * 1000 - 1,
            }),
          ),
        );
        return insertRoute(11, {
          pushVerificationHistoryId: '100',
          pushVerificationOwnershipVerifiedAt: now,
          pushVerificationRequestedAt: now,
        });
      });

      await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
        historyId: '101',
        routingDigest: digest,
      });

      const [pending, scheduled] = await t.run(async (ctx) =>
        Promise.all([
          ctx.db.get('mailProviderConnections', pendingConnectionId),
          ctx.db.system.query('_scheduled_functions').collect(),
        ]),
      );
      expect(pending!.pushVerifiedHistoryId).toBe('100');
      expect(
        scheduled.filter(({ name }) =>
          name.includes('continuePendingGmailConnectionVerification'),
        ),
      ).toStrictEqual([]);
    } finally {
      vi.useRealTimers();
    }
  });

  it('reads at most 100 of a digest’s verified Gmail routes, newest first', async () => {
    expect.assertions(1);

    const now = Date.now();
    const digest = routingDigest('crowded-digest@example.com');
    const t = convexTest(schema, modules);
    const newestDeviceId = await t.run(async (ctx) => {
      const productAccountId = await ctx.db.insert('productAccounts', {
        createdAt: now,
        lastSeenAt: now,
        tokenIdentifier: 'crowded-digest-account',
      });
      const insertRoute = async (
        index: number,
        verifiedAt: number,
        apns: Partial<Doc<'trustedDevices'>>,
      ) => {
        const trustedDeviceId = await ctx.db.insert('trustedDevices', {
          deviceIdentifier: `crowded-digest-device-${index}`,
          lastSeenAt: now,
          platform: 'ios',
          productAccountId,
          registeredAt: now,
          ...apns,
        });
        await ctx.db.insert('mailProviderConnections', {
          connectedAt: now,
          emailAddress: 'crowded-digest@example.com',
          gmailRoutingDigest: digest,
          gmailRoutingKeyVersion: 1,
          lastVerifiedAt: now,
          opaqueConnectionId: opaqueConnectionId(`crowded-digest-${index}`),
          productAccountId,
          provider: 'gmail',
          providerAccountIdentifier: `crowded-digest-${index}`,
          pushOwnershipVerifiedAt: verifiedAt,
          pushVerifiedAt: verifiedAt,
          pushVerifiedHistoryId: '100',
          trustedDeviceId,
          updatedAt: now,
        });
        return trustedDeviceId;
      };
      // The oldest route can be woken but lies beyond the 99 newer routes that cannot.
      await insertRoute(0, now - 1000, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('crowded-digest-oldest-token'),
      });
      await Promise.all(
        Array.from({ length: 99 }, async (_, index) =>
          insertRoute(index + 1, now - 500, {}),
        ),
      );
      return insertRoute(100, now, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('crowded-digest-newest-token'),
      });
    });

    await expect(
      t.query(internal.pushRelay.resolveGmailRecipients, {
        routingDigest: digest,
      }),
    ).resolves.toStrictEqual([
      expect.objectContaining({ trustedDeviceId: newestDeviceId }),
    ]);
  });

  it('rejects a spoofed low Gmail history id when the exact email differs', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const productConnection = await connectTrusted(t, asUser, {
      deviceIdentifier: 'attacker-device',
      platform: 'ios',
    });
    await registerGmailConnection(asUser, {
      emailAddress: 'victim@example.com',
      providerAccountIdentifier: 'client-asserted-id',
      trustedDeviceId: productConnection.trustedDeviceId,
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('attacker-device-token'),
      trustedDeviceId: productConnection.trustedDeviceId,
    });

    await expect(
      asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingVictimSubjectIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingVictimSubjectIdentityToken,
        ),
        historyId: '1',
        trustedDeviceId: productConnection.trustedDeviceId,
      }),
    ).rejects.toThrow('Gmail mailbox ownership proof rejected');
    await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
      routingDigest: routingDigest('victim@example.com'),
      historyId: '100',
    });

    await expect(
      t.query(internal.pushRelay.resolveGmailRecipients, {
        routingDigest: routingDigest('victim@example.com'),
      }),
    ).resolves.toStrictEqual([]);
  });

  it('verifies a Gmail watch from a later notification history id', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const productConnection = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    await registerGmailConnection(asUser, {
      emailAddress: 'matching@example.com',
      providerAccountIdentifier: 'gmail-user-001',
      trustedDeviceId: productConnection.trustedDeviceId,
    });

    await expect(
      asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingIdentityToken,
        ),
        historyId: '100',
        trustedDeviceId: productConnection.trustedDeviceId,
      }),
    ).resolves.toStrictEqual(expect.objectContaining({ verified: false }));
    await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
      routingDigest: routingDigest('matching@example.com'),
      historyId: '101',
    });
    await expect(
      asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingIdentityToken,
        ),
        historyId: '100',
        trustedDeviceId: productConnection.trustedDeviceId,
      }),
    ).resolves.toStrictEqual(expect.objectContaining({ verified: true }));
  });

  it('does not regress the verified Gmail history watermark', async () => {
    expect.assertions(3);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const productConnection = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    await registerGmailConnection(asUser, {
      emailAddress: 'matching@example.com',
      providerAccountIdentifier: 'gmail-user-001',
      trustedDeviceId: productConnection.trustedDeviceId,
    });
    await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
      routingDigest: routingDigest('matching@example.com'),
      historyId: '200',
    });
    await expect(
      asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingIdentityToken,
        ),
        historyId: '150',
        trustedDeviceId: productConnection.trustedDeviceId,
      }),
    ).resolves.toStrictEqual(expect.objectContaining({ verified: true }));
    await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
      routingDigest: routingDigest('matching@example.com'),
      historyId: '120',
    });
    await expect(
      asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingIdentityToken,
        ),
        historyId: '100',
        trustedDeviceId: productConnection.trustedDeviceId,
      }),
    ).resolves.toStrictEqual(expect.objectContaining({ verified: true }));
    await expect(
      asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: matchingIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingIdentityToken,
        ),
        historyId: '150',
        trustedDeviceId: productConnection.trustedDeviceId,
      }),
    ).resolves.toStrictEqual(expect.objectContaining({ verified: true }));
  });

  it('rejects mailbox ownership for another Google subject or a malformed proof', async () => {
    expect.assertions(5);

    const nowSpy = vi.spyOn(Date, 'now').mockReturnValue(1_784_000_000_000);
    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const productConnection = await connectTrusted(t, asUser, {
      deviceIdentifier: 'device-001',
      platform: 'ios',
    });
    await registerGmailConnection(asUser, {
      emailAddress: 'victim@example.com',
      providerAccountIdentifier: 'client-asserted-id',
      trustedDeviceId: productConnection.trustedDeviceId,
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'production',
      apnsToken: apnsToken('attacker-device-token'),
      trustedDeviceId: productConnection.trustedDeviceId,
    });
    const verifyVictimWatch = async (gmailIdentityToken: string) =>
      asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken,
        opaqueConnectionId:
          opaqueConnectionIdFromIdentityToken(gmailIdentityToken),
        historyId: 'victim-history-id',
        trustedDeviceId: productConnection.trustedDeviceId,
      });
    await expect(
      verifyVictimWatch(matchingVictimEmailIdentityToken),
    ).rejects.toThrow('Gmail mailbox ownership proof rejected');

    // Proofs for the registered identity that are unverified, expired or malformed fail closed.
    const victimProof = (
      overrides: Parameters<typeof createGoogleIdentityToken>[2],
    ) =>
      createGoogleIdentityToken(
        'victim@example.com',
        'client-asserted-id',
        overrides,
      );
    const [victimHeader, victimClaims, victimSignature] = victimProof({}).split(
      '.',
    );
    const malformedProofOutcomes = await Promise.allSettled(
      [
        victimProof({ claims: { email_verified: false } }),
        victimProof({ claims: { exp: 1_783_999_999 } }),
        `${Buffer.from('not-json').toString('base64url')}.${victimClaims}.${victimSignature}`,
        `${victimHeader}.${victimClaims}.not!base64url`,
      ].map(verifyVictimWatch),
    );
    expect(malformedProofOutcomes).toStrictEqual(
      Array.from({ length: 4 }, () => ({
        reason: expect.objectContaining({
          message: expect.stringContaining(
            'Gmail mailbox ownership proof rejected',
          ),
        }),
        status: 'rejected',
      })),
    );
    // Once the cached signing keys expire, an unknown key identifier refreshes
    // them, and they arrive malformed.
    nowSpy.mockReturnValue(4_000_000_000_000);
    googleSigningKeyFetch.mockResolvedValueOnce(
      Response.json({ keys: 'not-a-key-set' }),
    );
    await expect(
      verifyVictimWatch(victimProof({ keyId: 'rotated-google-key' })),
    ).rejects.toThrow('Gmail mailbox ownership proof rejected');
    nowSpy.mockReturnValue(1_784_000_600_001);

    await expect(
      t.mutation(internal.pushRelay.enqueueGmailWakeups, {
        routingDigest: routingDigest('victim@example.com'),
        historyId: 'victim-history-id',
      }),
    ).resolves.toStrictEqual({ recipientCount: 0 });
    await expect(
      t.query(internal.pushRelay.resolveGmailRecipients, {
        routingDigest: routingDigest('victim@example.com'),
      }),
    ).resolves.toStrictEqual([]);
    nowSpy.mockRestore();
  });

  it('decodes only Gmail Minimal Push Metadata from Pub/Sub and preserves numeric history ID boundaries', () => {
    expect.assertions(4);

    const encodedData = btoa(
      JSON.stringify({
        emailAddress: 'matching@example.com',
        historyId: 'history-123',
        ignoredProviderField: 'not-routed',
      }),
    )
      .replaceAll('+', '-')
      .replaceAll('/', '_')
      .replaceAll('=', '');

    expect(
      decodeGmailPushEnvelope({
        message: {
          data: encodedData,
          messageId: 'pubsub-message-001',
          publishTime: '2026-07-14T09:00:00Z',
        },
        subscription: 'projects/example/subscriptions/gmail-push',
      }),
    ).toStrictEqual({
      emailAddress: 'matching@example.com',
      historyId: 'history-123',
    });

    for (const { expected, historyId } of [
      { historyId: 0, expected: '0' },
      { historyId: 9_007_199_254_740_991, expected: '9007199254740991' },
      { historyId: '18446744073709551615', expected: '18446744073709551615' },
    ]) {
      expect(
        decodeGmailPushEnvelope({
          message: {
            data: btoa(
              JSON.stringify({
                emailAddress: 'matching@example.com',
                historyId,
              }),
            ),
          },
        })?.historyId,
      ).toBe(expected);
    }
  });

  it('preserves UTF-8 Gmail addresses from Pub/Sub in either base64 alphabet', () => {
    expect.assertions(2);

    // This history ID encodes to '+', '/' and padding in standard base64.
    const metadata = JSON.stringify({
      emailAddress: 'josé@example.com',
      historyId: 'h~~~>>>???',
    });

    expect(
      (['base64', 'base64url'] as const).map((encoding) =>
        decodeGmailPushEnvelope({
          message: {
            data: Buffer.from(metadata, 'utf8').toString(encoding),
          },
        }),
      ),
    ).toStrictEqual([
      { emailAddress: 'josé@example.com', historyId: 'h~~~>>>???' },
      { emailAddress: 'josé@example.com', historyId: 'h~~~>>>???' },
    ]);
    expect(Buffer.from(metadata, 'utf8').toString('base64')).toMatch(
      /\+.*\/.*=$/u,
    );
  });

  it('authenticates and validates the Gmail Pub/Sub HTTP ingress', async () => {
    expect.assertions(5);

    vi.stubEnv('GMAIL_PUSH_VERIFICATION_TOKEN', 'push-secret');
    try {
      const t = convexTest(schema, modules);
      const metadata = btoa(
        JSON.stringify({
          emailAddress: 'matching@example.com',
          historyId: 'history-123',
        }),
      );

      const missingToken = await t.fetch('/gmail/push', { method: 'POST' });
      expect(missingToken.status).toBe(401);

      const wrongTokenStatuses = await Promise.all(
        ['wrong', 'push-secre', 'push-secret-extra', ''].map(async (token) => {
          const response = await t.fetch(`/gmail/push?token=${token}`, {
            body: JSON.stringify({ message: { data: metadata } }),
            method: 'POST',
          });
          return response.status;
        }),
      );
      expect(wrongTokenStatuses).toStrictEqual([401, 401, 401, 401]);

      const malformed = await t.fetch('/gmail/push?token=push-secret', {
        body: JSON.stringify({ message: { data: 'not-base64-json' } }),
        method: 'POST',
      });
      expect(malformed.status).toBe(400);

      const malformedStatuses = await Promise.all(
        [
          null,
          { message: {} },
          ...['', -1, 1.5, 9_007_199_254_740_992, null, false, {}, []].map(
            (historyId) => ({
              message: {
                data: btoa(
                  JSON.stringify({
                    emailAddress: 'matching@example.com',
                    historyId,
                  }),
                ),
              },
            }),
          ),
        ].map(async (envelope) => {
          const response = await t.fetch('/gmail/push?token=push-secret', {
            body: JSON.stringify(envelope),
            method: 'POST',
          });
          return response.status;
        }),
      );
      expect(malformedStatuses).toStrictEqual([
        400, 400, 400, 400, 400, 400, 400, 400, 400, 400,
      ]);

      const accepted = await t.fetch('/gmail/push?token=push-secret', {
        body: JSON.stringify({ message: { data: metadata } }),
        method: 'POST',
      });
      expect(accepted.status).toBe(204);
    } finally {
      vi.unstubAllEnvs();
    }
  });

  it('refuses every Gmail push while no verification token is configured', async () => {
    expect.assertions(1);

    vi.stubEnv('GMAIL_PUSH_VERIFICATION_TOKEN', '');
    try {
      const t = convexTest(schema, modules);
      const metadata = btoa(
        JSON.stringify({
          emailAddress: 'matching@example.com',
          historyId: 'history-123',
        }),
      );
      const statuses = await Promise.all(
        ['/gmail/push', '/gmail/push?token='].map(async (path) => {
          const response = await t.fetch(path, {
            body: JSON.stringify({ message: { data: metadata } }),
            method: 'POST',
          });
          return response.status;
        }),
      );
      expect(statuses).toStrictEqual([401, 401]);
    } finally {
      vi.unstubAllEnvs();
    }
  });

  it('authenticates a Gmail push by its Pub/Sub OIDC token', async () => {
    expect.assertions(5);

    const audience = 'https://deployment.convex.site/gmail/push';
    const serviceAccount = 'gmail-push@project.iam.gserviceaccount.com';
    const pushToken = (
      overrides: Parameters<typeof createGoogleIdentityToken>[2] = {},
    ): string =>
      createGoogleIdentityToken(serviceAccount, '111111111111111111111', {
        ...overrides,
        claims: { aud: audience, ...overrides.claims },
      });
    const body = JSON.stringify({
      message: {
        data: btoa(
          JSON.stringify({
            emailAddress: 'matching@example.com',
            historyId: 'history-123',
          }),
        ),
      },
    });
    vi.stubEnv('GMAIL_PUSH_AUDIENCE', audience);
    vi.stubEnv('GMAIL_PUSH_SERVICE_ACCOUNT', serviceAccount);
    vi.stubEnv('GMAIL_PUSH_VERIFICATION_TOKEN', '');
    vi.stubEnv('GMAIL_ROUTING_KEY', 'gmail-routing-test-key');
    try {
      const t = convexTest(schema, modules);
      const push = async (
        headers: Readonly<Record<string, string>>,
        path = '/gmail/push',
      ): Promise<number> => {
        const response = await t.fetch(path, { body, headers, method: 'POST' });
        return response.status;
      };

      await expect(
        push({ authorization: `Bearer ${pushToken()}` }),
      ).resolves.toBe(204);
      // An unknown key id within a minute of the last fetch is refused unfetched.
      const fetches = googleSigningKeyFetch.mock.calls.length;

      const tampered = pushToken().replace(/\.(?<signature>[^.]+)$/u, '.AAAA');
      await expect(
        Promise.all(
          [
            {},
            ...[
              'Bearer',
              `Basic ${pushToken()}`,
              `Bearer ${pushToken()} extra`,
              `Bearer ${tampered}`,
              `Bearer ${pushToken({ keyId: 'unknown-key' })}`,
              `Bearer ${pushToken({ claims: { exp: 1 } })}`,
              `Bearer ${pushToken({ claims: { aud: 'gmail-client-id' } })}`,
              `Bearer ${pushToken({ claims: { iss: 'https://issuer.example' } })}`,
              `Bearer ${pushToken({ claims: { email: 'other@project.iam.gserviceaccount.com' } })}`,
              `Bearer ${pushToken({ claims: { email_verified: false } })}`,
            ].map((authorization) => ({ authorization })),
          ].map(async (headers) => push(headers)),
        ),
      ).resolves.toStrictEqual(Array.from({ length: 11 }, () => 401));
      expect(googleSigningKeyFetch).toHaveBeenCalledTimes(fetches);

      // During the rollout the query-string token still admits a push without a
      // bearer token, but never one whose bearer token fails.
      vi.stubEnv('GMAIL_PUSH_VERIFICATION_TOKEN', 'push-secret');
      const errors = vi.spyOn(console, 'error').mockReturnValue();
      const statuses = await Promise.all([
        push({}, '/gmail/push?token=push-secret'),
        push(
          { authorization: `Bearer ${pushToken({ claims: { exp: 1 } })}` },
          '/gmail/push?token=push-secret',
        ),
      ]);
      const logs = errors.mock.calls.map(String);
      errors.mockRestore();
      expect({ logs, statuses }).toStrictEqual({
        logs: [
          expect.stringContaining('Gmail push used the query-string token'),
        ],
        statuses: [204, 401],
      });

      vi.stubEnv('GMAIL_PUSH_SERVICE_ACCOUNT', '');
      await expect(
        push({ authorization: `Bearer ${pushToken()}` }),
      ).resolves.toBe(401);
    } finally {
      vi.unstubAllEnvs();
    }
  });

  it('verifies a pending Gmail watch from a numeric-history HTTP notification', async () => {
    expect.assertions(3);

    vi.stubEnv('GMAIL_PUSH_VERIFICATION_TOKEN', 'push-secret');
    vi.stubEnv('GMAIL_OAUTH_CLIENT_ID', 'gmail-client-id');
    vi.stubEnv('GMAIL_IDENTITY_BINDING_KEY', 'gmail-identity-binding-test-key');
    vi.stubEnv('GMAIL_ROUTING_KEY', 'gmail-routing-test-key');
    try {
      const t = convexTest(schema, modules);
      const asUser = t.withIdentity(appleIdentity);
      const device = await connectTrusted(t, asUser, {
        deviceIdentifier: 'numeric-history-device',
        platform: 'ios',
      });
      await registerGmailConnection(asUser, {
        emailAddress: 'matching@example.com',
        providerAccountIdentifier: 'gmail-user-001',
        trustedDeviceId: device.trustedDeviceId,
      });
      const proof = {
        gmailIdentityToken: matchingIdentityToken,
        opaqueConnectionId: opaqueConnectionIdFromIdentityToken(
          matchingIdentityToken,
        ),
        historyId: '1234567890',
        trustedDeviceId: device.trustedDeviceId,
      };
      await expect(
        asUser.action(api.pushRelay.verifyGmailWatch, proof),
      ).resolves.toStrictEqual(expect.objectContaining({ verified: false }));

      const response = await t.fetch('/gmail/push?token=push-secret', {
        body: JSON.stringify({
          message: {
            data: btoa(
              JSON.stringify({
                emailAddress: 'matching@example.com',
                historyId: 1_234_567_890,
              }),
            ),
          },
        }),
        method: 'POST',
      });
      expect(response.status).toBe(204);
      await expect(
        asUser.action(api.pushRelay.verifyGmailWatch, proof),
      ).resolves.toStrictEqual(expect.objectContaining({ verified: true }));
    } finally {
      vi.unstubAllEnvs();
    }
  });

  it('sends content-free background requests and handles APNs 410 Unregistered, 400 BadDeviceToken, 400 DeviceTokenNotForTopic, and 400 BadPriority rejections', async () => {
    expect.assertions(12);

    apnsMock.closedRequests = 0;
    apnsMock.connections.length = 0;
    apnsMock.requests.length = 0;
    apnsMock.responseBody = '';
    apnsMock.sessions.length = 0;
    apnsMock.status = 200;
    apnsMock.statusByToken = {};
    apnsMock.stallResponseBody = false;
    vi.stubEnv('APNS_KEY_ID', 'key-id');
    vi.stubEnv('APNS_TEAM_ID', 'team-id');
    vi.stubEnv('GMAIL_OAUTH_CLIENT_ID', 'gmail-client-id');
    vi.stubEnv('GMAIL_IDENTITY_BINDING_KEY', 'gmail-identity-binding-test-key');
    vi.stubEnv('GMAIL_ROUTING_KEY', 'gmail-routing-test-key');
    vi.stubEnv('APNS_PRIVATE_KEY', apnsPrivateKeyPem);
    vi.stubEnv('APNS_TOPIC', 'dev.unwired.mail');
    try {
      const t = convexTest(schema, modules);
      const asUser = t.withIdentity(appleIdentity);
      const goodDevice = await connectTrusted(t, asUser, {
        deviceIdentifier: 'good-device',
        platform: 'ios',
      });
      const goodIdentityToken = createGoogleIdentityToken(
        'good-device@example.com',
        'good-device-gmail',
      );
      await registerGmailConnection(asUser, {
        emailAddress: 'good-device@example.com',
        providerAccountIdentifier: 'good-device-gmail',
        trustedDeviceId: goodDevice.trustedDeviceId,
      });
      await asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken: goodIdentityToken,
        opaqueConnectionId:
          opaqueConnectionIdFromIdentityToken(goodIdentityToken),
        historyId: '100',
        trustedDeviceId: goodDevice.trustedDeviceId,
      });
      await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
        routingDigest: routingDigest('good-device@example.com'),
        historyId: '100',
      });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'sandbox',
        apnsToken: apnsToken('device-token'),
        trustedDeviceId: goodDevice.trustedDeviceId,
      });
      const goodRecipients = await t.query(
        internal.pushRelay.resolveGmailRecipients,
        { routingDigest: routingDigest('good-device@example.com') },
      );
      await t.action(internal.apns.deliverQueuedGmailWakeups, {
        historyId: 'history-123',
        recipients: goodRecipients,
      });

      expect(apnsMock.requests).toHaveLength(1);
      const request = apnsMock.requests[0]!;
      expect({
        authority: request.authority,
        connections: [...apnsMock.connections],
        path: request.headers[':path'],
        priority: request.headers['apns-priority'],
        pushType: request.headers['apns-push-type'],
        sessionErrorListeners: apnsMock.sessions.map((session) =>
          session.listenerCount('error'),
        ),
        topic: request.headers['apns-topic'],
      }).toStrictEqual({
        authority: 'https://api.sandbox.push.apple.com',
        connections: ['https://api.sandbox.push.apple.com'],
        path: `/3/device/${apnsToken('device-token')}`,
        priority: '5',
        pushType: 'background',
        sessionErrorListeners: [1],
        topic: 'dev.unwired.mail',
      });
      expect(parseJson(request.payload)).toStrictEqual({
        aps: { 'content-available': 1 },
        historyId: 'history-123',
        provider: 'gmail',
        routeId: goodRecipients[0]?.routeId,
      });
      expect(request.payload).not.toMatch(
        /email|subject|snippet|body|category|classification|accessToken|refreshToken/iu,
      );

      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('good-device-token'),
        trustedDeviceId: goodDevice.trustedDeviceId,
      });

      const rejections = [
        {
          deviceIdentifier: 'bad-device-unregistered',
          emailAddress: 'bad-unregistered@example.com',
          providerAccountIdentifier: 'bad-unregistered-gmail',
          prunedToken: undefined,
          reason: 'Unregistered',
          remainingRecipients: [],
          status: 410,
        },
        {
          deviceIdentifier: 'bad-device-token',
          emailAddress: 'bad-token@example.com',
          providerAccountIdentifier: 'bad-token-gmail',
          prunedToken: undefined,
          reason: 'BadDeviceToken',
          remainingRecipients: [],
          status: 400,
        },
        {
          deviceIdentifier: 'bad-device-topic',
          emailAddress: 'bad-topic@example.com',
          providerAccountIdentifier: 'bad-topic-gmail',
          prunedToken: undefined,
          reason: 'DeviceTokenNotForTopic',
          remainingRecipients: [],
          status: 400,
        },
        {
          deviceIdentifier: 'bad-device-priority',
          emailAddress: 'bad-priority@example.com',
          providerAccountIdentifier: 'bad-priority-gmail',
          prunedToken: apnsToken('bad-device-token'),
          reason: 'BadPriority',
          remainingRecipients: [
            expect.objectContaining({
              apnsToken: apnsToken('replacement-device-token'),
            }),
          ],
          status: 400,
        },
      ];

      for (const rejection of rejections) {
        apnsMock.connections.length = 0;
        apnsMock.requests.length = 0;
        apnsMock.sessions.length = 0;
        apnsMock.responseBody = JSON.stringify({ reason: rejection.reason });
        apnsMock.statusByToken = {
          [apnsToken('bad-device-token')]: rejection.status,
        };

        const badDevice = await connectTrusted(t, asUser, {
          deviceIdentifier: rejection.deviceIdentifier,
          platform: 'ios',
        });
        const badIdentityToken = createGoogleIdentityToken(
          rejection.emailAddress,
          rejection.providerAccountIdentifier,
        );
        await registerGmailConnection(asUser, {
          emailAddress: rejection.emailAddress,
          providerAccountIdentifier: rejection.providerAccountIdentifier,
          trustedDeviceId: badDevice.trustedDeviceId,
        });
        await asUser.action(api.pushRelay.verifyGmailWatch, {
          gmailIdentityToken: badIdentityToken,
          opaqueConnectionId:
            opaqueConnectionIdFromIdentityToken(badIdentityToken),
          historyId: '100',
          trustedDeviceId: badDevice.trustedDeviceId,
        });
        await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
          routingDigest: routingDigest(rejection.emailAddress),
          historyId: '100',
        });
        await asUser.mutation(api.pushRelay.registerDevice, {
          apnsEnvironment: 'production',
          apnsToken: apnsToken('bad-device-token'),
          trustedDeviceId: badDevice.trustedDeviceId,
        });

        const recipients = await Promise.all(
          [rejection.emailAddress, 'good-device@example.com'].map(
            async (emailAddress) =>
              t.query(internal.pushRelay.resolveGmailRecipients, {
                routingDigest: routingDigest(emailAddress),
              }),
          ),
        );
        await expect(
          t.action(internal.apns.deliverQueuedGmailWakeups, {
            historyId: 'history-124',
            recipients: recipients.flat(),
          }),
        ).resolves.toBeNull();
        const prunedDevice = await t.run(async (ctx) =>
          ctx.db.get('trustedDevices', badDevice.trustedDeviceId),
        );
        await asUser.mutation(api.pushRelay.registerDevice, {
          apnsEnvironment: 'production',
          apnsToken: apnsToken('replacement-device-token'),
          trustedDeviceId: badDevice.trustedDeviceId,
        });
        const remainingRecipients = await t.query(
          internal.pushRelay.resolveGmailRecipients,
          { routingDigest: routingDigest(rejection.emailAddress) },
        );
        expect({
          badAuthority: apnsMock.requests[0]?.authority,
          connections: apnsMock.connections,
          goodPath: apnsMock.requests[1]?.headers[':path'],
          prunedToken: prunedDevice?.apnsToken,
          remainingRecipients,
          sessionErrorListeners: apnsMock.sessions.map((session) =>
            session.listenerCount('error'),
          ),
        }).toStrictEqual({
          badAuthority: 'https://api.push.apple.com',
          connections: ['https://api.push.apple.com'],
          goodPath: `/3/device/${apnsToken('good-device-token')}`,
          prunedToken: rejection.prunedToken,
          remainingRecipients: rejection.remainingRecipients,
          sessionErrorListeners: [1],
        });
      }
    } finally {
      vi.unstubAllEnvs();
    }
  });

  it('times out stalled APNs response bodies', async () => {
    expect.assertions(3);

    vi.useFakeTimers();
    apnsMock.closedRequests = 0;
    apnsMock.connections.length = 0;
    apnsMock.requests.length = 0;
    apnsMock.responseBody = '';
    apnsMock.sessions.length = 0;
    apnsMock.status = 200;
    apnsMock.statusByToken = {};
    apnsMock.stallResponseBody = true;
    vi.stubEnv('APNS_KEY_ID', 'key-id');
    vi.stubEnv('APNS_TEAM_ID', 'team-id');
    vi.stubEnv('GMAIL_OAUTH_CLIENT_ID', 'gmail-client-id');
    vi.stubEnv('GMAIL_IDENTITY_BINDING_KEY', 'gmail-identity-binding-test-key');
    vi.stubEnv('GMAIL_ROUTING_KEY', 'gmail-routing-test-key');
    vi.stubEnv('APNS_PRIVATE_KEY', apnsPrivateKeyPem);
    vi.stubEnv('APNS_TOPIC', 'dev.unwired.mail');
    try {
      const t = convexTest(schema, modules);
      const asUser = t.withIdentity(appleIdentity);
      const device = await connectTrusted(t, asUser, {
        deviceIdentifier: 'stalled-device',
        platform: 'ios',
      });
      const gmailIdentityToken = createGoogleIdentityToken(
        'stalled@example.com',
        'stalled-gmail',
      );
      await registerGmailConnection(asUser, {
        emailAddress: 'stalled@example.com',
        providerAccountIdentifier: 'stalled-gmail',
        trustedDeviceId: device.trustedDeviceId,
      });
      await asUser.action(api.pushRelay.verifyGmailWatch, {
        gmailIdentityToken,
        opaqueConnectionId:
          opaqueConnectionIdFromIdentityToken(gmailIdentityToken),
        historyId: '100',
        trustedDeviceId: device.trustedDeviceId,
      });
      await t.mutation(internal.pushRelay.enqueueGmailWakeups, {
        routingDigest: routingDigest('stalled@example.com'),
        historyId: '100',
      });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'production',
        apnsToken: apnsToken('stalled-device-token'),
        trustedDeviceId: device.trustedDeviceId,
      });
      const delivery = t.action(internal.apns.deliverQueuedGmailWakeups, {
        historyId: 'history-125',
        recipients: await t.query(internal.pushRelay.resolveGmailRecipients, {
          routingDigest: routingDigest('stalled@example.com'),
        }),
      });

      await vi.waitUntil(() => apnsMock.requests.length > 0);
      expect(apnsMock.requests).toHaveLength(1);
      await vi.advanceTimersByTimeAsync(10_000);
      await expect(delivery).resolves.toBeNull();
      expect(apnsMock.closedRequests).toBe(1);
    } finally {
      vi.useRealTimers();
      vi.unstubAllEnvs();
      apnsMock.stallResponseBody = false;
    }
  });

  it('isolates and coalesces Microsoft Graph routes without forwarding provider data', async () => {
    expect.assertions(7);

    vi.useFakeTimers();
    apnsMock.connections.length = 0;
    apnsMock.requests.length = 0;
    apnsMock.responseBody = '';
    apnsMock.sessions.length = 0;
    apnsMock.status = 200;
    apnsMock.statusByToken = {};
    vi.stubEnv('APNS_KEY_ID', 'key-id');
    vi.stubEnv('APNS_TEAM_ID', 'team-id');
    vi.stubEnv('APNS_PRIVATE_KEY', apnsPrivateKeyPem);
    vi.stubEnv('APNS_TOPIC', 'dev.unwired.mail');
    try {
      const t = convexTest(schema, modules);
      const asUser = t.withIdentity(appleIdentity);
      const device = await connectTrusted(t, asUser, {
        deviceIdentifier: 'graph-device',
        platform: 'ios',
      });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'sandbox',
        apnsToken: apnsToken('graph-device-token'),
        trustedDeviceId: device.trustedDeviceId,
      });
      const clientState = 'graph-client-state';
      const clientStateDigest = createHash('sha256')
        .update(clientState)
        .digest('hex');
      const route = await asUser.mutation(
        api.pushRelay.prepareMicrosoftGraphRoute,
        {
          clientStateDigest,
          opaqueConnectionId: 'opaque-graph-connection',
          trustedDeviceId: device.trustedDeviceId,
        },
      );
      await asUser.mutation(api.pushRelay.confirmMicrosoftGraphRoute, {
        clientStateDigest,
        expiresAt: Date.now() + 10 * 60_000,
        routeId: route.routeId,
        subscriptionId: 'graph-subscription',
        trustedDeviceId: device.trustedDeviceId,
      });

      const validation = await t.fetch(
        '/microsoft-graph/push?validationToken=validation-value',
        { method: 'POST' },
      );
      await expect(validation.text()).resolves.toBe('validation-value');
      const notification = {
        clientState,
        resource: 'users/private/messages/provider-message-id',
        resourceData: {
          body: 'provider message content must not cross the boundary',
        },
        subscriptionId: 'graph-subscription',
      };
      const pushURL = `/microsoft-graph/push?routeId=${route.routeId}`;
      for (let index = 0; index < 2; index += 1) {
        const response = await t.fetch(pushURL, {
          body: JSON.stringify({ value: [notification] }),
          headers: { 'content-type': 'application/json' },
          method: 'POST',
        });
        expect(response.status).toBe(202);
      }
      const isolatedResponse = await t.fetch(pushURL, {
        body: JSON.stringify({
          value: [
            {
              ...notification,
              clientState: 'another-route-client-state',
            },
          ],
        }),
        headers: { 'content-type': 'application/json' },
        method: 'POST',
      });
      const oversizedResponse = await t.fetch(pushURL, {
        body: JSON.stringify({
          value: Array.from({ length: 101 }, () => notification),
        }),
        headers: { 'content-type': 'application/json' },
        method: 'POST',
      });
      const malformedResponse = await t.fetch(pushURL, {
        body: JSON.stringify({
          value: [{ ...notification, clientState: 1 }],
        }),
        headers: { 'content-type': 'application/json' },
        method: 'POST',
      });
      const pendingWakeups = await t.run((ctx) =>
        ctx.db.query('microsoftGraphWakeupStates').collect(),
      );
      expect({
        pendingWakeupCount: pendingWakeups.length,
        pendingWakeupRouteId: pendingWakeups[0]?.routeId,
        statuses: [
          isolatedResponse.status,
          oversizedResponse.status,
          malformedResponse.status,
        ],
      }).toStrictEqual({
        pendingWakeupCount: 1,
        pendingWakeupRouteId: route.routeId,
        statuses: [202, 202, 400],
      });

      apnsMock.status = 500;
      // The provider token is signed through Web Crypto, which settles in real time, so each
      // delivery waits for its APNs request before fake timers release the mocked response.
      const failedDelivery = t.action(
        internal.apns.deliverMicrosoftGraphWakeup,
        {
          routeId: route.routeId,
          scheduledAt: pendingWakeups[0]!.scheduledAt,
        },
      );
      await vi.waitUntil(() => apnsMock.requests.length > 0);
      await vi.advanceTimersByTimeAsync(0);
      await failedDelivery;
      const healthJobs = await t.run((ctx) =>
        ctx.db.system.query('_scheduled_functions').collect(),
      );
      const healthBudget = await t.run((ctx) =>
        ctx.db.query('errorReportingServiceHealth').unique(),
      );
      const retainedWakeups = await t.run((ctx) =>
        ctx.db.query('microsoftGraphWakeupStates').collect(),
      );
      expect({
        healthJobs: healthJobs
          .filter((job) => job.name === 'errorReporting:captureServiceHealth')
          .map((job) => job.args),
        attemptCount: retainedWakeups[0]!.attemptCount,
        requestCount: apnsMock.requests.length,
        retainedWakeupCount: retainedWakeups.length,
        retryWasRescheduled:
          retainedWakeups[0]!.scheduledAt > pendingWakeups[0]!.scheduledAt,
      }).toStrictEqual({
        healthJobs: [[{}]],
        attemptCount: 1,
        requestCount: 1,
        retainedWakeupCount: 1,
        retryWasRescheduled: true,
      });

      // A timed-out APNs request stays retryable instead of ending the wakeup.
      vi.setSystemTime(retainedWakeups[0]!.scheduledAt);
      apnsMock.stallResponseBody = true;
      const timedOutDelivery = t.action(
        internal.apns.deliverMicrosoftGraphWakeup,
        {
          routeId: route.routeId,
          scheduledAt: retainedWakeups[0]!.scheduledAt,
        },
      );
      await vi.waitUntil(() => apnsMock.requests.length > 1);
      await vi.advanceTimersByTimeAsync(10_000);
      await timedOutDelivery;
      apnsMock.stallResponseBody = false;
      const timedOutWakeup = await t.run((ctx) =>
        ctx.db.query('microsoftGraphWakeupStates').unique(),
      );
      const retainedHealthBudget = await t.run((ctx) =>
        ctx.db.query('errorReportingServiceHealth').unique(),
      );

      const previousScheduledAt = timedOutWakeup!.scheduledAt;
      await t.run(async (ctx) => {
        await ctx.db.patch(
          'microsoftGraphWakeupStates',
          retainedWakeups[0]!._id,
          { attemptCount: 4 },
        );
      });
      await vi.advanceTimersByTimeAsync(1);
      const newerNotification = await t.fetch(pushURL, {
        body: JSON.stringify({ value: [notification] }),
        headers: { 'content-type': 'application/json' },
        method: 'POST',
      });
      const refreshedWakeup = await t.run((ctx) =>
        ctx.db.query('microsoftGraphWakeupStates').unique(),
      );
      expect({
        attemptCount: refreshedWakeup?.attemptCount,
        scheduledAtChanged:
          refreshedWakeup?.scheduledAt !== previousScheduledAt,
        status: newerNotification.status,
        retainedHealthBudget,
        timedOutAttemptCount: timedOutWakeup?.attemptCount,
        timedOutRetryWasRescheduled:
          previousScheduledAt > retainedWakeups[0]!.scheduledAt,
      }).toStrictEqual({
        attemptCount: 0,
        scheduledAtChanged: false,
        status: 202,
        retainedHealthBudget: healthBudget,
        timedOutAttemptCount: 2,
        timedOutRetryWasRescheduled: true,
      });

      apnsMock.status = 200;
      await t.finishAllScheduledFunctions(vi.runAllTimers);

      const remainingAfterSuccessfulRetry = await t.run((ctx) =>
        ctx.db.query('microsoftGraphWakeupStates').collect(),
      );
      await asUser.mutation(api.pushRelay.confirmMicrosoftGraphRoute, {
        clientStateDigest,
        expiresAt: Date.now() + 10 * 60_000,
        routeId: route.routeId,
        subscriptionId: 'graph-subscription',
        trustedDeviceId: device.trustedDeviceId,
      });
      await t.fetch(pushURL, {
        body: JSON.stringify({ value: [notification] }),
        headers: { 'content-type': 'application/json' },
        method: 'POST',
      });
      const permanentWakeup = await t.run(async (ctx) =>
        ctx.db.query('microsoftGraphWakeupStates').unique(),
      );
      apnsMock.status = 400;
      const permanentDelivery = t.action(
        internal.apns.deliverMicrosoftGraphWakeup,
        {
          routeId: route.routeId,
          scheduledAt: permanentWakeup!.scheduledAt,
        },
      );
      await vi.waitUntil(() => apnsMock.requests.length > 3);
      await vi.advanceTimersByTimeAsync(0);
      await permanentDelivery;
      await t.finishAllScheduledFunctions(vi.runAllTimers);
      const remainingAfterPermanentFailure = await t.run((ctx) =>
        ctx.db.query('microsoftGraphWakeupStates').collect(),
      );
      expect({
        payload: parseJson(apnsMock.requests[0]!.payload),
        payloadContainsProviderData: apnsMock.requests[0]!.payload.includes(
          'provider-message-id',
        ),
        remainingAfterPermanentFailure,
        remainingAfterSuccessfulRetry,
        requestCount: apnsMock.requests.length,
      }).toStrictEqual({
        payload: {
          aps: { 'content-available': 1 },
          provider: 'microsoft-graph',
          routeId: route.routeId,
        },
        payloadContainsProviderData: false,
        remainingAfterPermanentFailure: [],
        remainingAfterSuccessfulRetry: [],
        // Failed, timed-out, successful retry and permanent-failure requests.
        requestCount: 4,
      });
    } finally {
      vi.useRealTimers();
      vi.unstubAllEnvs();
    }
  });

  it('retains a Microsoft Graph notification received before route confirmation', async () => {
    expect.assertions(4);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'graph-preconfirmation-device',
      platform: 'ios',
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('graph-preconfirmation-token'),
      trustedDeviceId: device.trustedDeviceId,
    });
    const clientStateDigest = createHash('sha256')
      .update('graph-preconfirmation-state')
      .digest('hex');
    const route = await asUser.mutation(
      api.pushRelay.prepareMicrosoftGraphRoute,
      {
        clientStateDigest,
        opaqueConnectionId: 'opaque-graph-preconfirmation',
        trustedDeviceId: device.trustedDeviceId,
      },
    );

    await expect(
      t.mutation(internal.pushRelay.enqueueMicrosoftGraphWakeups, {
        notifications: [
          {
            clientStateDigest,
            subscriptionId: 'graph-preconfirmation-subscription',
          },
        ],
        routeId: route.routeId,
      }),
    ).resolves.toStrictEqual({ accepted: 1 });
    const staged = await t.run((ctx) =>
      ctx.db.query('microsoftGraphWakeupStates').unique(),
    );
    expect(staged).toMatchObject({
      clientStateDigest,
      routeId: route.routeId,
      subscriptionId: 'graph-preconfirmation-subscription',
    });

    await asUser.mutation(api.pushRelay.confirmMicrosoftGraphRoute, {
      clientStateDigest,
      expiresAt: Date.now() + 60_000,
      routeId: route.routeId,
      subscriptionId: 'graph-preconfirmation-subscription',
      trustedDeviceId: device.trustedDeviceId,
    });
    const confirmed = await t.run((ctx) =>
      ctx.db.query('microsoftGraphWakeupStates').unique(),
    );
    expect(confirmed?.routeId).toBe(route.routeId);
    await expect(
      t.mutation(internal.pushRelay.claimMicrosoftGraphWakeup, {
        routeId: route.routeId,
        scheduledAt: confirmed!.scheduledAt,
      }),
    ).resolves.toMatchObject({
      apnsToken: apnsToken('graph-preconfirmation-token'),
      routeId: route.routeId,
    });
  });

  it("enqueues one request's Microsoft Graph notifications together, refusing a foreign client state and an oversized batch", async () => {
    expect.assertions(2);
    // Scheduled deliveries stay queued, so the schedule can be read.
    vi.useFakeTimers();
    onTestFinished(() => {
      vi.useRealTimers();
    });

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'graph-batch-device',
      platform: 'ios',
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('graph-batch-token'),
      trustedDeviceId: device.trustedDeviceId,
    });
    const digest = (state: string) =>
      createHash('sha256').update(state).digest('hex');
    const clientStateDigest = digest('graph-batch-state');
    const route = await asUser.mutation(
      api.pushRelay.prepareMicrosoftGraphRoute,
      {
        clientStateDigest,
        opaqueConnectionId: 'opaque-graph-batch',
        trustedDeviceId: device.trustedDeviceId,
      },
    );
    await asUser.mutation(api.pushRelay.confirmMicrosoftGraphRoute, {
      clientStateDigest,
      expiresAt: Date.now() + 60_000,
      routeId: route.routeId,
      subscriptionId: 'graph-batch-subscription',
      trustedDeviceId: device.trustedDeviceId,
    });
    const active = {
      clientStateDigest,
      subscriptionId: 'graph-batch-subscription',
    };

    await expect(
      t.mutation(internal.pushRelay.enqueueMicrosoftGraphWakeups, {
        notifications: Array.from({ length: 101 }, () => active),
        routeId: route.routeId,
      }),
    ).rejects.toThrow('Too many Microsoft Graph notifications');
    const accepted = await t.mutation(
      internal.pushRelay.enqueueMicrosoftGraphWakeups,
      {
        notifications: [
          active,
          { ...active, clientStateDigest: digest('another-route-state') },
          { ...active, subscriptionId: 'graph-batch-other-subscription' },
          active,
        ],
        routeId: route.routeId,
      },
    );
    const wakeups = await t.run((ctx) =>
      ctx.db.query('microsoftGraphWakeupStates').collect(),
    );
    const jobs = await t.run((ctx) =>
      ctx.db.system.query('_scheduled_functions').collect(),
    );

    expect({
      accepted,
      deliveries: jobs
        .filter(({ name }) => name === 'apns:deliverMicrosoftGraphWakeup')
        .map(({ args }) => args[0]),
      wakeups: wakeups.map(({ routeId, subscriptionId }) => ({
        routeId,
        subscriptionId,
      })),
    }).toStrictEqual({
      accepted: { accepted: 2 },
      deliveries: [
        { routeId: route.routeId, scheduledAt: wakeups[0]!.scheduledAt },
      ],
      wakeups: [
        { routeId: route.routeId, subscriptionId: 'graph-batch-subscription' },
      ],
    });
  });

  it('ends a Microsoft Graph wakeup whose claimed deliveries never complete', async () => {
    expect.assertions(1);
    // Scheduled deliveries stay queued, so only the claims below run.
    vi.useFakeTimers();
    onTestFinished(() => {
      vi.useRealTimers();
    });

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'graph-lease-device',
      platform: 'ios',
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('graph-lease-token'),
      trustedDeviceId: device.trustedDeviceId,
    });
    const clientStateDigest = createHash('sha256')
      .update('graph-lease-state')
      .digest('hex');
    const route = await asUser.mutation(
      api.pushRelay.prepareMicrosoftGraphRoute,
      {
        clientStateDigest,
        opaqueConnectionId: 'opaque-graph-lease',
        trustedDeviceId: device.trustedDeviceId,
      },
    );
    await asUser.mutation(api.pushRelay.confirmMicrosoftGraphRoute, {
      clientStateDigest,
      expiresAt: Date.now() + 60_000,
      routeId: route.routeId,
      subscriptionId: 'graph-lease-subscription',
      trustedDeviceId: device.trustedDeviceId,
    });
    await t.mutation(internal.pushRelay.enqueueMicrosoftGraphWakeups, {
      notifications: [
        { clientStateDigest, subscriptionId: 'graph-lease-subscription' },
      ],
      routeId: route.routeId,
    });
    const wakeup = await t.run((ctx) =>
      ctx.db.query('microsoftGraphWakeupStates').unique(),
    );
    // Each claim's delivery is lost before it completes, so only its lease claims it again.
    const claims = [];
    const states = [];
    for (let index = 0; index < 6; index += 1) {
      claims.push(
        await t.mutation(internal.pushRelay.claimMicrosoftGraphWakeup, {
          routeId: route.routeId,
          scheduledAt: wakeup!.scheduledAt,
        }),
      );
      states.push(
        await t.run((ctx) =>
          ctx.db.query('microsoftGraphWakeupStates').unique(),
        ),
      );
    }
    const jobs = await t.run((ctx) =>
      ctx.db.system.query('_scheduled_functions').collect(),
    );

    expect({
      claims,
      deliveries: jobs
        .filter(({ name }) => name === 'apns:deliverMicrosoftGraphWakeup')
        .map(({ args }) => args[0]),
      states,
    }).toMatchObject({
      claims: [
        ...Array.from({ length: 5 }, () => ({ routeId: route.routeId })),
        null,
      ],
      // The enqueued delivery and one lease per claimed attempt; the ended wakeup adds none.
      deliveries: Array.from({ length: 6 }, () => ({
        routeId: route.routeId,
        scheduledAt: wakeup!.scheduledAt,
      })),
      states: [
        ...[1, 2, 3, 4, 5].map((attemptCount) => ({ attemptCount })),
        null,
      ],
    });
  });

  it('counts a failed Microsoft Graph attempt that a newer notification overtook', async () => {
    expect.assertions(1);
    // Scheduled deliveries stay queued, so only the calls below run.
    vi.useFakeTimers();
    onTestFinished(() => {
      vi.useRealTimers();
    });

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'graph-overtaken-device',
      platform: 'ios',
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('graph-overtaken-token'),
      trustedDeviceId: device.trustedDeviceId,
    });
    const clientStateDigest = createHash('sha256')
      .update('graph-overtaken-state')
      .digest('hex');
    const route = await asUser.mutation(
      api.pushRelay.prepareMicrosoftGraphRoute,
      {
        clientStateDigest,
        opaqueConnectionId: 'opaque-graph-overtaken',
        trustedDeviceId: device.trustedDeviceId,
      },
    );
    await asUser.mutation(api.pushRelay.confirmMicrosoftGraphRoute, {
      clientStateDigest,
      expiresAt: Date.now() + 120_000,
      routeId: route.routeId,
      subscriptionId: 'graph-overtaken-subscription',
      trustedDeviceId: device.trustedDeviceId,
    });
    const notify = () =>
      t.mutation(internal.pushRelay.enqueueMicrosoftGraphWakeups, {
        notifications: [
          { clientStateDigest, subscriptionId: 'graph-overtaken-subscription' },
        ],
        routeId: route.routeId,
      });
    await notify();
    const wakeup = await t.run((ctx) =>
      ctx.db.query('microsoftGraphWakeupStates').unique(),
    );
    const schedule = {
      routeId: route.routeId,
      scheduledAt: wakeup!.scheduledAt,
    };
    await t.mutation(internal.pushRelay.claimMicrosoftGraphWakeup, schedule);

    // A newer notification restarts the count while the claimed delivery is still failing.
    vi.setSystemTime(wakeup!.scheduledAt + 1000);
    await notify();
    await t.mutation(internal.pushRelay.completeMicrosoftGraphWakeup, {
      ...schedule,
      delivered: false,
    });

    await expect(
      t.run((ctx) => ctx.db.query('microsoftGraphWakeupStates').unique()),
    ).resolves.toMatchObject({
      attemptCount: 1,
      scheduledAt: wakeup!.scheduledAt + 60_000,
    });
  });

  it('rejects Microsoft Graph wakeups after Apple revocation succeeds', async () => {
    expect.assertions(4);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'graph-deleting-device',
      platform: 'ios',
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('graph-deleting-token'),
      trustedDeviceId: device.trustedDeviceId,
    });
    const clientStateDigest = createHash('sha256')
      .update('graph-deleting-state')
      .digest('hex');
    const route = await asUser.mutation(
      api.pushRelay.prepareMicrosoftGraphRoute,
      {
        clientStateDigest,
        opaqueConnectionId: 'opaque-graph-deleting',
        trustedDeviceId: device.trustedDeviceId,
      },
    );
    await asUser.mutation(api.pushRelay.confirmMicrosoftGraphRoute, {
      clientStateDigest,
      expiresAt: Date.now() + 60_000,
      routeId: route.routeId,
      subscriptionId: 'graph-deleting-subscription',
      trustedDeviceId: device.trustedDeviceId,
    });
    const pending = await t.mutation(
      internal.pushRelay.enqueueMicrosoftGraphWakeups,
      {
        notifications: [
          { clientStateDigest, subscriptionId: 'graph-deleting-subscription' },
        ],
        routeId: route.routeId,
      },
    );
    expect(pending).toStrictEqual({ accepted: 1 });
    const wakeup = await t.run((ctx) =>
      ctx.db.query('microsoftGraphWakeupStates').unique(),
    );
    await t.run(async (ctx) => {
      await ctx.db.insert('productAccountDeletionRequests', {
        phase: 'revocation-pending',
        productAccountId: device.productAccountId,
        requestedAt: Date.now() - 1,
        requestedByTrustedDeviceId: device.trustedDeviceId,
        revocationSucceededAt: Date.now(),
        tokenIdentifier: appleIdentity.tokenIdentifier,
        updatedAt: Date.now() - 1,
      });
    });

    await expect(
      t.mutation(internal.pushRelay.enqueueMicrosoftGraphWakeups, {
        notifications: [
          { clientStateDigest, subscriptionId: 'graph-deleting-subscription' },
        ],
        routeId: route.routeId,
      }),
    ).resolves.toStrictEqual({ accepted: 0 });
    await expect(
      t.mutation(internal.pushRelay.claimMicrosoftGraphWakeup, {
        routeId: route.routeId,
        scheduledAt: wakeup!.scheduledAt,
      }),
    ).resolves.toBeNull();
    await expect(
      t.run((ctx) => ctx.db.query('microsoftGraphWakeupStates').collect()),
    ).resolves.toHaveLength(0);
  });

  it('rejects stale Microsoft Graph wakeups after deletion creates a tombstone', async () => {
    expect.assertions(4);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'graph-tombstoned-device',
      platform: 'ios',
    });
    await asUser.mutation(api.pushRelay.registerDevice, {
      apnsEnvironment: 'sandbox',
      apnsToken: apnsToken('graph-tombstoned-token'),
      trustedDeviceId: device.trustedDeviceId,
    });
    const clientStateDigest = createHash('sha256')
      .update('graph-tombstoned-state')
      .digest('hex');
    const route = await asUser.mutation(
      api.pushRelay.prepareMicrosoftGraphRoute,
      {
        clientStateDigest,
        opaqueConnectionId: 'opaque-graph-tombstoned',
        trustedDeviceId: device.trustedDeviceId,
      },
    );
    await asUser.mutation(api.pushRelay.confirmMicrosoftGraphRoute, {
      clientStateDigest,
      expiresAt: Date.now() + 60_000,
      routeId: route.routeId,
      subscriptionId: 'graph-tombstoned-subscription',
      trustedDeviceId: device.trustedDeviceId,
    });
    await expect(
      t.mutation(internal.pushRelay.enqueueMicrosoftGraphWakeups, {
        notifications: [
          {
            clientStateDigest,
            subscriptionId: 'graph-tombstoned-subscription',
          },
        ],
        routeId: route.routeId,
      }),
    ).resolves.toStrictEqual({ accepted: 1 });
    const wakeup = await t.run((ctx) =>
      ctx.db.query('microsoftGraphWakeupStates').unique(),
    );
    await t.run(async (ctx) => {
      await ctx.db.insert('productAccountDeletionTombstones', {
        deletedAt: Date.now(),
        productAccountId: device.productAccountId,
        tokenIdentifier: appleIdentity.tokenIdentifier,
      });
      // Deleting an account also tombstones each Linked Sign-In.
      await ctx.db.insert('productAccountDeletionTombstones', {
        deletedAt: Date.now(),
        productAccountId: device.productAccountId,
        tokenIdentifier: 'https://accounts.google.com|graph-tombstoned-linked',
      });
    });

    await expect(
      t.mutation(internal.pushRelay.enqueueMicrosoftGraphWakeups, {
        notifications: [
          {
            clientStateDigest,
            subscriptionId: 'graph-tombstoned-subscription',
          },
        ],
        routeId: route.routeId,
      }),
    ).resolves.toStrictEqual({ accepted: 0 });
    await expect(
      t.mutation(internal.pushRelay.claimMicrosoftGraphWakeup, {
        routeId: route.routeId,
        scheduledAt: wakeup!.scheduledAt,
      }),
    ).resolves.toBeNull();
    await expect(
      t.run((ctx) => ctx.db.query('microsoftGraphWakeupStates').collect()),
    ).resolves.toHaveLength(0);
  });

  it('caps Microsoft Graph routes per trusted device', async () => {
    expect.assertions(2);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'graph-route-cap-device',
      platform: 'ios',
    });
    await t.run(async (ctx) => {
      await Promise.all(
        Array.from({ length: 20 }, async (_, index) => {
          await ctx.db.insert('mailProviderConnections', {
            connectedAt: index,
            lastVerifiedAt: index,
            opaqueConnectionId: `opaque-graph-${String(index)}`,
            productAccountId: device.productAccountId,
            provider: 'microsoft-graph',
            trustedDeviceId: device.trustedDeviceId,
            updatedAt: index,
          });
        }),
      );
    });

    await expect(
      asUser.mutation(api.pushRelay.prepareMicrosoftGraphRoute, {
        clientStateDigest: 'new-client-state-digest',
        opaqueConnectionId: 'opaque-graph-over-limit',
        trustedDeviceId: device.trustedDeviceId,
      }),
    ).rejects.toThrow('Microsoft Graph connection limit reached');
    await expect(
      asUser.mutation(api.pushRelay.prepareMicrosoftGraphRoute, {
        clientStateDigest: 'replacement-client-state-digest',
        opaqueConnectionId: 'opaque-graph-0',
        trustedDeviceId: device.trustedDeviceId,
      }),
    ).resolves.toStrictEqual({ routeId: expect.any(String) });
  });

  it('rejects unauthenticated and cross-account Graph route mutations', async () => {
    expect.assertions(1);

    const t = convexTest(schema, modules);
    const firstUser = t.withIdentity(appleIdentity);
    const firstDevice = await connectTrusted(t, firstUser, {
      deviceIdentifier: 'graph-first-device',
      platform: 'ios',
    });
    const otherUser = t.withIdentity({
      ...appleIdentity,
      subject: 'apple-user-002',
      tokenIdentifier: 'https://appleid.apple.com|apple-user-002',
    });
    await connectTrusted(t, otherUser, {
      deviceIdentifier: 'graph-other-device',
      platform: 'ios',
    });
    const routeArgs = {
      clientStateDigest: 'graph-route-digest',
      opaqueConnectionId: 'opaque-graph-auth',
      trustedDeviceId: firstDevice.trustedDeviceId,
    };
    const route = await firstUser.mutation(
      api.pushRelay.prepareMicrosoftGraphRoute,
      routeArgs,
    );
    const confirmationArgs = {
      clientStateDigest: routeArgs.clientStateDigest,
      expiresAt: Date.now() + 60_000,
      routeId: route.routeId,
      subscriptionId: 'graph-auth-subscription',
      trustedDeviceId: firstDevice.trustedDeviceId,
    };
    const removalArgs = {
      opaqueConnectionId: routeArgs.opaqueConnectionId,
      trustedDeviceId: firstDevice.trustedDeviceId,
    };

    const results = await Promise.allSettled([
      t.mutation(api.pushRelay.prepareMicrosoftGraphRoute, routeArgs),
      t.mutation(api.pushRelay.confirmMicrosoftGraphRoute, confirmationArgs),
      t.mutation(api.pushRelay.removeMicrosoftGraphRoute, removalArgs),
      otherUser.mutation(api.pushRelay.prepareMicrosoftGraphRoute, routeArgs),
      otherUser.mutation(
        api.pushRelay.confirmMicrosoftGraphRoute,
        confirmationArgs,
      ),
      otherUser.mutation(api.pushRelay.removeMicrosoftGraphRoute, removalArgs),
    ]);

    expect(
      results.map((result) => String(Reflect.get(result, 'reason'))),
    ).toStrictEqual([
      expect.stringContaining('Authentication required'),
      expect.stringContaining('Authentication required'),
      expect.stringContaining('Authentication required'),
      expect.stringContaining('Trusted device required'),
      expect.stringContaining('Trusted device required'),
      expect.stringContaining('Trusted device required'),
    ]);
  });

  it('rejects a stale Microsoft Graph subscription confirmation', async () => {
    expect.assertions(3);

    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'graph-confirmation-device',
      platform: 'ios',
    });
    const firstDigest = createHash('sha256')
      .update('first-state')
      .digest('hex');
    const secondDigest = createHash('sha256')
      .update('second-state')
      .digest('hex');
    const firstRoute = await asUser.mutation(
      api.pushRelay.prepareMicrosoftGraphRoute,
      {
        clientStateDigest: firstDigest,
        opaqueConnectionId: 'opaque-graph-confirmation',
        trustedDeviceId: device.trustedDeviceId,
      },
    );
    const secondRoute = await asUser.mutation(
      api.pushRelay.prepareMicrosoftGraphRoute,
      {
        clientStateDigest: secondDigest,
        opaqueConnectionId: 'opaque-graph-confirmation',
        trustedDeviceId: device.trustedDeviceId,
      },
    );

    expect(secondRoute.routeId).toBe(firstRoute.routeId);
    await expect(
      asUser.mutation(api.pushRelay.confirmMicrosoftGraphRoute, {
        clientStateDigest: firstDigest,
        expiresAt: Date.now() + 60_000,
        routeId: firstRoute.routeId,
        subscriptionId: 'stale-subscription',
        trustedDeviceId: device.trustedDeviceId,
      }),
    ).rejects.toThrow('Microsoft Graph route rejected');
    await expect(
      asUser.mutation(api.pushRelay.confirmMicrosoftGraphRoute, {
        clientStateDigest: secondDigest,
        expiresAt: Date.now() + 60_000,
        routeId: secondRoute.routeId,
        subscriptionId: 'current-subscription',
        trustedDeviceId: device.trustedDeviceId,
      }),
    ).resolves.toStrictEqual({ routeId: secondRoute.routeId });
  });

  it('keeps a confirmed Microsoft Graph route active while preparing its replacement', async () => {
    expect.hasAssertions();
    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'graph-replacement-device',
      platform: 'ios',
    });
    const firstDigest = createHash('sha256')
      .update('active-state')
      .digest('hex');
    const replacementDigest = createHash('sha256')
      .update('replacement-state')
      .digest('hex');
    const route = await asUser.mutation(
      api.pushRelay.prepareMicrosoftGraphRoute,
      {
        clientStateDigest: firstDigest,
        opaqueConnectionId: 'opaque-graph-replacement',
        trustedDeviceId: device.trustedDeviceId,
      },
    );
    await asUser.mutation(api.pushRelay.confirmMicrosoftGraphRoute, {
      clientStateDigest: firstDigest,
      expiresAt: Date.now() + 120_000,
      routeId: route.routeId,
      subscriptionId: 'active-subscription',
      trustedDeviceId: device.trustedDeviceId,
    });

    await asUser.mutation(api.pushRelay.prepareMicrosoftGraphRoute, {
      clientStateDigest: replacementDigest,
      opaqueConnectionId: 'opaque-graph-replacement',
      trustedDeviceId: device.trustedDeviceId,
    });
    const prepared = await t.run((ctx) =>
      ctx.db.get('mailProviderConnections', route.routeId),
    );
    expect(prepared).toMatchObject({
      microsoftClientStateDigest: firstDigest,
      microsoftPendingClientStateDigest: replacementDigest,
      microsoftSubscriptionId: 'active-subscription',
    });
    const activePush = await t.fetch(
      `/microsoft-graph/push?routeId=${route.routeId}`,
      {
        body: JSON.stringify({
          value: [
            {
              clientState: 'active-state',
              subscriptionId: 'active-subscription',
            },
          ],
        }),
        headers: { 'content-type': 'application/json' },
        method: 'POST',
      },
    );
    expect(activePush.status).toBe(202);
    const pendingWakeup = await t.run((ctx) =>
      ctx.db.query('microsoftGraphWakeupStates').unique(),
    );
    expect(pendingWakeup?.routeId).toBe(route.routeId);

    await asUser.mutation(api.pushRelay.confirmMicrosoftGraphRoute, {
      clientStateDigest: firstDigest,
      expiresAt: Date.now() + 120_000,
      routeId: route.routeId,
      subscriptionId: 'active-subscription',
      trustedDeviceId: device.trustedDeviceId,
    });
    const renewed = await t.run((ctx) =>
      ctx.db.get('mailProviderConnections', route.routeId),
    );
    expect(renewed).toMatchObject({
      microsoftClientStateDigest: firstDigest,
      microsoftPendingClientStateDigest: replacementDigest,
      microsoftSubscriptionId: 'active-subscription',
    });

    await asUser.mutation(api.pushRelay.confirmMicrosoftGraphRoute, {
      clientStateDigest: replacementDigest,
      expiresAt: Date.now() + 120_000,
      routeId: route.routeId,
      subscriptionId: 'replacement-subscription',
      trustedDeviceId: device.trustedDeviceId,
    });
    const confirmed = await t.run((ctx) =>
      ctx.db.get('mailProviderConnections', route.routeId),
    );
    const retainedWakeup = await t.run((ctx) =>
      ctx.db.query('microsoftGraphWakeupStates').unique(),
    );
    expect({
      clientStateDigest: confirmed?.microsoftClientStateDigest,
      pendingClientStateDigest: confirmed?.microsoftPendingClientStateDigest,
      retainedWakeup: {
        clientStateDigest: retainedWakeup?.clientStateDigest,
        routeId: retainedWakeup?.routeId,
        subscriptionId: retainedWakeup?.subscriptionId,
      },
      subscriptionId: confirmed?.microsoftSubscriptionId,
    }).toStrictEqual({
      clientStateDigest: replacementDigest,
      pendingClientStateDigest: undefined,
      retainedWakeup: {
        clientStateDigest: replacementDigest,
        routeId: route.routeId,
        subscriptionId: 'replacement-subscription',
      },
      subscriptionId: 'replacement-subscription',
    });
  });

  it('rolls back only the matching failed Microsoft Graph preparation', async () => {
    expect.hasAssertions();
    const t = convexTest(schema, modules);
    const asUser = t.withIdentity(appleIdentity);
    const device = await connectTrusted(t, asUser, {
      deviceIdentifier: 'graph-rollback-device',
      platform: 'ios',
    });
    const firstDigest = createHash('sha256').update('first').digest('hex');
    const replacementDigest = createHash('sha256')
      .update('replacement')
      .digest('hex');
    const route = await asUser.mutation(
      api.pushRelay.prepareMicrosoftGraphRoute,
      {
        clientStateDigest: firstDigest,
        opaqueConnectionId: 'opaque-graph-rollback',
        trustedDeviceId: device.trustedDeviceId,
      },
    );
    await asUser.mutation(api.pushRelay.confirmMicrosoftGraphRoute, {
      clientStateDigest: firstDigest,
      expiresAt: Date.now() + 120_000,
      routeId: route.routeId,
      subscriptionId: 'active-subscription',
      trustedDeviceId: device.trustedDeviceId,
    });
    await asUser.mutation(api.pushRelay.prepareMicrosoftGraphRoute, {
      clientStateDigest: replacementDigest,
      opaqueConnectionId: 'opaque-graph-rollback',
      trustedDeviceId: device.trustedDeviceId,
    });

    await expect(
      asUser.mutation(api.pushRelay.rollbackMicrosoftGraphRoute, {
        clientStateDigest: replacementDigest,
        routeId: route.routeId,
        trustedDeviceId: device.trustedDeviceId,
      }),
    ).resolves.toStrictEqual({ rolledBack: true });
    const retained = await t.run((ctx) =>
      ctx.db.get('mailProviderConnections', route.routeId),
    );
    expect(retained).toMatchObject({
      microsoftClientStateDigest: firstDigest,
      microsoftSubscriptionId: 'active-subscription',
    });
    expect(retained?.microsoftPendingClientStateDigest).toBeUndefined();

    const unconfirmed = await asUser.mutation(
      api.pushRelay.prepareMicrosoftGraphRoute,
      {
        clientStateDigest: replacementDigest,
        opaqueConnectionId: 'opaque-graph-unconfirmed',
        trustedDeviceId: device.trustedDeviceId,
      },
    );
    await expect(
      asUser.mutation(api.pushRelay.rollbackMicrosoftGraphRoute, {
        clientStateDigest: replacementDigest,
        routeId: unconfirmed.routeId,
        trustedDeviceId: device.trustedDeviceId,
      }),
    ).resolves.toStrictEqual({ rolledBack: true });
    await expect(
      t.run((ctx) =>
        ctx.db.get('mailProviderConnections', unconfirmed.routeId),
      ),
    ).resolves.toBeNull();
  });

  it.each(['rolled back', 'left unconfirmed'])(
    'delivers later Microsoft Graph notifications after a staged replacement is %s',
    async (outcome) => {
      expect.assertions(2);
      // Scheduled deliveries stay queued, so the test decides which ones run.
      vi.useFakeTimers();
      onTestFinished(() => {
        vi.useRealTimers();
      });
      const t = convexTest(schema, modules);
      const asUser = t.withIdentity(appleIdentity);
      const { trustedDeviceId } = await connectTrusted(t, asUser, {
        deviceIdentifier: 'graph-staged-device',
        platform: 'ios',
      });
      await asUser.mutation(api.pushRelay.registerDevice, {
        apnsEnvironment: 'sandbox',
        apnsToken: apnsToken('graph-staged-token'),
        trustedDeviceId,
      });
      const prepare = (clientStateDigest: string) =>
        asUser.mutation(api.pushRelay.prepareMicrosoftGraphRoute, {
          clientStateDigest,
          opaqueConnectionId: 'opaque-graph-staged',
          trustedDeviceId,
        });
      const { routeId } = await prepare('active');
      await asUser.mutation(api.pushRelay.confirmMicrosoftGraphRoute, {
        clientStateDigest: 'active',
        expiresAt: Date.now() + 120_000,
        routeId,
        subscriptionId: 'active-subscription',
        trustedDeviceId,
      });
      await prepare('replacement');
      const notify = (name: string) =>
        t.mutation(internal.pushRelay.enqueueMicrosoftGraphWakeups, {
          notifications: [
            { clientStateDigest: name, subscriptionId: `${name}-subscription` },
          ],
          routeId,
        });
      // The staged delivery finds nothing to deliver and leaves no job behind.
      await notify('replacement');
      await t.finishAllScheduledFunctions(vi.runAllTimers);

      await (outcome === 'rolled back'
        ? asUser.mutation(api.pushRelay.rollbackMicrosoftGraphRoute, {
            clientStateDigest: 'replacement',
            routeId,
            trustedDeviceId,
          })
        : notify('active'));

      const jobs = await t.run((ctx) =>
        ctx.db.system.query('_scheduled_functions').collect(),
      );
      const pending = jobs.filter(
        ({ name, state }) =>
          name === 'apns:deliverMicrosoftGraphWakeup' &&
          state.kind === 'pending',
      );
      expect(pending).toHaveLength(1);
      await expect(
        t.mutation(
          internal.pushRelay.claimMicrosoftGraphWakeup,
          pending[0]!.args[0],
        ),
      ).resolves.toMatchObject({ routeId, trustedDeviceId });
    },
  );
});
