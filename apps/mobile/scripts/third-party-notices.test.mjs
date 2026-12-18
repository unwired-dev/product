import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';

import * as Schema from 'effect/Schema';

import thirdPartyNotices from '../plugins/third-party-notices.cjs';

const root = path.resolve(import.meta.dirname, '../../..');
const write = (file, text) => {
  mkdirSync(path.dirname(file), { recursive: true });
  writeFileSync(file, text);
};

test('mobile bundle failure cannot be replaced by a successful notice command', async () => {
  mkdirSync(path.join(root, 'scratchpad'), { recursive: true });
  const directory = mkdtempSync(path.join(root, 'scratchpad/notice-phase-'));
  try {
    const phase = {
      name: '"Bundle React Native code and images"',
      shellScript: JSON.stringify('/bin/sh "$BUNDLER_SCRIPT"'),
    };
    const apply = async () => {
      const config = thirdPartyNotices({ name: 'Fixture', slug: 'fixture' });
      await config.mods.ios.xcodeproj({
        ...config,
        modRequest: { platform: 'ios', modName: 'xcodeproj' },
        modResults: {
          hash: {
            project: { objects: { PBXShellScriptBuildPhase: { phase } } },
          },
        },
      });
    };
    await apply();
    await apply();
    const phaseScript = Schema.decodeSync(Schema.fromJsonString(Schema.String))(
      phase.shellScript,
    );
    const marker = path.join(directory, 'notice-generated');
    const bundler = path.join(directory, 'bundler.sh');
    const derived = path.join(directory, 'derived');
    // A preceding build left a usable source map. Successful notice generation
    // must still be unreachable when the next Metro/Hermes process fails.
    write(path.join(derived, 'Unwired-main.jsbundle.map'), '{"sources":[]}');
    write(
      path.join(directory, 'scripts/bundle-third-party-notices.sh'),
      'printf generated > "$NOTICES_MARKER"',
    );
    const run = () =>
      spawnSync('/bin/sh', ['-c', phaseScript], {
        encoding: 'utf8',
        env: {
          ...process.env,
          SRCROOT: path.join(directory, 'apps/mobile/ios'),
          DERIVED_FILE_DIR: derived,
          BUNDLER_SCRIPT: bundler,
          NOTICES_MARKER: marker,
        },
      });
    mkdirSync(path.join(directory, 'apps/mobile/ios'), { recursive: true });
    write(bundler, 'exit 17');
    assert.equal(run().status, 17);
    assert.equal(existsSync(marker), false);
    write(bundler, 'exit 0');
    assert.equal(run().status, 0);
    assert.equal(readFileSync(marker, 'utf8'), 'generated');
    assert.equal(phaseScript.split('# Unwired third-party notices').length, 2);
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
});
