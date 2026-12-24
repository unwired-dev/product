import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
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
import path from 'node:path';
import { env as inheritedEnv } from 'node:process';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { runInNewContext } from 'node:vm';

import * as Schema from 'effect/Schema';

const decodeJson = Schema.decodeUnknownSync(Schema.UnknownFromJsonString);

const root = fileURLToPath(new URL('..', import.meta.url));
const sha = 'a'.repeat(40);
const number = '202610031234';
const sentinel = 'SYNTHETIC_PRIVATE_KEY_SENTINEL';
// Archive inspection reads public certificates only; no signing key is needed.
const certificate = (name) =>
  spawnSync('ruby', [
    '-ropenssl',
    '-e',
    `key = OpenSSL::PKey::RSA.new(2048); c = OpenSSL::X509::Certificate.new; c.version = 2; c.serial = 1; c.subject = c.issuer = OpenSSL::X509::Name.parse('/CN=${name}'); c.public_key = key; c.not_before = Time.now; c.not_after = Time.now + 3600; c.sign(key, OpenSSL::Digest::SHA256.new); $stdout.binmode.write(c.to_der)`,
  ]).stdout;
const prepared = certificate('Prepared identity');
const identity = createHash('sha1')
  .update(prepared)
  .digest('hex')
  .toUpperCase();
const signedScenarios = new Set([
  'signed',
  'unsigned-archive',
  'other-identity',
]);
// These scenarios upload an error reporting qualification build.
const reportingMode = (scenario) =>
  ['qualification', 'unqualified-reporting'].includes(scenario)
    ? {
        client: '--qualification',
        qualification: '--qualification',
        channel: 'qualification',
        nativeQualified: true,
      }
    : {
        client: '--legacy',
        qualification: '',
        channel: 'testflight',
        nativeQualified: false,
      };

// fallow-ignore-next-line complexity -- One fixture builds the whole fake checkout and toolchain every release scenario shares.
function fixture(scenario, { dotenv = false } = {}) {
  mkdirSync(path.join(root, 'scratchpad'), { recursive: true });
  const directory = mkdtempSync(
    path.join(root, 'scratchpad/testflight-review-'),
  );
  const checkout = path.join(directory, 'checkout with spaces');
  const bin = path.join(directory, 'bin');
  for (const folder of [
    'scripts',
    'apps/apple',
    'apps/mobile/scripts',
    'apps/mobile/ios',
    'apps/macos/dist',
    'packages/mail-core/src',
  ]) {
    mkdirSync(path.join(checkout, folder), { recursive: true });
  }
  mkdirSync(bin);
  symlinkSync(process.execPath, path.join(bin, 'node'));
  const key = path.join(directory, 'AuthKey.p8');
  writeFileSync(key, 'synthetic, never used for signing');
  writeFileSync(path.join(directory, 'prepared.der'), prepared);
  writeFileSync(
    path.join(directory, 'other.der'),
    scenario === 'other-identity' ? certificate('Other identity') : '',
  );
  for (const name of [
    'native-build-lock.zsh',
    'archive-symbols.rb',
    'check-swift-archive.rb',
    'testflight.zsh',
    'testflight-env.mjs',
    'archive-inventory.mjs',
    'licence-inventory.mjs',
    'notice-files.mjs',
    'native-licence-inventory.mjs',
    'archive-findings.mjs',
  ]) {
    cpSync(
      path.join(root, 'scripts', name),
      path.join(checkout, 'scripts', name),
    );
  }
  // Notes transport is tested separately with an ephemeral EC key and fake HTTP.
  writeFileSync(
    path.join(checkout, 'scripts/testflight-notes.rb'),
    `File.open(${JSON.stringify(path.join(directory, 'notes'))}, 'a') { |f| f.puts ARGV.join(' ') }\n`,
  );
  cpSync(
    path.join(root, 'apps/mobile/scripts/verify-bundle.ts'),
    path.join(checkout, 'apps/mobile/scripts/verify-bundle.ts'),
  );
  for (const name of ['index', 'theme']) {
    cpSync(
      path.join(root, `packages/mail-core/src/${name}.ts`),
      path.join(checkout, `packages/mail-core/src/${name}.ts`),
    );
  }
  writeFileSync(
    path.join(checkout, 'apps/apple/create-project.rb'),
    "abort unless ARGV == ['--testflight']\n",
  );
  for (const host of ['mobile', 'macos', 'apple']) {
    writeFileSync(
      path.join(checkout, `apps/${host}/package.json`),
      JSON.stringify({ type: 'module', version: '0.1.0' }),
    );
  }
  symlinkSync(
    path.join(root, 'node_modules'),
    path.join(checkout, 'node_modules'),
  );
  let env = {
    // Keep host-wide Nix zsh initialization from replacing the stub-only PATH.
    __ETC_ZSHENV_SOURCED: '1',
    PATH: `${bin}:${inheritedEnv.PATH}`,
    HOME: directory,
    ASC_KEY_ID: 'SYNTHETIC1',
    ASC_ISSUER_ID: 'synthetic-issuer',
    ASC_KEY_PATH: key,
    ASC_PRIVATE_KEY: sentinel,
    APPLE_DEVELOPMENT_TEAM: 'SYNTHETIC1',
    UNWIRED_GOOGLE_CLIENT_ID: '123-test.apps.googleusercontent.com',
    UNWIRED_CONVEX_URL: 'https://synthetic.convex.cloud',
    UNWIRED_GMAIL_PUBSUB_TOPIC: 'projects/synthetic/topics/gmail-push',
    UNWIRED_BUILD_NUMBER: number,
  };
  if (dotenv) {
    const fields = Object.entries(env).filter(
      ([name]) =>
        ![
          'PATH',
          'HOME',
          'ASC_PRIVATE_KEY',
          'UNWIRED_BUILD_NUMBER',
          '__ETC_ZSHENV_SOURCED',
        ].includes(name),
    );
    writeFileSync(
      path.join(checkout, '.env.local'),
      `${fields.map(([name, value]) => `${name}=${JSON.stringify(value)}`).join('\n')}\nUNRELATED_SECRET=NEVER_INHERIT\n`,
    );
    const localNames = new Set(fields.map(([name]) => name));
    env = Object.fromEntries(
      Object.entries(env).filter(([name]) => !localNames.has(name)),
    );
  }
  const stub = `#!${process.execPath}
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
const base = ${JSON.stringify(directory)};
const checkout = ${JSON.stringify(checkout)};
const scenario = ${JSON.stringify(scenario)};
const command = path.basename(process.argv[1]);
const args = process.argv.slice(2);
const value = (flag) => args[args.indexOf(flag) + 1];
const record = (name, text) => fs.appendFileSync(path.join(base, name), text + '\\n');
if (process.env.UNRELATED_SECRET) throw Error('unrelated dotenv secret reached build');
if (command === 'codesign') {
  if (args.includes('--verify')) process.exit(0);
  if (args.includes('--entitlements') && process.env.SWIFT_TEST) {
    const mac = args.at(-1).includes('macos.xcarchive');
    const id = mac ? 'com.apple.application-identifier' : 'application-identifier';
    const push = mac ? 'com.apple.developer.aps-environment' : 'aps-environment';
    console.log('<?xml version="1.0"?><plist version="1.0"><dict><key>' + id + '</key><string>SYNTHETIC1.dev.unwired.mail</string><key>' + push + '</key><string>' + (scenario === 'wrong-push' ? 'missing' : 'development') + '</string><key>com.apple.developer.applesignin</key><array><string>Default</string></array><key>com.apple.security.app-sandbox</key><true/></dict></plist>');
    process.exit(0);
  }
  if (scenario === 'unsigned-archive') { console.log('code object is not signed at all'); process.exit(1); }
  if (args.includes('--entitlements')) { console.log('<?xml version="1.0"?><plist version="1.0"><dict><key>application-identifier</key><string>SYNTHETIC1.dev.unwired.mail</string></dict></plist>'); process.exit(0); }
  const prefix = args.find(arg => arg.startsWith('--extract-certificates=')).slice('--extract-certificates='.length);
  fs.copyFileSync(path.join(base, scenario === 'other-identity' ? 'other.der' : 'prepared.der'), prefix + '0');
}
if (command === 'git' && args.includes('rev-parse')) console.log(${JSON.stringify(sha)});
if (command === 'git' && args.includes('status') && process.env.STUB_DIRTY_WORKTREE) console.log(' M tracked-file');
if (command === 'git' && args.includes('status') && process.env.STUB_GIT_FAILURE) process.exit(128);
if (command === 'pod') {
  record('commands', 'pod install');
  if (process.cwd() !== path.join(checkout, 'apps/mobile/ios')) throw Error('Expo Pods require the generated iOS project directory');
  record('pod-attempts', process.cwd());
  const attempts = fs.readFileSync(path.join(base, 'pod-attempts'), 'utf8').trim().split('\\n').length;
  if (scenario === 'pod-failure') {
    const runs = fs.readdirSync(path.join(checkout, 'artifacts/testflight'));
    for (const host of ['ios', 'macos']) {
      fs.mkdirSync(path.join(checkout, 'artifacts/testflight', runs[0], host + '-DerivedData'), { recursive: true });
    }
    process.exit(77);
  }
  if (scenario === 'pod-retry' && attempts < 3) process.exit(77);
}
if (command === 'pnpm' && args.includes('exec')) {
  const { spawnSync } = await import('node:child_process');
  const result = spawnSync(${JSON.stringify(process.execPath)}, args.slice(args.indexOf('node') + 1), { cwd: value('--dir'), env: process.env, stdio: 'inherit' });
  process.exit(result.status ?? 1);
}
if (command === 'pnpm' && args.includes('native:generate') && args.includes('@private-email/macos')) {
  fs.writeFileSync(path.join(base, 'generated-profile'), process.env.UNWIRED_MAC_PROFILE ?? '');
}
if (command === 'xcodebuild') {
  const swift = !!process.env.SWIFT_TEST;
  const mode = ${JSON.stringify(reportingMode(scenario))};
  const flag = mode.nativeQualified ? '1' : '0';
  if (process.env.UNWIRED_ERROR_REPORTING_CHANNEL !== mode.channel || process.env.UNWIRED_ERROR_REPORTING_QUALIFICATION !== flag ||
    process.env.UNWIRED_NATIVE_ERROR_REPORTING_QUALIFIED !== flag) throw Error('TestFlight archive lacks its reporting configuration');
  record('commands', args[0]);
  if (process.env.ASC_PRIVATE_KEY) console.log(process.env.ASC_PRIVATE_KEY);
  if (args[0] === '-exportArchive') {
    if (!fs.readFileSync(value('-exportOptionsPlist'), 'utf8').includes('<key>testFlightInternalTestingOnly</key><' + (swift || mode.nativeQualified) + '/>')) throw Error('Export does not match the internal testing scope');
    if (scenario === 'export-failure') { console.log('unexpected ordinary signing failure'); process.exit(65); }
    process.exit(0);
  }
  const derived = value('-derivedDataPath');
  fs.mkdirSync(derived, { recursive: true });
  fs.writeFileSync(path.join(derived, 'owned'), '');
  // One pod, one Swift package and their licences, as an archive build leaves them.
  if (!swift) {
  const pods = path.join(path.dirname(value('-workspace')), 'Pods');
  fs.mkdirSync(path.join(pods, 'Target Support Files/Pods-UnwiredMail'), { recursive: true });
  fs.writeFileSync(path.join(pods, 'Manifest.lock'), scenario === 'native-licence-failure' ? 'unreadable' : 'PODS:\\n  - AppAuth (3.0.0)\\n\\nCOCOAPODS: 1.17.0\\n');
  fs.writeFileSync(path.join(pods, 'Target Support Files/Pods-UnwiredMail/Pods-UnwiredMail-acknowledgements.plist'), '<?xml version="1.0"?><plist version="1.0"><dict><key>PreferenceSpecifiers</key><array><dict><key>Title</key><string>AppAuth</string><key>License</key><string>Apache-2.0</string><key>FooterText</key><string>Apache permission text</string></dict></array></dict></plist>');
  }
  fs.mkdirSync(path.join(derived, 'SourcePackages/checkouts/swift-log'), { recursive: true });
  fs.writeFileSync(path.join(derived, 'SourcePackages/checkouts/swift-log/LICENSE.txt'), 'Apache permission text');
  fs.writeFileSync(path.join(derived, 'SourcePackages/workspace-state.json'), JSON.stringify({ object: { dependencies: [{ packageRef: { identity: 'swift-log', location: 'https://github.com/apple/swift-log.git' }, state: { checkoutState: { revision: 'c'.repeat(40), version: '1.6.4' } }, subpath: 'swift-log' }] } }));
  if (scenario === 'archive-failure') { console.log('unexpected ordinary signing failure'); process.exit(65); }
  if (scenario === 'interrupted') { process.kill(process.ppid, 'SIGTERM'); process.exit(143); }
  if (scenario === 'missing-app') process.exit(0);
  const host = value('-archivePath').includes('macos.xcarchive') ? 'macos' : 'ios';
  const profile = args.find(arg => arg.startsWith('PROVISIONING_PROFILE_SPECIFIER='))?.slice('PROVISIONING_PROFILE_SPECIFIER='.length)
    ?? (!swift && host === 'macos' ? fs.readFileSync(path.join(base, 'generated-profile'), 'utf8') : '');
  if (args.includes('CODE_SIGN_STYLE=Automatic') && profile) { console.log('Conflicting automatic signing and manual provisioning profile'); process.exit(65); }
  const app = path.join(value('-archivePath'), 'Products/Applications/UnwiredMail.app');
  const info = path.join(app, host === 'ios' ? 'Info.plist' : 'Contents/Info.plist');
  fs.mkdirSync(path.dirname(info), { recursive: true });
  const fields = { CFBundleVersion: process.env.UNWIRED_BUILD_NUMBER, CFBundleShortVersionString: '0.1.0', CFBundleIdentifier: 'dev.unwired.mail', CFBundleExecutable: 'UnwiredMail', UnwiredCommit: process.env.UNWIRED_COMMIT, UnwiredConvexURL: process.env.UNWIRED_CONVEX_URL, GIDClientID: process.env.UNWIRED_GOOGLE_CLIENT_ID, UnwiredGmailTopic: process.env.UNWIRED_GMAIL_PUBSUB_TOPIC, UnwiredErrorReportingChannel: process.env.UNWIRED_ERROR_REPORTING_CHANNEL, UnwiredNativeErrorReportingQualified: mode.nativeQualified };
  if (scenario === 'qualified-reporting') fields.UnwiredNativeErrorReportingQualified = true;
  if (scenario === 'unqualified-reporting') fields.UnwiredNativeErrorReportingQualified = false;
  if (scenario === 'mock-plist') fields.UnwiredMockScenario = 'open-read-relaunch';
  if (scenario === 'wrong-backend') fields.UnwiredConvexURL = 'https://wrong.convex.cloud';
  if (scenario === 'missing-topic') delete fields.UnwiredGmailTopic;
  if (scenario === 'wrong-sha') fields.UnwiredCommit = 'b'.repeat(40);
  if (scenario === 'wrong-number') fields.CFBundleVersion = '1';
  fs.writeFileSync(info, '<?xml version="1.0"?><plist version="1.0"><dict>' + Object.entries(fields).map(([key, val]) => '<key>' + key + '</key>' + (typeof val === 'boolean' ? '<' + val + '/>' : '<string>' + val + '</string>')).join('') + '</dict></plist>');
  const resources = host === 'ios' ? app : path.join(app, 'Contents/Resources');
  const executable = host === 'ios' ? path.join(app, 'UnwiredMail') : path.join(app, 'Contents/MacOS/UnwiredMail');
  fs.mkdirSync(resources, { recursive: true }); fs.mkdirSync(path.dirname(executable), { recursive: true });
  // The inventory reads the executable's linked libraries and symbols.
  if (scenario === 'native-test-path') fs.writeFileSync(executable, 'UNWIRED_LIFECYCLE_PATH');
  else fs.copyFileSync('/usr/bin/true', executable);
  if (swift) {
    if (host === 'ios' && scenario !== 'missing-orientations') {
      const orientations = ['Portrait', 'PortraitUpsideDown', 'LandscapeLeft', 'LandscapeRight'].map(side => 'UIInterfaceOrientation' + side);
      execFileSync('plutil', ['-insert', 'UISupportedInterfaceOrientations~ipad', '-json', JSON.stringify(orientations), info]);
    }
    if (!args.includes('-project') || value('-scheme') !== (host === 'ios' ? 'UnwiredMobile' : 'UnwiredMac') || args.some(arg => arg.startsWith('SOURCEMAP_FILE='))) throw Error('Wrong Swift archive');
    const editor = path.join(checkout, 'packages/draft-editor/dist');
    fs.mkdirSync(path.join(editor, 'node_modules/editor'), { recursive: true });
    fs.writeFileSync(path.join(editor, 'page.sources.json'), JSON.stringify({ sources: ['node_modules/editor/index.js'] }));
    fs.writeFileSync(path.join(editor, 'node_modules/editor/package.json'), JSON.stringify({ name: 'editor', version: '1.0.0', license: 'MIT' }));
    fs.writeFileSync(path.join(resources, 'Editor.html'), '<html></html>');
    fs.writeFileSync(path.join(resources, 'Assets.car'), 'icon');
    fs.writeFileSync(path.join(resources, 'PrivacyInfo.xcprivacy'), '<?xml version="1.0"?><plist version="1.0"><dict><key>NSPrivacyTracking</key><false/></dict></plist>');
    fs.writeFileSync(path.join(resources, 'ThirdPartyNotices.txt'), 'notices');
    const { createHash } = await import('node:crypto');
    fs.writeFileSync(path.join(resources, 'ThirdPartyNotices.json'), JSON.stringify({
      sha256: createHash('sha256').update('notices').digest('hex'),
      components: [{ id: 'npm:editor@1.0.0' }, { id: 'swift:swift-log@1.6.4' }], unresolved: [],
    }));
    // Xcode embeds a static framework as a library without code or symbols.
    const framework = path.join(host === 'ios' ? app : path.join(app, 'Contents'), 'Frameworks/Sentry.framework');
    const library = path.join(framework, 'Sentry');
    const dsym = path.join(value('-archivePath'), 'dSYMs/Sentry.framework.dSYM');
    fs.mkdirSync(framework, { recursive: true });
    fs.writeFileSync(path.join(framework, 'Info.plist'), '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>Sentry</string></dict></plist>');
    execFileSync('xcrun', ['clang', '-dynamiclib', '-g', '-arch', 'arm64', '-arch', 'x86_64', '-x', 'c', '-', '-o', library], { input: scenario.endsWith('-symbols') ? 'int shipped(void) { return 2; }' : '' });
    // Symbols for one shipped architecture do not cover the other.
    if (scenario === 'mismatched-symbols') execFileSync('xcrun', ['dsymutil', '-arch', 'arm64', library, '-o', dsym]);
    if (scenario === 'fixture') fs.writeFileSync(path.join(resources, 'renamed'), 'pilot-archive-v1');
    process.exit(0);
  }
  fs.writeFileSync(path.join(resources, 'main.jsbundle'), 'production bundle');
  fs.writeFileSync(path.join(resources, 'PrivacyInfo.xcprivacy'), scenario === 'inventory-failure' ? 'unreadable' : '<?xml version="1.0"?><plist version="1.0"><dict><key>NSPrivacyTracking</key><false/></dict></plist>');
  // Expo lists sources from the Metro server root, the checkout.
  const sources = ['/vendor/react@19.3.0/node_modules/react/index.js', 'react-native@0.88.2/node_modules/react-native/index.js', 'effect@4.2.1/index.js', 'react-native-screens/src/components/gamma/split/SplitHost.tsx', '/mail-core/src/index.ts', '/mail-core/src/theme.ts'];
  if (scenario === 'mock-bundle') sources.push('/mail-core/src/testing/mock.ts');
  const sourcesContent = sources.map(source => source.endsWith('/mail-core/src/index.ts') ? fs.readFileSync(path.join(checkout, 'packages/mail-core/src/index.ts'), 'utf8') : source.endsWith('/mail-core/src/theme.ts') ? fs.readFileSync(path.join(checkout, 'packages/mail-core/src/theme.ts'), 'utf8') : null);
  const map = args.find(arg => arg.startsWith('SOURCEMAP_FILE='))?.slice('SOURCEMAP_FILE='.length);
  if (map && scenario !== 'missing-map') {
    fs.mkdirSync(path.dirname(map), { recursive: true }); fs.writeFileSync(map, JSON.stringify({ sources, sourcesContent }));
    for (const source of sources.filter(source => source.includes('/node_modules/'))) {
      const folder = path.join(source.startsWith('/') ? checkout : path.dirname(map), path.dirname(source));
      fs.mkdirSync(folder, { recursive: true });
      fs.writeFileSync(path.join(folder, 'package.json'), scenario === 'licence-failure' ? 'unreadable' : JSON.stringify({ name: path.basename(folder), version: '1.0.0', license: 'MIT' }));
    }
    if (host === 'macos') {
      fs.copyFileSync(map, path.join(checkout, 'apps/macos/dist/main.jsbundle.map'));
      fs.writeFileSync(path.join(checkout, 'apps/macos/dist/main.jsbundle'), scenario === 'stale-mac-bundle' ? 'different bundle' : 'production bundle');
    }
  }
}
`;
  for (const command of ['pnpm', 'pod', 'git', 'xcodebuild', 'codesign']) {
    writeFileSync(path.join(bin, command), stub, { mode: 0o755 });
  }
  return { directory, checkout, env };
}

for (const [scenario, refusal, platforms] of [
  ['success'],
  ['archive-only'],
  ['other-identity', /not signed by the prepared identity/u],
  ['wrong-backend', /unexpected archive configuration/u],
  ['wrong-sha', /unexpected archive configuration/u],
  ['wrong-number', /unexpected archive configuration/u],
  ['wrong-push', /Unexpected signing entitlements/u],
  ['missing-orientations', /Missing iPad multitasking orientations/u, ['ios']],
  ['fixture', /Test support or legacy runtime/u],
  ['missing-symbols', /Missing symbols for Sentry\.framework/u],
  ['mismatched-symbols', /Mismatched symbols for Sentry\.framework/u],
]) {
  for (const platform of platforms ?? (refusal ? ['ios', 'macos'] : ['both'])) {
    test(
      `Swift TestFlight archive: ${scenario}, ${platform}`,
      { skip: process.platform !== 'darwin' },
      () => {
        const { directory, checkout, env } = fixture(scenario);
        try {
          const result = spawnSync(
            '/bin/zsh',
            [
              'scripts/testflight.zsh',
              platform,
              // Uploads name no client: Swift is the default.
              ...(scenario === 'archive-only'
                ? ['--swift', '--archive-only']
                : []),
            ],
            {
              cwd: checkout,
              env: {
                ...env,
                TESTFLIGHT_IDENTITY_SHA1: identity,
                SWIFT_TEST: '1',
                UNWIRED_NATIVE_BUILD_LOCK: '0',
              },
              encoding: 'utf8',
            },
          );
          const commands = readFileSync(
            path.join(directory, 'commands'),
            'utf8',
          );
          if (refusal) {
            assert.equal(result.status, 1, scenario);
            assert.match(result.stderr, refusal);
            assert.equal(commands, 'archive\n');
          } else {
            assert.equal(result.status, 0, scenario + result.stderr);
            const steps =
              scenario === 'success'
                ? 'archive\n-exportArchive\n'
                : 'archive\n';
            assert.equal(commands, steps.repeat(2));
            const evidence = path.join(checkout, 'artifacts/testflight');
            const [run] = readdirSync(evidence);
            for (const [host, frameworks] of [
              ['ios', 'Frameworks'],
              ['macos', 'Contents/Frameworks'],
            ]) {
              const archive = path.join(evidence, run, `${host}.xcarchive`);
              const [library, dsym] = [
                `Products/Applications/UnwiredMail.app/${frameworks}/Sentry.framework/Sentry`,
                'dSYMs/Sentry.framework.dSYM',
              ].map((file) =>
                spawnSync(
                  'xcrun',
                  ['dwarfdump', '--uuid', path.join(archive, file)],
                  { encoding: 'utf8' },
                ).stdout.match(/^UUID: \S+ \(\S+\)/gmu),
              );
              assert.equal(library?.length, 2);
              assert.deepEqual(dsym, library);
            }
          }
        } finally {
          rmSync(directory, { recursive: true, force: true });
        }
      },
    );
  }
}

for (const [scenario, platform, expected, workflowRevision] of [
  ['success', 'both', 0],
  ['success', 'ios', 0],
  ['success', 'macos', 0],
  ['signed', 'both', 0],
  ['unsigned-archive', 'ios', 1],
  ['other-identity', 'macos', 1],
  ['signed', 'both', 0, true],
  ['other-identity', 'macos', 1, true],
  ['local-profile', 'macos', 0],
  ['pod-retry', 'ios', 0],
  ['pod-failure', 'both', 1],
  ['archive-failure', 'ios', 1],
  ['export-failure', 'ios', 1],
  ['inventory-failure', 'ios', 1],
  ['licence-failure', 'macos', 1],
  ['native-licence-failure', 'ios', 1],
  ['interrupted', 'ios', 143],
  ['missing-app', 'ios', 1],
  ['mock-plist', 'ios', 1],
  ['mock-bundle', 'ios', 1],
  ['native-test-path', 'macos', 1],
  ['wrong-backend', 'ios', 1],
  ['missing-topic', 'ios', 1],
  ['missing-topic', 'macos', 1],
  ['wrong-sha', 'ios', 1],
  ['wrong-number', 'ios', 1],
  ['missing-map', 'ios', 1],
  ['stale-mac-bundle', 'macos', 1],
  ['qualified-reporting', 'ios', 1],
  ['qualification', 'both', 0],
  ['qualification', 'macos', 0, true],
  ['unqualified-reporting', 'ios', 1],
]) {
  test(
    `TestFlight runner protects release boundary: ${scenario}, ${platform}${workflowRevision ? ', older build ref' : ''}`,
    { skip: process.platform !== 'darwin' },
    // fallow-ignore-next-line complexity -- One table-driven case asserts every refusal and its cleanup together.
    () => {
      const { directory, checkout, env } = fixture(scenario, { dotenv: true });
      try {
        if (scenario === 'local-profile') {
          env.UNWIRED_MAC_PROFILE = '/installed/development.provisionprofile';
        }
        if (signedScenarios.has(scenario)) {
          env.TESTFLIGHT_IDENTITY_SHA1 = identity;
        }
        // Run from outside the checkout, as the script must not rely on it.
        const { client, qualification, channel, nativeQualified } =
          reportingMode(scenario);
        let args = [
          path.join(checkout, 'scripts/testflight.zsh'),
          platform,
          client,
        ];
        if (workflowRevision) {
          const tools = path.join(
            checkout,
            'artifacts/testflight/signing-tools/scripts',
          );
          mkdirSync(tools, { recursive: true });
          for (const name of [
            'testflight.zsh',
            'testflight-env.mjs',
            'archive-inventory.mjs',
            'licence-inventory.mjs',
            'notice-files.mjs',
            'native-licence-inventory.mjs',
            'archive-findings.mjs',
          ]) {
            cpSync(path.join(root, 'scripts', name), path.join(tools, name));
          }
          // Live App Store Connect keys are loaded: notes run from the tools copy.
          cpSync(
            path.join(checkout, 'scripts/testflight-notes.rb'),
            path.join(tools, 'testflight-notes.rb'),
          );
          writeFileSync(
            path.join(checkout, 'scripts/testflight-notes.rb'),
            'exit 98\n',
          );
          // The wrapper is covered separately; exercise the workflow's actual upload command.
          writeFileSync(path.join(tools, 'testflight-signing.zsh'), '"$@"\n');
          writeFileSync(
            path.join(checkout, 'scripts/testflight.zsh'),
            'exit 92\n',
          );
          writeFileSync(
            path.join(checkout, 'scripts/testflight-env.mjs'),
            'process.exit(93);\n',
          );
          writeFileSync(
            path.join(checkout, 'scripts/archive-inventory.mjs'),
            'process.exit(94);\n',
          );
          writeFileSync(
            path.join(checkout, 'scripts/licence-inventory.mjs'),
            'process.exit(95);\n',
          );
          writeFileSync(
            path.join(checkout, 'scripts/native-licence-inventory.mjs'),
            'process.exit(96);\n',
          );
          writeFileSync(
            path.join(checkout, 'scripts/archive-findings.mjs'),
            'process.exit(97);\n',
          );
          const workflow = readFileSync(
            path.join(root, '.github/workflows/testflight.yml'),
            'utf8',
          );
          const script = workflow
            .split('      - name: Archive and upload\n')[1]
            .split('        run: |\n')[1]
            .split('\n      - ')[0]
            .replaceAll(/^ {10}/gmu, '');
          env.RUNNER_TEMP = directory;
          env.HOST = platform;
          env.QUALIFICATION = qualification;
          args = ['-e', '-o', 'pipefail', '-c', script];
        }
        const result = spawnSync('/bin/zsh', args, {
          cwd: workflowRevision ? checkout : directory,
          env,
          encoding: 'utf8',
        });
        assert.equal(result.status, expected, result.stdout + result.stderr);
        const refusal = {
          'missing-topic': `Refusing to upload ${platform}: unexpected archive configuration`,
          'qualified-reporting': `Refusing to upload ${platform}: unexpected error reporting configuration`,
          'unqualified-reporting': `Refusing to upload ${platform}: unexpected error reporting configuration`,
        }[scenario];
        if (refusal) {
          assert.equal(result.stderr.trim(), refusal);
        }
        if (expected === 1 && signedScenarios.has(scenario)) {
          assert.equal(
            result.stderr.trim(),
            `Refusing to upload ${platform}: archive is not signed by the prepared identity`,
          );
        }
        const evidence = path.join(checkout, 'artifacts/testflight');
        const runs = readdirSync(evidence).filter(
          (name) => name !== 'signing-tools',
        );
        assert.equal(runs.length, 1);
        const run = path.join(evidence, runs[0]);
        assert.ok(!existsSync(path.join(run, 'ios-DerivedData')));
        assert.ok(!existsSync(path.join(run, 'macos-DerivedData')));
        for (const file of readdirSync(run).filter((name) => {
          if (name.endsWith('.log')) {
            return true;
          }
          return name === 'status.txt';
        })) {
          assert.ok(
            !readFileSync(path.join(run, file), 'utf8').includes(sentinel),
          );
        }
        const commands = readFileSync(path.join(directory, 'commands'), 'utf8');
        if (scenario.startsWith('pod-')) {
          assert.equal(
            readFileSync(path.join(directory, 'pod-attempts'), 'utf8'),
            `${path.join(checkout, 'apps/mobile/ios')}\n`.repeat(3),
          );
        }
        if (scenario === 'pod-failure') {
          assert.equal(commands, 'pod install\npod install\npod install\n');
          const status = readFileSync(path.join(run, 'status.txt'), 'utf8');
          assert.equal(
            status,
            `Source: ${sha}; build: ${number}; channel: testflight\nExit status: 1\n`,
          );
          assert.ok(!existsSync(path.join(directory, 'notes')));
        }
        if (expected === 0) {
          assert.ok(commands.includes('-exportArchive'));
          const hosts = platform === 'both' ? ['ios', 'macos'] : [platform];
          assert.deepEqual(
            readFileSync(path.join(run, 'status.txt'), 'utf8')
              .split('\n')
              .filter((line) => line.startsWith('Signed:')),
            scenario === 'signed'
              ? hosts.map(
                  (host) => `Signed: ${host}; prepared identity ${identity}`,
                )
              : [],
          );
          for (const host of hosts) {
            const { build, reporting, withoutPrivacyManifest } = decodeJson(
              readFileSync(path.join(run, `${host}-inventory.json`), 'utf8'),
            );
            assert.deepEqual(reporting, {
              channel,
              nativeQualified,
              backendConfigured: true,
            });
            assert.deepEqual(build, {
              bundleId: 'dev.unwired.mail',
              version: '0.1.0',
              buildNumber: number,
              commit: sha,
              platform: host,
            });
            assert.deepEqual(withoutPrivacyManifest, []);
            assert.deepEqual(
              decodeJson(
                readFileSync(path.join(run, `${host}-licences.json`), 'utf8'),
              ).packages.map(({ name, licence }) => `${name} ${licence}`),
              ['react MIT', 'react-native MIT'],
            );
            const native = decodeJson(
              readFileSync(
                path.join(run, `${host}-native-licences.json`),
                'utf8',
              ),
            );
            assert.deepEqual(
              [
                ...native.pods.map(({ name, licence }) => `${name} ${licence}`),
                ...native.swiftPackages.map(
                  (item) => `${item.identity} ${item.licenceFiles}`,
                ),
              ],
              ['AppAuth Apache-2.0', 'swift-log LICENSE.txt'],
            );
            const findings = decodeJson(
              readFileSync(path.join(run, `${host}-findings.json`), 'utf8'),
            );
            assert.deepEqual(findings.build, build);
            // The fixture's npm packages ship no licence file and its
            // Info.plist declares no encryption use.
            assert.deepEqual(
              findings.findings.map(
                ({ kind, subject }) => `${kind} ${subject}`,
              ),
              [
                'missing-licence-text npm react@1.0.0',
                'missing-licence-text npm react-native@1.0.0',
                'missing-bundled-notices .',
                'missing-encryption-declaration ITSAppUsesNonExemptEncryption',
              ],
            );
          }
          assert.deepEqual(
            readFileSync(path.join(run, 'status.txt'), 'utf8')
              .split('\n')
              .filter((line) => line.startsWith('Findings:')),
            hosts.map(
              (host) => `Findings: ${host}; 4 unresolved, 3 owner submissions`,
            ),
          );
          assert.ok(
            readFileSync(path.join(directory, 'notes'), 'utf8').includes(
              `${number} ${sha} ${channel}`,
            ),
          );
          assert.ok(
            readFileSync(path.join(run, 'status.txt'), 'utf8').startsWith(
              `Source: ${sha}; build: ${number}; channel: ${channel}\n`,
            ),
          );
        } else if (scenario !== 'export-failure') {
          assert.ok(!commands.includes('-exportArchive'));
        }
        if (scenario.endsWith('failure')) {
          assert.match(
            result.stderr,
            scenario === 'pod-failure'
              ? /CocoaPods installation failed/u
              : /Failed:/u,
          );
        }
        const log = {
          'licence-failure': /Failed: .*macos-licences\.log/u,
          'native-licence-failure': /Failed: .*ios-native-licences\.log/u,
        }[scenario];
        if (log) {
          assert.match(result.stderr, log);
        }
      } finally {
        rmSync(directory, { recursive: true, force: true });
      }
    },
  );
}

test(
  'release inputs fail before generation and environment overrides dotenv data',
  { skip: process.platform !== 'darwin' },
  () => {
    const { directory, checkout, env } = fixture('success', { dotenv: true });
    try {
      for (const invalid of [
        { UNWIRED_BUILD_NUMBER: '../escape' },
        { UNWIRED_MOCK_SCENARIO: 'open-read-relaunch' },
        { APPLE_DEVELOPMENT_TEAM: '<invalid>' },
        { UNWIRED_GMAIL_PUBSUB_TOPIC: '' },
        { UNWIRED_GMAIL_PUBSUB_TOPIC: 'gmail-push' },
        { UNWIRED_GMAIL_PUBSUB_TOPIC: 'projects/synthetic/topics/' },
        { STUB_DIRTY_WORKTREE: '1' },
        { STUB_GIT_FAILURE: '1' },
      ]) {
        const result = spawnSync(
          '/bin/zsh',
          ['scripts/testflight.zsh', 'ios'],
          {
            cwd: checkout,
            env: { ...env, ...invalid },
            encoding: 'utf8',
          },
        );
        assert.equal(result.status, 2, result.stderr);
        if ('UNWIRED_GMAIL_PUBSUB_TOPIC' in invalid) {
          assert.match(
            result.stderr,
            invalid.UNWIRED_GMAIL_PUBSUB_TOPIC
              ? /Invalid UNWIRED_GMAIL_PUBSUB_TOPIC/u
              : /Missing UNWIRED_GMAIL_PUBSUB_TOPIC/u,
          );
        }
        assert.ok(!existsSync(path.join(directory, 'commands')));
      }
      for (const args of [
        ['bogus'],
        ['ios', '--bogus'],
        ['ios', '--qualification', 'extra'],
      ]) {
        const result = spawnSync(
          '/bin/zsh',
          ['scripts/testflight.zsh', ...args],
          {
            cwd: checkout,
            env,
            encoding: 'utf8',
          },
        );
        assert.equal(result.status, 2);
        assert.match(result.stderr, /Usage:/u);
      }
    } finally {
      rmSync(directory, { recursive: true, force: true });
    }
  },
);

test('TestFlight rejects tracked changes and untracked source files before generation', () => {
  const { directory, checkout, env } = fixture('success');
  try {
    // Exercise real Git status, including a user setting that hides untracked files.
    rmSync(path.join(directory, 'bin/git'));
    const git = (...args) => {
      const result = spawnSync('git', args, {
        cwd: checkout,
        env,
        encoding: 'utf8',
      });
      assert.equal(result.status, 0, result.stderr);
    };
    writeFileSync(
      path.join(checkout, '.gitignore'),
      'node_modules/\nartifacts/\n.env.local\n',
    );
    git('init');
    git('add', '.');
    git(
      '-c',
      'user.name=TestFlight fixture',
      '-c',
      'user.email=testflight@example.invalid',
      '-c',
      'commit.gpgsign=false',
      'commit',
      '-m',
      'Fixture',
    );
    git('config', 'status.showUntrackedFiles', 'no');
    // Stop at generation so no Apple tools or provider credentials are needed.
    writeFileSync(
      path.join(directory, 'bin/pnpm'),
      '#!/bin/sh\necho GENERATION_REACHED\nexit 77\n',
    );
    const run = (expected) => {
      const result = spawnSync(
        '/bin/zsh',
        ['scripts/testflight.zsh', 'ios', '--legacy'],
        {
          cwd: checkout,
          env: { ...env, UNWIRED_TESTFLIGHT_ENV_LOADED: '1' },
          encoding: 'utf8',
        },
      );
      assert.equal(result.status, expected, result.stdout + result.stderr);
      assert.equal(
        result.stdout.includes('GENERATION_REACHED'),
        expected === 77,
      );
      if (expected === 2) {
        assert.match(
          result.stderr,
          /tracked changes and non-ignored untracked files/u,
        );
        assert.ok(!existsSync(path.join(checkout, 'artifacts')));
      } else {
        rmSync(path.join(checkout, 'artifacts'), { recursive: true });
      }
    };
    run(77);
    writeFileSync(path.join(checkout, '.env.local'), 'IGNORED_FIXTURE=1\n');
    run(77);
    const source = path.join(checkout, 'new-source');
    mkdirSync(source);
    writeFileSync(path.join(source, 'input.js'), 'export const input = 1;\n');
    run(2);
    git('add', 'new-source');
    run(2);
    git('reset', '--', 'new-source');
    rmSync(source, { recursive: true });
    writeFileSync(path.join(checkout, 'apps/mobile/package.json'), '{}\n');
    run(2);
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
});

test('Only a dispatched TestFlight run builds for error reporting qualification', () => {
  const workflow = readFileSync(
    path.join(root, '.github/workflows/testflight.yml'),
    'utf8',
  );
  const [triggers] = workflow.split('\npermissions:\n');
  const [dispatch, call] = triggers.split('\n  workflow_call:\n');
  assert.match(
    dispatch,
    /\n {6}qualification:\n {8}description: .*\n {8}type: boolean\n {8}default: false$/u,
  );
  // Nightly and release uploads cannot ask for one.
  assert.doesNotMatch(call, /qualification/u);
  assert.doesNotMatch(
    readFileSync(path.join(root, '.github/workflows/release.yml'), 'utf8'),
    /qualification/u,
  );
  assert.match(
    workflow,
    /\n {10}QUALIFICATION: \$\{\{ inputs\.qualification == true && '--qualification' \|\| '' \}\}\n/u,
  );
});

test('Each TestFlight trigger uploads its client', () => {
  const workflow = readFileSync(
    path.join(root, '.github/workflows/testflight.yml'),
    'utf8',
  );
  const [dispatch, call] = workflow
    .split('\npermissions:\n')[0]
    .split('\n  workflow_call:\n')
    .map((trigger) => ({
      client: /\n {6}client:\n(?: {8}.*\n)*? {8}default: (?<client>\w+)/u.exec(
        trigger,
      )?.groups?.client,
    }));
  const expression = (name) =>
    new RegExp(`\\n +${name}: \\$\\{\\{ (?<value>.*) \\}\\}\\n`, 'u').exec(
      workflow,
    )?.groups?.value;
  const options = /scripts\/testflight\.zsh "\$HOST" (?<options>.*)\n/u.exec(
    workflow,
  )?.groups?.options;
  const symbolOptions =
    /upload-release-symbols\.mjs \\\n +--platform "\$HOST" (?<options>.*) \\\n/u.exec(
      workflow,
    )?.groups?.options;
  for (const [trigger, inputs, client] of [
    ['nightly', {}, '--swift'],
    ['dispatch', dispatch, '--swift'],
    ['legacy dispatch', { client: 'legacy' }, '--legacy'],
    [
      'qualification dispatch',
      { ...dispatch, qualification: true },
      '--qualification',
    ],
    ['versioned release', call, '--legacy'],
  ]) {
    // These expressions mean the same in JavaScript.
    const env = Object.fromEntries(
      ['SWIFT_CLIENT', 'QUALIFICATION'].map((name) => [
        name,
        runInNewContext(expression(name), { inputs }),
      ]),
    );
    const result = spawnSync(
      '/bin/sh',
      ['-c', `echo ${options}; echo ${symbolOptions}`],
      {
        env,
        encoding: 'utf8',
      },
    );
    // Legacy symbol uploads also send Hermes maps, so only Swift passes its flag.
    const symbols = client === '--swift' ? client : '';
    assert.equal(result.stdout, `${client}\n${symbols}\n`, trigger);
  }
  // The release names no client, so it takes the workflow_call default.
  assert.doesNotMatch(
    readFileSync(path.join(root, '.github/workflows/release.yml'), 'utf8'),
    /\n +client:/u,
  );
});

test('TestFlight notes authenticate and update the exact build without network access', () => {
  const result = spawnSync('ruby', ['scripts/testflight-notes.test.rb'], {
    cwd: root,
    env: { PATH: inheritedEnv.PATH },
    encoding: 'utf8',
  });
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.match(result.stdout, /Passed TestFlight notes contracts/u);
});

test('Development signing reuses and renews certificates without network access', () => {
  const result = spawnSync(
    'ruby',
    ['scripts/testflight-certificates.test.rb'],
    {
      cwd: root,
      env: { PATH: inheritedEnv.PATH },
      encoding: 'utf8',
    },
  );
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.match(result.stdout, /Passed TestFlight certificate contracts/u);
});

// Runs the preflight step script with a stub helper that checks the key file it received.
function preflight(script, scenario) {
  const directory = mkdtempSync(
    path.join(root, 'scratchpad/testflight-preflight-'),
  );
  try {
    const bin = path.join(directory, 'bin');
    mkdirSync(bin);
    writeFileSync(
      path.join(bin, 'ruby'),
      `#!${process.execPath}
import fs from 'node:fs';
if (process.env.HOME !== process.env.RUNNER_TEMP) throw Error('Missing isolated home');
if (process.env.ASC_PRIVATE_KEY || process.env.TESTFLIGHT_SIGNING_KEY) throw Error('Private key leaked to helper environment');
if ((fs.statSync(process.env.TESTFLIGHT_SIGNING_KEY_PATH).mode & 0o077) !== 0) throw Error('Signing key permissions too broad');
if (fs.readFileSync(process.env.TESTFLIGHT_SIGNING_KEY_PATH, 'utf8').trim() !== ${JSON.stringify(sentinel)}) throw Error('Signing key not written');
if ((fs.statSync(process.env.ASC_KEY_PATH).mode & 0o077) !== 0) throw Error('Private key permissions too broad');
if (fs.readFileSync(process.env.ASC_KEY_PATH, 'utf8').trim() !== ${JSON.stringify(sentinel)}) throw Error('Private key not written');
if (${JSON.stringify(scenario)}.startsWith('SIG')) process.kill(process.ppid, ${JSON.stringify(scenario)});
process.exit(${scenario === 'failure' ? 1 : 0});
`,
      { mode: 0o755 },
    );
    // Interrupt or fail after printf has written the key, before the helper starts.
    const setup = scenario.startsWith('setup-')
      ? `printf() { builtin printf "$@"; ${scenario === 'setup-failure' ? 'return 1' : `kill -s ${scenario.slice(6)} "$$"`}; }\n`
      : '';
    const result = spawnSync(
      '/bin/bash',
      [
        '-e',
        '-o',
        'pipefail',
        '-c',
        setup + script.replaceAll(/^ {10}/gmu, ''),
      ],
      {
        cwd: root,
        env: {
          __ETC_ZSHENV_SOURCED: '1',
          HOME: directory,
          PATH: `${bin}:${inheritedEnv.PATH}`,
          RUNNER_TEMP: directory,
          ASC_PRIVATE_KEY: sentinel,
          TESTFLIGHT_SIGNING_KEY: sentinel,
          GITHUB_OUTPUT: path.join(directory, 'outputs'),
        },
        encoding: 'utf8',
      },
    );
    return {
      status: result.status,
      output: result.stdout + result.stderr,
      retained: ['AuthKey.p8', 'signing.pem'].some((file) =>
        existsSync(path.join(directory, file)),
      ),
    };
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
}

test('Certificate preflight uses the workflow revision and removes both private keys on every exit', () => {
  const workflow = readFileSync(
    path.join(root, '.github/workflows/testflight.yml'),
    'utf8',
  );
  const certificates = workflow
    .split('\n  certificates:\n')[1]
    ?.split(/\n {2}[a-z0-9-]+:\n/u)[0];
  assert.ok(certificates, 'Missing certificate preflight');
  assert.match(
    certificates,
    /ref: \$\{\{ github\.sha \}\}/u,
    'Older build refs must not supply signing code',
  );
  const [, rawScript] = certificates.split('        run: |\n');
  const script = rawScript
    ?.split('\n')
    .filter((line) => line === '' || line.startsWith('          '))
    .join('\n');
  assert.ok(script, 'Missing certificate preflight command');
  assert.doesNotMatch(script, /posthog-cli/u);
  mkdirSync(path.join(root, 'scratchpad'), { recursive: true });
  for (const [scenario, expected] of [
    ['success', 0],
    ['failure', 1],
    ['SIGINT', 130],
    ['SIGTERM', 143],
    ['setup-failure', 1],
    ['setup-SIGINT', 130],
    ['setup-SIGTERM', 143],
  ]) {
    const { status, output, retained } = preflight(script, scenario);
    assert.equal(status, expected, output);
    assert.equal(retained, false, `${scenario} retained the private key`);
    assert.equal(
      output.includes(sentinel),
      false,
      'Private key reached diagnostics',
    );
  }
});

test('Signing wrapper imports the reusable identity and cleans up on every exit', () => {
  const result = spawnSync('ruby', ['scripts/testflight-signing.test.rb'], {
    cwd: root,
    env: { PATH: inheritedEnv.PATH },
    encoding: 'utf8',
  });
  assert.equal(result.status, 0, result.stdout + result.stderr);
  assert.match(result.stdout, /Passed TestFlight keychain contracts/u);
});

test(
  'TestFlight runner forwards external SwiftPM checkouts while keeping archive DerivedData ephemeral',
  { skip: process.platform !== 'darwin' },
  () => {
    const { directory, checkout, env } = fixture('success');
    try {
      const sourcePackages = path.join(directory, 'external-packages');
      mkdirSync(path.join(sourcePackages, 'checkouts/external-swift-pkg'), {
        recursive: true,
      });
      writeFileSync(
        path.join(sourcePackages, 'checkouts/external-swift-pkg/LICENSE.txt'),
        'Apache permission text',
      );
      writeFileSync(
        path.join(sourcePackages, 'workspace-state.json'),
        JSON.stringify({
          object: {
            dependencies: [
              {
                packageRef: {
                  identity: 'external-swift-pkg',
                  location: 'https://github.com/example/external-swift-pkg.git',
                },
                state: {
                  checkoutState: { revision: 'd'.repeat(40), version: '2.1.0' },
                },
                subpath: 'external-swift-pkg',
              },
            ],
          },
        }),
      );
      const xcodebuildPath = path.join(directory, 'bin/xcodebuild');
      writeFileSync(
        xcodebuildPath,
        readFileSync(xcodebuildPath, 'utf8').replace(
          "record('commands', args[0]);",
          "record('commands', args[0]);\n  record('xcodebuild-args', args.join(' '));",
        ),
        { mode: 0o755 },
      );
      const result = spawnSync(
        '/bin/zsh',
        [path.join(checkout, 'scripts/testflight.zsh'), 'ios', '--legacy'],
        {
          cwd: directory,
          env: {
            ...env,
            UNWIRED_SWIFT_SOURCE_PACKAGES: sourcePackages,
          },
          encoding: 'utf8',
        },
      );
      assert.equal(result.status, 0, result.stdout + result.stderr);
      const xcodeArgs = readFileSync(
        path.join(directory, 'xcodebuild-args'),
        'utf8',
      );
      assert.ok(
        xcodeArgs.includes(`-clonedSourcePackagesDirPath ${sourcePackages}`),
        xcodeArgs,
      );
      assert.ok(
        xcodeArgs.includes(`UNWIRED_SOURCE_PACKAGES=${sourcePackages}`),
        xcodeArgs,
      );
      const evidence = path.join(checkout, 'artifacts/testflight');
      const [run] = readdirSync(evidence);
      assert.equal(
        existsSync(path.join(evidence, run, 'ios-DerivedData')),
        false,
      );
      assert.equal(
        existsSync(path.join(sourcePackages, 'workspace-state.json')),
        true,
      );
      const nativeLicences = decodeJson(
        readFileSync(
          path.join(evidence, run, 'ios-native-licences.json'),
          'utf8',
        ),
      );
      assert.deepEqual(
        nativeLicences.swiftPackages.map(
          (item) => `${item.identity} ${item.licenceFiles}`,
        ),
        ['external-swift-pkg LICENSE.txt'],
      );
    } finally {
      rmSync(directory, { recursive: true, force: true });
    }
  },
);
