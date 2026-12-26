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
  realpathSync,
  renameSync,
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

const convertSrgb = !values['no-srgb'] && platform === 'darwin';

let filterRegex = null;
if (values.filter) {
  try {
    filterRegex = new RegExp(values.filter, 'iu');
  } catch (error) {
    stderr.write(
      `xcresult-attachments: invalid --filter regex: ${error.message}\n`,
    );
    exit(2);
  }
}

function buildExportName({ human, exportedFileName, index }) {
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
  return { logicalName, ext, fileName: `${seq}-${slug}${ext}` };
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
      `xcresult-attachments: xcrun export failed: ${String(error.stderr ?? '').trim() || error.message}\n`,
    );
    return false;
  }
}

function stageAttachment(sourcePath, stagedPath, ext) {
  copyFileSync(sourcePath, stagedPath);
  let srgbConverted = false;
  let width = null;
  let height = null;
  if (ext === '.png') {
    if (convertSrgb) {
      execFileSync(SIPS_BIN, ['--matchTo', SRGB_PROFILE, stagedPath], {
        stdio: 'pipe',
      });
      srgbConverted = true;
    }
    ({ width, height } = PNG.sync.read(readFileSync(stagedPath)));
  }
  return {
    srgbConverted,
    width,
    height,
    bytes: statSync(stagedPath).size,
  };
}

function writeValidatedOutputs(validated, outDir, sourceLabel) {
  const stageDir = mkdtempSync(path.join(outDir, '.xcresult-stage-'));
  try {
    const stagedFiles = [];
    const records = [];

    for (const { entry, sourcePath } of validated) {
      const human = entry.suggestedHumanReadableName;
      const { logicalName, ext, fileName } = buildExportName({
        human,
        exportedFileName: entry.exportedFileName,
        index: records.length + 1,
      });
      const stagedPath = path.join(stageDir, fileName);
      const destPath = path.join(outDir, fileName);
      const metadata = stageAttachment(sourcePath, stagedPath, ext);
      stagedFiles.push({ stagedPath, destPath });

      records.push({
        index: records.length + 1,
        name: logicalName,
        suggestedHumanReadableName: human,
        exportedFileName: entry.exportedFileName,
        fileName,
        path: destPath,
        ext,
        ...metadata,
      });
    }

    const summary = {
      source: sourceLabel,
      outDir,
      count: records.length,
      attachments: records,
    };
    const stagedSummaryPath = path.join(stageDir, 'summary.json');
    writeFileSync(stagedSummaryPath, `${JSON.stringify(summary, null, 2)}\n`);
    stagedFiles.push({
      stagedPath: stagedSummaryPath,
      destPath: path.join(outDir, 'summary.json'),
    });

    // POSIX rename atomically replaces any existing symlink at destPath without
    // following it, keeping every write strictly inside outDir.
    for (const { stagedPath, destPath } of stagedFiles) {
      renameSync(stagedPath, destPath);
    }

    return summary;
  } finally {
    rmSync(stageDir, { recursive: true, force: true });
  }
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
      const sourcePath = path.join(sourceDir, entry.exportedFileName);
      if (!existsSync(sourcePath)) {
        stderr.write(
          `xcresult-attachments: listed attachment missing on disk: ${entry.exportedFileName}\n`,
        );
        return 1;
      }
      // Exports are shared publicly, so a manifest path or symlink must not reach another local file.
      if (path.dirname(realpathSync(sourcePath)) !== realpathSync(sourceDir)) {
        stderr.write(
          `xcresult-attachments: attachment is outside the source directory: ${entry.exportedFileName}\n`,
        );
        return 1;
      }
      validated.push({ entry, sourcePath });
    }

    const outDir = path.resolve(values.out);
    mkdirSync(outDir, { recursive: true });
    const summary = writeValidatedOutputs(
      validated,
      outDir,
      values.xcresult ?? values.attachments,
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
