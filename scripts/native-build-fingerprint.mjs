// Computes a deterministic SHA-256 fingerprint of every input that affects Xcode
// project generation and CocoaPods installation for the mobile or macOS host.
// Usage: node scripts/native-build-fingerprint.mjs <mobile|macos> <configuration>
import { createHash } from 'node:crypto';
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import path from 'node:path';
import { argv, env, exit, stderr, stdout } from 'node:process';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));
const [host, configuration = 'Release'] = argv.slice(2);

if (host !== 'mobile' && host !== 'macos') {
  stderr.write(
    'Usage: node scripts/native-build-fingerprint.mjs <mobile|macos> <configuration>\n',
  );
  exit(2);
}

const hash = createHash('sha256');
hash.update(`v2\0host=${host}\0config=${configuration}\0`);

function addFile(relativePath, includeContent = true) {
  const absolute = path.join(root, relativePath);
  if (!existsSync(absolute)) {
    hash.update(`missing:${relativePath}\0`);
    return;
  }
  hash.update(`file:${relativePath}\0`);
  if (includeContent) {
    hash.update(readFileSync(absolute));
    hash.update('\0');
  }
}

function addDirectory(relativeDir, { includeContent, skipNames = new Set() }) {
  const absoluteDir = path.join(root, relativeDir);
  if (!existsSync(absoluteDir)) {
    hash.update(`missing-dir:${relativeDir}\0`);
    return;
  }
  const entries = readdirSync(absoluteDir).toSorted();
  for (const name of entries) {
    if (!skipNames.has(name) && !name.startsWith('.')) {
      const rel = path.join(relativeDir, name);
      const full = path.join(root, rel);
      const stats = statSync(full);
      if (stats.isDirectory()) {
        addDirectory(rel, { includeContent, skipNames });
      } else if (stats.isFile()) {
        addFile(rel, includeContent);
      }
    }
  }
}

function addEnv(names) {
  for (const name of names) {
    hash.update(`env:${name}=${env[name] ?? ''}\0`);
  }
}

const sharedFiles = [
  'pnpm-lock.yaml',
  'pnpm-workspace.yaml',
  'scripts/mock-mail-scenarios.json',
  'scripts/mock-mail-build.cjs',
  '.env.local',
];
for (const file of sharedFiles) {
  addFile(file);
}
addDirectory('patches', { includeContent: true });

const sharedEnv = [
  'UNWIRED_MOCK_SCENARIO',
  'UNWIRED_GOOGLE_CLIENT_ID',
  'UNWIRED_MICROSOFT_CLIENT_ID',
  'UNWIRED_CONVEX_URL',
  'UNWIRED_GMAIL_PUBSUB_TOPIC',
  'UNWIRED_BUILD_NUMBER',
  'UNWIRED_COMMIT',
  'UNWIRED_DEVELOPMENT_TEAM',
  'UNWIRED_ERROR_REPORTING_QUALIFICATION',
  'UNWIRED_NATIVE_ERROR_REPORTING_QUALIFIED',
  'UNWIRED_ERROR_REPORTING_CHANNEL',
];
addEnv(sharedEnv);

if (host === 'mobile') {
  // Include Expo's effective dotenv/mode controls and EXPO_PUBLIC_* variables,
  // excluding build-runner control variables such as UNWIRED_FORCE_REGENERATE or
  // UNWIRED_IOS_ARTIFACT_ROOT that do not change the generated workspace.
  addEnv([
    'NODE_ENV',
    'APP_VARIANT',
    'EXPO_NO_DOTENV',
    '__EXPO_CONFIG_MODE',
    'EAS_BUILD',
  ]);
  const expoPublicKeys = Object.keys(env)
    .filter((key) => key.startsWith('EXPO_PUBLIC_'))
    .toSorted();
  addEnv(expoPublicKeys);
  for (const file of [
    'apps/mobile/app.config.ts',
    'apps/mobile/package.json',
    'apps/mobile/.env',
    'apps/mobile/.env.local',
    'apps/mobile/.env.development',
    'apps/mobile/.env.development.local',
    'apps/mobile/.env.production',
    'apps/mobile/.env.production.local',
  ]) {
    addFile(file);
  }
  addDirectory('apps/mobile/plugins', { includeContent: true });
  // Expo config plugins copy native sources and localization catalogs into apps/mobile/ios.
  addDirectory('native', {
    includeContent: true,
    skipNames: new Set(['.build', 'DerivedData', 'node_modules']),
  });
  addDirectory('packages/localization/catalogs.bundle', {
    includeContent: true,
  });
  addDirectory('packages/localization/src/testing', { includeContent: true });
} else {
  addEnv(['UNWIRED_SIGNING_IDENTITY', 'UNWIRED_MAC_PROFILE']);
  if (env.UNWIRED_MAC_PROFILE && existsSync(env.UNWIRED_MAC_PROFILE)) {
    hash.update('mac-profile:');
    hash.update(readFileSync(env.UNWIRED_MAC_PROFILE));
    hash.update('\0');
  }
  for (const file of [
    'apps/macos/package.json',
    'apps/macos/scripts/create-project.rb',
    'apps/macos/scripts/cocoapods-paths.rb',
    'apps/macos/macos/Podfile',
    'apps/macos/macos/Podfile.lock',
    'apps/macos/macos/UnwiredMail/Info.plist',
    'apps/macos/macos/UnwiredMail/UnwiredMail.entitlements',
    'apps/macos/macos/UnwiredMail/UnwiredMail.adhoc.entitlements',
    'native/private-inbox/Package.swift',
    'native/private-inbox/Package.resolved',
  ]) {
    addFile(file);
  }
  // create-project.rb globs native/private-inbox source filenames when generating the project.
  addDirectory('native/private-inbox', {
    includeContent: false,
    skipNames: new Set(['.build', 'DerivedData', 'Tests', 'integration']),
  });
}

stdout.write(`${hash.digest('hex')}\n`);
