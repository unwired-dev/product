import { base64url } from 'jose';

import { env } from './_generated/server.js';

type GmailRoutingKey = Readonly<{ key: string; version: number }>;

function environmentValue(name: keyof typeof env): string | undefined {
  const value = env[name];
  return value === undefined || value.length === 0 ? undefined : value;
}

function routingKeyVersion(name: keyof typeof env, fallback?: number): number {
  const value = environmentValue(name);
  const version = value === undefined ? fallback : Number(value);
  if (version === undefined || !Number.isSafeInteger(version) || version < 1) {
    throw new Error('Gmail routing key version is invalid');
  }
  return version;
}

function currentRoutingKey(): GmailRoutingKey {
  const key = environmentValue('GMAIL_ROUTING_KEY');
  if (key === undefined) {
    throw new Error('Gmail routing is not configured');
  }
  return {
    key,
    version: routingKeyVersion('GMAIL_ROUTING_KEY_VERSION', 1),
  };
}

function previousRoutingKey(): GmailRoutingKey | null {
  const key = environmentValue('GMAIL_ROUTING_PREVIOUS_KEY');
  const versionValue = environmentValue('GMAIL_ROUTING_PREVIOUS_KEY_VERSION');
  if (key === undefined && versionValue === undefined) {
    return null;
  }
  if (key === undefined || versionValue === undefined) {
    throw new Error('Previous Gmail routing key is not configured completely');
  }
  return {
    key,
    version: routingKeyVersion('GMAIL_ROUTING_PREVIOUS_KEY_VERSION'),
  };
}

function identityBindingKey(): string {
  const key = environmentValue('GMAIL_IDENTITY_BINDING_KEY');
  if (key === undefined) {
    throw new Error('Gmail identity binding is not configured');
  }
  return key;
}

async function hmacBase64Url(key: string, message: string): Promise<string> {
  const signingKey = await crypto.subtle.importKey(
    'raw',
    new TextEncoder().encode(key),
    { hash: 'SHA-256', name: 'HMAC' },
    false,
    ['sign'],
  );
  const signature = await crypto.subtle.sign(
    'HMAC',
    signingKey,
    new TextEncoder().encode(message),
  );
  return base64url.encode(new Uint8Array(signature));
}

export async function gmailIdentityBindingDigest(
  productAccountId: string,
  providerAccountIdentifier: string,
): Promise<string> {
  const digest = await hmacBase64Url(
    identityBindingKey(),
    `identity-binding\0${productAccountId}\0${providerAccountIdentifier}`,
  );
  return `identity:${digest}`;
}

export async function opaqueGmailConnectionId(
  productAccountId: string,
  providerAccountIdentifier: string,
): Promise<string> {
  const digest = await crypto.subtle.digest(
    'SHA-256',
    new TextEncoder().encode(
      `dev.unwired.mail.gmail-operational-connection.v1\0${productAccountId}\0${providerAccountIdentifier}`,
    ),
  );
  return base64url.encode(new Uint8Array(digest));
}

type GmailRouting = Readonly<{ digest: string; keyVersion: number }>;

async function routingDigest(
  canonicalEmailAddress: string,
  routingKey: GmailRoutingKey,
): Promise<GmailRouting> {
  const digest = await hmacBase64Url(
    routingKey.key,
    `${String(routingKey.version)}\0${canonicalEmailAddress}`,
  );
  return {
    digest: `${String(routingKey.version)}:${digest}`,
    keyVersion: routingKey.version,
  };
}

export async function gmailRoutingDigests(
  canonicalEmailAddress: string,
): Promise<readonly [GmailRouting, ...GmailRouting[]]> {
  const current = currentRoutingKey();
  const previous = previousRoutingKey();
  if (previous?.version === current.version) {
    throw new Error('Gmail routing key versions must be distinct');
  }
  return Promise.all([
    routingDigest(canonicalEmailAddress, current),
    ...(previous === null
      ? []
      : [routingDigest(canonicalEmailAddress, previous)]),
  ]);
}
