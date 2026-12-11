import * as Schema from 'effect/Schema';

import type { SyntheticRegistrationRelay } from '../src/synthetic-registration.ts';

import {
  answerSyntheticRegistration,
  sealEnrollment,
} from '../src/testing/synthetic-registration.ts';

type Outcome = Readonly<{ reply?: string; code?: string }>;
// A reply's JSON, as the native relay would parse it.
const decoded = <S extends Schema.Top & { readonly DecodingServices: never }>(
  schema: S,
  outcome: Outcome,
) => Schema.decodeUnknownSync(Schema.fromJsonString(schema))(outcome.reply);
const identity = { provider: 'google', subject: 'synthetic-product-subject' };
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

// One launch's relay over the run's state, as the native relay keeps it between launches.
function launch(scenario: string, storage: { state: string | null }) {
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
    progress: () => undefined,
    readState: () => Promise.resolve(storage.state),
    saveState: (state) => {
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
      ['google.signIn', { mail: false, hint: null, settings: false }],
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
});
