import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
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
const latePorts = 'waits until the mail fixtures have written their ports';
const empty = [`◇ Test run started.\n${summary(0)}`, 0];
const credential = 'synthetic = $ !\nwith a second line';
const stalled = ['Writing result bundle at path', null];
const running = '◇ Test run started.\n◇ Test checksStorage() started.';
const frozen = `${running}
StorageHost did not run for 225 seconds
✘ Test checksStorage() recorded an issue: Time limit was exceeded: 120.000 seconds${'\n✔ Test later() passed.'.repeat(60)}`;
const issue = (cached, message) =>
  `✘ Test checksStorage(cached:) recorded an issue with 1 argument cached → ${cached} at StorageTests.swift:9:4: ${message}`;
const timeLimit = issue(true, 'Time limit was exceeded: 120.000 seconds');
const limited = `${running}
${timeLimit}
${issue(true, 'Expectation failed: CancellationError()')}`;
const unloaded = readFileSync(
  path.join(root, 'native/private-inbox/integration/unused-simulator-jobs.txt'),
  'utf8',
)
  .trim()
  .split('\n')
  .map((job) => `/runtime/System/Library/LaunchDaemons/${job}.plist`);
const unload = (attempt) =>
  JSON.stringify([
    `owned-${attempt}`,
    'launchctl',
    'unload',
    '-w',
    ...unloaded,
  ]);
const assertFirstRunKept = ([first], output, progress) => {
  if (first?.[0] === frozen) {
    assert.match(
      output,
      /StorageHost did not run for 225 seconds[^]*Time limit was exceeded/u,
    );
    assert.match(progress, /test-1 StorageHost did not run for 225 seconds/u);
  }
  if (first?.[1] === 'late') {
    assert.match(progress, /startup timed out before first test, load/u);
    assert.doesNotMatch(output + progress, /no (?:storage )?test ran/iu);
  }
};
const assertStallsKept = (stalls, { probe, progress, output }) => {
  const files = readdirSync(probe);
  for (const attempt of stalls) {
    assert.ok(
      progress.includes(`test-${attempt} test session startup timed out`),
    );
    assert.ok(
      existsSync(path.join(probe, `result-${attempt}.xcresult/partial`)),
    );
    assert.ok(existsSync(path.join(probe, `test-${attempt}.log`)));
    const captured = files.filter((file) =>
      file.startsWith(`stall-test-${attempt}-`),
    );
    assert.deepEqual(
      captured.map((file) => readFileSync(path.join(probe, file), 'utf8')),
      [`sampled owned-${attempt}`, 'Processes: second\n'],
    );
  }
  if (stalls.length === 2) {
    assert.match(output, /No storage test ran in this attempt/u);
  }
};
for (const [name, builds, runs, expectedExit, hangBoot, denial] of [
  ['bounds a stalled boot and deletes its simulator', [''], [], 1, true],
  ['replaces a stalled session once', [''], [stalled, success], 0],
  [
    'rechecks a denied group probe before retrying',
    [''],
    [stalled, success],
    0,
    false,
    'probe',
  ],
  [
    'preserves the timeout when forced termination races exit',
    [''],
    [stalled, success],
    0,
    false,
    'kill',
  ],
  [
    'blocks retry when cleanup cannot be confirmed',
    [''],
    [stalled],
    1,
    false,
    'persistent',
  ],
  [
    'does not retry a disconnect after tests start',
    [''],
    [[`${running}\nCoreSimulator disconnected`, 65]],
    1,
  ],
  [
    'fails a passing run if shutdown cleanup is uncertain',
    [''],
    [success],
    1,
    false,
    'shutdown',
  ],
  [
    'replaces a simulator that stopped running the tests and keeps their failure',
    [''],
    [[frozen, 65], success],
    0,
  ],
  [
    'fails after two frozen simulators',
    [''],
    [
      [frozen, 65],
      [frozen, 65],
    ],
    1,
  ],
  [
    'does not retry a test that timed out while its process ran',
    [''],
    [[frozen.replace(/^StorageHost.*\n/mu, ''), 65]],
    1,
  ],
  [
    'replaces a session whose only failure is a time limit while the Mac was held up',
    [''],
    [[limited, 65, 'held up'], success],
    0,
  ],
  [
    'does not retry another failed test case while the Mac was held up',
    [''],
    [
      [
        `${limited}\n${issue(false, 'Expectation failed: false')}`,
        65,
        'held up',
      ],
    ],
    1,
  ],
  [
    'does not retry an unclassified failure while the Mac was held up',
    [''],
    [[`${limited}\nCaught error: .offline`, 65, 'held up']],
    1,
  ],
  [
    'does not retry a failure before the time limit while the Mac was held up',
    [''],
    [
      [
        `${running}\n${issue(true, 'Expectation failed: false')}\n${timeLimit}`,
        65,
        'held up',
      ],
    ],
    1,
  ],
  ['rejects an incomplete suite even on exit zero', [''], [[running, 0]], 1],
  [
    'does not say that no test ran when one starts during shutdown',
    [''],
    [['session pending', 'late']],
    1,
  ],
  ['fails after two stalled sessions', [''], [stalled, stalled], 1],
  [
    'does not retry after an assertion and a stall',
    [''],
    [['Expectation failed', null]],
    1,
  ],
  [
    'lets a running test finish beyond the startup deadline',
    [''],
    [[running, 'slow']],
    0,
  ],
  [
    'rejects a passing summary after an assertion failure',
    [''],
    [[`Expectation failed\n${summary(56)}`, 0]],
    1,
  ],
  [
    'allows slow simulator teardown after a passing suite',
    [''],
    [[summary(55), 'slow-teardown']],
    0,
  ],
  ['forwards credentials only to the test command', [''], [success], 0],
  [latePorts, [''], [success], 0],
  [
    'cleans up without a writable progress log',
    [''],
    [[summary(56), 'no-log']],
    0,
  ],
  [
    'reports failed simulator deletion and still cleans DerivedData',
    [''],
    [[summary(56), 'no-delete']],
    1,
  ],
  [
    'stops after one failed deletion before a retry',
    [''],
    [[summary(0), 'no-delete']],
    1,
  ],
  ['retries a completed zero-test run', [''], [empty, success], 0],
  [
    'rejects a zero-test summary after an individual start',
    [''],
    [[`${running}\n${summary(0)}`, 0]],
    1,
  ],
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
    for (const file of [
      'test.zsh',
      'run-stage.py',
      'unused-simulator-jobs.txt',
    ]) {
      cpSync(
        path.join(root, 'native/private-inbox/integration', file),
        path.join(integration, file),
      );
    }
    const stub = `#!${process.execPath}
import fs from 'node:fs';
import { spawn } from 'node:child_process';
import path from 'node:path';
const base = ${JSON.stringify(directory)};
const command = path.basename(process.argv[1]);
const args = process.argv.slice(2);
const probe = process.env.UNWIRED_STORAGE_PROBE;
const testing = command === 'xcodebuild' && args.includes('test-without-building');
if (process.env.TEST_RUNNER_SYNTHETIC !== (testing ? ${JSON.stringify(credential)} : undefined)) {
  throw new Error('Incorrect credential forwarding');
}
if (command === 'df') console.log('Filesystem Blocks Used Available Capacity Mounted\\ndisk 99999999 0 99999999 0% /');
const actions = path.join(base, 'actions');
const prior = fs.existsSync(actions) ? fs.readFileSync(actions, 'utf8').trim().split('\\n') : [];
const record = (value) => fs.appendFileSync(actions, value + '\\n');
if (command === 'xcrun') {
  if (args[1] === 'shutdown' && ${denial === 'shutdown'}) setInterval(() => {}, 1000);
  if (args[1] === 'bootstatus' && ${Boolean(hangBoot)}) setInterval(() => {}, 1000);
  if (args[1] === 'create') console.log('owned-' + (1 + prior.filter(a => a.startsWith('boot ')).length));
  if (args[1] === 'list') console.log(JSON.stringify({ runtimes: [{ identifier: 'com.apple.CoreSimulator.SimRuntime.iOS-27-0', runtimeRoot: '/runtime' }] }));
  if (['boot', 'delete'].includes(args[1])) record(args[1] + ' ' + args[2]);
  if (args[1] === 'spawn') record(JSON.stringify(args.slice(2)));
  if (args[1] === 'delete' && ${runs[0]?.[1] === 'no-delete'}) process.exit(1);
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
  const [output, code, heldUp] = ${JSON.stringify(runs)}[prior.filter(a => a.startsWith('platform=')).length];
  console.log(output);
  if (heldUp) fs.appendFileSync(path.join(probe, 'progress.log'), 'now test-1 host did not run for 90 seconds\\n');
  if (code === 'slow-teardown') process.exit(0);
  if (code === 'no-log' || code === 'no-delete') {
    fs.mkdirSync(path.join(probe, 'DerivedData'));
    if (code === 'no-log') {
      const progress = path.join(probe, 'progress.log');
      fs.unlinkSync(progress);
      fs.mkdirSync(progress);
    }
    process.exit(0);
  }
  if (code === null) {
    const bundle = args[args.indexOf('-resultBundlePath') + 1];
    fs.mkdirSync(bundle);
    fs.writeFileSync(path.join(bundle, 'partial'), 'session pending');
    const child = spawn(process.execPath, ['-e', 'process.on("SIGTERM", () => {}); setInterval(() => {}, 1000)']);
    fs.appendFileSync(path.join(base, 'children'), child.pid + '\\n');
    setInterval(() => {}, 1000);
  } else if (code === 'late') {
    process.on('SIGTERM', () => {
      console.log('◇ Test checksStorage() started.');
      process.exit(0);
    });
    setInterval(() => {}, 1000);
  } else if (code === 'slow') {
    setTimeout(() => console.log('${summary(56)}'), 3000);
  } else process.exit(code);
}
if (command === 'top') console.log('Processes: first\\nProcesses: second');
if (command === 'pgrep') console.log(/^(owned-\\d+)\\/.*\\/StorageHost\\( \\|\\$\\)$/.exec(args[1])[1]);
if (command === 'sample') fs.writeFileSync(args[3], 'sampled ' + args[0]);
if (command === 'node') {
  const directory = args[1];
  const smtp = args[0].endsWith('smtp-server.mjs');
  fs.appendFileSync(path.join(base, 'servers'), process.pid + '\\n');
  if (!smtp) fs.writeFileSync(path.join(directory, 'ca.pem'), 'synthetic');
  const ports = path.join(directory, smtp ? 'smtp-ports' : 'port');
  if (${name === latePorts}) {
    fs.writeFileSync(ports, '');
    await new Promise((resolve) => setTimeout(resolve, 500));
  }
  fs.writeFileSync(ports, smtp ? '1234,1235,1236,1237,1238' : '1233');
  process.on('SIGTERM', () => {
    fs.writeFileSync(path.join(directory, smtp ? 'smtp-result.json' : 'result.json'), '{}');
    process.exit(0);
  });
  setInterval(() => {}, 1000);
}
`;
    for (const command of [
      'df',
      'ruby',
      'node',
      'xcrun',
      'xcodebuild',
      'top',
      'pgrep',
      'sample',
    ]) {
      writeFileSync(path.join(bin, command), stub, { mode: 0o755 });
    }
    installWatchdogWrapper(bin, directory, { denial, runs });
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
          UNWIRED_STORAGE_STARTUP_SECONDS: '2',
          UNWIRED_STORAGE_QUIET_SECONDS: '1',
          TEST_RUNNER_SYNTHETIC: credential,
        },
        encoding: 'utf8',
        timeout: 45_000,
      },
    );
    assert.ifError(result.error);
    assert.equal(result.status, expectedExit, result.stdout + result.stderr);
    assert.deepEqual(
      readFileSync(path.join(directory, 'actions'), 'utf8').trim().split('\n'),
      [
        ...builds.map(() => 'build'),
        ...(hangBoot ? ['boot owned-1', unload(1), 'delete owned-1'] : []),
        ...runs.flatMap((_, index) => [
          `boot owned-${index + 1}`,
          unload(index + 1),
          `platform=iOS Simulator,id=owned-${index + 1}`,
          `delete owned-${index + 1}`,
        ]),
      ],
    );
    const artifacts = path.join(directory, 'artifacts/private-inbox');
    const probe = path.join(artifacts, readdirSync(artifacts)[0]);
    assert.equal(existsSync(path.join(probe, 'DerivedData')), false);
    if (runs[0]?.[1] === 'no-log') {
      assert.match(result.stderr, /progress log unavailable/u);
      return;
    }
    if (runs[0]?.[1] === 'no-delete') {
      assert.match(result.stderr, /Failed to delete/u);
    }
    const progress = readFileSync(path.join(probe, 'progress.log'), 'utf8');
    if (denial) {
      assert.equal(
        readFileSync(path.join(directory, 'stage-exit'), 'utf8').trim(),
        denial === 'shutdown' ? '1' : '124',
      );
      assert.match(progress, /cleanup .*PermissionError/u);
      if (denial === 'persistent' || denial === 'shutdown') {
        assert.match(progress, /cleanup unconfirmed/u);
      }
    }
    if (hangBoot) {
      assert.match(progress, /bootstatus-1 deadline exceeded/u);
    }
    if (runs[0]?.[1] === 'slow') {
      assert.match(progress, /test-1 test started checksStorage/u);
      assert.match(progress, /no test output for 1 seconds, load \d+ on/u);
    }
    assertFirstRunKept(runs, result.stderr, progress);
    const stalls = runs.flatMap(([, code], index) =>
      code === null ? [index + 1] : [],
    );
    assertStallsKept(stalls, { probe, progress, output: result.stderr });
    if (stalls.length > 0) {
      const children = readFileSync(path.join(directory, 'children'), 'utf8');
      for (const pid of children.trim().split('\n')) {
        assert.throws(() => process.kill(Number(pid), 0), { code: 'ESRCH' });
      }
    }
  });
}

function installWatchdogWrapper(bin, directory, { denial, runs }) {
  const slowTeardown = runs[0]?.[1] === 'slow-teardown';
  // Keep the real process tree. Inject Darwin's EPERM at the syscall boundary
  // after delivering KILL so the fault itself cannot strand the fixture.
  const shutdown = denial === 'shutdown';
  if (denial) {
    writeFileSync(
      path.join(bin, 'deny.py'),
      `import os, runpy, signal, sys
sys.argv.pop(0)
killpg = os.killpg
mode = "${denial}"
killed = False
def deny(group, sig):
    global mode, killed
    if sig == signal.SIGKILL:
        killed = True
        killpg(group, sig)
        if mode == "kill":
            raise PermissionError()
    elif sig == 0 and killed and mode in ("probe", "persistent", "shutdown"):
        if mode == "probe":
            mode = None
        raise PermissionError()
    else:
        killpg(group, sig)
os.killpg = deny
runpy.run_path(sys.argv[0], run_name="__main__")
`,
    );
  }
  writeFileSync(
    path.join(bin, 'python3'),
    `#!/bin/zsh -f
if [[ -n "\${TEST_RUNNER_SYNTHETIC:-}" ]]; then exit 90; fi
# Simulate the hosted Keychain call’s 153s delay on both cleanup commands without sleeping.
if ${slowTeardown} && [[ "$4" == shutdown-* || "$4" == delete ]]; then
  argv[5]=$(( $5 - 153 ))
fi
if [[ "$4" == ${shutdown ? 'shutdown-1' : 'test-1'} && -f "${bin}/deny.py" ]]; then
  ${shutdown ? 'argv[5]=1' : ''}
  shift 2
  /usr/bin/python3 -I -S "${bin}/deny.py" "$@"
  code=$?
  echo "$code" > "${directory}/stage-exit"
  exit "$code"
fi
exec /usr/bin/python3 "$@"
`,
    { mode: 0o755 },
  );
}
