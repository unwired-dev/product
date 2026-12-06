import * as Vitest from '@effect/vitest';
import * as Arr from 'effect/Array';
import * as Effect from 'effect/Effect';
import * as Base64Url from 'effect/encoding/Base64Url';
import * as Layer from 'effect/Layer';
import * as Order from 'effect/Order';
import * as Result from 'effect/Result';
import * as Schema from 'effect/Schema';

import type { SyntheticRegistrationRelay } from '../src/synthetic-registration.ts';

import { invitationOf } from '../src/invitations.ts';
import {
  calendarPart,
  decodeFullMessage,
  partText,
} from '../src/message-body.ts';
import {
  SyntheticGmailMessages,
  SyntheticGoogle,
  SyntheticScenario,
  answerSyntheticRegistration,
  sealEnrollment,
} from '../src/testing/synthetic-registration.ts';

const Message = Schema.fromJsonString(
  Schema.Struct({
    payload: Schema.Struct({
      headers: Schema.Array(
        Schema.Struct({ name: Schema.String, value: Schema.String }),
      ),
      body: Schema.optionalKey(
        Schema.Struct({ size: Schema.Finite, data: Schema.String }),
      ),
    }),
  }),
);
const Page = Schema.fromJsonString(
  Schema.Struct({
    messages: Schema.Array(Schema.Struct({ id: Schema.String })),
    nextPageToken: Schema.optionalKey(Schema.String),
  }),
);
const Receipt = Schema.Struct({
  trustedDeviceId: Schema.String,
  pending: Schema.optionalKey(Schema.Boolean),
});
// A Convex function's HTTP reply, whose body is the Convex envelope.
const Exchange = Schema.Struct({
  status: Schema.Finite,
  body: Schema.fromJsonString(
    Schema.Struct({ status: Schema.String, value: Schema.Unknown }),
  ),
});
type Outcome = Readonly<{ reply?: string; code?: string }>;
// A reply's JSON, as the native relay would parse it.
const decoded = <S extends Schema.Top & { readonly DecodingServices: never }>(
  schema: S,
  outcome: Outcome,
) => Schema.decodeUnknownSync(Schema.fromJsonString(schema))(outcome.reply);
const identity = { provider: 'google', subject: 'synthetic-product-subject' };
const deviceKey = 'ZGV2aWNlLWVuY3J5cHRpb24ta2V5';
// An approval the TypeScript layer sealed, which native CryptoKit opens in the hosted Swift suite
// (`recoveryAndEnrollmentEnvelopesOpenOnlyForTheirAccountAndRecipient`): Curve25519 keys of 32 bytes of 1 (one-time) and 3 (encryption).
const approvalVector = {
  ring: '{"current":1,"keys":[{"version":1,"key":"KnLll/+hFLlv/cYU5tbSeaNGZmbnGjqNLWuv4LcLZe8="}]}',
  oneTimeKey: 'pOCSkrZRwni5dyxWn1+puxPZBrRqtoyd+dwrRAn4ogk=',
  deviceKey: 'Xf7dO2vUf2+ijuFdlp1bsOpTd01Ii9r53xxuASSz7yI=',
  code: 'W65S-JAHG-7NHT-52ZB-74MF-RZQ5-B803-ZRRF-HBCM-CH52-5A1A-PTSC-BF7V-7TB5',
  encapsulatedKey: 'zo060cy2M+x7cMF4FKXHbs0CloUFDTRHRboFhw5YfVk=',
  ciphertext:
    'LbIyKdbb6gpUjiVZMVlUiSKdVk9l5bY0nmGvQ+d1yYTIIsN/PxwHn79g+o0Z6DNOVU3+NOeqFUAbyCLfEP3Lmujm0DIuGNxIB2rq3qGgwT3DvcXkJx8ofSXv75v391WKseSvlYSQC9hs',
};
const attachment = 'attachment; filename=body.html';

// One launch's relay over the run's state, as the native relay keeps it between launches.
// `progress` hears each read's reported bytes.
function launch(
  scenario: string,
  storage: { state: string | null; refuseSave?: boolean },
  progress: (received: number) => void = () => undefined,
) {
  const listeners: Array<(value: unknown) => void> = [];
  const waiting = new Map<string, (outcome: Outcome) => void>();
  const relay: SyntheticRegistrationRelay = {
    scenario,
    listen: (listener) => {
      listeners.push(listener);
    },
    answer: (id, reply) => {
      waiting.get(id)?.({ reply });
    },
    refuse: (id, code) => {
      waiting.get(id)?.({ code });
    },
    progress: (_id, received) => {
      progress(received);
    },
    readState: () => Promise.resolve(storage.state),
    saveState: (state) => {
      if (storage.refuseSave === true) {
        return Promise.reject(new Error('synthetic storage unavailable'));
      }
      storage.state = state;
      return Promise.resolve(null);
    },
  };
  answerSyntheticRegistration(relay);
  let next = 0;
  return (operation: string, payload: Readonly<Record<string, unknown>>) => {
    next += 1;
    const id = String(next);
    const { promise, resolve } = Promise.withResolvers<Outcome>();
    waiting.set(id, resolve);
    for (const listener of listeners) {
      listener({ id, operation, payload });
    }
    return promise;
  };
}

// The synthetic Google layer, optionally over an injected test mailbox.
function gmail(
  messages?: Readonly<Record<string, Readonly<Record<string, string>>>>,
) {
  const scenario = Layer.succeed(SyntheticScenario, {
    scenario: 'registration-declined',
    launch: 'test',
  });
  const layer = SyntheticGoogle.layer.pipe(
    Layer.provide(scenario),
    Layer.provide(
      messages === undefined
        ? Layer.empty
        : Layer.succeed(SyntheticGmailMessages, messages),
    ),
  );
  return (subject: string, url: string) =>
    SyntheticGoogle.use((google) =>
      google.gmail({ subject, url, body: null }),
    ).pipe(Effect.provide(layer));
}
const messageURL = (id: string, format: string, headers: readonly string[]) =>
  `https://gmail.googleapis.com/gmail/v1/users/me/messages/${id}?format=${format}${headers
    .map((header) => `&metadataHeaders=${header}`)
    .join('')}`;

/* oxlint-disable vitest/no-standalone-expect, vitest/require-hook -- Oxlint does not recognize @effect/vitest's effect tests. */
describe('the synthetic Gmail mailbox answers as Gmail does', () => {
  const ask = gmail({
    attached: { html: '<p>Attached body</p>', disposition: attachment },
    inline: { text: 'Inline body', disposition: 'inline' },
    absent: { text: 'Ordinary body' },
  });
  const read = Effect.fnUntraced(function* (
    id: string,
    headers: readonly string[],
    format = 'metadata',
  ) {
    const { body } = yield* ask(
      'synthetic-alternate-mailbox',
      messageURL(id, format, headers),
    );
    const { payload } = yield* Schema.decodeEffect(Message)(body);
    return {
      headers: Object.fromEntries(
        payload.headers.map(({ name, value }) => [name, value]),
      ),
      body: payload.body,
      text:
        payload.body === undefined
          ? undefined
          : Result.getOrThrow(Base64Url.decodeString(payload.body.data)),
    };
  });

  Vitest.it.effect(
    'keeps both admission headers whatever the selectors order or case, without body bytes',
    () =>
      Effect.gen(function* () {
        /* oxlint-disable vitest/max-expects -- One fixture proves every selector form. */
        expect.hasAssertions();
        for (const selectors of [
          ['Content-Type', 'Content-Disposition'],
          ['Content-Disposition', 'Content-Type'],
          ['cOnTeNt-DiSpOsItIoN', 'CONTENT-TYPE', 'Content-Disposition'],
        ]) {
          expect(yield* read('attached', selectors)).toStrictEqual({
            headers: {
              'Content-Type': 'text/html; charset=UTF-8',
              'Content-Disposition': attachment,
            },
            body: undefined,
            text: undefined,
          });
        }
        expect(yield* read('attached', ['Content-Type'])).toMatchObject({
          headers: { 'Content-Type': 'text/html; charset=UTF-8' },
        });
        expect(yield* read('attached', ['Content-Disposition'])).toStrictEqual({
          headers: { 'Content-Disposition': attachment },
          body: undefined,
          text: undefined,
        });
        expect(
          yield* read('inline', ['Content-Type', 'Content-Disposition']),
        ).toMatchObject({
          headers: {
            'Content-Type': 'text/plain; charset=UTF-8',
            'Content-Disposition': 'inline',
          },
        });
        expect(
          yield* read('absent', ['Content-Type', 'Content-Disposition']),
        ).toStrictEqual({
          headers: { 'Content-Type': 'text/plain; charset=UTF-8' },
          body: undefined,
          text: undefined,
        });
      }),
  );

  Vitest.it.effect(
    'serves the full single part, and refuses missing messages and other identities',
    () =>
      Effect.gen(function* () {
        expect.hasAssertions();
        for (const selectors of [[], ['Content-Type', 'Content-Disposition']]) {
          const full = yield* read('attached', selectors, 'full');
          expect({
            headers: full.headers,
            size: full.body?.size,
            text: full.text,
          }).toStrictEqual({
            headers: {
              'Content-Type': 'text/html; charset=UTF-8',
              'Content-Disposition': attachment,
            },
            size: '<p>Attached body</p>'.length,
            text: '<p>Attached body</p>',
          });
        }
        expect(
          yield* ask(
            'synthetic-alternate-mailbox',
            messageURL('missing', 'metadata', ['Content-Type']),
          ),
        ).toMatchObject({ status: 404 });
        expect(
          yield* ask(
            'synthetic-product-subject',
            messageURL('attached', 'metadata', ['Content-Type']),
          ),
        ).toMatchObject({ status: 401 });
      }),
  );

  Vitest.it.effect(
    'keeps the packaged mailbox and its two list pages when no test mailbox is injected',
    () =>
      Effect.gen(function* () {
        expect.hasAssertions();
        const packaged = gmail();
        const page = Effect.fnUntraced(function* (query: string) {
          const { body } = yield* packaged(
            'synthetic-alternate-mailbox',
            `https://gmail.googleapis.com/gmail/v1/users/me/messages${query}`,
          );
          const { messages, nextPageToken } =
            yield* Schema.decodeEffect(Page)(body);
          return { ids: messages.map(({ id }) => id), nextPageToken };
        });
        expect(yield* page('?labelIds=INBOX')).toStrictEqual({
          ids: ['19a0c0ffee000001', '19a0c0ffee000002'],
          nextPageToken: '2',
        });
        expect(yield* page('?labelIds=INBOX&pageToken=2')).toStrictEqual({
          ids: ['19a0c0ffee000003'],
          nextPageToken: undefined,
        });
        // Other views list the packaged label's archived message and the trashed one.
        expect(yield* page('?labelIds=Label_1')).toStrictEqual({
          ids: ['19a0c0ffee000004'],
          nextPageToken: undefined,
        });
        expect(yield* page('?labelIds=TRASH')).toStrictEqual({
          ids: [],
          nextPageToken: undefined,
        });
        expect(
          yield* page('?labelIds=TRASH&includeSpamTrash=true'),
        ).toStrictEqual({
          ids: ['19a0c0ffee000005'],
          nextPageToken: undefined,
        });
      }),
  );
});

/* oxlint-enable vitest/no-standalone-expect, vitest/require-hook */

describe('the synthetic trusted device approves as CryptoKit seals', () => {
  it('seals the approval the native suite opens', () => {
    expect.hasAssertions();
    const bytes = (base64: string) =>
      Uint8Array.from(Buffer.from(base64, 'base64'));
    const sealed = sealEnrollment({
      ring: approvalVector.ring,
      keyVersion: 1,
      recipient: bytes(approvalVector.oneTimeKey),
      code: approvalVector.code,
      account: 'synthetic-product-account',
      device: 'synthetic-pending-installation',
      deviceKey: approvalVector.deviceKey,
      ephemeral: new Uint8Array(32).fill(2),
    });
    expect({
      encapsulatedKey: Buffer.from(sealed.encapsulatedKey).toString('base64'),
      ciphertext: Buffer.from(sealed.ciphertext).toString('base64'),
    }).toStrictEqual({
      encapsulatedKey: approvalVector.encapsulatedKey,
      ciphertext: approvalVector.ciphertext,
    });
  });
});

describe('the synthetic backend keeps its state across launches', () => {
  it('answers sign-in and connection seams with non-secret fields only', async () => {
    expect.hasAssertions();
    const ask = launch('registration-declined', { state: null });
    for (const [operation, payload] of [
      ['google.signIn', { mail: false, hint: null }],
      ['apple.signIn', {}],
      ['microsoft.signIn', { hint: null, settings: null }],
      ['convex.connect', { identity, deviceIdentifier: 'installation-1' }],
    ] as const) {
      const value = decoded(
        Schema.Record(Schema.String, Schema.Unknown),
        await ask(operation, payload),
      );
      expect(Object.keys(value)).not.toStrictEqual(
        expect.arrayContaining([
          expect.stringMatching(/(?:token|credential)/iu),
        ]),
      );
    }
  });

  it('grants a requested mailbox settings scope and keeps it on refresh', async () => {
    expect.hasAssertions();
    const ask = launch('registration-declined', { state: null });
    const scopes = async (
      operation: string,
      payload: Readonly<Record<string, unknown>>,
    ) =>
      decoded(
        Schema.Struct({ scopes: Schema.Array(Schema.String) }),
        await ask(operation, payload),
      ).scopes;
    await expect(
      scopes('microsoft.signIn', { hint: null, settings: null }),
    ).resolves.not.toContain('MailboxSettings.ReadWrite');
    await expect(
      scopes('microsoft.signIn', { hint: null, settings: 'write' }),
    ).resolves.toContain('MailboxSettings.ReadWrite');
    await expect(scopes('microsoft.refresh', {})).resolves.toContain(
      'MailboxSettings.ReadWrite',
    );
  });

  it('keeps failed writes absent from readback and from later committed state', async () => {
    /* oxlint-disable vitest/max-expects -- A failed write must stay absent before and after another save and relaunch. */
    expect.hasAssertions();
    const storage = { state: null, refuseSave: false };
    const ask = launch('registration-declined', storage);
    const product = decoded(
      Schema.Unknown,
      await ask('convex.connect', {
        identity,
        deviceIdentifier: 'installation-1',
      }),
    );
    storage.refuseSave = true;
    await expect(
      ask('productSync.put', {
        product,
        identifier: 'failed-record',
        payload: {
          algorithm: 'AES-GCM-256',
          ciphertextBase64: 'AA==',
          keyVersion: 1,
          nonceBase64: 'AA==',
          schemaVersion: 1,
          tagBase64: 'AA==',
        },
        expectedUpdatedAt: null,
      }),
    ).resolves.toStrictEqual({ code: 'unavailable' });
    expect(
      decoded(
        Schema.Unknown,
        await ask('productSync.get', { product, identifier: 'failed-record' }),
      ),
    ).toStrictEqual({ stored: null });
    storage.refuseSave = false;
    await ask('productSync.claimDelivery', {
      product,
      identifier: 'other-record',
    });
    const relaunched = launch('registration-declined', storage);
    expect(
      decoded(
        Schema.Unknown,
        await relaunched('productSync.get', {
          product,
          identifier: 'failed-record',
        }),
      ),
    ).toStrictEqual({ stored: null });
  });

  it('answers the Mail Profile fence and commits atomic Profile writes only over the stored versions', async () => {
    expect.hasAssertions();
    const ask = launch('registration-apple', { state: null });
    const connected = await ask('convex.connect', {
      identity,
      deviceIdentifier: 'installation-1',
    });
    const product = decoded(Schema.Unknown, connected);
    const call = async (
      path: string,
      args: Readonly<Record<string, unknown>>,
    ) =>
      decoded(
        Exchange,
        await ask('convex.call', { path, args, identity, product }),
      ).body.value;
    const sealed = {
      algorithm: 'AES-GCM-256',
      ciphertextBase64: 'AA==',
      keyVersion: 1,
      nonceBase64: 'AA==',
      schemaVersion: 3,
      tagBase64: 'AA==',
    };
    await call('productSync:initialize', {
      encryptedPayload: sealed,
      recoveryVerifier: 'verifier',
      deviceEncryptionPublicKey: deviceKey,
    });
    await expect(
      call('productSync:declareMailProfileCapability', {
        capabilityVersion: 1,
      }),
    ).resolves.toStrictEqual({ fenced: false });
    // Each write expects no stored record.
    const write = (identifiers: readonly string[]) =>
      call('productSync:putEncryptedPayloadsAtomically', {
        checks: [],
        deletes: [],
        writes: identifiers.map((payloadIdentifier) => ({
          payloadIdentifier,
          encryptedPayload: sealed,
        })),
      });
    const work = {
      payloadIdentifier: 'profile.work',
      encryptedPayload: sealed,
      updatedAt: 1,
    };
    const home = { ...work, payloadIdentifier: 'profile.home' };
    await expect(
      write(['profile.work', 'profile.home']),
    ).resolves.toStrictEqual({
      committed: true,
      payloads: [work, home],
    });
    // A conflict in one record must also keep the other new record unpublished.
    await expect(
      write(['profile.personal', 'profile.work']),
    ).resolves.toStrictEqual({
      committed: false,
      payloads: [work],
    });
    // A batch writing one record twice is refused before anything is stored.
    const duplicate = await ask('convex.call', {
      path: 'productSync:putEncryptedPayloadsAtomically',
      args: {
        checks: [],
        deletes: [],
        writes: ['profile.extra', 'profile.extra'].map((payloadIdentifier) => ({
          payloadIdentifier,
          encryptedPayload: sealed,
        })),
      },
      identity,
      product,
    });
    expect(
      decoded(
        Schema.Struct({
          body: Schema.fromJsonString(Schema.Struct({ status: Schema.String })),
        }),
        duplicate,
      ).body.status,
    ).toBe('error');
    await expect(
      call('productSync:listEncryptedPayloadsForTrustedDevice', {
        payloadIdentifierPrefix: 'profile.',
      }),
    ).resolves.toStrictEqual({
      page: [home, work],
      isDone: true,
      continueCursor: '',
    });
  });

  it('learns on relaunch that another device removed this one, which then waits as a new device', async () => {
    /* oxlint-disable vitest/max-expects -- One journey spans the removal and the new sign-in. */
    expect.hasAssertions();
    const storage = { state: null };
    const first = launch('registration-revoked', storage);
    const connected = await first('convex.connect', {
      identity,
      deviceIdentifier: 'installation-1',
    });
    expect(decoded(Receipt, connected)).toStrictEqual({
      trustedDeviceId: 'synthetic-device-installation-1',
    });
    const product = decoded(Schema.Unknown, connected);
    const initialized = await first('convex.call', {
      path: 'productSync:initialize',
      args: {
        encryptedPayload: {
          algorithm: 'AES-GCM-256',
          ciphertextBase64: 'AA==',
          keyVersion: 1,
          nonceBase64: 'AA==',
          schemaVersion: 3,
          tagBase64: 'AA==',
        },
        recoveryVerifier: 'verifier',
        deviceEncryptionPublicKey: deviceKey,
      },
      identity,
      product,
    });
    expect(decoded(Exchange, initialized).body).toStrictEqual({
      status: 'success',
      value: { initialized: true },
    });

    const relaunched = launch('registration-revoked', storage);
    await expect(
      relaunched('convex.connect', {
        identity,
        deviceIdentifier: 'installation-1',
      }),
    ).resolves.toStrictEqual({ code: 'revoked' });
    expect(
      decoded(
        Schema.Unknown,
        await relaunched('convex.deviceRevoked', { product }),
      ),
    ).toStrictEqual({ revoked: true });
    expect(
      decoded(
        Receipt,
        await relaunched('convex.connect', {
          identity,
          deviceIdentifier: 'installation-2',
        }),
      ),
    ).toStrictEqual({
      trustedDeviceId: 'synthetic-pending-installation-2',
      pending: true,
    });
  });

  it('admits a Pending Device once when recovery completion requests overlap', async () => {
    /* oxlint-disable vitest/max-expects -- One recovery spans request, proof, admission and readback. */
    expect.hasAssertions();
    const ask = launch('registration-recovery', { state: null });
    const connected = await ask('convex.connect', {
      identity,
      deviceIdentifier: 'installation-1',
    });
    expect(decoded(Receipt, connected).pending).toBe(true);
    const product = decoded(Schema.Unknown, connected);
    const call = async (
      path: string,
      args: Readonly<Record<string, unknown>>,
    ) =>
      decoded(
        Exchange,
        await ask('convex.call', { path, args, identity, product }),
      ).body.value;
    await expect(
      call('productSyncEnrollment:request', {
        enrollmentPublicKey: deviceKey,
        deviceEncryptionPublicKey: deviceKey,
      }),
    ).resolves.toStrictEqual({ expiresAt: 1_788_400_000_000 });
    await expect(
      call('productSyncEnrollment:status', {}),
    ).resolves.toStrictEqual({ state: 'pending' });
    await expect(
      call('productSyncEnrollment:recover', {
        recoveryVerifier: 'not-the-verifier',
        deviceEncryptionPublicKey: deviceKey,
      }),
    ).resolves.toBeNull();
    // The public verifier native code derives from the fixed Recovery Key the journey types.
    await expect(
      call('productSyncEnrollment:recover', {
        recoveryVerifier:
          '0689248a24ce2251c651e89dff1967f4f2222f2178bb98cd5010d90581fbf6d0',
        deviceEncryptionPublicKey: deviceKey,
      }),
    ).resolves.toMatchObject({ schemaVersion: 3, keyVersion: 1 });
    await expect(
      Promise.all([
        call('productSyncEnrollment:complete', {
          keyVersion: 1,
          deviceEncryptionPublicKey: deviceKey,
        }),
        call('productSyncEnrollment:complete', {
          keyVersion: 1,
          deviceEncryptionPublicKey: deviceKey,
        }),
      ]),
    ).resolves.toStrictEqual([
      {
        admitted: true,
        trustedDeviceId: 'synthetic-device-installation-1',
      },
      { admitted: false },
    ]);
    await expect(
      call('productSync:listEncryptedPayloadsForTrustedDevice', {
        payloadIdentifierPrefix: 'mailbox.',
      }),
    ).resolves.toMatchObject({
      page: [{ payloadIdentifier: 'mailbox.4522f315d883760cd42fe8fd1d8bef94' }],
    });
  });

  it('approves a Pending Device with the code it shows and admits only the approved key', async () => {
    /* oxlint-disable vitest/max-expects -- One enrollment spans request, approval, admission and readback. */
    expect.hasAssertions();
    const storage = { state: null };
    const ask = launch('registration-enrollment', storage);
    const connected = await ask('convex.connect', {
      identity,
      deviceIdentifier: 'installation',
    });
    expect(decoded(Receipt, connected)).toStrictEqual({
      trustedDeviceId: 'synthetic-pending-installation',
      pending: true,
    });
    const product = decoded(Schema.Unknown, connected);
    const call = async (
      path: string,
      args: Readonly<Record<string, unknown>>,
      relaunched = ask,
    ) =>
      decoded(
        Exchange,
        await relaunched('convex.call', { path, args, identity, product }),
      ).body.value;
    await call('productSyncEnrollment:request', {
      enrollmentPublicKey: approvalVector.oneTimeKey,
      deviceEncryptionPublicKey: approvalVector.deviceKey,
    });
    await expect(
      call('productSyncEnrollment:status', {}),
    ).resolves.toStrictEqual({ state: 'pending' });
    const approved = await call('productSyncEnrollment:status', {
      shownEnrollmentCode: approvalVector.code,
    });
    expect(approved).toStrictEqual({
      state: 'approved',
      approval: {
        keyVersion: 1,
        encapsulatedKeyBase64: expect.any(String),
        ciphertextBase64: expect.any(String),
      },
    });
    // The approval is sealed once and survives a relaunch.
    await expect(
      call(
        'productSyncEnrollment:status',
        { shownEnrollmentCode: approvalVector.code },
        launch('registration-enrollment', storage),
      ),
    ).resolves.toStrictEqual(approved);
    await expect(
      call('productSyncEnrollment:complete', {
        keyVersion: 1,
        deviceEncryptionPublicKey: deviceKey,
      }),
    ).resolves.toStrictEqual({ admitted: false });
    await expect(
      call('productSyncEnrollment:complete', {
        keyVersion: 1,
        deviceEncryptionPublicKey: approvalVector.deviceKey,
      }),
    ).resolves.toStrictEqual({
      admitted: true,
      trustedDeviceId: 'synthetic-device-installation',
    });
    await expect(
      call('productSync:listEncryptedPayloadsForTrustedDevice', {
        payloadIdentifierPrefix: 'mailbox.',
      }),
    ).resolves.toMatchObject({
      page: [{ payloadIdentifier: 'mailbox.4522f315d883760cd42fe8fd1d8bef94' }],
    });
  });

  it('refuses a seam it does not know, as native reports an unavailable service', async () => {
    expect.hasAssertions();
    const ask = launch('registration-declined', { state: null });
    await expect(ask('google.unknown', {})).resolves.toStrictEqual({
      code: 'unavailable',
    });
    await expect(
      ask('google.signIn', { mail: true, hint: 'other@example.invalid' }),
    ).resolves.toMatchObject({ reply: expect.any(String) });
  });
});

describe('the performance mailboxes', () => {
  it('list 125 more Inbox Threads in Gmail and in Microsoft, each with its own body', async () => {
    expect.hasAssertions();
    const ask = launch('registration-performance', { state: null });
    // A provider reply: its status and its JSON body.
    const exchange = <
      S extends Schema.Top & { readonly DecodingServices: never },
    >(
      body: S,
    ) => Schema.Struct({ status: Schema.Finite, body });
    const gmailPage = async (query: string) =>
      decoded(
        exchange(Page),
        await ask('google.gmail', {
          subject: 'synthetic-alternate-mailbox',
          url: `https://gmail.googleapis.com/gmail/v1/users/me/messages?labelIds=INBOX${query}`,
          body: null,
        }),
      ).body;
    const first = await gmailPage('');
    const rest = await gmailPage('&pageToken=2');
    expect(first.messages.length + rest.messages.length).toBe(128);
    expect(rest.nextPageToken).toBeUndefined();
    const graph = async (url: string) =>
      ask('microsoft.graph', {
        url: `https://graph.microsoft.com/v1.0/me/${url}`,
        method: 'GET',
        body: null,
        contentType: 'application/json',
      });
    const Listed = Schema.fromJsonString(
      Schema.Struct({
        value: Schema.Array(Schema.Struct({ conversationId: Schema.String })),
      }),
    );
    for (const url of [
      'mailFolders/inbox/messages/delta?$select=id',
      'mailFolders/inbox/messages?$select=id&$top=200',
    ]) {
      const { value } = decoded(exchange(Listed), await graph(url)).body;
      expect(
        new Set(value.map(({ conversationId }) => conversationId)).size,
      ).toBe(126);
    }
    const Body = Schema.fromJsonString(
      Schema.Struct({ body: Schema.Struct({ content: Schema.String }) }),
    );
    expect(
      decoded(
        exchange(Body),
        await graph(
          'messages/AAMkAGI2-synthetic-performance-125=?$select=body',
        ),
      ).body.body.content,
    ).toBe('Outlook update 125 body. Nothing here came from a real mailbox.');
  });

  it('read a Microsoft delta change with the folder it is in, as the Inbox checks it', async () => {
    expect.hasAssertions();
    const ask = launch('registration-performance', { state: null });
    const Placed = Schema.fromJsonString(
      Schema.Struct({ id: Schema.String, parentFolderId: Schema.String }),
    );
    for (const id of [
      'AAMkAGI2-synthetic-outlook=',
      'AAMkAGI2-synthetic-performance-125=',
    ]) {
      const { status, body } = decoded(
        Schema.Struct({ status: Schema.Finite, body: Placed }),
        await ask('microsoft.graph', {
          url: `https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages/${id}?$select=id,conversationId,receivedDateTime,subject,bodyPreview,from,isRead,parentFolderId`,
          method: 'GET',
          body: null,
          contentType: 'application/json',
        }),
      );
      expect(status).toBe(200);
      expect(body.id).toBe(id);
      expect(body.parentFolderId).not.toBe('');
    }
  });

  it('confirm marking an added Microsoft message unread by its own ID', async () => {
    expect.hasAssertions();
    const ask = launch('registration-performance', { state: null });
    const id = 'AAMkAGI2-synthetic-performance-003=';
    const Placed = Schema.Struct({
      status: Schema.Finite,
      body: Schema.fromJsonString(
        Schema.Struct({
          id: Schema.String,
          parentFolderId: Schema.String,
          isRead: Schema.Boolean,
        }),
      ),
    });
    const graph = async (method: string, query: string, body: string | null) =>
      decoded(
        Placed,
        await ask('microsoft.graph', {
          url: `https://graph.microsoft.com/v1.0/me/messages/${id}${query}`,
          method,
          body,
          contentType: 'application/json',
        }),
      );
    const unread = {
      status: 200,
      body: { id, parentFolderId: 'AQMkAGI2-synthetic-inbox=', isRead: false },
    };
    await expect(graph('PATCH', '', '{"isRead":false}')).resolves.toStrictEqual(
      unread,
    );
    await expect(
      graph('GET', '?$select=id,parentFolderId,isRead', null),
    ).resolves.toStrictEqual(unread);
  });
});

describe('the invitation mailbox', () => {
  const offerOf = async (id: string) => {
    const ask = launch('registration-invitation', { state: null });
    const gmail = (path: string) =>
      ask('google.gmail', {
        subject: 'synthetic-alternate-mailbox',
        url: `https://gmail.googleapis.com/gmail/v1/users/me/${path}`,
        body: null,
      });
    const exchange = <
      S extends Schema.Top & { readonly DecodingServices: never },
    >(
      body: S,
    ) => Schema.Struct({ status: Schema.Finite, body });
    const read = decoded(
      exchange(Schema.String),
      await gmail(`messages/${id}?format=full`),
    ).body;
    return Effect.runPromise(
      Effect.gen(function* () {
        const message = yield* decodeFullMessage(read);
        const part = yield* Effect.fromNullishOr(calendarPart(message.payload));
        const data = yield* Effect.fromNullishOr(part.body?.data);
        const calendar = yield* partText(part, data);
        return invitationOf(
          { id: message.id, calendar },
          'other@example.invalid',
        );
      }),
    );
  };

  it("serves a meeting invitation to the mailbox's own address", async () => {
    expect.hasAssertions();
    await expect(offerOf('19a0c0ffee000031')).resolves.toMatchObject({
      kind: 'invited',
      address: 'other@example.invalid',
      details: {
        summary: 'Q4 roadmap review',
        organizer: { name: 'Lena Fischer', address: 'lena@example.invalid' },
      },
    });
  });

  it.each([
    [
      '19a0c0ffee000040',
      { kind: 'elsewhere', invited: ['mara@example.invalid'] },
    ],
    ['19a0c0ffee000041', { kind: 'cancelled' }],
    [
      '19a0c0ffee000042',
      { kind: 'invited', details: { starts: expect.any(Array) } },
    ],
    [
      '19a0c0ffee000043',
      { kind: 'invited', details: { recurrence: Date.UTC(2026, 10, 20, 15) } },
    ],
    ['19a0c0ffee000044', { kind: 'ambiguous' }],
    ['19a0c0ffee000045', { kind: 'unreadable' }],
    [
      '19a0c0ffee000046',
      {
        kind: 'invited',
        uid: 'roadmap-42@example.invalid',
        sequence: 1,
        details: { start: { at: Date.UTC(2026, 10, 13, 9) } },
      },
    ],
  ])('serves %s as an invitation state', async (id, state) => {
    expect.hasAssertions();
    await expect(offerOf(id)).resolves.toMatchObject(state);
  });

  it('fails responses to the supplier walkthrough in turn, and sends the rest', async () => {
    expect.hasAssertions();
    await expect(offerOf('19a0c0ffee000047')).resolves.toMatchObject({
      kind: 'invited',
      details: { summary: 'Supplier walkthrough' },
    });
    const ask = launch('registration-invitation', { state: null });
    const send = (subject: string) =>
      ask('google.gmail', {
        subject: 'synthetic-alternate-mailbox',
        url: 'https://gmail.googleapis.com/upload/gmail/v1/users/me/messages/send?uploadType=multipart',
        body: `Subject: ${subject}\r\n`,
      });
    const status = async (subject: string) =>
      decoded(Schema.Struct({ status: Schema.Finite }), await send(subject))
        .status;
    const walkthrough = 'Re: Invitation: Supplier walkthrough';
    await expect(status('Re: Invitation: Q4 roadmap review')).resolves.toBe(
      200,
    );
    await expect(send(walkthrough)).resolves.toStrictEqual({
      code: 'unavailable',
    });
    for (const expected of [400, 500, 401, 200]) {
      await expect(status(walkthrough)).resolves.toBe(expected);
    }
  });
});

describe('the sync status mailbox', () => {
  it('holds its Gmail history after two messages, fails that page once, then lists the rest', async () => {
    expect.hasAssertions();
    const ask = launch('registration-sync-status', { state: null });
    const gmail = (path: string) =>
      ask('google.gmail', {
        subject: 'synthetic-alternate-mailbox',
        url: `https://gmail.googleapis.com/gmail/v1/users/me/${path}`,
        body: null,
      });
    const exchange = <
      S extends Schema.Top & { readonly DecodingServices: never },
    >(
      body: S,
    ) => Schema.Struct({ status: Schema.Finite, body });
    const { messagesTotal } = decoded(
      exchange(
        Schema.fromJsonString(Schema.Struct({ messagesTotal: Schema.Finite })),
      ),
      await gmail('profile'),
    ).body;
    const first = decoded(
      exchange(Page),
      await gmail('messages?maxResults=100'),
    ).body;
    expect(first).toMatchObject({ nextPageToken: 'rest' });
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
    try {
      let answered = false;
      const held = (async () => {
        const outcome = await gmail('messages?maxResults=100&pageToken=rest');
        answered = true;
        return outcome;
      })();
      await vi.advanceTimersByTimeAsync(119_000);
      expect(answered).toBe(false);
      await vi.advanceTimersByTimeAsync(1000);
      expect(decoded(exchange(Schema.String), await held).status).toBe(503);
    } finally {
      vi.useRealTimers();
    }
    const rest = decoded(
      exchange(Page),
      await gmail('messages?maxResults=100&pageToken=rest'),
    ).body;
    expect([first.messages.length, rest.messages.length]).toStrictEqual([
      2,
      messagesTotal - 2,
    ]);
    // A view's listing of All Mail is not the history download: it lists every message at once.
    expect(
      decoded(exchange(Page), await gmail('messages?maxResults=50')).body
        .messages,
    ).toHaveLength(messagesTotal);
  });
});

describe('the forward mailbox', () => {
  it('lists an attachment it serves over 30 seconds with progress, at its declared size', async () => {
    expect.hasAssertions();
    const reported: number[] = [];
    const ask = launch('registration-forward', { state: null }, (received) => {
      reported.push(received);
    });
    const gmail = (path: string) =>
      ask('google.gmail', {
        subject: 'synthetic-alternate-mailbox',
        url: `https://gmail.googleapis.com/gmail/v1/users/me/${path}`,
        body: null,
      });
    const exchange = <
      S extends Schema.Top & { readonly DecodingServices: never },
    >(
      body: S,
    ) => Schema.Struct({ status: Schema.Finite, body });
    const Part = Schema.Struct({
      filename: Schema.optionalKey(Schema.String),
      body: Schema.Struct({
        size: Schema.Finite,
        attachmentId: Schema.optionalKey(Schema.String),
      }),
    });
    const { payload } = decoded(
      exchange(
        Schema.fromJsonString(
          Schema.Struct({
            payload: Schema.Struct({ parts: Schema.Array(Part) }),
          }),
        ),
      ),
      await gmail('messages/19a0c0ffee000051?format=full'),
    ).body;
    const file = payload.parts.find(
      ({ filename }) => filename === 'budget.csv',
    );
    expect(file?.body.attachmentId).toBeDefined();
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
    try {
      let answered = false;
      const held = (async () => {
        const outcome = await gmail(
          `messages/19a0c0ffee000051/attachments/${file?.body.attachmentId}`,
        );
        answered = true;
        return outcome;
      })();
      await vi.advanceTimersByTimeAsync(29_000);
      expect(answered).toBe(false);
      expect(reported).toHaveLength(29);
      await vi.advanceTimersByTimeAsync(1000);
      const outcome = await held;
      // Each second's report grows, short of the whole answer.
      expect(reported).toStrictEqual(
        Arr.dedupe(Arr.sort(reported, Order.Number)),
      );
      expect(reported.at(-1)).toBeLessThan(String(outcome.reply).length);
      const served = decoded(
        exchange(
          Schema.fromJsonString(
            Schema.Struct({ size: Schema.Finite, data: Schema.String }),
          ),
        ),
        outcome,
      ).body;
      expect(served.size).toBe(file?.body.size);
      expect(
        new TextDecoder().decode(
          Result.getOrThrow(Base64Url.decode(served.data)),
        ),
      ).toContain('Engineering,48000');
    } finally {
      vi.useRealTimers();
    }
  });
});
