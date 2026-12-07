import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import {
  existsSync,
  lstatSync,
  mkdtempSync,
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

const script = fileURLToPath(new URL('design-judge-diff.mjs', import.meta.url));
const parseJson = Schema.decodeUnknownSync(Schema.UnknownFromJsonString);

function paintRect({ width, height, bg, rect = null }) {
  const png = new PNG({ width, height });
  for (let y = 0; y < height; y += 1) {
    for (let x = 0; x < width; x += 1) {
      const inside =
        rect &&
        x >= rect.x &&
        x < rect.x + rect.w &&
        y >= rect.y &&
        y < rect.y + rect.h;
      const [red, green, blue, alpha] = inside ? rect.color : bg;
      const index = (y * width + x) * 4;
      png.data[index] = red;
      png.data[index + 1] = green;
      png.data[index + 2] = blue;
      png.data[index + 3] = alpha;
    }
  }
  return PNG.sync.write(png);
}

test('writes diff artifacts, tight diff bounds and sRGB samples for aligned images', (t) => {
  const directory = mkdtempSync(path.join(os.tmpdir(), 'judge-diff-test-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const framePath = path.join(directory, 'frame.png');
  const appPath = path.join(directory, 'app.png');
  const outDir = path.join(directory, 'out');

  writeFileSync(
    framePath,
    paintRect({
      width: 20,
      height: 16,
      bg: [255, 255, 255, 255],
      rect: {
        x: 4,
        y: 6,
        w: 6,
        h: 4,
        color: [32, 64, 128, 255],
      },
    }),
  );
  writeFileSync(
    appPath,
    paintRect({
      width: 20,
      height: 16,
      bg: [255, 255, 255, 255],
      rect: {
        x: 4,
        y: 6,
        w: 6,
        h: 4,
        color: [200, 30, 30, 255],
      },
    }),
  );

  const result = spawnSync(
    process.execPath,
    [
      script,
      '--frame',
      framePath,
      '--app',
      appPath,
      '--out',
      outDir,
      '--scale-frame',
      '2',
      '--scale-app',
      '2',
      '--sample',
      '5,7',
      '--sample-pt',
      '2.5,3.5',
      '--json',
    ],
    { encoding: 'utf8' },
  );
  assert.equal(result.status, 0, result.stderr);
  const report = parseJson(result.stdout);
  assert.equal(report.exactSizeMatch, true);
  assert.equal(report.resampled, false);
  assert.equal(report.diffPixels, 24);
  assert.deepEqual(report.diffBoundsPx, { x: 4, y: 6, width: 6, height: 4 });
  assert.deepEqual(report.diffBoundsPt, { x: 2, y: 3, width: 3, height: 2 });
  assert.equal(report.samples.length, 2);
  assert.equal(report.samples[0].frameHex, '#204080');
  assert.equal(report.samples[0].appHex, '#C81E1E');
  assert.equal(report.samples[0].maxChannelDelta, 168);
  assert.equal(report.samples[1].unit, 'pt');
  assert.equal(report.samples[1].frameHex, '#204080');
  assert.ok(existsSync(path.join(outDir, 'side-by-side.png')));
  assert.ok(existsSync(path.join(outDir, 'overlay.png')));
  assert.ok(existsSync(path.join(outDir, 'diff.png')));
  const sideBySide = PNG.sync.read(
    readFileSync(path.join(outDir, 'side-by-side.png')),
  );
  assert.equal(sideBySide.width, 42);
  assert.equal(sideBySide.height, 16);
});

test('resamples scale-mismatched captures and flags resampled in the report', (t) => {
  const directory = mkdtempSync(path.join(os.tmpdir(), 'judge-diff-scale-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const framePath = path.join(directory, 'frame-2x.png');
  const appPath = path.join(directory, 'app-3x.png');
  const outDir = path.join(directory, 'out');

  writeFileSync(
    framePath,
    paintRect({ width: 20, height: 20, bg: [240, 240, 240, 255] }),
  );
  writeFileSync(
    appPath,
    paintRect({ width: 30, height: 30, bg: [240, 240, 240, 255] }),
  );

  const result = spawnSync(
    process.execPath,
    [
      script,
      '--frame',
      framePath,
      '--app',
      appPath,
      '--out',
      outDir,
      '--scale-frame',
      '2',
      '--scale-app',
      '3',
      '--json',
    ],
    { encoding: 'utf8' },
  );
  assert.equal(result.status, 0, result.stderr);
  const report = parseJson(result.stdout);
  assert.equal(report.exactSizeMatch, false);
  assert.equal(report.resampled, true);
  assert.equal(report.diffPixels, 0);
  assert.equal(report.diffBoundsPx, null);
  assert.equal(report.frame.widthPt, 10);
  assert.equal(report.app.widthPt, 10);
});

test('rejects incompatible point viewports and samples original un-interpolated capture pixels', (t) => {
  const directory = mkdtempSync(path.join(os.tmpdir(), 'judge-diff-geom-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const framePath = path.join(directory, 'frame-2x.png');
  const tallAppPath = path.join(directory, 'app-3x-tall.png');
  const bwAppPath = path.join(directory, 'app-3x-bw.png');
  const outDir = path.join(directory, 'out');

  writeFileSync(
    framePath,
    paintRect({ width: 20, height: 20, bg: [255, 255, 255, 255] }),
  );
  // 30x45 @3x = 10x15pt vs frame 20x20 @2x = 10x10pt -> incompatible viewport.
  writeFileSync(
    tallAppPath,
    paintRect({ width: 30, height: 45, bg: [255, 255, 255, 255] }),
  );
  const mismatch = spawnSync(
    process.execPath,
    [
      script,
      '--frame',
      framePath,
      '--app',
      tallAppPath,
      '--out',
      outDir,
      '--scale-frame',
      '2',
      '--scale-app',
      '3',
    ],
    { encoding: 'utf8' },
  );
  assert.equal(mismatch.status, 1);
  assert.match(mismatch.stderr, /incompatible viewports/u);

  // Equal pixel dimensions with conflicting declared scales (20x20 @2x = 10pt vs @3x = 6.67pt) must fail (S7).
  const samePxDiffScale = spawnSync(
    process.execPath,
    [
      script,
      '--frame',
      framePath,
      '--app',
      framePath,
      '--out',
      outDir,
      '--scale-frame',
      '2',
      '--scale-app',
      '3',
    ],
    { encoding: 'utf8' },
  );
  assert.equal(samePxDiffScale.status, 1);
  assert.match(samePxDiffScale.stderr, /incompatible viewports/u);

  // Alternating black/white pixels at 3x: --sample must read an exact source pixel, never interpolated gray.
  const bw = new PNG({ width: 30, height: 30 });
  for (let y = 0; y < 30; y += 1) {
    for (let x = 0; x < 30; x += 1) {
      const val = (x + y) % 2 === 0 ? 0 : 255;
      const idx = (y * 30 + x) * 4;
      bw.data[idx] = val;
      bw.data[idx + 1] = val;
      bw.data[idx + 2] = val;
      bw.data[idx + 3] = 255;
    }
  }
  writeFileSync(bwAppPath, PNG.sync.write(bw));
  const sampled = spawnSync(
    process.execPath,
    [
      script,
      '--frame',
      framePath,
      '--app',
      bwAppPath,
      '--out',
      outDir,
      '--scale-frame',
      '2',
      '--scale-app',
      '3',
      '--sample',
      '5,5',
      '--json',
    ],
    { encoding: 'utf8' },
  );
  assert.equal(sampled.status, 0, sampled.stderr);
  const report = parseJson(sampled.stdout);
  assert.equal(report.samples.length, 1);
  assert.ok(['#000000', '#FFFFFF'].includes(report.samples[0].appHex));
  assert.deepEqual(report.samples[0].frameCoord, { x: 5, y: 5 });
  assert.deepEqual(report.samples[0].appCoord, { x: 8, y: 8 });

  // Destination symlinks inside outDir are replaced atomically without touching external targets.
  const outsideDiff = path.join(directory, 'outside-diff.txt');
  const outsideReport = path.join(directory, 'outside-report.txt');
  writeFileSync(outsideDiff, 'keep-diff');
  writeFileSync(outsideReport, 'keep-report');
  rmSync(path.join(outDir, 'diff.png'), { force: true });
  rmSync(path.join(outDir, 'report.json'), { force: true });
  symlinkSync(outsideDiff, path.join(outDir, 'diff.png'));
  symlinkSync(outsideReport, path.join(outDir, 'report.json'));
  const rerun = spawnSync(
    process.execPath,
    [
      script,
      '--frame',
      framePath,
      '--app',
      bwAppPath,
      '--out',
      outDir,
      '--scale-frame',
      '2',
      '--scale-app',
      '3',
    ],
    { encoding: 'utf8' },
  );
  assert.equal(rerun.status, 0, rerun.stderr);
  assert.equal(readFileSync(outsideDiff, 'utf8'), 'keep-diff');
  assert.equal(readFileSync(outsideReport, 'utf8'), 'keep-report');
  assert.equal(
    lstatSync(path.join(outDir, 'diff.png')).isSymbolicLink(),
    false,
  );
  assert.equal(
    lstatSync(path.join(outDir, 'report.json')).isSymbolicLink(),
    false,
  );
});
