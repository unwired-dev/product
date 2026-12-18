import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';

import * as Schema from 'effect/Schema';

const Pin = Schema.Struct({
  location: Schema.String,
  state: Schema.Struct({
    revision: Schema.String,
    version: Schema.optionalKey(Schema.String),
  }),
});
const ResolvedPins = Schema.fromJsonString(
  Schema.Struct({ pins: Schema.Array(Pin) }),
);

test('Private Inbox packages keep their reviewed pins', () => {
  const root = new URL('../native/private-inbox/', import.meta.url);
  const manifest = readFileSync(new URL('Package.swift', root), 'utf8');
  // Match the revision syntax used by both hosts during project generation.
  const dependencies = [
    ...manifest.matchAll(
      /\.package\(\s*url: "(?<url>[^"]+)",\s*(?<kind>exact|revision): "(?<value>[^"]+)"\s*\)/gu,
    ),
  ].map(({ groups }) => ({
    url: groups?.url,
    kind: groups?.kind,
    value: groups?.value,
  }));
  assert.equal(
    dependencies.length,
    [...manifest.matchAll(/\.package\(/gu)].length,
    'Private Inbox requires exact versions or commit revisions.',
  );
  // The maintained hosts get GoogleSignIn from CocoaPods. SwiftPM pins it separately.
  assert.deepEqual(
    dependencies.map(({ url, kind }) => [url, kind]),
    [
      ['https://github.com/google/GoogleSignIn-iOS.git', 'exact'],
      ['https://github.com/getsentry/sentry-cocoa.git', 'revision'],
      ['https://github.com/Cocoanetics/SwiftMail.git', 'revision'],
      ['https://github.com/apple/swift-log.git', 'revision'],
    ],
    'Review Swift packages before expanding the Private Inbox graph.',
  );
  const { pins } = Schema.decodeSync(ResolvedPins)(
    readFileSync(new URL('Package.resolved', root), 'utf8'),
  );
  for (const { url, kind, value } of dependencies) {
    const pin = pins.find(({ location }) => location === url);
    assert.ok(pin, `Package.resolved is missing ${url}.`);
    assert.match(pin.state.revision, /^[0-9a-f]{40}$/u);
    assert.equal(
      kind === 'exact' ? pin.state.version : pin.state.revision,
      value,
      `Package.resolved does not record ${url} at its pinned ${kind === 'exact' ? 'version' : 'revision'}.`,
    );
  }
});
