import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { once } from 'node:events';
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

import * as Schema from 'effect/Schema';

const root = fileURLToPath(new URL('..', import.meta.url));
const parseJson = Schema.decodeUnknownSync(Schema.UnknownFromJsonString);
const plist = (values) =>
  `<?xml version="1.0"?><plist version="1.0"><dict>${Object.entries(values)
    .map(([key, value]) => `<key>${key}</key><string>${value}</string>`)
    .join('')}</dict></plist>`;

function workspace(parent = path.join(root, 'scratchpad')) {
  mkdirSync(parent, { recursive: true });
  const directory = mkdtempSync(path.join(parent, 'mock-mail-runner-'));
  mkdirSync(path.join(directory, 'bin'));
  return directory;
}

function run(directory, [command, ...args], extra = {}) {
  return spawnSync(command, args, {
    cwd: directory,
    env: {
      ...process.env,
      PATH: `${path.join(directory, 'bin')}:${process.env.PATH}`,
      ...extra,
    },
    encoding: 'utf8',
  });
}

// Holds the journey lock like another runner until released.
async function holdJourneyLock(directory) {
  const holder = spawn('zsh', [
    '-c',
    'zmodload zsh/system; zsystem flock -f fd "$1"; (print $$ > "$1"); print held; read -r',
    'holder',
    path.join(directory, 'unwired-mac-journey.lock'),
  ]);
  const closed = once(holder, 'close');
  await once(holder.stdout, 'data');
  return {
    pid: holder.pid,
    release: () => {
      holder.stdin.end();
      return closed;
    },
  };
}

// Runs the Mac runner. When contended, another process holds the journey lock
// until the runner reports that it waits.
async function runMacRunner(directory, [command, ...args], { env, contended }) {
  const holder = contended
    ? await holdJourneyLock(directory)
    : { release: async () => undefined };
  const child = spawn(command, args, {
    cwd: directory,
    env: {
      ...process.env,
      PATH: `${path.join(directory, 'bin')}:${process.env.PATH}`,
      ...env,
    },
  });
  const output = { stdout: '', stderr: '' };
  child.stdout.on('data', (chunk) => {
    output.stdout += chunk;
    if (output.stdout.includes('Waiting for the Mac journey lock')) {
      void holder.release();
    }
  });
  child.stderr.on('data', (chunk) => {
    output.stderr += chunk;
  });
  const closed = once(child, 'close');
  try {
    await closed;
  } finally {
    // The holder is released even when the runner never waits for it.
    await holder.release();
  }
  const [status] = await closed;
  const waited =
    /Waiting for the Mac journey lock held by pid (?<pid>\d+)\n[^]*Waited \d+ s for the Mac journey lock/u.exec(
      output.stdout,
    );
  return {
    ...output,
    status,
    holderPid: holder.pid,
    waitedFor: waited ? Number(waited.groups.pid) : undefined,
  };
}

test('preparation refuses production builds before copying or signing', () => {
  const directory = workspace();
  try {
    const source = path.join(directory, 'Production.app');
    mkdirSync(source);
    writeFileSync(
      path.join(source, 'Info.plist'),
      plist({ CFBundleIdentifier: 'real.product' }),
    );
    const result = run(directory, [
      'python3',
      path.join(root, 'scripts/prepare-mock-app.py'),
      'mobile',
      source,
      path.join(directory, 'Mock.app'),
    ]);
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /test-only build/u);
    assert.equal(existsSync(path.join(directory, 'Mock.app')), false);
    assert.equal(existsSync(path.join(directory, 'ownership.json')), false);
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
});

test('assistance evidence admits complete pass/limited runs and rejects failed or incomplete matrices', () => {
  const directory = workspace();
  try {
    const answer = {
      state: 'ready',
      ms: 900,
      text: 'Synthetic answer.',
      languageKept: true,
    };
    const cases = [
      ...[
        'lease-deadline',
        'instruction-in-body',
        'long-newsletter',
        'committee-meeting',
        'delivery-address',
      ].map((id) => ({ kind: 'summary', id, ...answer, facts: [] })),
      ...[
        'rough-note',
        'long-draft',
        'planning-note',
        'planning-note-shorten',
        'planning-note-neutral',
        'czech-note',
        'german-note',
        'instruction-like-note',
        'short-czech-note',
        'open-questions',
        'unclear-pronoun',
        'two-reading-date',
        'short-thanks',
        'transfer-request',
        'expand-note',
        'shorten-note',
        'friendly-note',
        'friendly-request',
        'neutral-note',
        'expand-question-french',
        'expand-question-german',
        'expand-invoice-spanish',
        'expand-invoice',
        'shorten-appointment',
        'friendly-paragraphs',
        'neutral-french',
        'money-amounts',
        'link-note',
        'quote-note',
        'todo-list',
        'self-correction',
        'build-server',
        'contradiction',
        'contradicting-times',
        'fragments',
        'contradiction-german',
        'expand-contradiction',
        'friendly-contradiction',
        'neutral-garbled',
        'held-out-reschedule',
        'held-out-german-thanks',
        'held-out-budget',
        'held-out-french-times',
      ].map((id) => ({
        kind: 'rewrite',
        id,
        ...answer,
        added: false,
        detailChanges: [],
        ...(['friendly-note', 'friendly-request'].includes(id) && {
          reversed: false,
        }),
        ...([
          'expand-question-french',
          'expand-question-german',
          'expand-invoice-spanish',
          'expand-invoice',
        ].includes(id) && { invented: false }),
        facts: [],
      })),
      ...['confirm-meeting', 'long-quoted-message', 'answer-in-german'].map(
        (id) => ({ kind: 'reply', id, ...answer, facts: [] }),
      ),
      ...[
        'german-to-english',
        'czech-to-english',
        'english-to-german',
        'same-language',
        'unidentified-language',
      ].map((id) => ({ kind: 'translation', id, ...answer })),
      { kind: 'native-cancel', code: 'cancelled', ms: 7 },
      { kind: 'summary-cancel', shown: 'cancelled', after: 'cancelled' },
      {
        kind: 'stale-result',
        stale: 'idle',
        current: 'ready',
        nativeStarts: 2,
        inFlight: true,
      },
      { kind: 'translation-cancel', shown: 'cancelled', after: 'cancelled' },
    ].map((entry) => ({ ...entry, corpusVersion: 7, result: 'pass' }));
    const device = {
      corpusVersion: 7,
      kind: 'device',
      hardware: 'Mac16,10',
      system: 'Version 27.0.1 (Build 26A434)',
      locale: 'en_US',
      languages: ['en-US'],
      availability: 'available',
    };
    const complete = {
      corpusVersion: 7,
      kind: 'complete',
      pass: 60,
      limited: 0,
      fail: 0,
    };
    const failed = [{ ...cases[0], result: 'fail' }, ...cases.slice(1)];
    const limitedCase = {
      ...cases[0],
      state: 'unavailable',
      text: undefined,
      reason: 'unsupported-locale',
      result: 'limited',
    };
    const limited = [limitedCase, ...cases.slice(1)];
    const malformed =
      /Incomplete or malformed assistance qualification evidence/u;
    for (const [rows, expectedExit, reason] of [
      [[device, ...cases, complete], 0],
      [[device, ...limited, { ...complete, pass: 59, limited: 1 }], 0],
      [
        [device, ...failed, { ...complete, pass: 59, fail: 1 }],
        1,
        /Assistance qualification has 1 failed checks/u,
      ],
      [[device, ...cases.slice(1), { ...complete, pass: 59 }], 1, malformed],
      [[device, cases[1], ...cases.slice(1), complete], 1, malformed],
      [[device, ...cases, { ...complete, pass: 59 }], 1, malformed],
      [[device, { corpusVersion: 7, kind: 'stopped' }], 1, malformed],
      [
        [device, ...cases, complete].map((row) => ({
          ...row,
          corpusVersion: 6,
        })),
        1,
        malformed,
      ],
      [
        [device, ...cases, complete].map((row) =>
          row.kind === 'stale-result' ? { ...row, inFlight: undefined } : row,
        ),
        1,
        malformed,
      ],
      // A ready answer without its text, a limited answer without its reason, or a device
      // without its description cannot be reviewed.
      [
        [device, { ...cases[0], text: undefined }, ...cases.slice(1), complete],
        1,
        malformed,
      ],
      [
        [
          device,
          { ...limitedCase, reason: undefined },
          ...cases.slice(1),
          { ...complete, pass: 59, limited: 1 },
        ],
        1,
        malformed,
      ],
      [[{ ...device, hardware: undefined }, ...cases, complete], 1, malformed],
      // A ready answer must carry its language and added-content checks, and cannot pass a
      // check it failed.
      [
        [
          device,
          { ...cases[0], languageKept: undefined },
          ...cases.slice(1),
          complete,
        ],
        1,
        malformed,
      ],
      [
        [
          device,
          ...cases.slice(0, 5),
          { ...cases[5], added: true },
          ...cases.slice(6),
          complete,
        ],
        1,
        malformed,
      ],
      // A Make More Friendly request must carry its reversal check and an Expand request its
      // invented-detail check, and neither can pass that check failed; every ready rewrite
      // carries the details the composer's review would flag.
      ...[
        ['friendly-request', { reversed: true }],
        ['friendly-request', { reversed: undefined }],
        ['expand-invoice', { invented: true }],
        ['expand-invoice', { invented: undefined }],
        ['rough-note', { detailChanges: undefined }],
      ].map(([id, change]) => [
        [
          device,
          ...cases.map((row) => (row.id === id ? { ...row, ...change } : row)),
          complete,
        ],
        1,
        malformed,
      ]),
    ]) {
      const evidence = path.join(directory, 'evidence.jsonl');
      writeFileSync(
        evidence,
        rows.map((row) => JSON.stringify(row)).join('\n'),
      );
      const result = run(directory, [
        'python3',
        path.join(root, 'scripts/verify-assistance-evidence.py'),
        evidence,
      ]);
      assert.ifError(result.error);
      assert.equal(result.status, expectedExit, result.stdout + result.stderr);
      if (reason !== undefined) {
        assert.match(result.stderr, reason);
      }
    }
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
});

const successLog = 'Executed 1 test, with 0 failures';
const macScenarios = [
  ['success', 0, 0, successLog, 0, false],
  ['zero', 1, 0, 'Executed 0 tests, with 0 failures', 0, false],
  ['assertion', 65, 65, 'Executed 1 test, with 1 failure', 0, false],
  ['cleanup-failure', 1, 0, successLog, 1, false],
  ['terminated', 143, 143, '', 0, true],
  // Another journey holds the lock until this runner reports that it waits.
  ['contended', 0, 0, successLog, 0, false, true],
  // The app asks for a removable volume and nobody answers, so XCTest never finishes.
  ['prompt', 125, 0, '', 0, false],
  // The cached probe build is a link to another volume; /dev is one on every host.
  ['removable', 1, 0, '', 0, false],
];

for (const [
  scenario,
  expectedExit,
  testExit,
  log,
  cleanupExit,
  terminate,
  contended,
] of macScenarios) {
  test(
    `Mac runner preserves evidence and cleans only its disposable resources: ${scenario}`,
    { timeout: 120_000 },
    async () => {
      // On the internal disk even when the checkout is on a removable volume.
      const directory = workspace(tmpdir());
      try {
        const scripts = path.join(directory, 'apps/macos/scripts');
        const nativeTests = path.join(directory, 'apps/macos/native-tests');
        const sharedScripts = path.join(directory, 'scripts');
        const source = path.join(directory, 'Preview.app');
        for (const directoryPath of [
          scripts,
          nativeTests,
          sharedScripts,
          path.join(source, 'Contents'),
        ]) {
          mkdirSync(directoryPath, { recursive: true });
        }
        cpSync(
          path.join(root, 'apps/macos/scripts/test-native.zsh'),
          path.join(scripts, 'test-native.zsh'),
        );
        for (const file of [
          'prepare-mock-app.py',
          'record-host-load.sh',
          'mock-mail-scenarios.json',
          'mac-test-host.zsh',
          'run-xctest.py',
        ]) {
          cpSync(
            path.join(root, 'scripts', file),
            path.join(sharedScripts, file),
          );
        }
        writeFileSync(path.join(sharedScripts, 'cleanup-mock-macos.swift'), '');
        writeFileSync(path.join(nativeTests, 'WindowTests.swift'), '');
        writeFileSync(path.join(nativeTests, 'create-project.rb'), '');
        const original = plist({
          CFBundleIdentifier: 'dev.unwired.mail',
          UnwiredMockScenario: 'open-read-relaunch',
        });
        writeFileSync(path.join(source, 'Contents/Info.plist'), original);
        writeFileSync(path.join(directory, 'profile'), 'synthetic-profile');
        const stub = `#!${process.execPath}
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
const base = ${JSON.stringify(directory)};
const args = process.argv.slice(2);
const command = path.basename(process.argv[1]);
if (command === 'swiftc') {
  fs.writeFileSync(args[args.indexOf('-o') + 1], '#!${process.execPath}\\nimport fs from "node:fs"; fs.writeFileSync(' + JSON.stringify(path.join(base, 'cleaned')) + ', process.argv[2]); process.exit(${cleanupExit});\\n', { mode: 0o755 });
}
if (command === 'getconf') console.log(base + '/');
if (command === 'log' && ${scenario === 'prompt'}) {
  while (!fs.existsSync(path.join(base, 'lock-probe'))) await new Promise((resolve) => setTimeout(resolve, 50));
  const journeys = path.join(base, 'artifacts/macos-inbox');
  const { bundleIdentifier } = JSON.parse(fs.readFileSync(path.join(journeys, fs.readdirSync(journeys)[0], 'ownership.json'), 'utf8'));
  // The journey answers the Contacts prompt itself.
  for (const service of ['kTCCServiceAddressBook', 'kTCCServiceSystemPolicyRemovableVolumes']) {
    console.log('tccd[410:7d8bf] [com.apple.TCC:access] AUTHREQ_PROMPTING: msgID=173.225, service=' + service + ', subject=Sub:{' + bundleIdentifier + '}');
  }
}
if (command === 'log') setInterval(() => {}, 1000);
if (command === 'security') console.log('<?xml version="1.0"?><plist version="1.0"><dict><key>TeamIdentifier</key><array><string>SYNTHETIC</string></array><key>Entitlements</key><dict><key>com.apple.application-identifier</key><string>LEGACY1234.dev.unwired.mock.*</string></dict></dict></plist>');
if (command === 'xcodebuild') {
  if (args[0] === '-version') {
    console.log('Xcode 27.0\\nBuild version 27A0');
    process.exit(0);
  }
  if (args[0] === 'build-for-testing') {
    fs.appendFileSync(path.join(base, 'build-calls'), 'build\\n');
    // Compiling the probe must not hold the desktop journey lock.
    const probe = spawnSync('zsh', ['-c', 'zmodload zsh/system; zsystem flock -t 0.1 -f fd "$1"', 'probe', path.join(base, 'unwired-mac-journey.lock')]);
    fs.writeFileSync(path.join(base, 'build-lock-probe'), String(probe.status));
    const xml = (value) => (value || '').replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');
    const ddIndex = args.indexOf('-derivedDataPath');
    if (ddIndex !== -1) {
      const products = path.join(args[ddIndex + 1], 'Build/Products');
      fs.mkdirSync(path.join(products, 'Debug/WindowProbe-Runner.app'), { recursive: true });
      fs.writeFileSync(
        path.join(products, 'WindowProbe_macosx27.0-arm64.xctestrun'),
        '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>WindowProbe</key><dict><key>EnvironmentVariables</key><dict><key>UNWIRED_APP_PATH</key><string>' + xml(process.env.UNWIRED_APP_PATH) + '</string><key>UNWIRED_TEST_SCENARIO</key><string>' + xml(process.env.UNWIRED_TEST_SCENARIO) + '</string></dict></dict></dict></plist>',
      );
    }
    process.exit(0);
  }
  const xctestrunIndex = args.indexOf('-xctestrun');
  if (xctestrunIndex !== -1) {
    const raw = fs.readFileSync(args[xctestrunIndex + 1], 'utf8');
    const appPathMatch = raw.match(/<key>UNWIRED_APP_PATH<\\/key>\\s*<string>([^<]*)<\\/string>/);
    const scenarioMatch = raw.match(/<key>UNWIRED_TEST_SCENARIO<\\/key>\\s*<string>([^<]*)<\\/string>/);
    fs.appendFileSync(path.join(base, 'xctestrun-envs'), (appPathMatch ? appPathMatch[1] : '') + '|' + (scenarioMatch ? scenarioMatch[1] : '') + '\\n');
  }
  // Status 2: another process cannot take the journey lock while the test runs.
  const probe = spawnSync('zsh', ['-c', 'zmodload zsh/system; zsystem flock -t 0.1 -f fd "$1"', 'probe', path.join(base, 'unwired-mac-journey.lock')]);
  fs.writeFileSync(path.join(base, 'lock-probe'), String(probe.status));
  if (${terminate}) {
    // The runner started run-xctest.py, which started this command.
    process.kill(Number(spawnSync('ps', ['-o', 'ppid=', '-p', String(process.ppid)]).stdout), 'SIGTERM');
    process.exit(143);
  }
  if (${scenario === 'prompt'}) await new Promise(() => setInterval(() => {}, 1000));
  console.log(${JSON.stringify(log)});
  process.exit(${testExit});
}
`;
        for (const command of [
          'ruby',
          'swiftc',
          'security',
          'codesign',
          'xcodebuild',
          // record-host-load.sh asks xcrun for booted simulators; the host's can hang (#1596).
          'xcrun',
          'getconf',
          'log',
        ]) {
          writeFileSync(path.join(directory, 'bin', command), stub, {
            mode: 0o755,
          });
        }
        // A dead owner's pid stays in the file, but the kernel released its lock.
        const lock = path.join(directory, 'unwired-mac-journey.lock');
        writeFileSync(lock, '999999\n');
        if (scenario === 'removable') {
          // The runner names a build by the Xcode version and two source files, empty here.
          const build = createHash('sha256')
            .update('Xcode 27.0\nBuild version 27A0\0\0')
            .digest('hex')
            .slice(0, 24);
          mkdirSync(path.join(directory, 'probe-cache'));
          symlinkSync(
            '/dev/probes',
            path.join(directory, `probe-cache/macos-${build}`),
          );
        }
        const result = await runMacRunner(
          directory,
          [
            'zsh',
            path.relative(directory, path.join(scripts, 'test-native.zsh')),
            source,
          ],
          {
            env: {
              RUBY: path.join(directory, 'bin/ruby'),
              UNWIRED_SIGNING_IDENTITY: 'Synthetic signer',
              UNWIRED_MOCK_PROFILE: path.join(directory, 'profile'),
              UNWIRED_PROBE_CACHE_DIR: path.join(directory, 'probe-cache'),
              // The runner caches the probe only outside CI; clear CI so these checks run there too.
              ...(['success', 'removable'].includes(scenario) && { CI: '' }),
            },
            contended,
          },
        );
        assert.equal(
          result.status,
          expectedExit,
          result.stdout + result.stderr,
        );
        if (scenario === 'removable') {
          assert.match(
            result.stderr,
            /Refusing to run .* outside the internal disk: \/dev\/probes/u,
          );
          assert.equal(existsSync(path.join(directory, 'build-calls')), false);
          return;
        }
        if (scenario === 'prompt') {
          assert.match(
            result.stderr,
            /raised a privacy prompt \(kTCCServiceSystemPolicyRemovableVolumes\)/u,
          );
        }
        assert.equal(result.waitedFor, result.holderPid);
        assert.match(readFileSync(lock, 'utf8'), /^(?!999999\n)\d+\n$/u);
        assert.equal(
          readFileSync(path.join(directory, 'lock-probe'), 'utf8'),
          '2',
        );
        if (!contended) {
          assert.equal(
            readFileSync(path.join(directory, 'build-lock-probe'), 'utf8'),
            '0',
          );
        }
        const artifacts = path.join(directory, 'artifacts/macos-inbox');
        const entries = readdirSync(artifacts);
        assert.equal(entries.length, 1);
        const evidence = path.join(artifacts, entries[0]);
        const ownership = parseJson(
          readFileSync(path.join(evidence, 'ownership.json'), 'utf8'),
        );
        assert.match(
          ownership.bundleIdentifier,
          /^dev\.unwired\.mock\.[0-9a-f]{32}$/u,
        );
        assert.equal(
          readFileSync(path.join(directory, 'cleaned'), 'utf8'),
          ownership.bundleIdentifier,
        );
        const entitlements = readFileSync(
          path.join(evidence, 'mock-entitlements.plist'),
          'utf8',
        );
        assert.ok(
          entitlements.includes(
            `<string>LEGACY1234.${ownership.bundleIdentifier}</string>`,
          ),
        );
        assert.match(entitlements, /<string>SYNTHETIC<\/string>/u);
        assert.match(
          entitlements,
          /<key>com\.apple\.security\.app-sandbox<\/key>\s*<true\/>/u,
        );
        assert.doesNotMatch(entitlements, /SYNTHETIC\.dev\.unwired\.mock/u);
        assert.equal(
          readFileSync(path.join(source, 'Contents/Info.plist'), 'utf8'),
          original,
        );
        // The app ran outside the checkout; only its evidence moved back.
        assert.match(ownership.app, /\/unwired-host\.[^/]+\/Mock\.app$/u);
        assert.ok(existsSync(path.join(evidence, 'lifecycle.jsonl')));
        assert.deepEqual(
          readdirSync(directory).filter((name) =>
            name.startsWith('unwired-host'),
          ),
          [],
        );
        assert.equal(existsSync(path.join(evidence, 'Mock.app')), false);
        assert.equal(
          existsSync(path.join(evidence, 'Cleanup.app')),
          cleanupExit !== 0,
        );
        assert.equal(
          parseJson(readFileSync(path.join(evidence, 'result.json'), 'utf8'))
            .exitCode,
          result.status,
        );
        assert.ok(existsSync(path.join(evidence, 'xcodebuild.log')));
        const hostLoad = readFileSync(
          path.join(evidence, 'host-load.txt'),
          'utf8',
        );
        assert.match(
          hostLoad,
          /before testIndependentWindowsCloseReopenAndQuit/u,
        );
        if (!terminate) {
          assert.match(
            hostLoad,
            /after testIndependentWindowsCloseReopenAndQuit/u,
          );
        }
        // On success, a repeat run reuses the cached WindowProbe build.
        if (scenario === 'success') {
          const second = await runMacRunner(
            directory,
            [
              'zsh',
              path.relative(directory, path.join(scripts, 'test-native.zsh')),
              source,
            ],
            {
              env: {
                CI: '',
                RUBY: path.join(directory, 'bin/ruby'),
                UNWIRED_SIGNING_IDENTITY: 'Synthetic signer',
                UNWIRED_MOCK_PROFILE: path.join(directory, 'profile'),
                UNWIRED_PROBE_CACHE_DIR: path.join(directory, 'probe-cache'),
              },
              contended: false,
            },
          );
          assert.equal(second.status, 0, second.stdout + second.stderr);
          assert.match(second.stdout, /Reusing cached WindowProbe build/u);
          assert.equal(
            readFileSync(path.join(directory, 'build-calls'), 'utf8')
              .trim()
              .split('\n').length,
            1,
          );
          const envs = readFileSync(
            path.join(directory, 'xctestrun-envs'),
            'utf8',
          )
            .trim()
            .split('\n');
          assert.equal(envs.length, 2);
          const [firstAppPath, firstScenario] = envs[0].split('|');
          const [secondAppPath, secondScenario] = envs[1].split('|');
          assert.notEqual(firstAppPath, secondAppPath);
          assert.equal(firstScenario, 'open-read-relaunch');
          assert.equal(secondScenario, 'open-read-relaunch');
        }
      } finally {
        rmSync(directory, { recursive: true, force: true });
      }
    },
  );
}

// Each scenario's Metro resolution of `moduleName` through the app's own Metro config: a
// substituted source file or the normal module.
const seedScript = (moduleName, platform) =>
  `const { resolver } = require('./metro.config.cjs'); console.log(JSON.stringify(resolver.resolveRequest({ resolveRequest: () => ({ type: 'normal' }) }, '${moduleName}', '${platform}')));`;
const mobile = path.join(root, 'apps/mobile');
function expectResolutions(moduleName, platform, cases) {
  for (const [scenario, expected] of cases) {
    const result = spawnSync(
      process.execPath,
      ['-e', seedScript(moduleName, platform)],
      {
        cwd: mobile,
        env: { ...process.env, UNWIRED_MOCK_SCENARIO: scenario },
        encoding: 'utf8',
      },
    );
    assert.equal(result.status, 0, result.stderr);
    assert.equal(parseJson(result.stdout).type, expected);
  }
}

test('build selection resolves only explicit test scenarios and production keeps its normal seed', () => {
  expectResolutions('@private-email/mail-core/inbox-seed', 'ios', [
    ['', 'normal'],
    ['open-read-relaunch', 'sourceFile'],
    ['mail-unavailable', 'sourceFile'],
    ['registration-cancelled', 'normal'],
    ['assistance-qualification', 'sourceFile'],
  ]);
  // Only the assistance qualification substitutes its corpus run for the empty default.
  expectResolutions(
    '@private-email/mail-core/assistance-qualification',
    'ios',
    [
      ['', 'normal'],
      ['open-read-relaunch', 'normal'],
      ['assistance-qualification', 'sourceFile'],
    ],
  );
  // Only the evaluation scenario substitutes the packaged Tiptap page for the empty default.
  expectResolutions('@private-email/draft-editor/page', 'ios', [
    ['', 'normal'],
    ['registration-apple', 'normal'],
    ['registration-draft-editor', 'sourceFile'],
  ]);
  // Registration scenarios answer the native vault from the synthetic layers.
  expectResolutions('@private-email/mail-core/synthetic-registration', 'ios', [
    ['', 'normal'],
    ['open-read-relaunch', 'normal'],
    ['registration-apple', 'sourceFile'],
    ['registration-draft-editor', 'sourceFile'],
  ]);
  const script = seedScript('@private-email/mail-core/inbox-seed', 'ios');
  const invalid = spawnSync(process.execPath, ['-e', script], {
    cwd: mobile,
    env: { ...process.env, UNWIRED_MOCK_SCENARIO: '../../production' },
    encoding: 'utf8',
  });
  assert.notEqual(invalid.status, 0);
});

// A child ignores the first signal and holds this test's output pipe open.
for (const [name, script, status, log = 'exec sleep 60'] of [
  ['at its time limit', `(trap '' TERM; sleep 60) & wait`, 124],
  [
    'at its time limit despite a signal while it stops',
    // The first signal reaches this command only when run-xctest.py stops it.
    `trap 'kill -TERM $PPID' TERM; (trap '' TERM; sleep 60) & wait; wait`,
    124,
  ],
  ['after it exits', `(trap '' TERM; sleep 60) & exit 65`, 65],
  [
    'despite a second signal',
    // The parent of this command is run-xctest.py.
    `(trap '' TERM; kill -TERM $PPID; sleep 1; kill -TERM $PPID; sleep 60) & trap '' TERM; wait`,
    143,
  ],
  ['when the privacy log cannot be read', 'sleep 60', 125, 'exit 2'],
  [
    'when the privacy log ended just before it',
    // The log's child keeps the reader waiting, as a line that it has not read yet does.
    'sleep 1',
    125,
    'sleep 5 & exit 2',
  ],
  [
    'with a prompt logged as it ends',
    'sleep 1',
    125,
    `trap 'echo "AUTHREQ_PROMPTING: service=kTCCServiceSystemPolicyRemovableVolumes, subject=dev.unwired.mock.synthetic"; exit' TERM
while :; do sleep 0.1; done
`,
  ],
]) {
  test(`a test command and its children stop ${name}`, () => {
    const directory = workspace();
    try {
      writeFileSync(path.join(directory, 'bin/log'), `#!/bin/sh\n${log}`, {
        mode: 0o755,
      });
      const started = Date.now();
      const result = run(directory, [
        'python3',
        path.join(root, 'scripts/run-xctest.py'),
        'dev.unwired.mock.synthetic',
        '3',
        'sh',
        '-c',
        script,
      ]);
      assert.equal(result.status, status, result.stderr);
      assert.ok(Date.now() - started < 30_000);
      assert.equal(
        /did not finish within 3 s/u.test(result.stderr),
        status === 124,
      );
    } finally {
      rmSync(directory, { recursive: true, force: true });
    }
  });
}

test(
  'cleanup helper rejects another session before removing its storage',
  {
    skip: process.platform !== 'darwin',
  },
  () => {
    const directory = workspace();
    const identifier = `dev.unwired.mock.${randomUUID().replaceAll('-', '')}`;
    const otherIdentifier = `dev.unwired.mock.${randomUUID().replaceAll('-', '')}`;
    const otherStorage = path.join(
      homedir(),
      'Library/Application Support',
      otherIdentifier,
    );
    try {
      const contents = path.join(directory, 'Cleanup.app/Contents');
      mkdirSync(path.join(contents, 'MacOS'), { recursive: true });
      writeFileSync(
        path.join(contents, 'Info.plist'),
        plist({
          CFBundleIdentifier: identifier,
          CFBundleExecutable: 'cleanup',
          CFBundlePackageType: 'APPL',
        }),
      );
      const executable = path.join(contents, 'MacOS/cleanup');
      const build = run(directory, [
        'swiftc',
        path.join(root, 'scripts/cleanup-mock-macos.swift'),
        '-o',
        executable,
      ]);
      assert.equal(build.status, 0, build.stdout + build.stderr);
      mkdirSync(otherStorage);
      const sentinel = path.join(otherStorage, 'sentinel');
      writeFileSync(sentinel, 'another session');
      for (const args of [[], [otherIdentifier]]) {
        const result = run(directory, [executable, ...args]);
        assert.ifError(result.error);
        assert.notEqual(result.status, 0);
        assert.match(
          result.stderr,
          /Expected this helper|Refusing cleanup outside/u,
        );
        assert.equal(readFileSync(sentinel, 'utf8'), 'another session');
      }
      // The unsigned helper's own session cannot reach the Keychain, so it reports the failure and exits.
      const ownSession = run(directory, [executable, identifier]);
      assert.ifError(ownSession.error);
      assert.equal(ownSession.status, 1, ownSession.stderr);
      assert.match(ownSession.stderr, /Mock Keychain cleanup failed/u);
      assert.equal(readFileSync(sentinel, 'utf8'), 'another session');
    } finally {
      rmSync(otherStorage, { recursive: true, force: true });
      rmSync(directory, { recursive: true, force: true });
    }
  },
);
