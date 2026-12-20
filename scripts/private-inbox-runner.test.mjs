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

const summary = (count) =>
  `Test run with ${count} tests in 4 suites passed after 1 second.`;
const lost = `xcodebuild: error: Unable to find a device matching the provided destination specifier:
    { platform:iOS Simulator, id:owned-1 }
The requested device could not be found because no available devices matched the request.`;
const timeout = `xcodebuild: error: Could not resolve package dependencies:
  failed downloading 'https://github.com/getsentry/sentry-cocoa/releases/download/9.30.2/Sentry.xcframework.zip' which is required by binary target 'Sentry': downloadError("The request timed out.")`;

// Each build entry is its error output (empty on success). Each run gives its output and exit code.
const success = [summary(56), 0];
const empty = [summary(0), 0];
for (const [name, builds, runs, expectedExit] of [
  ['accepts a positive test count', [''], [[summary(55), 0]], 0],
  ['passes on the first attempt', [''], [success], 0],
  ['limits zero-test retries', [''], [empty, empty], 1],
  [
    'rejects a failed exit despite a passing summary',
    [''],
    [[summary(56), 65]],
    1,
  ],
  ['does not retry a compile error', ['compile error'], [], 1],
  [
    'replaces a lost simulator without rebuilding',
    [''],
    [[lost, 70], success],
    0,
  ],
  [
    'never retries a test failure alongside destination loss',
    [''],
    [[`Expectation failed\n${lost}`, 65]],
    1,
  ],
  [
    'retries a timed-out binary download before boot',
    [timeout, ''],
    [success],
    0,
  ],
  ['stops after two binary download timeouts', [timeout, timeout], [], 1],
]) {
  test(`private Inbox runner: ${name}`, (t) => {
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
const actions = path.join(base, 'actions');
const prior = fs.existsSync(actions) ? fs.readFileSync(actions, 'utf8').trim().split('\\n') : [];
const record = (value) => fs.appendFileSync(actions, value + '\\n');
if (command === 'xcrun') {
  if (args[1] === 'create') console.log('owned-' + (1 + prior.filter(a => a.startsWith('boot ')).length));
  if (['boot', 'delete'].includes(args[1])) record(args[1] + ' ' + args[2]);
}
if (command === 'xcodebuild') {
  if (args.includes('build-for-testing')) {
    record('build');
    const error = ${JSON.stringify(builds)}[prior.length];
    if (error) console.error(error);
    process.exit(error === '' ? 0 : 65);
  }
  if (!args.includes('test-without-building')) process.exit(1);
  record(args[args.indexOf('-destination') + 1]);
  const [output, code] = ${JSON.stringify(runs)}[prior.filter(a => a.startsWith('platform=')).length];
  console.log(output);
  process.exit(code);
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
      [
        ...builds.map(() => 'build'),
        ...runs.flatMap((_, index) => [
          `boot owned-${index + 1}`,
          `platform=iOS Simulator,id=owned-${index + 1}`,
          `delete owned-${index + 1}`,
        ]),
      ],
    );
  });
}
