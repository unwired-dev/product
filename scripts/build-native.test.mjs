import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import {
  cpSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import path from 'node:path';
import { env as inheritedEnv } from 'node:process';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));

function createFixture(t, { host, podFailures = 0 }) {
  mkdirSync(path.join(root, 'scratchpad'), { recursive: true });
  const directory = mkdtempSync(path.join(root, 'scratchpad/build-native-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const checkout = path.join(directory, 'checkout');
  const bin = path.join(directory, 'bin');
  mkdirSync(path.join(checkout, `apps/${host}/scripts`), { recursive: true });
  mkdirSync(path.join(checkout, 'scripts'), { recursive: true });
  mkdirSync(path.join(checkout, 'native/private-inbox'), { recursive: true });
  mkdirSync(bin);
  cpSync(
    path.join(root, `apps/${host}/scripts/build-native.zsh`),
    path.join(checkout, `apps/${host}/scripts/build-native.zsh`),
  );
  cpSync(
    path.join(root, 'scripts/native-build-lock.zsh'),
    path.join(checkout, 'scripts/native-build-lock.zsh'),
  );
  cpSync(
    path.join(root, 'scripts/native-build-fingerprint.mjs'),
    path.join(checkout, 'scripts/native-build-fingerprint.mjs'),
  );
  writeFileSync(
    path.join(checkout, 'native/private-inbox/Package.resolved'),
    '{}',
  );
  if (host === 'mobile') {
    writeFileSync(path.join(checkout, 'apps/mobile/app.config.ts'), '// v1\n');
  } else {
    writeFileSync(
      path.join(checkout, 'apps/macos/scripts/create-project.rb'),
      '# v1\n',
    );
  }
  const log = path.join(directory, 'commands');
  const nativeDir = host === 'mobile' ? 'ios' : 'macos';
  const stub = `#!${process.execPath}
import fs from 'node:fs';
import path from 'node:path';
const command = path.basename(process.argv[1]);
const args = process.argv.slice(2);
fs.appendFileSync(${JSON.stringify(log)}, [command, ...args].join(' ') + '\\n');
if (command === 'ruby') process.stdout.write(${JSON.stringify(bin)});
if (command === 'pnpm' && args[0] === 'native:generate') {
  fs.mkdirSync(path.join(process.cwd(), ${JSON.stringify(nativeDir)}, 'UnwiredMail.xcodeproj'), { recursive: true });
  fs.mkdirSync(path.join(process.cwd(), ${JSON.stringify(nativeDir)}, 'UnwiredMail.xcworkspace'), { recursive: true });
}
if ((command === 'pnpm' && args[0] === 'native:pods') || (command === 'pod' && args[0] === 'install')) {
  const expected = command === 'pod' ? 'pod install' : 'pnpm native:pods';
  const attempts = fs.readFileSync(${JSON.stringify(log)}, 'utf8').split('\\n').filter((line) => line === expected).length;
  if (attempts <= ${podFailures}) process.exit(77);
  const podsBase = command === 'pod' ? process.cwd() : path.join(process.cwd(), 'macos');
  fs.mkdirSync(path.join(podsBase, 'Pods'), { recursive: true });
  fs.writeFileSync(path.join(podsBase, 'Podfile.lock'), 'PODS: 1\\n');
  fs.writeFileSync(path.join(podsBase, 'Pods/Manifest.lock'), 'PODS: 1\\n');
}
`;
  for (const name of ['pnpm', 'pod', 'ruby', 'xcodebuild']) {
    writeFileSync(path.join(bin, name), stub, { mode: 0o755 });
  }
  const lockFile = path.join(directory, 'native-build.lock');
  return {
    directory,
    checkout,
    bin,
    log,
    lockFile,
    run(configuration, extraEnv = {}) {
      writeFileSync(log, '');
      const result = spawnSync(
        '/bin/zsh',
        [
          path.join(checkout, `apps/${host}/scripts/build-native.zsh`),
          configuration,
        ],
        {
          cwd: checkout,
          encoding: 'utf8',
          env: {
            // Keep host-wide Nix zsh initialization from replacing the stub-only PATH.
            __ETC_ZSHENV_SOURCED: '1',
            PATH: `${bin}:${path.dirname(process.execPath)}:${inheritedEnv.PATH}`,
            HOME: directory,
            UNWIRED_DEVELOPMENT_TEAM: 'SYNTHETIC1',
            UNWIRED_NATIVE_BUILD_LOCK_FILE: lockFile,
            ...extraEnv,
          },
        },
      );
      const commands = readFileSync(log, 'utf8')
        .trim()
        .split('\n')
        .filter(Boolean);
      return { ...result, commands };
    },
  };
}

test('a failed pod install is repeated, then the signed build runs', (t) => {
  const fixture = createFixture(t, { host: 'macos', podFailures: 1 });
  const { status, commands, stdout } = fixture.run('Debug');
  assert.equal(status, 0);
  assert.equal(
    commands.filter((line) => line === 'pnpm native:pods').length,
    2,
  );
  const xcodebuild = commands.filter((line) => line.startsWith('xcodebuild '));
  assert.equal(xcodebuild.length, 1);
  assert.match(
    xcodebuild[0],
    / CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=SYNTHETIC1 /u,
  );
  assert.match(stdout, /Built app: .*Debug\/UnwiredMail\.app/u);
});

test('three failed pod installs stop the build', (t) => {
  const fixture = createFixture(t, { host: 'macos', podFailures: 3 });
  const { status, stderr, commands } = fixture.run('Debug');
  assert.equal(status, 1);
  assert.match(stderr, /CocoaPods installation failed/u);
  assert.equal(
    commands.filter((line) => line === 'pnpm native:pods').length,
    3,
  );
  assert.ok(!commands.some((line) => line.startsWith('xcodebuild ')));
});

test('Mac build reuses unchanged workspace and regenerates on input change or force flag', (t) => {
  const fixture = createFixture(t, { host: 'macos' });
  const first = fixture.run('Testing', {
    UNWIRED_MOCK_SCENARIO: 'open-read-relaunch',
  });
  assert.equal(first.status, 0, first.stderr);
  assert.equal(
    first.commands.filter((line) => line === 'pnpm native:generate').length,
    1,
  );
  assert.equal(
    first.commands.filter((line) => line === 'pnpm native:pods').length,
    1,
  );

  // Unchanged inputs skip project generation and CocoaPods.
  const second = fixture.run('Testing', {
    UNWIRED_MOCK_SCENARIO: 'open-read-relaunch',
  });
  assert.equal(second.status, 0, second.stderr);
  assert.equal(
    second.commands.filter((line) => line === 'pnpm native:generate').length,
    0,
  );
  assert.equal(
    second.commands.filter((line) => line === 'pnpm native:pods').length,
    0,
  );
  assert.equal(
    second.commands.filter((line) => line.startsWith('xcodebuild ')).length,
    1,
  );

  // Changing the mock scenario invalidates the fingerprint.
  const changed = fixture.run('Testing', {
    UNWIRED_MOCK_SCENARIO: 'registration-apple',
  });
  assert.equal(changed.status, 0, changed.stderr);
  assert.equal(
    changed.commands.filter((line) => line === 'pnpm native:generate').length,
    1,
  );

  // Explicit force flag regenerates even with identical inputs, and the next
  // ordinary build reuses that workspace without regenerating again (S11).
  const forced = fixture.run('Testing', {
    UNWIRED_MOCK_SCENARIO: 'registration-apple',
    UNWIRED_FORCE_REGENERATE: '1',
  });
  assert.equal(forced.status, 0, forced.stderr);
  assert.equal(
    forced.commands.filter((line) => line === 'pnpm native:generate').length,
    1,
  );
  const afterForced = fixture.run('Testing', {
    UNWIRED_MOCK_SCENARIO: 'registration-apple',
  });
  assert.equal(afterForced.status, 0, afterForced.stderr);
  assert.equal(
    afterForced.commands.filter((line) => line === 'pnpm native:generate')
      .length,
    0,
  );

  // Editing apps/macos/react-native.config.cjs invalidates workspace reuse so
  // CocoaPods autolinking changes re-run pod install.
  writeFileSync(
    path.join(fixture.checkout, 'apps/macos/react-native.config.cjs'),
    'module.exports = { project: { macos: { sourceDir: "./macos" } } };\n',
  );
  const autolinkingChanged = fixture.run('Testing', {
    UNWIRED_MOCK_SCENARIO: 'registration-apple',
  });
  assert.equal(autolinkingChanged.status, 0, autolinkingChanged.stderr);
  assert.equal(
    autolinkingChanged.commands.filter(
      (line) => line === 'pnpm native:generate',
    ).length,
    1,
  );

  // Removing the workspace stamp (as standalone create-project.rb does) forces
  // the next build to regenerate rather than reusing an overwritten project (S1).
  rmSync(
    path.join(
      fixture.checkout,
      'apps/macos/macos/UnwiredMail.xcworkspace/.unwired-build-fingerprint',
    ),
  );
  const afterStandaloneGen = fixture.run('Testing', {
    UNWIRED_MOCK_SCENARIO: 'registration-apple',
  });
  assert.equal(afterStandaloneGen.status, 0, afterStandaloneGen.stderr);
  assert.equal(
    afterStandaloneGen.commands.filter(
      (line) => line === 'pnpm native:generate',
    ).length,
    1,
  );
});

test('Mobile build retries pod install, reuses unchanged workspace, and regenerates on native edit', (t) => {
  const fixture = createFixture(t, { host: 'mobile', podFailures: 1 });
  const first = fixture.run('Release', {
    UNWIRED_MOCK_SCENARIO: 'open-read-relaunch',
  });
  assert.equal(first.status, 0, first.stderr);
  assert.equal(
    first.commands.filter(
      (line) => line === 'pnpm native:generate --no-install',
    ).length,
    1,
  );
  assert.equal(
    first.commands.filter((line) => line === 'pod install').length,
    2,
  );
  assert.match(
    first.stdout,
    /Built app: .*Release-iphonesimulator\/UnwiredMail\.app/u,
  );

  const second = fixture.run('Release', {
    UNWIRED_MOCK_SCENARIO: 'open-read-relaunch',
  });
  assert.equal(second.status, 0, second.stderr);
  assert.equal(
    second.commands.filter((line) => line.startsWith('pnpm native:generate'))
      .length,
    0,
  );
  assert.equal(
    second.commands.filter((line) => line === 'pod install').length,
    0,
  );
  assert.equal(
    second.commands.filter((line) => line.startsWith('xcodebuild ')).length,
    1,
  );

  // Editing an Expo config or native source forces regeneration.
  writeFileSync(
    path.join(fixture.checkout, 'apps/mobile/app.config.ts'),
    '// v2\n',
  );
  const third = fixture.run('Release', {
    UNWIRED_MOCK_SCENARIO: 'open-read-relaunch',
  });
  assert.equal(third.status, 0, third.stderr);
  assert.equal(
    third.commands.filter(
      (line) => line === 'pnpm native:generate --no-install',
    ).length,
    1,
  );

  // Editing copied localization catalogs invalidates the fingerprint (S5 regression).
  mkdirSync(
    path.join(fixture.checkout, 'packages/localization/catalogs.bundle'),
    { recursive: true },
  );
  writeFileSync(
    path.join(
      fixture.checkout,
      'packages/localization/catalogs.bundle/en.json',
    ),
    '{"hello":"world"}\n',
  );
  const fourth = fixture.run('Release', {
    UNWIRED_MOCK_SCENARIO: 'open-read-relaunch',
  });
  assert.equal(fourth.status, 0, fourth.stderr);
  assert.equal(
    fourth.commands.filter(
      (line) => line === 'pnpm native:generate --no-install',
    ).length,
    1,
  );

  // Switching artifact directories between production and mock must never reuse
  // the other scenario's generated workspace (S1 regression).
  const prodA = fixture.run('Release', {
    UNWIRED_MOCK_SCENARIO: '',
    UNWIRED_IOS_ARTIFACT_ROOT: path.join(fixture.directory, 'artifacts-prod'),
  });
  assert.equal(prodA.status, 0, prodA.stderr);
  assert.equal(
    prodA.commands.filter(
      (line) => line === 'pnpm native:generate --no-install',
    ).length,
    1,
  );
  const mockB = fixture.run('Release', {
    UNWIRED_MOCK_SCENARIO: 'open-read-relaunch',
    UNWIRED_IOS_ARTIFACT_ROOT: path.join(fixture.directory, 'artifacts-mock'),
  });
  assert.equal(mockB.status, 0, mockB.stderr);
  assert.equal(
    mockB.commands.filter(
      (line) => line === 'pnpm native:generate --no-install',
    ).length,
    1,
  );
  const prodAgain = fixture.run('Release', {
    UNWIRED_MOCK_SCENARIO: '',
    UNWIRED_IOS_ARTIFACT_ROOT: path.join(fixture.directory, 'artifacts-prod'),
  });
  assert.equal(prodAgain.status, 0, prodAgain.stderr);
  assert.equal(
    prodAgain.commands.filter(
      (line) => line === 'pnpm native:generate --no-install',
    ).length,
    1,
  );

  // Changing only UNWIRED_IOS_ARTIFACT_ROOT with the same scenario reuses the workspace (S11).
  const prodOtherDir = fixture.run('Release', {
    UNWIRED_MOCK_SCENARIO: '',
    UNWIRED_IOS_ARTIFACT_ROOT: path.join(fixture.directory, 'artifacts-prod-2'),
  });
  assert.equal(prodOtherDir.status, 0, prodOtherDir.stderr);
  assert.equal(
    prodOtherDir.commands.filter(
      (line) => line === 'pnpm native:generate --no-install',
    ).length,
    0,
  );

  // Changing Expo's dotenv mode invalidates the iOS fingerprint (S5).
  const modeChanged = fixture.run('Release', {
    UNWIRED_MOCK_SCENARIO: '',
    UNWIRED_IOS_ARTIFACT_ROOT: path.join(fixture.directory, 'artifacts-prod-2'),
    __EXPO_CONFIG_MODE: 'production',
  });
  assert.equal(modeChanged.status, 0, modeChanged.stderr);
  assert.equal(
    modeChanged.commands.filter(
      (line) => line === 'pnpm native:generate --no-install',
    ).length,
    1,
  );

  // CocoaPods config switches such as RCT_USE_PREBUILT_RNCORE invalidate the iOS fingerprint (S5).
  const podSwitchChanged = fixture.run('Release', {
    UNWIRED_MOCK_SCENARIO: '',
    UNWIRED_IOS_ARTIFACT_ROOT: path.join(fixture.directory, 'artifacts-prod-2'),
    __EXPO_CONFIG_MODE: 'production',
    RCT_USE_PREBUILT_RNCORE: '0',
  });
  assert.equal(podSwitchChanged.status, 0, podSwitchChanged.stderr);
  assert.equal(
    podSwitchChanged.commands.filter(
      (line) => line === 'pnpm native:generate --no-install',
    ).length,
    1,
  );
});

test('fingerprint distinguishes unset vs empty env vars and refuses stamping mid-build input mutations', (t) => {
  const fpScript = path.join(root, 'scripts/native-build-fingerprint.mjs');
  for (const host of ['mobile', 'macos']) {
    const baseEnv = { PATH: inheritedEnv.PATH };
    const unsetFp = spawnSync(process.execPath, [fpScript, host, 'Release'], {
      encoding: 'utf8',
      env: baseEnv,
    });
    const emptyFp = spawnSync(process.execPath, [fpScript, host, 'Release'], {
      encoding: 'utf8',
      env: { ...baseEnv, UNWIRED_BUILD_NUMBER: '' },
    });
    assert.equal(unsetFp.status, 0, unsetFp.stderr);
    assert.equal(emptyFp.status, 0, emptyFp.stderr);
    assert.notEqual(unsetFp.stdout.trim(), emptyFp.stdout.trim());

    // Hermes source overrides affect podspecs on both iOS and macOS (S5).
    for (const [key, value] of [
      ['HERMES_ENGINE_TARBALL_PATH', '/tmp/hermes.tgz'],
      ['HERMES_COMMIT', 'abc123'],
      ['REACT_NATIVE_OVERRIDE_HERMES_DIR', '/tmp/hermes-src'],
    ]) {
      const toggled = spawnSync(process.execPath, [fpScript, host, 'Release'], {
        encoding: 'utf8',
        env: { ...baseEnv, [key]: value },
      });
      assert.equal(toggled.status, 0, toggled.stderr);
      assert.notEqual(
        toggled.stdout.trim(),
        unsetFp.stdout.trim(),
        `expected ${key} to change ${host} fingerprint`,
      );
    }
  }

  // Podspec switches for react-native-screens, Reanimated, and Worklets affect
  // iOS compiler flags and must invalidate the fingerprint (S5).
  const baseMobileFp = spawnSync(
    process.execPath,
    [fpScript, 'mobile', 'Release'],
    { encoding: 'utf8', env: { PATH: inheritedEnv.PATH } },
  );
  assert.equal(baseMobileFp.status, 0, baseMobileFp.stderr);
  for (const key of [
    'RNS_DEBUG_LOGGING',
    'RNS_USE_CXXBRIDGE',
    'IS_REANIMATED_PROFILING',
    'IS_WORKLETS_PROFILING',
  ]) {
    const toggled = spawnSync(
      process.execPath,
      [fpScript, 'mobile', 'Release'],
      { encoding: 'utf8', env: { PATH: inheritedEnv.PATH, [key]: '1' } },
    );
    assert.equal(toggled.status, 0, toggled.stderr);
    assert.notEqual(
      toggled.stdout.trim(),
      baseMobileFp.stdout.trim(),
      `expected ${key}=1 to change mobile fingerprint`,
    );
  }

  for (const host of ['mobile', 'macos']) {
    const fixture = createFixture(t, { host });
    const nativeDir = host === 'mobile' ? 'ios' : 'macos';
    const inputPath = path.join(
      fixture.checkout,
      host === 'mobile'
        ? 'apps/mobile/app.config.ts'
        : 'apps/macos/scripts/create-project.rb',
    );
    const markerFile = path.join(fixture.directory, 'mutated');
    // Inject a pod stub that mutates the generation input mid-build on the first run.
    const mutateCmd = host === 'mobile' ? 'pod' : 'pnpm';
    const original = readFileSync(path.join(fixture.bin, mutateCmd), 'utf8');
    writeFileSync(
      path.join(fixture.bin, mutateCmd),
      `${original}
if (((command === 'pod' && args[0] === 'install') || (command === 'pnpm' && args[0] === 'native:pods')) && !fs.existsSync(${JSON.stringify(markerFile)})) {
  fs.writeFileSync(${JSON.stringify(markerFile)}, '1');
  fs.writeFileSync(${JSON.stringify(inputPath)}, '// v2 mid-build\\n');
}
`,
      { mode: 0o755 },
    );
    const first = fixture.run('Release');
    assert.equal(first.status, 0, first.stderr);
    assert.match(first.stdout, /leaving workspace unstamped/u);
    const second = fixture.run('Release');
    assert.equal(second.status, 0, second.stderr);
    assert.equal(
      second.commands.filter((line) => line.startsWith('pnpm native:generate'))
        .length,
      1,
      `expected ${host} (${nativeDir}) to regenerate after mid-build input mutation`,
    );
  }
});

test('native build lock serializes concurrent builds and reports the holder pid', async (t) => {
  const fixture = createFixture(t, { host: 'mobile' });
  writeFileSync(fixture.lockFile, '');
  const holder = spawn('zsh', [
    '-c',
    'zmodload zsh/system; zsystem flock -f fd "$1"; (print $$ > "$1"); print held; read -r',
    'holder',
    fixture.lockFile,
  ]);
  const holderClosed = once(holder, 'close');
  await once(holder.stdout, 'data');
  const child = spawn(
    '/bin/zsh',
    [
      path.join(fixture.checkout, 'apps/mobile/scripts/build-native.zsh'),
      'Release',
    ],
    {
      cwd: fixture.checkout,
      env: {
        __ETC_ZSHENV_SOURCED: '1',
        PATH: `${fixture.bin}:${path.dirname(process.execPath)}:${inheritedEnv.PATH}`,
        HOME: fixture.directory,
        UNWIRED_NATIVE_BUILD_LOCK_FILE: fixture.lockFile,
      },
    },
  );
  let stdout = '';
  let stderr = '';
  child.stdout.on('data', (chunk) => {
    stdout += chunk;
    if (stdout.includes('Waiting for the native build lock')) {
      holder.stdin.end();
    }
  });
  child.stderr.on('data', (chunk) => {
    stderr += chunk;
  });
  let status = null;
  try {
    [status] = await once(child, 'close');
  } finally {
    holder.stdin.end();
    await holderClosed;
  }
  assert.equal(status, 0, stderr);
  assert.match(
    stdout,
    new RegExp(
      `Waiting for the native build lock held by pid ${holder.pid}\\nWaited \\d+ s for the native build lock`,
      'u',
    ),
  );
});

test('with-native-build-lock serializes standalone generators and allows re-entry when already held', async (t) => {
  const fixture = createFixture(t, { host: 'mobile' });
  const lockWrapper = path.join(root, 'scripts/with-native-build-lock.zsh');
  writeFileSync(fixture.lockFile, '');

  // Re-entrant nested call under an already-held lock succeeds immediately without deadlocking.
  const nested = spawnSync(
    '/bin/zsh',
    [lockWrapper, '/bin/zsh', lockWrapper, 'print', '-r', '--', 'nested-ok'],
    {
      encoding: 'utf8',
      timeout: 5000,
      env: {
        __ETC_ZSHENV_SOURCED: '1',
        PATH: inheritedEnv.PATH,
        UNWIRED_NATIVE_BUILD_LOCK_FILE: fixture.lockFile,
      },
    },
  );
  assert.equal(nested.status, 0, nested.stderr);
  assert.equal(nested.stdout.trim(), 'nested-ok');

  // Standalone generator blocks while another process holds the build lock (S15).
  const holder = spawn('zsh', [
    '-c',
    'zmodload zsh/system; zsystem flock -f fd "$1"; (print $$ > "$1"); print held; read -r',
    'holder',
    fixture.lockFile,
  ]);
  const holderClosed = once(holder, 'close');
  await once(holder.stdout, 'data');

  const standalone = spawn(
    '/bin/zsh',
    [lockWrapper, 'print', '-r', '--', 'generated'],
    {
      env: {
        __ETC_ZSHENV_SOURCED: '1',
        PATH: inheritedEnv.PATH,
        UNWIRED_NATIVE_BUILD_LOCK_FILE: fixture.lockFile,
      },
    },
  );
  let stdout = '';
  let stderr = '';
  standalone.stdout.on('data', (chunk) => {
    stdout += chunk;
    if (stdout.includes('Waiting for the native build lock')) {
      holder.stdin.end();
    }
  });
  standalone.stderr.on('data', (chunk) => {
    stderr += chunk;
  });
  let status = null;
  try {
    [status] = await once(standalone, 'close');
  } finally {
    holder.stdin.end();
    await holderClosed;
  }
  assert.equal(status, 0, stderr);
  assert.match(stdout, /Waiting for the native build lock/u);
  assert.match(stdout, /generated/u);
});
