import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import {
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

import * as Schema from 'effect/Schema';
import { PNG } from 'pngjs';

const script = fileURLToPath(
  new URL('xcresult-attachments.mjs', import.meta.url),
);
const parseJson = Schema.decodeUnknownSync(Schema.UnknownFromJsonString);

function makePng(width, height, rgba) {
  const [red, green, blue, alpha] = rgba;
  const png = new PNG({ width, height });
  for (let index = 0; index < png.data.length; index += 4) {
    png.data[index] = red;
    png.data[index + 1] = green;
    png.data[index + 2] = blue;
    png.data[index + 3] = alpha;
  }
  return PNG.sync.write(png);
}

function writeManifest(directory, file) {
  writeFileSync(
    path.join(directory, 'manifest.json'),
    JSON.stringify([
      {
        attachments: [
          {
            exportedFileName: file,
            suggestedHumanReadableName:
              'Shot_0_11111111-2222-3333-4444-555555555555.png',
          },
        ],
      },
    ]),
  );
}

function run(attachments, out, ...flags) {
  return spawnSync(
    process.execPath,
    [script, '--attachments', attachments, '--out', out, '--no-srgb', ...flags],
    { encoding: 'utf8' },
  );
}

test('maps UUID attachments to deterministic human-readable files and reports PNG dimensions', (t) => {
  const directory = mkdtempSync(path.join(os.tmpdir(), 'xcresult-att-test-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const attachmentsDir = path.join(directory, 'exported');
  const outDir = path.join(directory, 'out');
  mkdirSync(attachmentsDir);

  writeFileSync(
    path.join(attachmentsDir, 'A1B2.png'),
    makePng(12, 8, [10, 20, 30, 255]),
  );
  writeFileSync(
    path.join(attachmentsDir, 'C3D4.png'),
    makePng(24, 16, [40, 50, 60, 255]),
  );
  writeFileSync(path.join(attachmentsDir, 'E5F6.json'), '{"ok":true}\n');
  writeFileSync(
    path.join(attachmentsDir, 'manifest.json'),
    JSON.stringify([
      {
        attachments: [
          {
            exportedFileName: 'A1B2.png',
            suggestedHumanReadableName:
              'Filters Popover (Light)_0_11111111-2222-3333-4444-555555555555.png',
          },
          {
            exportedFileName: 'C3D4.png',
            suggestedHumanReadableName:
              'Filters Popover (Light)_1_66666666-7777-8888-9999-AAAAAAAAAAAA.png',
          },
          {
            exportedFileName: 'E5F6.json',
            suggestedHumanReadableName:
              'Visual environment_0_BBBBBBBB-CCCC-DDDD-EEEE-FFFFFFFFFFFF.json',
          },
        ],
      },
    ]),
  );

  const result = run(attachmentsDir, outDir, '--json');
  assert.equal(result.status, 0, result.stderr);
  const summary = parseJson(result.stdout);
  assert.equal(summary.count, 3);
  assert.deepEqual(
    summary.attachments.map((item) => [
      item.name,
      item.fileName,
      item.width,
      item.height,
      item.srgbConverted,
    ]),
    [
      ['Filters Popover (Light)', '01-filters-popover-light.png', 12, 8, false],
      [
        'Filters Popover (Light)',
        '02-filters-popover-light.png',
        24,
        16,
        false,
      ],
      ['Visual environment', '03-visual-environment.json', null, null, false],
    ],
  );
  assert.ok(existsSync(path.join(outDir, '01-filters-popover-light.png')));
  assert.ok(existsSync(path.join(outDir, 'summary.json')));

  // Filter selects only matching attachments.
  const filteredOut = path.join(directory, 'filtered');
  const filtered = run(
    attachmentsDir,
    filteredOut,
    '--filter',
    'environment',
    '--json',
  );
  assert.equal(filtered.status, 0, filtered.stderr);
  assert.equal(parseJson(filtered.stdout).count, 1);
});

test('fails clearly when a manifest-listed attachment file is missing on disk', (t) => {
  const directory = mkdtempSync(path.join(os.tmpdir(), 'xcresult-att-miss-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  writeManifest(directory, 'missing.png');
  const result = run(directory, path.join(directory, 'out'));
  assert.equal(result.status, 1);
  assert.match(result.stderr, /missing on disk/u);
});

test('refuses attachments that reach files outside the attachment directory', (t) => {
  const directory = mkdtempSync(path.join(os.tmpdir(), 'xcresult-att-sec-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const attachmentsDir = path.join(directory, 'exported');
  const outDir = path.join(directory, 'out');
  mkdirSync(attachmentsDir);
  const secretPath = path.join(directory, 'secret.txt');
  writeFileSync(secretPath, 'private-token\n');
  symlinkSync(secretPath, path.join(attachmentsDir, 'linked.txt'));

  for (const file of ['../secret.txt', 'linked.txt']) {
    writeManifest(attachmentsDir, file);
    const result = run(attachmentsDir, outDir);
    assert.equal(result.status, 1);
    assert.match(result.stderr, /outside the source directory/u);
    assert.equal(existsSync(outDir), false);
  }
});

test('removes temporary export directory when xcrun export fails', (t) => {
  const directory = mkdtempSync(path.join(os.tmpdir(), 'xcresult-att-fail-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const bin = path.join(directory, 'bin');
  const tmp = path.join(directory, 'tmp');
  const fakeBundle = path.join(directory, 'Run.xcresult');
  mkdirSync(bin);
  mkdirSync(tmp);
  mkdirSync(fakeBundle);
  writeFileSync(
    path.join(bin, 'xcrun'),
    '#!/usr/bin/env sh\necho "xcrun boom" >&2\nexit 1\n',
    { mode: 0o755 },
  );
  const result = spawnSync(
    process.execPath,
    [script, '--xcresult', fakeBundle, '--out', path.join(directory, 'out')],
    {
      encoding: 'utf8',
      env: {
        ...process.env,
        PATH: `${bin}:${process.env.PATH}`,
        TMPDIR: tmp,
      },
    },
  );
  assert.equal(result.status, 1);
  assert.match(result.stderr, /xcrun export failed: xcrun boom/u);
  assert.deepEqual(readdirSync(tmp), []);
});

test('keeps writes inside output directory and never follows destination symlinks', (t) => {
  const directory = mkdtempSync(path.join(os.tmpdir(), 'xcresult-att-dest-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const attachmentsDir = path.join(directory, 'exported');
  const outDir = path.join(directory, 'out');
  mkdirSync(attachmentsDir);
  mkdirSync(outDir);
  writeFileSync(
    path.join(attachmentsDir, 'uuid-1.png'),
    makePng(2, 2, [255, 0, 0, 255]),
  );
  writeManifest(attachmentsDir, 'uuid-1.png');

  const outsideShot = path.join(directory, 'outside-shot.txt');
  const outsideSummary = path.join(directory, 'outside-summary.txt');
  writeFileSync(outsideShot, 'keep-shot');
  writeFileSync(outsideSummary, 'keep-summary');
  symlinkSync(outsideShot, path.join(outDir, '01-shot.png'));
  symlinkSync(outsideSummary, path.join(outDir, 'summary.json'));

  const result = run(attachmentsDir, outDir);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(readFileSync(outsideShot, 'utf8'), 'keep-shot');
  assert.equal(readFileSync(outsideSummary, 'utf8'), 'keep-summary');
  assert.equal(
    lstatSync(path.join(outDir, '01-shot.png')).isSymbolicLink(),
    false,
  );
  assert.equal(
    lstatSync(path.join(outDir, 'summary.json')).isSymbolicLink(),
    false,
  );
  assert.equal(
    readdirSync(outDir).some((name) => name.startsWith('.xcresult-stage-')),
    false,
  );
});
