import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import {
  cpSync,
  existsSync,
  readdirSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

import * as Schema from 'effect/Schema';

const root = fileURLToPath(new URL('..', import.meta.url));
const parseJson = Schema.decodeUnknownSync(Schema.UnknownFromJsonString);
const running = (pid) => {
  const ps = spawnSync('ps', ['-o', 'stat=', '-p', pid], { encoding: 'utf8' });
  return ps.status === 0 && !ps.stdout.trim().startsWith('Z');
};
const scenarios = [
  ['success', 0, 2],
  // CoreSimulator may shut a device down before the runner does (#2741).
  ['already-shut-down', 0, 2],
  ['shutdown-failure', 1, 1],
  ['delete-failure', 1, 2],
  ['terminated', 143, 1],
  ['multiple-tests', 0, 2],
  ['no-results', 1, 1],
  ['assertion-with-connection-log', 1, 1],
  ['assertion-with-infrastructure-error', 1, 1],
  // An infrastructure retry must not hide a prompt.
  ['prompt-with-connection-log', 1, 1],
  ['socket', 0, 3],
  ['disconnect', 0, 3],
  ['zero', 0, 3],
  ['persistent', 1, 2],
  ['assertion', 1, 1],
  // CI runs one device per job; a selection must run exactly that device.
  [
    'selected-device',
    0,
    1,
    ['com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5-12GB'],
  ],
];

for (const [
  scenario,
  expectedExit,
  expectedDevices,
  deviceTypes = [],
] of scenarios) {
  test(`native runner: ${scenario}`, () => {
    mkdirSync(path.join(root, 'scratchpad'), { recursive: true });
    const directory = mkdtempSync(path.join(root, 'scratchpad/native-runner-'));
    try {
      const scripts = path.join(directory, 'apps/mobile/scripts');
      const nativeTests = path.join(directory, 'apps/mobile/native-tests');
      const bin = path.join(directory, 'bin');
      for (const directoryPath of [
        scripts,
        nativeTests,
        bin,
        path.join(directory, 'Preview.app'),
        path.join(directory, 'scripts'),
      ]) {
        mkdirSync(directoryPath, { recursive: true });
      }
      cpSync(
        path.join(root, 'apps/mobile/scripts/test-native.zsh'),
        path.join(scripts, 'test-native.zsh'),
      );
      writeFileSync(path.join(nativeTests, 'InboxTests.swift'), '');
      cpSync(
        path.join(root, 'scripts/record-host-load.sh'),
        path.join(directory, 'scripts/record-host-load.sh'),
      );
      cpSync(
        path.join(root, 'scripts/run-xctest.py'),
        path.join(directory, 'scripts/run-xctest.py'),
      );
      cpSync(
        path.join(root, 'scripts/prepare-mock-app.py'),
        path.join(directory, 'scripts/prepare-mock-app.py'),
      );
      cpSync(
        path.join(root, 'scripts/mock-mail-scenarios.json'),
        path.join(directory, 'scripts/mock-mail-scenarios.json'),
      );
      writeFileSync(
        path.join(directory, 'Preview.app/Info.plist'),
        `<?xml version="1.0"?><plist version="1.0"><dict><key>UnwiredMockScenario</key><string>open-read-relaunch</string></dict></plist>`,
      );
      const stub = `#!${process.execPath}
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
const base = ${JSON.stringify(directory)};
const scenario = ${JSON.stringify(scenario)};
const command = path.basename(process.argv[1]);
const args = process.argv.slice(2);
const next = (name) => {
  const file = path.join(base, name);
  const count = fs.existsSync(file) ? Number(fs.readFileSync(file, 'utf8')) + 1 : 1;
  fs.writeFileSync(file, String(count));
  return count;
};
if (command === 'xcrun' && args[1] === 'create') { fs.appendFileSync(path.join(base, 'created'), args[3] + '\\n'); console.log('owned-' + next('devices')); }
if (command === 'xcrun' && args[1] === 'shutdown' && scenario === 'already-shut-down') { console.error('Unable to shutdown device in current state: Shutdown'); process.exit(149); }
if (command === 'xcrun' && args[1] === 'shutdown' && scenario === 'shutdown-failure') { console.error('Unable to shutdown device in current state: Booted'); process.exit(1); }
if (command === 'xcrun' && args[1] === 'delete') { fs.appendFileSync(path.join(base, 'deleted'), args[2] + '\\n'); if (scenario === 'delete-failure') process.exit(1); }
if (command === 'log' && scenario === 'prompt-with-connection-log') {
  while (!fs.existsSync(path.join(base, 'attempts'))) await new Promise((resolve) => setTimeout(resolve, 50));
  const runs = path.join(base, 'artifacts/expo-bootstrap');
  const { bundleIdentifier } = JSON.parse(fs.readFileSync(path.join(runs, fs.readdirSync(runs)[0], 'ownership.json'), 'utf8'));
  console.log('AUTHREQ_PROMPTING: msgID=173.225, service=kTCCServiceSystemPolicyRemovableVolumes, subject=Sub:{' + bundleIdentifier + '}');
}
if (command === 'log') setInterval(() => {}, 1000);
if (command === 'xcodebuild' && args[0] === 'build-for-testing') {
  const dd = args[args.indexOf('-derivedDataPath') + 1];
  const products = path.join(dd, 'Build/Products');
  fs.mkdirSync(path.join(products, 'Debug-iphonesimulator/InboxProbe-Runner.app'), { recursive: true });
  fs.writeFileSync(
    path.join(products, 'InboxProbe_iphonesimulator27.0-arm64.xctestrun'),
    '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>InboxProbe</key><dict><key>EnvironmentVariables</key><dict><key>UNWIRED_BUNDLE_ID</key><string>dev.unwired.mock.prebuild</string><key>UNWIRED_APPEARANCE</key><string>stale</string><key>UNWIRED_TEST_SCENARIO</key><string>stale</string></dict></dict></dict></plist>',
  );
}
if (command === 'xcodebuild' && args[0] === 'test-without-building') {
  const attempt = next('attempts');
  if (scenario === 'terminated') {
    // The runner started run-xctest.py, which started this command.
    process.kill(Number(spawnSync('ps', ['-o', 'ppid=', '-p', String(process.ppid)]).stdout), 'SIGTERM');
    process.exit(143);
  }
  if (scenario === 'prompt-with-connection-log') {
    console.log('testmanagerd connection interrupted');
    await new Promise(() => setInterval(() => {}, 1000));
  }
  if (scenario === 'no-results') process.exit(0);
  if (scenario === 'multiple-tests') { console.log('Executed 2 tests, with 0 failures'); process.exit(0); }
  if (scenario === 'assertion-with-connection-log') { console.log('testmanagerd connection established'); console.log('XCTAssertTrue failed'); process.exit(65); }
  if (scenario === 'assertion-with-infrastructure-error') { console.log('CoreSimulator service disconnected'); console.log('XCTAssertTrue failed'); process.exit(65); }
  if (scenario === 'assertion') { console.log('XCTAssertEqual failed'); process.exit(65); }
  if (scenario === 'persistent' || attempt === 1) {
    if (scenario === 'socket' || scenario === 'persistent') { console.log('testmanagerd socket missing'); process.exit(65); }
    if (scenario === 'disconnect') { console.log('CoreSimulator service disconnected'); process.exit(65); }
    if (scenario === 'zero') { console.log('Executed 0 tests, with 0 failures'); process.exit(0); }
  }
  console.log('Executed 1 test, with 0 failures');
}
`;
      for (const command of [
        'xcrun',
        'xcodebuild',
        'ruby',
        'codesign',
        'log',
      ]) {
        writeFileSync(path.join(bin, command), stub, { mode: 0o755 });
      }
      const result = spawnSync(
        'zsh',
        [
          path.join(scripts, 'test-native.zsh'),
          path.join(directory, 'Preview.app'),
          ...deviceTypes,
        ],
        {
          cwd: root,
          env: {
            ...process.env,
            PATH: `${bin}:${process.env.PATH}`,
            RUBY: path.join(bin, 'ruby'),
            UNWIRED_PROBE_CACHE_DIR: path.join(directory, 'probe-cache'),
          },
          encoding: 'utf8',
        },
      );
      assert.ifError(result.error);
      assert.equal(result.status, expectedExit, result.stdout + result.stderr);
      assert.equal(
        Number(readFileSync(path.join(directory, 'devices'), 'utf8')),
        expectedDevices,
      );
      if (deviceTypes.length > 0) {
        assert.deepEqual(
          readFileSync(path.join(directory, 'created'), 'utf8')
            .trim()
            .split('\n'),
          deviceTypes,
        );
      }
      const artifacts = path.join(directory, 'artifacts/expo-bootstrap');
      const entries = readdirSync(artifacts);
      assert.equal(entries.length, 1);
      const evidence = path.join(artifacts, entries[0]);
      const hostLoad = readFileSync(
        path.join(evidence, 'host-load.txt'),
        'utf8',
      );
      assert.match(hostLoad, /before .* attempt 1/u);
      assert.equal(
        /after .* attempt 1/u.test(hostLoad),
        scenario !== 'terminated',
      );
      const ownership = parseJson(
        readFileSync(path.join(evidence, 'ownership.json'), 'utf8'),
      );
      assert.match(
        ownership.bundleIdentifier,
        /^dev\.unwired\.mock\.[0-9a-f]{32}$/u,
      );
      assert.equal(existsSync(path.join(evidence, 'Mock.app')), false);
      const deleted = new Set(
        readFileSync(path.join(directory, 'deleted'), 'utf8')
          .trim()
          .split('\n'),
      );
      assert.deepEqual(
        deleted,
        new Set(
          Array.from(
            { length: expectedDevices },
            (_, index) => `owned-${index + 1}`,
          ),
        ),
      );
    } finally {
      rmSync(directory, { recursive: true, force: true });
    }
  });
}

test('native runner: caches InboxProbe build and runs multi-appearance on one simulator', (t) => {
  mkdirSync(path.join(root, 'scratchpad'), { recursive: true });
  const directory = mkdtempSync(path.join(root, 'scratchpad/native-runner-'));
  const hungDescendantPidFile = path.join(directory, 'hung-descendant-pid');
  t.after(() => {
    if (existsSync(hungDescendantPidFile)) {
      const pid = readFileSync(hungDescendantPidFile, 'utf8').trim();
      if (pid && running(pid)) {
        try {
          process.kill(Number(pid), 'SIGKILL');
        } catch {
          // Process already exited between running() and kill().
        }
      }
    }
    rmSync(directory, { recursive: true, force: true });
  });
  const scripts = path.join(directory, 'apps/mobile/scripts');
  const nativeTests = path.join(directory, 'apps/mobile/native-tests');
  const bin = path.join(directory, 'bin');
  const probeCache = path.join(directory, 'probe-cache');
  for (const directoryPath of [
    scripts,
    nativeTests,
    bin,
    path.join(directory, 'Preview.app'),
    path.join(directory, 'scripts'),
  ]) {
    mkdirSync(directoryPath, { recursive: true });
  }
  cpSync(
    path.join(root, 'apps/mobile/scripts/test-native.zsh'),
    path.join(scripts, 'test-native.zsh'),
  );
  writeFileSync(path.join(nativeTests, 'InboxTests.swift'), '// swift v1\n');
  writeFileSync(path.join(nativeTests, 'create-project.rb'), '# rb v1\n');
  cpSync(
    path.join(root, 'scripts/record-host-load.sh'),
    path.join(directory, 'scripts/record-host-load.sh'),
  );
  cpSync(
    path.join(root, 'scripts/run-xctest.py'),
    path.join(directory, 'scripts/run-xctest.py'),
  );
  cpSync(
    path.join(root, 'scripts/prepare-mock-app.py'),
    path.join(directory, 'scripts/prepare-mock-app.py'),
  );
  cpSync(
    path.join(root, 'scripts/mock-mail-scenarios.json'),
    path.join(directory, 'scripts/mock-mail-scenarios.json'),
  );
  writeFileSync(
    path.join(directory, 'Preview.app/Info.plist'),
    `<?xml version="1.0"?><plist version="1.0"><dict><key>UnwiredMockScenario</key><string>open-read-relaunch</string></dict></plist>`,
  );
  const eventsLog = path.join(directory, 'events.log');
  const stub = `#!${process.execPath}
import fs from 'node:fs';
import path from 'node:path';
const command = path.basename(process.argv[1]);
const args = process.argv.slice(2);
const log = (entry) => fs.appendFileSync(${JSON.stringify(eventsLog)}, entry + '\\n');
const nextDevice = () => {
  const file = ${JSON.stringify(path.join(directory, 'sim-count'))};
  const count = fs.existsSync(file) ? Number(fs.readFileSync(file, 'utf8')) + 1 : 1;
  fs.writeFileSync(file, String(count));
  return 'owned-' + count;
};
if (command === 'xcrun' && args[1] === 'create') { log('sim-create'); console.log(nextDevice()); }
if (command === 'xcrun' && args[1] === 'install') { log('sim-install'); }
if (command === 'xcrun' && args[1] === 'uninstall') {
  log('sim-uninstall:' + args[3]);
  if (process.env.FAIL_UNINSTALL === '1') {
    console.error('uninstall failed');
    process.exit(1);
  }
}
if (command === 'codesign' && process.env.FAIL_VISUAL_CODESIGN_ONCE === '1') {
  const countFile = ${JSON.stringify(path.join(directory, 'fail-codesign-count'))};
  const n = fs.existsSync(countFile) ? Number(fs.readFileSync(countFile, 'utf8')) + 1 : 1;
  fs.writeFileSync(countFile, String(n));
  if (n === 3) {
    console.error('simulated visual codesign failure');
    process.exit(1);
  }
}
if (command === 'codesign' && process.env.HANG_VISUAL_CODESIGN === '1') {
  const countFile = ${JSON.stringify(path.join(directory, 'codesign-count'))};
  const n = fs.existsSync(countFile) ? Number(fs.readFileSync(countFile, 'utf8')) + 1 : 1;
  fs.writeFileSync(countFile, String(n));
  if (n > 1) {
    const { spawn } = await import('node:child_process');
    spawn(
      'sh',
      ['-c', 'trap "" TERM; echo $$ > "$1"; exec sleep 30', 'sh', ${JSON.stringify(hungDescendantPidFile)}],
      { stdio: ['ignore', 'inherit', 'inherit'] },
    );
    setInterval(() => {}, 1000);
    await new Promise(() => {});
  }
}
if (command === 'xcrun' && args[1] === 'status_bar') {
  log('status-bar');
  if (process.env.FAIL_STATUS_BAR === '1') {
    console.error('status_bar override failed');
    process.exit(1);
  }
}
if (command === 'xcrun' && args[1] === 'privacy') { log('privacy:' + args[5]); }
if (command === 'xcrun' && args[1] === 'ui' && args[3] === 'appearance') { log('appearance:' + args[4]); }
if (command === 'xcodebuild' && args[0] === '-version') { console.log('Xcode 27.0'); }
if (command === 'log') setInterval(() => {}, 1000);
if (command === 'xcodebuild' && args[0] === 'build-for-testing') {
  log('build-for-testing');
  const dd = args[args.indexOf('-derivedDataPath') + 1];
  const products = path.join(dd, 'Build/Products');
  fs.mkdirSync(path.join(products, 'Debug-iphonesimulator/InboxProbe-Runner.app'), { recursive: true });
  // Bake sentinel build-time values so tests prove cached runs override the .xctestrun env.
  fs.writeFileSync(
    path.join(products, 'InboxProbe_iphonesimulator27.0-arm64.xctestrun'),
    '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>InboxProbe</key><dict><key>EnvironmentVariables</key><dict><key>UNWIRED_BUNDLE_ID</key><string>dev.unwired.mock.prebuild</string><key>UNWIRED_APPEARANCE</key><string>stale</string><key>UNWIRED_TEST_SCENARIO</key><string>stale</string></dict></dict></dict></plist>',
  );
}
if (command === 'xcodebuild' && args[0] === 'test-without-building') {
  const resultPath = args[args.indexOf('-resultBundlePath') + 1];
  const xctestrunPath = args[args.indexOf('-xctestrun') + 1];
  const raw = fs.readFileSync(xctestrunPath, 'utf8');
  const bundleMatch = raw.match(/<key>UNWIRED_BUNDLE_ID<\\/key>\\s*<string>([^<]*)<\\/string>/);
  const appearanceMatch = raw.match(/<key>UNWIRED_APPEARANCE<\\/key>\\s*<string>([^<]*)<\\/string>/);
  const scenarioMatch = raw.match(/<key>UNWIRED_TEST_SCENARIO<\\/key>\\s*<string>([^<]*)<\\/string>/);
  log('test:' + path.basename(resultPath) + ':' + (bundleMatch ? bundleMatch[1] : '') + ':' + (appearanceMatch ? appearanceMatch[1] : '') + ':' + (scenarioMatch ? scenarioMatch[1] : ''));
  console.log('Executed 1 test, with 0 failures');
}
`;
  for (const command of ['xcrun', 'xcodebuild', 'ruby', 'codesign', 'log']) {
    writeFileSync(path.join(bin, command), stub, { mode: 0o755 });
  }
  const runOnce = (
    appearance,
    extraEnv = {},
    devices = ['com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro'],
  ) => {
    const env = {
      ...process.env,
      PATH: `${bin}:${process.env.PATH}`,
      RUBY: path.join(bin, 'ruby'),
      UNWIRED_APPEARANCE: appearance,
      UNWIRED_PROBE_CACHE_DIR: probeCache,
    };
    delete env.CI;
    Object.assign(env, extraEnv);
    return spawnSync(
      'zsh',
      [
        path.join(scripts, 'test-native.zsh'),
        path.join(directory, 'Preview.app'),
        ...devices,
      ],
      { cwd: root, env, encoding: 'utf8' },
    );
  };

  // First run: builds probe once and runs light + dark on BOTH default devices
  // (iPhone + iPad) with distinct disposable bundle IDs per appearance.
  const first = runOnce('light,dark', {}, []);
  assert.equal(first.status, 0, first.stdout + first.stderr);
  const events1 = readFileSync(eventsLog, 'utf8').trim().split('\n');
  assert.equal(
    events1.filter((entry) => entry === 'build-for-testing').length,
    1,
  );
  assert.equal(events1.filter((entry) => entry === 'sim-create').length, 2);
  assert.equal(
    events1.filter((entry) => entry.startsWith('sim-uninstall:')).length,
    2,
  );
  assert.equal(events1.filter((entry) => entry === 'sim-install').length, 4);
  assert.deepEqual(
    events1.filter((entry) => entry.startsWith('appearance:')),
    [
      'appearance:light',
      'appearance:dark',
      'appearance:light',
      'appearance:dark',
    ],
  );
  const tests1 = events1.filter((entry) => entry.startsWith('test:'));
  assert.equal(tests1.length, 4);
  const [, d1Light, b1Light, a1Light] = tests1[0].split(':');
  const [, d1Dark, b1Dark, a1Dark] = tests1[1].split(':');
  const [, d2Light, b2Light, a2Light] = tests1[2].split(':');
  const [, d2Dark, b2Dark, a2Dark] = tests1[3].split(':');
  assert.equal(d1Light, 'owned-1-light.xcresult');
  assert.equal(d1Dark, 'owned-1-dark.xcresult');
  assert.equal(d2Light, 'owned-2-light.xcresult');
  assert.equal(d2Dark, 'owned-2-dark.xcresult');
  assert.equal(a1Light, 'light');
  assert.equal(a1Dark, 'dark');
  assert.equal(a2Light, 'light');
  assert.equal(a2Dark, 'dark');
  assert.notEqual(b1Light, 'dev.unwired.mock.prebuild');
  assert.notEqual(b1Light, b1Dark);
  assert.notEqual(b2Light, b2Dark);
  assert.notEqual(b1Dark, b2Dark);

  // Duplicate or empty UNWIRED_APPEARANCE entries fail before booting a simulator.
  for (const invalidAppearance of ['light,light', 'light,', ',dark']) {
    writeFileSync(eventsLog, '');
    const invalid = runOnce(invalidAppearance);
    assert.equal(invalid.status, 2);
    assert.equal(readFileSync(eventsLog, 'utf8').trim(), '');
  }

  // An uninstall failure between appearances must fail the run, never silently continue.
  writeFileSync(eventsLog, '');
  const uninstallFail = runOnce('light,dark', { FAIL_UNINSTALL: '1' });
  assert.notEqual(uninstallFail.status, 0);

  // Second run with unchanged InboxTests.swift skips build-for-testing completely and patches the
  // cached .xctestrun with fresh bundle ID and appearance (never the prebuilt sentinels).
  writeFileSync(eventsLog, '');
  const second = runOnce('dark');
  assert.equal(second.status, 0, second.stdout + second.stderr);
  assert.match(second.stdout, /Reusing cached InboxProbe build/u);
  const events2 = readFileSync(eventsLog, 'utf8').trim().split('\n');
  assert.equal(
    events2.filter((entry) => entry === 'build-for-testing').length,
    0,
  );
  const tests2 = events2.filter((entry) => entry.startsWith('test:'));
  assert.equal(tests2.length, 1);
  const [, cachedResult, cachedBundle, cachedAppearance, cachedScenario] =
    tests2[0].split(':');
  assert.match(cachedResult, /\.xcresult$/u);
  assert.match(cachedBundle, /^dev\.unwired\.mock\.[0-9a-f]{32}$/u);
  assert.notEqual(cachedBundle, b1Light);
  assert.equal(cachedAppearance, 'dark');
  assert.equal(cachedScenario, 'open-read-relaunch');

  // Editing InboxTests.swift invalidates the probe cache and triggers a rebuild.
  writeFileSync(path.join(nativeTests, 'InboxTests.swift'), '// swift v2\n');
  writeFileSync(eventsLog, '');
  const third = runOnce('dark');
  assert.equal(third.status, 0, third.stdout + third.stderr);
  const events3 = readFileSync(eventsLog, 'utf8').trim().split('\n');
  assert.equal(
    events3.filter((entry) => entry === 'build-for-testing').length,
    1,
  );

  // CI can opt in to InboxProbe caching and run E2E + visual journeys on one simulator
  // with fresh disposable bundle IDs and exported visual attachments.
  const visualDir = path.join(directory, 'visual-captures');
  writeFileSync(eventsLog, '');
  const combined = runOnce('dark', {
    CI: '1',
    UNWIRED_PROBE_CACHE: '1',
    UNWIRED_JOURNEY: 'testSelectAndReplaceMessage,testInboxVisual',
    UNWIRED_VISUAL_CAPTURE_DIR: visualDir,
  });
  assert.equal(combined.status, 0, combined.stdout + combined.stderr);
  assert.match(combined.stdout, /Reusing cached InboxProbe build/u);
  const events4 = readFileSync(eventsLog, 'utf8').trim().split('\n');
  assert.equal(
    events4.filter((entry) => entry === 'build-for-testing').length,
    0,
  );
  assert.equal(events4.filter((entry) => entry === 'sim-create').length, 1);
  assert.equal(events4.filter((entry) => entry === 'sim-install').length, 2);
  assert.equal(
    events4.filter((entry) => entry.startsWith('sim-uninstall:')).length,
    1,
  );
  const combinedTests = events4.filter((entry) => entry.startsWith('test:'));
  assert.equal(combinedTests.length, 2);
  const [, j1Result, j1Bundle, j1Appearance] = combinedTests[0].split(':');
  const [, j2Result, j2Bundle, j2Appearance] = combinedTests[1].split(':');
  assert.equal(j1Result, 'owned-6-testSelectAndReplaceMessage.xcresult');
  assert.equal(j2Result, 'owned-6-testInboxVisual.xcresult');
  assert.notEqual(j1Bundle, j2Bundle);
  assert.notEqual(j1Bundle, 'dev.unwired.mock.prebuild');
  assert.notEqual(j2Bundle, 'dev.unwired.mock.prebuild');
  assert.equal(j1Appearance, 'dark');
  assert.equal(j2Appearance, 'dark');
  assert.equal(existsSync(visualDir), true);

  // Under UNWIRED_ALLOW_VISUAL_FAILURE=1, a visual setup failure does not fail the E2E journey.
  writeFileSync(eventsLog, '');
  const isolatedVisualFail = runOnce('dark', {
    CI: '1',
    UNWIRED_PROBE_CACHE: '1',
    UNWIRED_JOURNEY: 'testSelectAndReplaceMessage,testInboxVisual',
    UNWIRED_ALLOW_VISUAL_FAILURE: '1',
    FAIL_STATUS_BAR: '1',
  });
  assert.equal(
    isolatedVisualFail.status,
    0,
    isolatedVisualFail.stdout + isolatedVisualFail.stderr,
  );
  assert.match(isolatedVisualFail.stderr, /Visual status bar override failed/u);

  // When remaining step budget is exhausted, optional visual capture is skipped cleanly so cleanup stays protected.
  writeFileSync(eventsLog, '');
  const exhaustedBudget = runOnce('dark', {
    CI: '1',
    UNWIRED_PROBE_CACHE: '1',
    UNWIRED_JOURNEY: 'testSelectAndReplaceMessage,testInboxVisual',
    UNWIRED_ALLOW_VISUAL_FAILURE: '1',
    UNWIRED_STEP_BUDGET_SECONDS: '0',
  });
  assert.equal(
    exhaustedBudget.status,
    0,
    exhaustedBudget.stdout + exhaustedBudget.stderr,
  );
  assert.match(
    exhaustedBudget.stderr,
    /Visual phase skipped.*budget exhausted/u,
  );
  assert.equal(
    readFileSync(eventsLog, 'utf8')
      .trim()
      .split('\n')
      .filter((entry) => entry.startsWith('test:')).length,
    1,
  );

  // Under UNWIRED_ALLOW_VISUAL_FAILURE=1, an optional visual uninstall failure does not fail E2E.
  writeFileSync(eventsLog, '');
  const isolatedUninstallFail = runOnce('dark', {
    CI: '1',
    UNWIRED_PROBE_CACHE: '1',
    UNWIRED_JOURNEY: 'testSelectAndReplaceMessage,testInboxVisual',
    UNWIRED_ALLOW_VISUAL_FAILURE: '1',
    FAIL_UNINSTALL: '1',
  });
  assert.equal(
    isolatedUninstallFail.status,
    0,
    isolatedUninstallFail.stdout + isolatedUninstallFail.stderr,
  );
  assert.match(isolatedUninstallFail.stderr, /Visual app uninstall failed/u);
  assert.equal(
    readFileSync(eventsLog, 'utf8')
      .trim()
      .split('\n')
      .filter((entry) => entry.startsWith('test:')).length,
    1,
  );

  // Under UNWIRED_ALLOW_VISUAL_FAILURE=1, a failed visual app prep does not leave a stale bundle ID
  // for the next appearance's uninstall; the following appearance installs and runs cleanly.
  writeFileSync(eventsLog, '');
  const prepFailRecovery = runOnce('light,dark', {
    CI: '1',
    UNWIRED_PROBE_CACHE: '1',
    UNWIRED_JOURNEY: 'testSelectAndReplaceMessage,testInboxVisual',
    UNWIRED_ALLOW_VISUAL_FAILURE: '1',
    FAIL_VISUAL_CODESIGN_ONCE: '1',
  });
  assert.equal(
    prepFailRecovery.status,
    0,
    prepFailRecovery.stdout + prepFailRecovery.stderr,
  );
  assert.match(prepFailRecovery.stderr, /Visual app installation failed/u);
  const prepEvents = readFileSync(eventsLog, 'utf8').trim().split('\n');
  const prepUninstalls = prepEvents.filter((entry) =>
    entry.startsWith('sim-uninstall:'),
  );
  // Two uninstalls total: interaction light->dark, then interaction dark -> visual light.
  // Visual dark must NOT uninstall again because visual light never installed.
  assert.equal(prepUninstalls.length, 2, prepUninstalls.join('\n'));
  for (const entry of prepUninstalls) {
    assert.match(
      entry,
      /^sim-uninstall:dev\.unwired\.mock\.[0-9a-f]{32}$/u,
      entry,
    );
  }
  const prepTests = prepEvents.filter((entry) => entry.startsWith('test:'));
  assert.equal(prepTests.length, 3, prepTests.join('\n'));
  assert.equal(prepTests[2].split(':')[3], 'dark');

  // A hung visual descendant holding stdout open is terminated with its whole process group on timeout.
  writeFileSync(eventsLog, '');
  const hangStart = Date.now();
  const hungVisual = runOnce('dark', {
    CI: '1',
    UNWIRED_PROBE_CACHE: '1',
    UNWIRED_JOURNEY: 'testSelectAndReplaceMessage,testInboxVisual',
    UNWIRED_ALLOW_VISUAL_FAILURE: '1',
    UNWIRED_VISUAL_TIMEOUT_SECONDS: '2',
    HANG_VISUAL_CODESIGN: '1',
  });
  const hangElapsedMs = Date.now() - hangStart;
  assert.equal(hungVisual.status, 0, hungVisual.stdout + hungVisual.stderr);
  assert.match(hungVisual.stderr, /Visual app installation failed/u);
  assert.equal(
    existsSync(hungDescendantPidFile),
    true,
    'Expected hanging visual descendant to start before timeout',
  );
  const descendantPid = readFileSync(hungDescendantPidFile, 'utf8').trim();
  assert.match(descendantPid, /^\d+$/u);
  assert.equal(
    running(descendantPid),
    false,
    `Expected hanging descendant ${descendantPid} to be killed on timeout`,
  );
  assert.ok(
    hangElapsedMs < 10_000,
    `Expected process-group kill well under 10s, took ${hangElapsedMs}ms`,
  );

  // Per-run .xctestrun plans are cleaned up and never accumulate inside the shared probe cache.
  for (const entry of readdirSync(probeCache)) {
    const products = path.join(probeCache, entry, 'Build/Products');
    if (existsSync(products)) {
      const leftover = readdirSync(products).filter((name) =>
        name.startsWith('run-'),
      );
      assert.deepEqual(leftover, []);
    }
  }
});

test('host load reports unavailable inspection and never overrides a runner result', (t) => {
  mkdirSync(path.join(root, 'scratchpad'), { recursive: true });
  const directory = mkdtempSync(path.join(root, 'scratchpad/host-load-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  for (const command of ['uptime', 'pgrep', 'xcrun']) {
    writeFileSync(path.join(directory, command), '#!/bin/sh\nexit 2\n', {
      mode: 0o755,
    });
  }
  const file = path.join(directory, 'load.txt');
  const invoke = (output) =>
    spawnSync(
      path.join(root, 'scripts/record-host-load.sh'),
      [output, 'after failure'],
      {
        encoding: 'utf8',
        env: { ...process.env, PATH: `${directory}:${process.env.PATH}` },
      },
    );
  assert.equal(invoke(file).status, 0);
  const evidence = readFileSync(file, 'utf8');
  assert.match(evidence, /after failure/u);
  for (const label of [
    'load averages',
    'xcodebuild processes',
    'booted simulators',
  ]) {
    assert.ok(evidence.includes(`${label}: unavailable`), evidence);
  }
  assert.equal(invoke(directory).status, 0);
});

// A hung CoreSimulator: xcrun never answers, or exits while its child keeps the output.
for (const [name, end] of [
  ['hangs', 'wait'],
  ['exits early', 'exit 0'],
]) {
  test(`host load stops simctl when xcrun ${name}, then reports it timed out`, (t) => {
    mkdirSync(path.join(root, 'scratchpad'), { recursive: true });
    const directory = mkdtempSync(path.join(root, 'scratchpad/host-load-'));
    const pids = path.join(directory, 'pids');
    const fixture = () =>
      existsSync(pids) ? readFileSync(pids, 'utf8').trim().split(' ') : [];
    t.after(() => {
      for (const pid of fixture().filter(running)) {
        process.kill(Number(pid));
      }
      rmSync(directory, { recursive: true, force: true });
    });
    writeFileSync(
      path.join(directory, 'xcrun'),
      `#!/bin/sh\nsleep 600 &\necho $$ $! > "${pids}"\n${end}\n`,
      { mode: 0o755 },
    );
    const file = path.join(directory, 'load.txt');
    const result = spawnSync(
      path.join(root, 'scripts/record-host-load.sh'),
      [file, 'before journey'],
      {
        encoding: 'utf8',
        env: { ...process.env, PATH: `${directory}:${process.env.PATH}` },
        timeout: 30_000,
      },
    );
    assert.ifError(result.error);
    assert.equal(result.status, 0);
    assert.match(
      readFileSync(file, 'utf8'),
      /booted simulators: unavailable \(timed out\)/u,
    );
    assert.equal(fixture().length, 2);
    // Killed children are reaped by launchd shortly after the group is stopped.
    const deadline = Date.now() + 5000;
    while (fixture().some(running) && Date.now() < deadline) {
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 100);
    }
    assert.deepEqual(fixture().filter(running), []);
  });
}
