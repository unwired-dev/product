// Compares a Figma frame export PNG against an app capture PNG for design-judge
// reviews: writes side-by-side, 50/50 overlay and pixel-diff PNGs, reports diff
// ratio and tight diff bounding box, and samples exact sRGB hex values from the
// original un-interpolated captures.
// Usage: node scripts/design-judge-diff.mjs --frame <png> --app <png> --out <dir> [--threshold 0.1] [--scale-frame <n>] [--scale-app <n>] [--sample x,y]... [--sample-pt x,y]... [--json]
import {
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  renameSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import path from 'node:path';
import { argv, exit, stderr, stdout } from 'node:process';
import { parseArgs } from 'node:util';

import pixelmatch from 'pixelmatch';
import { PNG } from 'pngjs';

function usage() {
  stderr.write(
    'Usage: node scripts/design-judge-diff.mjs --frame <png> --app <png> --out <dir> [--threshold 0.1] [--scale-frame <n>] [--scale-app <n>] [--sample x,y]... [--sample-pt x,y]... [--json]\n',
  );
  exit(2);
}

function parsePositiveNumber(raw, flag) {
  if (raw === undefined) {
    return null;
  }
  const value = Number(raw);
  if (!Number.isFinite(value) || value <= 0) {
    stderr.write(`design-judge-diff: ${flag} must be a positive number\n`);
    exit(2);
  }
  return value;
}

function parseCoords(list, flag) {
  return (list ?? []).map((entry) => {
    const match = /^\s*(?<x>\d+(?:\.\d+)?)\s*,\s*(?<y>\d+(?:\.\d+)?)\s*$/u.exec(
      entry,
    );
    if (!match?.groups) {
      stderr.write(
        `design-judge-diff: invalid ${flag} coordinate "${entry}" (expected x,y)\n`,
      );
      exit(2);
    }
    return { x: Number(match.groups.x), y: Number(match.groups.y) };
  });
}

// Bilinear resampling by the declared scale ratio when two images share the
// same point viewport (within 1 px rounding) at different pixel densities.
function resampleBilinear(source, targetWidth, targetHeight) {
  const dest = new PNG({ width: targetWidth, height: targetHeight });
  const scaleX = source.width / targetWidth;
  const scaleY = source.height / targetHeight;
  for (let y = 0; y < targetHeight; y += 1) {
    const srcY = (y + 0.5) * scaleY - 0.5;
    const y0 = Math.max(0, Math.min(source.height - 1, Math.floor(srcY)));
    const y1 = Math.max(0, Math.min(source.height - 1, y0 + 1));
    const fy = Math.max(0, Math.min(1, srcY - y0));
    for (let x = 0; x < targetWidth; x += 1) {
      const srcX = (x + 0.5) * scaleX - 0.5;
      const x0 = Math.max(0, Math.min(source.width - 1, Math.floor(srcX)));
      const x1 = Math.max(0, Math.min(source.width - 1, x0 + 1));
      const fx = Math.max(0, Math.min(1, srcX - x0));
      const idx00 = (y0 * source.width + x0) * 4;
      const idx10 = (y0 * source.width + x1) * 4;
      const idx01 = (y1 * source.width + x0) * 4;
      const idx11 = (y1 * source.width + x1) * 4;
      const outIdx = (y * targetWidth + x) * 4;
      for (let channel = 0; channel < 4; channel += 1) {
        const top =
          source.data[idx00 + channel] * (1 - fx) +
          source.data[idx10 + channel] * fx;
        const bottom =
          source.data[idx01 + channel] * (1 - fx) +
          source.data[idx11 + channel] * fx;
        dest.data[outIdx + channel] = Math.round(top * (1 - fy) + bottom * fy);
      }
    }
  }
  return dest;
}

function readPixel(png, x, y) {
  const cx = Math.max(0, Math.min(png.width - 1, Math.round(x)));
  const cy = Math.max(0, Math.min(png.height - 1, Math.round(y)));
  const index = (cy * png.width + cx) * 4;
  const r = png.data[index];
  const g = png.data[index + 1];
  const b = png.data[index + 2];
  const a = png.data[index + 3];
  const hex =
    `#${[r, g, b].map((v) => v.toString(16).padStart(2, '0')).join('')}`.toUpperCase();
  return { x: cx, y: cy, r, g, b, a, hex };
}

const { values } = parseArgs({
  args: argv.slice(2),
  options: {
    frame: { type: 'string' },
    app: { type: 'string' },
    out: { type: 'string' },
    threshold: { type: 'string', default: '0.1' },
    'scale-frame': { type: 'string' },
    'scale-app': { type: 'string' },
    sample: { type: 'string', multiple: true },
    'sample-pt': { type: 'string', multiple: true },
    json: { type: 'boolean', default: false },
  },
});

if (!values.frame || !values.app || !values.out) {
  usage();
}

const threshold = Number(values.threshold);
if (!Number.isFinite(threshold) || threshold < 0 || threshold > 1) {
  stderr.write('design-judge-diff: --threshold must be between 0 and 1\n');
  exit(2);
}

const scaleFrame = parsePositiveNumber(values['scale-frame'], '--scale-frame');
const scaleApp = parsePositiveNumber(values['scale-app'], '--scale-app');
const pxSamples = parseCoords(values.sample, '--sample');
const ptSamples = parseCoords(values['sample-pt'], '--sample-pt');

if (ptSamples.length > 0 && (scaleFrame === null || scaleApp === null)) {
  stderr.write(
    'design-judge-diff: --sample-pt requires both --scale-frame and --scale-app\n',
  );
  exit(2);
}

const framePng = PNG.sync.read(readFileSync(values.frame));
const appPng = PNG.sync.read(readFileSync(values.app));
const exactSizeMatch =
  framePng.width === appPng.width && framePng.height === appPng.height;

// Validate point geometry whenever both scales are declared, and never silently
// stretch mismatched pixel dimensions without matching point viewports.
if (scaleFrame !== null && scaleApp !== null) {
  const ratio = scaleFrame / scaleApp;
  const scaledAppW = Math.round(appPng.width * ratio);
  const scaledAppH = Math.round(appPng.height * ratio);
  if (
    Math.abs(scaledAppW - framePng.width) > 1 ||
    Math.abs(scaledAppH - framePng.height) > 1
  ) {
    const framePtW = (framePng.width / scaleFrame).toFixed(2);
    const framePtH = (framePng.height / scaleFrame).toFixed(2);
    const appPtW = (appPng.width / scaleApp).toFixed(2);
    const appPtH = (appPng.height / scaleApp).toFixed(2);
    stderr.write(
      `design-judge-diff: incompatible viewports (frame ${framePtW}x${framePtH} pt @${scaleFrame}x vs app ${appPtW}x${appPtH} pt @${scaleApp}x); refusing to stretch\n`,
    );
    exit(1);
  }
} else if (!exactSizeMatch) {
  stderr.write(
    `design-judge-diff: image dimensions differ (frame ${framePng.width}x${framePng.height} vs app ${appPng.width}x${appPng.height}); pass --scale-frame and --scale-app to verify matching point viewports\n`,
  );
  exit(1);
}

const alignedApp = exactSizeMatch
  ? appPng
  : resampleBilinear(appPng, framePng.width, framePng.height);

const { width, height } = framePng;
const diffPng = new PNG({ width, height });
const maskPng = new PNG({ width, height });

const diffPixels = pixelmatch(
  framePng.data,
  alignedApp.data,
  diffPng.data,
  width,
  height,
  { threshold },
);
pixelmatch(framePng.data, alignedApp.data, maskPng.data, width, height, {
  threshold,
  diffMask: true,
});

// Tight bounding box of differing pixels (excluding transparent background).
let minX = width;
let minY = height;
let maxX = -1;
let maxY = -1;
for (let y = 0; y < height; y += 1) {
  for (let x = 0; x < width; x += 1) {
    const idx = (y * width + x) * 4;
    if (maskPng.data[idx + 3] > 0) {
      if (x < minX) {
        minX = x;
      }
      if (y < minY) {
        minY = y;
      }
      if (x > maxX) {
        maxX = x;
      }
      if (y > maxY) {
        maxY = y;
      }
    }
  }
}
const diffBoundsPx =
  maxX >= minX
    ? { x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1 }
    : null;
const diffBoundsPt =
  diffBoundsPx && scaleFrame
    ? {
        x: Number((diffBoundsPx.x / scaleFrame).toFixed(2)),
        y: Number((diffBoundsPx.y / scaleFrame).toFixed(2)),
        width: Number((diffBoundsPx.width / scaleFrame).toFixed(2)),
        height: Number((diffBoundsPx.height / scaleFrame).toFixed(2)),
      }
    : null;

const overlayPng = new PNG({ width, height });
for (let index = 0; index < overlayPng.data.length; index += 4) {
  for (let channel = 0; channel < 3; channel += 1) {
    overlayPng.data[index + channel] = Math.round(
      (framePng.data[index + channel] + alignedApp.data[index + channel]) / 2,
    );
  }
  overlayPng.data[index + 3] = 255;
}

const divider = 2;
const sideBySide = new PNG({ width: width * 2 + divider, height });
for (let y = 0; y < height; y += 1) {
  for (let x = 0; x < width; x += 1) {
    const src = (y * width + x) * 4;
    const left = (y * sideBySide.width + x) * 4;
    const right = (y * sideBySide.width + width + divider + x) * 4;
    for (let channel = 0; channel < 4; channel += 1) {
      sideBySide.data[left + channel] = framePng.data[src + channel];
      sideBySide.data[right + channel] = alignedApp.data[src + channel];
    }
  }
  for (let dx = 0; dx < divider; dx += 1) {
    const mid = (y * sideBySide.width + width + dx) * 4;
    sideBySide.data[mid] = 128;
    sideBySide.data[mid + 1] = 128;
    sideBySide.data[mid + 2] = 128;
    sideBySide.data[mid + 3] = 255;
  }
}

// Always sample the original un-interpolated capture so color readings never
// report blended resampled pixels.
const mapRatioX =
  scaleFrame && scaleApp
    ? scaleApp / scaleFrame
    : appPng.width / framePng.width;
const mapRatioY =
  scaleFrame && scaleApp
    ? scaleApp / scaleFrame
    : appPng.height / framePng.height;

const samples = [
  ...pxSamples.map(({ x, y }) => {
    const f = readPixel(framePng, x, y);
    const a = readPixel(appPng, x * mapRatioX, y * mapRatioY);
    return {
      unit: 'px',
      x,
      y,
      frameCoord: { x: f.x, y: f.y },
      appCoord: { x: a.x, y: a.y },
      frameHex: f.hex,
      appHex: a.hex,
      maxChannelDelta: Math.max(
        Math.abs(f.r - a.r),
        Math.abs(f.g - a.g),
        Math.abs(f.b - a.b),
      ),
    };
  }),
  ...ptSamples.map(({ x, y }) => {
    const f = readPixel(framePng, x * scaleFrame, y * scaleFrame);
    const a = readPixel(appPng, x * scaleApp, y * scaleApp);
    return {
      unit: 'pt',
      x,
      y,
      frameCoord: { x: f.x, y: f.y },
      appCoord: { x: a.x, y: a.y },
      frameHex: f.hex,
      appHex: a.hex,
      maxChannelDelta: Math.max(
        Math.abs(f.r - a.r),
        Math.abs(f.g - a.g),
        Math.abs(f.b - a.b),
      ),
    };
  }),
];

const outDir = path.resolve(values.out);
try {
  if (!lstatSync(outDir).isDirectory()) {
    stderr.write(
      `design-judge-diff: output path must be a real directory: ${outDir}\n`,
    );
    exit(1);
  }
} catch (error) {
  if (error instanceof Error && 'code' in error && error.code === 'ENOENT') {
    mkdirSync(outDir, { recursive: true });
  } else {
    throw error;
  }
}
const sideBySidePath = path.join(outDir, 'side-by-side.png');
const overlayPath = path.join(outDir, 'overlay.png');
const diffPath = path.join(outDir, 'diff.png');
const reportPath = path.join(outDir, 'report.json');

const totalPixels = width * height;
const diffRatio = totalPixels > 0 ? diffPixels / totalPixels : 0;
const report = {
  frame: {
    path: path.resolve(values.frame),
    width: framePng.width,
    height: framePng.height,
    scale: scaleFrame,
    widthPt: scaleFrame
      ? Number((framePng.width / scaleFrame).toFixed(2))
      : null,
    heightPt: scaleFrame
      ? Number((framePng.height / scaleFrame).toFixed(2))
      : null,
  },
  app: {
    path: path.resolve(values.app),
    width: appPng.width,
    height: appPng.height,
    scale: scaleApp,
    widthPt: scaleApp ? Number((appPng.width / scaleApp).toFixed(2)) : null,
    heightPt: scaleApp ? Number((appPng.height / scaleApp).toFixed(2)) : null,
  },
  exactSizeMatch,
  resampled: !exactSizeMatch,
  threshold,
  diffPixels,
  totalPixels,
  diffRatio: Number(diffRatio.toFixed(6)),
  diffPercent: Number((diffRatio * 100).toFixed(3)),
  diffBoundsPx,
  diffBoundsPt,
  samples,
  outputs: {
    sideBySide: sideBySidePath,
    overlay: overlayPath,
    diff: diffPath,
    report: reportPath,
  },
};

const stageDir = mkdtempSync(path.join(outDir, '.design-judge-stage-'));
try {
  const outputs = [
    ['side-by-side.png', PNG.sync.write(sideBySide)],
    ['overlay.png', PNG.sync.write(overlayPng)],
    ['diff.png', PNG.sync.write(diffPng)],
    ['report.json', `${JSON.stringify(report, null, 2)}\n`],
  ];
  for (const [name, contents] of outputs) {
    writeFileSync(path.join(stageDir, name), contents);
  }
  for (const [name] of outputs) {
    renameSync(path.join(stageDir, name), path.join(outDir, name));
  }
} finally {
  rmSync(stageDir, { recursive: true, force: true });
}

if (values.json) {
  stdout.write(`${JSON.stringify(report, null, 2)}\n`);
} else {
  stdout.write(
    `Frame: ${framePng.width}x${framePng.height}${scaleFrame ? ` (${report.frame.widthPt}x${report.frame.heightPt} pt @${scaleFrame}x)` : ''}\n`,
  );
  stdout.write(
    `App:   ${appPng.width}x${appPng.height}${scaleApp ? ` (${report.app.widthPt}x${report.app.heightPt} pt @${scaleApp}x)` : ''}${exactSizeMatch ? '' : ' [resampled by declared scale ratio for diff/overlay]'}\n`,
  );
  stdout.write(
    `Diff:  ${diffPixels}/${totalPixels} pixels (${report.diffPercent}%, threshold ${threshold})\n`,
  );
  if (diffBoundsPx) {
    stdout.write(
      `Bounds: (${diffBoundsPx.x}, ${diffBoundsPx.y}) ${diffBoundsPx.width}x${diffBoundsPx.height} px${diffBoundsPt ? ` / (${diffBoundsPt.x}, ${diffBoundsPt.y}) ${diffBoundsPt.width}x${diffBoundsPt.height} pt` : ''}\n`,
    );
  }
  for (const sample of samples) {
    stdout.write(
      `Sample (${sample.x}, ${sample.y}) ${sample.unit}: frame@${sample.frameCoord.x},${sample.frameCoord.y} ${sample.frameHex} vs app@${sample.appCoord.x},${sample.appCoord.y} ${sample.appHex} (max Δ=${sample.maxChannelDelta})\n`,
    );
  }
  stdout.write(`Outputs: ${outDir}\n`);
}
