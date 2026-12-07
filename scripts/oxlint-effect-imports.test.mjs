import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

import * as Schema from 'effect/Schema';

const root = fileURLToPath(new URL('..', import.meta.url));
const parseJson = Schema.decodeUnknownSync(Schema.UnknownFromJsonString);
const cases = [
  ["import * as Effect from 'effect/Effect';", false],
  ["import type * as EffectTypes from 'effect/Effect';", false],
  ["import * as Presets from '@effect/tsgo/oxlint-presets';", false],
  ["import { succeed } from 'effect/Effect';", true],
  ["import type { Effect as EffectType } from 'effect/Effect';", true],
  ["import EffectDefault from 'effect/Effect';", true],
  ["import { Effect as BarrelEffect } from 'effect';", true],
  ["import * as Barrel from 'effect';", true],
  ["import { recommended } from '@effect/tsgo/oxlint-presets';", true],
  ["import 'effect/Effect';", true],
  ["import Default, * as Mixed from 'effect/Effect';", true],
  ["import { readFile } from 'node:fs';", false],
  ["export { succeed } from 'effect/Effect';", true],
  ["export type { Effect as EffectAlias } from 'effect/Effect';", true],
  ["export * from 'effect/Effect';", true],
  ["export * as ReExported from 'effect/Effect';", false],
  ["export { Schema } from 'effect';", true],
  ["export * from 'effect';", true],
  ["export const loadBarrel = () => import('effect');", true],
  ["export const loadModule = () => import('effect/Effect');", false],
  ['export const loadTemplateBarrel = () => import(`effect`);', true],
  ['export const loadTemplateModule = () => import(`effect/Effect`);', false],
  ['export { readFile as read };', false],
];

for (const config of [
  'oxlint.config.ts',
  'apps/mobile/oxlint.config.ts',
  'apps/macos/oxlint.config.ts',
]) {
  test(`${config} enforces Effect namespace imports`, () => {
    const scratchpad = path.join(root, 'scratchpad');
    mkdirSync(scratchpad, { recursive: true });
    const directory = mkdtempSync(
      path.join(scratchpad, 'effect-import-policy-'),
    );
    try {
      const fixture = path.join(directory, 'imports.ts');
      writeFileSync(fixture, cases.map(([source]) => source).join('\n'));
      const result = spawnSync(
        path.join(root, 'node_modules/.bin/oxlint'),
        ['--config', path.join(root, config), '--format', 'json', fixture],
        { cwd: root, encoding: 'utf8' },
      );
      assert.ifError(result.error);
      assert.equal(result.status, 1, result.stderr);
      const output = parseJson(result.stdout);
      const violations = output.diagnostics.filter(
        (diagnostic) => diagnostic.code === 'effect-imports(namespace-imports)',
      );
      assert.deepEqual(
        violations
          .map((diagnostic) => diagnostic.labels[0].span.line)
          .toSorted((a, b) => a - b),
        cases.flatMap(([, rejected], index) => (rejected ? [index + 1] : [])),
      );
      assert.ok(
        violations.every((diagnostic) => diagnostic.severity === 'error'),
      );
      assert.equal(
        output.diagnostics.filter(
          (diagnostic) =>
            diagnostic.code === 'import(no-namespace)' &&
            [1, 2, 3].includes(diagnostic.labels[0].span.line),
        ).length,
        0,
        'Namespace imports must not conflict with the shared import/no-namespace rule',
      );
    } finally {
      rmSync(directory, { recursive: true, force: true });
    }
  });
}
