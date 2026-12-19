// Protect distribution notices against silently dropping vendor terms or
// presenting an unresolved component as complete.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import {
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import path from 'node:path';
import test from 'node:test';

import * as Schema from 'effect/Schema';

const decode = Schema.decodeUnknownSync(Schema.UnknownFromJsonString);
const root = path.join(import.meta.dirname, '..');
const script = path.join(import.meta.dirname, 'third-party-notices.mjs');
const write = (file, text) => {
  mkdirSync(path.dirname(file), { recursive: true });
  writeFileSync(file, text);
};

test(
  'packages exact installed notice text and reports missing parent terms',
  { skip: process.platform !== 'darwin' },
  () => {
    const directory = mkdtempSync(path.join(root, 'scratchpad/notices-'));
    try {
      const npm = path.join(directory, 'node_modules/example');
      write(
        path.join(npm, 'package.json'),
        JSON.stringify({ name: 'example', version: '1.0.0', license: 'MIT' }),
      );
      write(
        path.join(npm, 'vendor/LICENSE'),
        'Vendor copyright and permission\n',
      );
      write(
        path.join(npm, 'THIRD_PARTY_NOTICES.md'),
        'Bundled npm vendor notice',
      );
      const map = path.join(directory, 'bundle.map');
      write(map, JSON.stringify({ sources: [path.join(npm, 'index.js')] }));
      const pods = path.join(directory, 'ios/Pods');
      write(
        path.join(pods, 'Manifest.lock'),
        'PODS:\n  - ExamplePod (1.0.0)\n\n',
      );
      write(
        path.join(
          pods,
          'Target Support Files/Pods-UnwiredMail/Pods-UnwiredMail-acknowledgements.plist',
        ),
        '<plist version="1.0"><dict><key>PreferenceSpecifiers</key><array><dict><key>Title</key><string>ExamplePod</string><key>License</key><string>MIT</string><key>FooterText</key><string>Pod copyright and permission</string></dict></array></dict></plist>',
      );
      const swift = path.join(directory, 'SourcePackages');
      write(
        path.join(swift, 'workspace-state.json'),
        JSON.stringify({
          object: {
            dependencies: [
              {
                packageRef: {
                  identity: 'example-swift',
                  location: 'https://example.com/swift',
                },
                state: {
                  checkoutState: { revision: 'abcdef', version: '1.0.0' },
                },
                subpath: 'example-swift',
              },
            ],
          },
        }),
      );
      write(
        path.join(swift, 'checkouts/example-swift/LICENSE'),
        'Swift copyright and permission',
      );
      write(
        path.join(swift, 'checkouts/example-swift/THIRD_PARTY_NOTICES.md'),
        'KSCrash, fishhook and Apple vendor terms',
      );
      const output = path.join(directory, 'resources');
      const result = spawnSync(
        process.execPath,
        [script, map, pods, swift, output],
        { encoding: 'utf8' },
      );
      assert.equal(result.status, 0, result.stderr);
      const text = readFileSync(
        path.join(output, 'ThirdPartyNotices.txt'),
        'utf8',
      );
      assert.match(text, /Vendor copyright and permission/u);
      assert.match(text, /Pod copyright and permission/u);
      assert.match(text, /Swift copyright and permission/u);
      assert.match(text, /KSCrash, fishhook and Apple vendor terms/u);
      assert.match(text, /Bundled npm vendor notice/u);
      const report = decode(
        readFileSync(path.join(output, 'ThirdPartyNotices.json'), 'utf8'),
      );
      assert.deepEqual(report.unresolved, ['npm:example@1.0.0']);
      assert.equal(report.components.length, 3);
      assert.ok(!text.includes(directory));
      write(path.join(npm, 'LICENSE'), 'Main copyright and permission');
      const resolved = spawnSync(
        process.execPath,
        [script, map, pods, swift, output],
        { encoding: 'utf8' },
      );
      assert.equal(resolved.status, 0, resolved.stderr);
      assert.deepEqual(
        decode(
          readFileSync(path.join(output, 'ThirdPartyNotices.json'), 'utf8'),
        ).unresolved,
        [],
      );
      for (const suffix of [
        'Build/Products',
        'Build/Intermediates.noindex/ArchiveIntermediates/UnwiredMail/BuildProductsPath',
      ]) {
        const buildDir = path.join(directory, suffix);
        mkdirSync(buildDir, { recursive: true });
        const bundled = spawnSync(
          '/bin/sh',
          [path.join(root, 'scripts/bundle-third-party-notices.sh')],
          {
            encoding: 'utf8',
            env: {
              ...process.env,
              CONFIGURATION: 'Release',
              BUILD_DIR: buildDir,
              UNWIRED_SOURCE_PACKAGES: '',
              SOURCEMAP_FILE: map,
              PODS_ROOT: pods,
              TARGET_BUILD_DIR: output,
              UNLOCALIZED_RESOURCES_FOLDER_PATH: 'Fixture.app',
              NODE_BINARY: process.execPath,
            },
          },
        );
        assert.equal(bundled.status, 0, bundled.stderr);
        assert.match(
          readFileSync(
            path.join(output, 'Fixture.app/ThirdPartyNotices.txt'),
            'utf8',
          ),
          /KSCrash, fishhook and Apple vendor terms/u,
        );
      }
      // When SwiftPM checkouts are relocated outside DerivedData (with no SourcePackages in any
      // ancestor of BUILD_DIR), default lookup fails and UNWIRED_SOURCE_PACKAGES locates them.
      const detachedRoot = mkdtempSync(
        path.join(root, 'scratchpad/notices-detached-'),
      );
      try {
        const detachedBuildDir = path.join(detachedRoot, 'Build/Products');
        mkdirSync(detachedBuildDir, { recursive: true });
        const missingOverride = spawnSync(
          '/bin/sh',
          [path.join(root, 'scripts/bundle-third-party-notices.sh')],
          {
            encoding: 'utf8',
            env: {
              ...process.env,
              CONFIGURATION: 'Release',
              BUILD_DIR: detachedBuildDir,
              UNWIRED_SOURCE_PACKAGES: '',
              SOURCEMAP_FILE: map,
              PODS_ROOT: pods,
              TARGET_BUILD_DIR: output,
              UNLOCALIZED_RESOURCES_FOLDER_PATH: 'DetachedMissing.app',
              NODE_BINARY: process.execPath,
            },
          },
        );
        assert.notEqual(missingOverride.status, 0);
        assert.match(
          missingOverride.stderr,
          /resolved Swift packages not found/u,
        );
        const detachedBundled = spawnSync(
          '/bin/sh',
          [path.join(root, 'scripts/bundle-third-party-notices.sh')],
          {
            encoding: 'utf8',
            env: {
              ...process.env,
              CONFIGURATION: 'Release',
              BUILD_DIR: detachedBuildDir,
              UNWIRED_SOURCE_PACKAGES: swift,
              SOURCEMAP_FILE: map,
              PODS_ROOT: pods,
              TARGET_BUILD_DIR: output,
              UNLOCALIZED_RESOURCES_FOLDER_PATH: 'DetachedFixture.app',
              NODE_BINARY: process.execPath,
            },
          },
        );
        assert.equal(detachedBundled.status, 0, detachedBundled.stderr);
        assert.match(
          readFileSync(
            path.join(output, 'DetachedFixture.app/ThirdPartyNotices.txt'),
            'utf8',
          ),
          /KSCrash, fishhook and Apple vendor terms/u,
        );
      } finally {
        rmSync(detachedRoot, { recursive: true, force: true });
      }
      const stateFile = path.join(swift, 'workspace-state.json');
      const originalState = readFileSync(stateFile, 'utf8');
      const unknown = decode(originalState);
      unknown.object.dependencies[0].packageRef.identity = 'swift-nio-ssl';
      unknown.object.dependencies[0].state.checkoutState.version = '99.0.0';
      write(stateFile, JSON.stringify(unknown));
      assert.equal(
        spawnSync(process.execPath, [script, map, pods, swift, output], {
          encoding: 'utf8',
        }).status,
        0,
      );
      assert.deepEqual(
        decode(
          readFileSync(path.join(output, 'ThirdPartyNotices.json'), 'utf8'),
        ).unresolved,
        ['swift:swift-nio-ssl@99.0.0'],
      );
      write(stateFile, originalState);
      const tools = path.join(directory, 'tools');
      mkdirSync(tools, { recursive: true });
      for (const file of [
        'third-party-notices.mjs',
        'licence-inventory.mjs',
        'native-licence-inventory.mjs',
        'notice-files.mjs',
      ]) {
        copyFileSync(path.join(root, 'scripts', file), path.join(tools, file));
      }
      write(
        path.join(tools, 'third-party-licences/index.json'),
        JSON.stringify([
          {
            ecosystem: 'npm',
            name: 'example',
            version: '1.0.0',
            file: 'LICENSE',
            url: 'https://example.com/pinned',
            role: 'root',
            sha256: 'incorrect',
          },
        ]),
      );
      write(path.join(tools, 'third-party-licences/LICENSE'), 'tampered terms');
      const tampered = spawnSync(
        process.execPath,
        [path.join(tools, 'third-party-notices.mjs'), map, pods, swift, output],
        { encoding: 'utf8' },
      );
      assert.notEqual(tampered.status, 0);
      assert.match(tampered.stderr, /supplement hash mismatch/u);
      const guarded = [
        {
          ecosystem: 'npm',
          name: 'example',
          version: '1.0.0',
          file: 'LICENSE',
          url: 'https://example.com/guarded',
          role: 'vendor',
          sha256: createHash('sha256').update('Guarded terms').digest('hex'),
          requires: [
            { ecosystem: 'pod', name: 'ExamplePod', version: '2.0.0' },
          ],
        },
      ];
      write(path.join(tools, 'third-party-licences/LICENSE'), 'Guarded terms');
      write(
        path.join(tools, 'third-party-licences/index.json'),
        JSON.stringify(guarded),
      );
      const runGuarded = () =>
        spawnSync(
          process.execPath,
          [
            path.join(tools, 'third-party-notices.mjs'),
            map,
            pods,
            swift,
            output,
          ],
          { encoding: 'utf8' },
        );
      assert.equal(runGuarded().status, 0);
      assert.ok(
        !readFileSync(
          path.join(output, 'ThirdPartyNotices.txt'),
          'utf8',
        ).includes('Guarded terms'),
      );
      guarded[0].requires[0].version = '1.0.0';
      write(
        path.join(tools, 'third-party-licences/index.json'),
        JSON.stringify(guarded),
      );
      assert.equal(runGuarded().status, 0);
      assert.ok(
        readFileSync(
          path.join(output, 'ThirdPartyNotices.txt'),
          'utf8',
        ).includes('Guarded terms'),
      );
      write(map, 'invalid json');
      assert.notEqual(
        spawnSync(process.execPath, [script, map, pods, swift, output], {
          encoding: 'utf8',
        }).status,
        0,
      );
    } finally {
      rmSync(directory, { recursive: true, force: true });
    }
  },
);

test('pinned licence source bytes remain intact', () => {
  const directory = path.join(root, 'scripts/third-party-licences');
  for (const entry of decode(
    readFileSync(path.join(directory, 'index.json'), 'utf8'),
  )) {
    const text = readFileSync(path.join(directory, entry.file));
    assert.ok(text.length > 0, entry.file);
    assert.equal(
      createHash('sha256').update(text).digest('hex'),
      entry.sha256,
      entry.file,
    );
  }
});
