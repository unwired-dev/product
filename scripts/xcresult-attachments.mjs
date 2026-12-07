// Exports or reads XCTest attachments from an .xcresult bundle, maps cryptic
// UUID filenames back to deterministic human-readable names, optionally converts
// Display P3 PNGs to sRGB on macOS, and reports exact image dimensions.
// Usage: node scripts/xcresult-attachments.mjs (--xcresult <bundle> | --attachments <dir>) --out <dir> [--filter <regex>] [--no-srgb] [--json]
import { execFileSync } from 'node:child_process';
import {
  copyFileSync,
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { argv, exit, platform, stderr, stdout } from 'node:process';
import { parseArgs } from 'node:util';

import * as Schema from 'effect/Schema';
import { PNG } from 'pngjs';

const SRGB_PROFILE = '/System/Library/ColorSync/Profiles/sRGB Profile.icc';
const SIPS_BIN = '/usr/bin/sips';

const ExportedManifest = Schema.Array(
  Schema.Struct({
    attachments: Schema.Array(
      Schema.Struct({
        exportedFileName: Schema.NonEmptyString,
        suggestedHumanReadableName: Schema.NonEmptyString,
      }),
    ),
  }),
);

function usage() {
  stderr.write(
    'Usage: node scripts/xcresult-attachments.mjs (--xcresult <bundle> | --attachments <dir>) --out <dir> [--filter <regex>] [--no-srgb] [--json]\n',
  );
  exit(2);
}

const { values } = parseArgs({
  args: argv.slice(2),
  options: {
    xcresult: { type: 'string' },
    attachments: { type: 'string' },
    out: { type: 'string' },
    filter: { type: 'string' },
    srgb: { type: 'boolean', default: true },
    'no-srgb': { type: 'boolean', default: false },
    json: { type: 'boolean', default: false },
  },
});

if (!values.out || (!values.xcresult && !values.attachments)) {
  usage();
}
if (values.xcresult && values.attachments) {
  stderr.write(
    'xcresult-attachments: pass either --xcresult or --attachments, not both\n',
  );
  exit(2);
}

const convertSrgb =
  values.srgb &&
  !values['no-srgb'] &&
  platform === 'darwin' &&
  existsSync(SIPS_BIN) &&
  existsSync(SRGB_PROFILE);

let filterRegex = null;
if (values.filter) {
  try {
    filterRegex = new RegExp(values.filter, 'iu');
  } catch (error) {
    stderr.write(
      `xcresult-attachments: invalid --filter regex: ${error instanceof Error ? error.message : String(error)}\n`,
    );
    exit(2);
  }
}

function resolveSafeAttachment(sourceDir, sourceReal, exportedFileName) {
  if (
    exportedFileName.includes('/') ||
    exportedFileName.includes('\\') ||
    exportedFileName === '.' ||
    exportedFileName === '..' ||
    path.basename(exportedFileName) !== exportedFileName
  ) {
    return {
      ok: false,
      error: `unsafe attachment filename in manifest: ${exportedFileName}`,
    };
  }
  const sourcePath = path.join(sourceDir, exportedFileName);
  if (!existsSync(sourcePath)) {
    return {
      ok: false,
      error: `listed attachment missing on disk: ${exportedFileName}`,
    };
  }
  const linkStats = lstatSync(sourcePath);
  if (linkStats.isSymbolicLink() || !linkStats.isFile()) {
    return {
      ok: false,
      error: `attachment must be a regular file inside the source directory: ${exportedFileName}`,
    };
  }
  const resolved = realpathSync(sourcePath);
  const expectedPrefix = sourceReal.endsWith(path.sep)
    ? sourceReal
    : `${sourceReal}${path.sep}`;
  if (!resolved.startsWith(expectedPrefix)) {
    return {
      ok: false,
      error: `attachment resolves outside the source directory: ${exportedFileName}`,
    };
  }
  return { ok: true, path: resolved };
}

function buildExportName({ human, exportedFileName, index, usedNames }) {
  // XCTest formats suggested names as "<Name>_<index>_<UUID>.<ext>".
  const parsedName = /^(?<name>.+?)_\d+_[0-9A-Fa-f-]{36}(?<ext>\.[^.]+)$/u.exec(
    human,
  );
  const logicalName =
    parsedName?.groups?.name ?? path.basename(human, path.extname(human));
  const ext = (
    parsedName?.groups?.ext ?? path.extname(exportedFileName)
  ).toLowerCase();
  const rawSlug = logicalName
    .toLowerCase()
    .replaceAll(/[^a-z0-9]+/gu, '-')
    .replaceAll(/^-+|-+$/gu, '');
  const slug = rawSlug.length > 0 ? rawSlug : 'attachment';
  const seq = String(index).padStart(2, '0');
  const baseKey = `${slug}${ext}`;
  const seen = (usedNames.get(baseKey) ?? 0) + 1;
  usedNames.set(baseKey, seen);
  const fileName =
    seen === 1 ? `${seq}-${slug}${ext}` : `${seq}-${slug}-${seen}${ext}`;
  return { logicalName, ext, fileName };
}

function writeSummaryOutput(summary) {
  if (values.json) {
    stdout.write(`${JSON.stringify(summary, null, 2)}\n`);
    return;
  }
  stdout.write(
    `Exported ${summary.count} attachment(s) to ${summary.outDir}\n`,
  );
  if (summary.count === 0) {
    return;
  }
  stdout.write('\n| # | Name | File | Dimensions | sRGB | Bytes |\n');
  stdout.write('| --- | --- | --- | --- | --- | --- |\n');
  for (const item of summary.attachments) {
    const dims =
      item.width !== null && item.height !== null
        ? `${item.width}x${item.height}`
        : '-';
    stdout.write(
      `| ${item.index} | ${item.name} | ${item.fileName} | ${dims} | ${item.srgbConverted ? 'yes' : 'no'} | ${item.bytes} |\n`,
    );
  }
}

function formatXcrunError(error) {
  if (
    error instanceof Error &&
    'stderr' in error &&
    typeof error.stderr === 'string' &&
    error.stderr.trim()
  ) {
    return error.stderr.trim();
  }
  if (error instanceof Error) {
    return error.message;
  }
  return String(error);
}

function exportXcresult(xcresultPath, tempExportDir) {
  try {
    execFileSync(
      'xcrun',
      [
        'xcresulttool',
        'export',
        'attachments',
        '--path',
        xcresultPath,
        '--output-path',
        tempExportDir,
      ],
      { stdio: 'pipe', encoding: 'utf8' },
    );
    return true;
  } catch (error) {
    stderr.write(
      `xcresult-attachments: xcrun export failed: ${formatXcrunError(error)}\n`,
    );
    return false;
  }
}

function copyValidatedEntries(validated, outDir) {
  mkdirSync(outDir, { recursive: true });
  const usedNames = new Map();
  const records = [];

  for (const { entry, sourcePath } of validated) {
    const human = entry.suggestedHumanReadableName;
    const { logicalName, ext, fileName } = buildExportName({
      human,
      exportedFileName: entry.exportedFileName,
      index: records.length + 1,
      usedNames,
    });
    const destPath = path.join(outDir, fileName);
    copyFileSync(sourcePath, destPath);

    let srgbConverted = false;
    let width = null;
    let height = null;
    if (ext === '.png') {
      if (convertSrgb) {
        execFileSync(SIPS_BIN, ['--matchTo', SRGB_PROFILE, destPath], {
          stdio: 'pipe',
        });
        srgbConverted = true;
      }
      ({ width, height } = PNG.sync.read(readFileSync(destPath)));
    }

    records.push({
      index: records.length + 1,
      name: logicalName,
      suggestedHumanReadableName: human,
      exportedFileName: entry.exportedFileName,
      fileName,
      path: destPath,
      ext,
      width,
      height,
      srgbConverted,
      bytes: statSync(destPath).size,
    });
  }

  return records;
}

function run() {
  let tempExportDir = null;
  try {
    let sourceDir = values.attachments;
    if (values.xcresult) {
      if (!existsSync(values.xcresult)) {
        stderr.write(
          `xcresult-attachments: missing xcresult bundle: ${values.xcresult}\n`,
        );
        return 1;
      }
      tempExportDir = mkdtempSync(path.join(os.tmpdir(), 'xcresult-att-'));
      sourceDir = tempExportDir;
      if (!exportXcresult(values.xcresult, tempExportDir)) {
        return 1;
      }
    }
    const manifestPath = path.join(sourceDir, 'manifest.json');
    if (!existsSync(manifestPath)) {
      stderr.write(
        `xcresult-attachments: manifest.json not found in ${sourceDir}\n`,
      );
      return 1;
    }

    const sourceReal = realpathSync(sourceDir);
    const rawManifest = Schema.decodeSync(
      Schema.fromJsonString(ExportedManifest),
    )(readFileSync(manifestPath, 'utf8'));
    const entries = rawManifest.flatMap((testEntry) => testEntry.attachments);
    const filteredEntries = filterRegex
      ? entries.filter((entry) =>
          filterRegex.test(entry.suggestedHumanReadableName),
        )
      : entries;

    // Validate all listed attachments before creating or writing output files.
    const validated = [];
    for (const entry of filteredEntries) {
      const check = resolveSafeAttachment(
        sourceDir,
        sourceReal,
        entry.exportedFileName,
      );
      if (!check.ok) {
        stderr.write(`xcresult-attachments: ${check.error}\n`);
        return 1;
      }
      validated.push({ entry, sourcePath: check.path });
    }

    const outDir = path.resolve(values.out);
    const records = copyValidatedEntries(validated, outDir);
    const summary = {
      source: values.xcresult ?? values.attachments,
      outDir,
      count: records.length,
      attachments: records,
    };
    writeFileSync(
      path.join(outDir, 'summary.json'),
      `${JSON.stringify(summary, null, 2)}\n`,
    );
    writeSummaryOutput(summary);
    return 0;
  } finally {
    if (tempExportDir) {
      rmSync(tempExportDir, { recursive: true, force: true });
    }
  }
}

process.exitCode = run();
