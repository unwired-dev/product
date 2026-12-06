// Exports or reads XCTest attachments from an .xcresult bundle, maps cryptic
// UUID filenames back to deterministic human-readable names, optionally converts
// Display P3 PNGs to sRGB on macOS, and reports exact image dimensions.
// Usage: node scripts/xcresult-attachments.mjs (--xcresult <bundle> | --attachments <dir>) --out <dir> [--filter <regex>] [--no-srgb] [--json]
import { execFileSync } from 'node:child_process';
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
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

let tempExportDir = null;
let sourceDir = values.attachments;
try {
  if (values.xcresult) {
    if (!existsSync(values.xcresult)) {
      stderr.write(
        `xcresult-attachments: missing xcresult bundle: ${values.xcresult}\n`,
      );
      exit(1);
    }
    tempExportDir = mkdtempSync(path.join(os.tmpdir(), 'xcresult-att-'));
    sourceDir = tempExportDir;
    execFileSync(
      'xcrun',
      [
        'xcresulttool',
        'export',
        'attachments',
        '--path',
        values.xcresult,
        '--output-path',
        sourceDir,
      ],
      { stdio: 'pipe', encoding: 'utf8' },
    );
  }

  const manifestPath = path.join(sourceDir, 'manifest.json');
  if (!existsSync(manifestPath)) {
    stderr.write(
      `xcresult-attachments: manifest.json not found in ${sourceDir}\n`,
    );
    exit(1);
  }

  const rawManifest = Schema.decodeSync(
    Schema.fromJsonString(ExportedManifest),
  )(readFileSync(manifestPath, 'utf8'));
  const entries = rawManifest.flatMap((testEntry) => testEntry.attachments);

  const outDir = path.resolve(values.out);
  mkdirSync(outDir, { recursive: true });

  const usedNames = new Map();
  const records = [];

  const filteredEntries = filterRegex
    ? entries.filter((entry) =>
        filterRegex.test(entry.suggestedHumanReadableName),
      )
    : entries;

  for (const entry of filteredEntries) {
    const human = entry.suggestedHumanReadableName;
    const sourcePath = path.join(sourceDir, entry.exportedFileName);
    if (!existsSync(sourcePath)) {
      stderr.write(
        `xcresult-attachments: listed attachment missing on disk: ${entry.exportedFileName}\n`,
      );
      exit(1);
    }

    // XCTest formats suggested names as "<Name>_<index>_<UUID>.<ext>".
    const parsedName =
      /^(?<name>.+?)_\d+_[0-9A-Fa-f-]{36}(?<ext>\.[^.]+)$/u.exec(human);
    const logicalName =
      parsedName?.groups?.name ?? path.basename(human, path.extname(human));
    const ext = (
      parsedName?.groups?.ext ?? path.extname(entry.exportedFileName)
    ).toLowerCase();
    const slug =
      logicalName
        .toLowerCase()
        .replaceAll(/[^a-z0-9]+/gu, '-')
        .replaceAll(/^-+|-+$/gu, '') || 'attachment';

    const seq = String(records.length + 1).padStart(2, '0');
    const baseKey = `${slug}${ext}`;
    const seen = (usedNames.get(baseKey) ?? 0) + 1;
    usedNames.set(baseKey, seen);
    const fileName =
      seen === 1 ? `${seq}-${slug}${ext}` : `${seq}-${slug}-${seen}${ext}`;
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

    const bytes = statSync(destPath).size;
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
      bytes,
    });
  }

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

  if (values.json) {
    stdout.write(`${JSON.stringify(summary, null, 2)}\n`);
  } else {
    stdout.write(`Exported ${records.length} attachment(s) to ${outDir}\n`);
    if (records.length > 0) {
      stdout.write('\n| # | Name | File | Dimensions | sRGB | Bytes |\n');
      stdout.write('| --- | --- | --- | --- | --- | --- |\n');
      for (const item of records) {
        const dims =
          item.width !== null && item.height !== null
            ? `${item.width}x${item.height}`
            : '-';
        stdout.write(
          `| ${item.index} | ${item.name} | ${item.fileName} | ${dims} | ${item.srgbConverted ? 'yes' : 'no'} | ${item.bytes} |\n`,
        );
      }
    }
  }
} finally {
  if (tempExportDir) {
    rmSync(tempExportDir, { recursive: true, force: true });
  }
}
