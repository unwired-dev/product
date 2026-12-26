import { generateKeyPairSync, sign } from 'node:crypto';

const {
  privateKey: googleIdentityPrivateKey,
  publicKey: googleIdentityPublicKey,
  // oxlint-disable-next-line node/no-sync -- One key pair per test file, made while it loads.
} = generateKeyPairSync('rsa', { modulusLength: 2048 });
export const googleIdentitySigningKey = {
  ...googleIdentityPublicKey.export({ format: 'jwk' }),
  alg: 'RS256',
  kid: 'google-test-key',
  use: 'sig',
};

export function createGoogleIdentityToken(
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
