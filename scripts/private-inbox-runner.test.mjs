import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));

const attempt = ['boot', 'test-without-building'];

for (const [count, code, buildCode, expectedExit, expectedAttempts] of [
  [55, 0, 0, 0, attempt],
  [56, 0, 0, 0, attempt],
  [0, 0, 0, 1, [...attempt, ...attempt]],
  [56, 65, 0, 1, attempt],
  [56, 0, 65, 1, []],
]) {
  test(`private Inbox runner: ${count} completed tests, build exit ${buildCode}, test exit ${code}`, (t) => {
    mkdirSync(path.join(root, 'scratchpad'), { recursive: true });
    const directory = mkdtempSync(
      path.join(root, 'scratchpad/private-inbox-runner-'),
    );
    t.after(() => {
      const servers = path.join(directory, 'servers');
      if (existsSync(servers)) {
        for (const pid of readFileSync(servers, 'utf8').trim().split('\n')) {
          try {
            process.kill(Number(pid), 'SIGTERM');
          } catch {
            /* Already stopped by the runner. */
          }
        }
      }
      rmSync(directory, { recursive: true, force: true });
    });
    const integration = path.join(
      directory,
      'native/private-inbox/integration',
    );
    const bin = path.join(directory, 'bin');
    const home = path.join(directory, 'home');
    for (const entry of [integration, bin, home]) {
      mkdirSync(entry, { recursive: true });
    }
    cpSync(
      path.join(root, 'native/private-inbox/integration/test.zsh'),
      path.join(integration, 'test.zsh'),
    );
    const stub = `#!${process.execPath}
import fs from 'node:fs';
import path from 'node:path';
const base = ${JSON.stringify(directory)};
const command = path.basename(process.argv[1]);
const args = process.argv.slice(2);
if (command === 'df') console.log('Filesystem Blocks Used Available Capacity Mounted\\ndisk 99999999 0 99999999 0% /');
if (command === 'xcrun' && args[1] === 'create') console.log('owned-' + Date.now());
const action = args.find((arg) => ['boot', 'build-for-testing', 'test-without-building'].includes(arg));
if (action) fs.appendFileSync(path.join(base, 'actions'), action + '\\n');
if (action === 'build-for-testing') process.exit(${buildCode});
if (command === 'xcodebuild') {
  console.log('Test run with ${count} tests in 4 suites passed after 1 second.');
  process.exit(${code});
}
if (command === 'node') {
  const directory = args[1];
  const smtp = args[0].endsWith('smtp-server.mjs');
  fs.appendFileSync(path.join(base, 'servers'), process.pid + '\\n');
  if (!smtp) fs.writeFileSync(path.join(directory, 'ca.pem'), 'synthetic');
  fs.writeFileSync(path.join(directory, smtp ? 'smtp-ports' : 'port'), smtp ? '1234,1235,1236' : '1233');
  process.on('SIGTERM', () => {
    fs.writeFileSync(path.join(directory, smtp ? 'smtp-result.json' : 'result.json'), '{}');
    process.exit(0);
  });
  setInterval(() => {}, 1000);
}
`;
    for (const command of ['df', 'ruby', 'node', 'xcrun', 'xcodebuild']) {
      writeFileSync(path.join(bin, command), stub, { mode: 0o755 });
    }
    const result = spawnSync(
      'zsh',
      ['-f', '-o', 'nobgnice', path.join(integration, 'test.zsh'), 'ios'],
      {
        cwd: directory,
        env: {
          ...process.env,
          HOME: home,
          ZDOTDIR: home,
          PATH: `${bin}:${process.env.PATH}`,
          RUBY: path.join(bin, 'ruby'),
        },
        encoding: 'utf8',
        timeout: 20_000,
      },
    );
    assert.ifError(result.error);
    assert.equal(result.status, expectedExit, result.stdout + result.stderr);
    assert.deepEqual(
      readFileSync(path.join(directory, 'actions'), 'utf8').trim().split('\n'),
      ['build-for-testing', ...expectedAttempts],
    );
  });
}

test('private Inbox runner forwards external SwiftPM checkouts to both xcodebuild steps while keeping DerivedData ephemeral', (t) => {
  mkdirSync(path.join(root, 'scratchpad'), { recursive: true });
  const directory = mkdtempSync(
    path.join(root, 'scratchpad/private-inbox-runner-'),
  );
  t.after(() => {
    const servers = path.join(directory, 'servers');
    if (existsSync(servers)) {
      for (const pid of readFileSync(servers, 'utf8').trim().split('\n')) {
        try {
          process.kill(Number(pid), 'SIGTERM');
        } catch {
          /* Already stopped by the runner. */
        }
      }
    }
    rmSync(directory, { recursive: true, force: true });
  });
  const integration = path.join(directory, 'native/private-inbox/integration');
  const bin = path.join(directory, 'bin');
  const home = path.join(directory, 'home');
  const sourcePackages = path.join(directory, 'source-packages');
  for (const entry of [integration, bin, home, sourcePackages]) {
    mkdirSync(entry, { recursive: true });
  }
  writeFileSync(path.join(sourcePackages, 'keep'), 'cached');
  cpSync(
    path.join(root, 'native/private-inbox/integration/test.zsh'),
    path.join(integration, 'test.zsh'),
  );
  const stub = `#!${process.execPath}
import fs from 'node:fs';
import path from 'node:path';
const base = ${JSON.stringify(directory)};
const command = path.basename(process.argv[1]);
const args = process.argv.slice(2);
if (command === 'df') console.log('Filesystem Blocks Used Available Capacity Mounted\\ndisk 99999999 0 99999999 0% /');
if (command === 'xcrun' && args[1] === 'create') console.log('owned-' + Date.now());
if (command === 'xcodebuild') {
  fs.appendFileSync(path.join(base, 'xcodebuild-calls'), args.join(' ') + '\\n');
  const ddIndex = args.indexOf('-derivedDataPath');
  if (ddIndex !== -1) {
    const dd = args[ddIndex + 1];
    fs.mkdirSync(dd, { recursive: true });
    fs.writeFileSync(path.join(dd, 'marker'), 'ephemeral');
    fs.appendFileSync(path.join(base, 'derived-paths'), dd + '\\n');
  }
  if (args.includes('test-without-building')) {
    console.log('Test run with 55 tests in 4 suites passed after 1 second.');
  }
  process.exit(0);
}
if (command === 'node') {
  const dir = args[1];
  const smtp = args[0].endsWith('smtp-server.mjs');
  fs.appendFileSync(path.join(base, 'servers'), process.pid + '\\n');
  if (!smtp) fs.writeFileSync(path.join(dir, 'ca.pem'), 'synthetic');
  fs.writeFileSync(path.join(dir, smtp ? 'smtp-ports' : 'port'), smtp ? '1234,1235,1236' : '1233');
  process.on('SIGTERM', () => {
    fs.writeFileSync(path.join(dir, smtp ? 'smtp-result.json' : 'result.json'), '{}');
    process.exit(0);
  });
  setInterval(() => {}, 1000);
}
`;
  for (const command of ['df', 'ruby', 'node', 'xcrun', 'xcodebuild']) {
    writeFileSync(path.join(bin, command), stub, { mode: 0o755 });
  }
  const result = spawnSync(
    'zsh',
    ['-f', '-o', 'nobgnice', path.join(integration, 'test.zsh'), 'ios'],
    {
      cwd: directory,
      env: {
        ...process.env,
        HOME: home,
        ZDOTDIR: home,
        PATH: `${bin}:${process.env.PATH}`,
        RUBY: path.join(bin, 'ruby'),
        UNWIRED_SWIFT_SOURCE_PACKAGES: sourcePackages,
      },
      encoding: 'utf8',
      timeout: 20_000,
    },
  );
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stdout + result.stderr);
  const calls = readFileSync(path.join(directory, 'xcodebuild-calls'), 'utf8')
    .trim()
    .split('\n');
  assert.equal(calls.length, 2);
  for (const call of calls) {
    assert.ok(
      call.includes(`-clonedSourcePackagesDirPath ${sourcePackages}`),
      call,
    );
  }
  const derivedPaths = readFileSync(
    path.join(directory, 'derived-paths'),
    'utf8',
  )
    .trim()
    .split('\n');
  assert.equal(derivedPaths.length, 2);
  assert.equal(derivedPaths[0], derivedPaths[1]);
  assert.ok(
    derivedPaths[0].startsWith(
      path.join(directory, 'artifacts/private-inbox/integration.'),
    ),
    derivedPaths[0],
  );
  assert.ok(derivedPaths[0].endsWith('/DerivedData'), derivedPaths[0]);
  assert.equal(existsSync(derivedPaths[0]), false);
  assert.equal(existsSync(path.join(sourcePackages, 'keep')), true);
});
