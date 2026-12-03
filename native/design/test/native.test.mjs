/* oxlint-disable node/no-sync -- The probe is compiled and run once, in order. */
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

import * as Schema from 'effect/Schema';

const design = fileURLToPath(new URL('../', import.meta.url));
const parseJson = Schema.decodeUnknownSync(Schema.UnknownFromJsonString);

test('a text storage edited off the main thread does not wait for the main queue (#3239) and a removed observer stays quiet (#3400)', () => {
  const directory = mkdtempSync(path.join(tmpdir(), 'unwired-text-storage-'));
  const binary = path.join(directory, 'Probe');
  try {
    execFileSync('xcrun', [
      'clang',
      '-fobjc-arc',
      '-Wall',
      '-Wextra',
      '-Werror',
      '-Wno-unused-parameter',
      '-framework',
      'Foundation',
      path.join(design, 'UnwiredTextStorageObservers.m'),
      path.join(design, 'test/TextStorageObserversProbe.m'),
      '-o',
      binary,
    ]);
    assert.deepEqual(
      parseJson(execFileSync(binary, { encoding: 'utf8', timeout: 30_000 })),
      {
        // On the main thread the observer still runs before the post returns.
        immediate: true,
        // Off it, the post returns while the main thread is busy, and the observer runs there later.
        waited: false,
        mainRuns: 2,
        otherRuns: 0,
        // A call still queued when its observer is removed, by either form, never runs (#3400).
        runsAfterRemoval: [0, 0],
      },
    );
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
});

test('missing and malformed menu and alert values read as safe values instead of throwing (#3350)', () => {
  const directory = mkdtempSync(path.join(tmpdir(), 'unwired-bridge-values-'));
  const binary = path.join(directory, 'Probe');
  try {
    execFileSync('xcrun', [
      'clang',
      '-fobjc-arc',
      '-Wall',
      '-Wextra',
      '-Werror',
      '-framework',
      'Foundation',
      '-I',
      design,
      path.join(design, 'test/BridgeValuesProbe.m'),
      '-o',
      binary,
    ]);
    assert.deepEqual(
      parseJson(execFileSync(binary, { encoding: 'utf8', timeout: 30_000 })),
      {
        // Titles, letters and symbols: nil, null and a number read as empty.
        texts: ['', '', '', '', '#', 'FF8000', '#zz', '#FF8000'],
        // Colors: anything but `#RRGGBB` reads as black; 16_744_448 is 0xFF8000.
        colors: [0, 0, 0, 0, 0, 0, 0, 16_744_448],
        // Alert buttons: only a number within the two buttons marks one.
        indexes: [null, null, null, null, 0, 1, null],
        noButtons: null,
        // Converted colors: a number, or three or four numeric components.
        readableColors: [true, true, true, false, false, false, false],
      },
    );
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
});
