// Upload one signed archive's Hermes map and dSYM with the manifest from
// reporting-artifacts.mjs. Credentials stay in this process: preparation and
// the CLI version check run without them, and output is redacted.
import { spawnSync } from 'node:child_process';
import {
  appendFileSync,
  existsSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  readdirSync,
  rmSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';

import * as Schema from 'effect/Schema';

export const euHost = 'https://eu.posthog.com';
const cliVersion = '0.18.10';
const dropped = new Set([
  'POSTHOG_API_TOKEN',
  'POSTHOG_RELEASE_MODE',
  'POSTHOG_CLI_TOKEN',
  'POSTHOG_CLI_ENV_ID',
  'POSTHOG_CLI_DOTENV_FILE',
  'POSTHOG_CLI_DRY_RUN',
]);
const decodeManifest = Schema.decodeUnknownSync(
  Schema.fromJsonString(
    Schema.Struct({
      appVersion: Schema.String,
      build: Schema.String,
      uploadCommands: Schema.Array(Schema.Array(Schema.String)),
    }),
  ),
);

export function credentialFailure(env) {
  if (!/^phx_\S*$/u.test(env.POSTHOG_CLI_API_KEY)) {
    return 'POSTHOG_CLI_API_KEY is required; symbol upload cannot be skipped.';
  }
  if (!/^[0-9]{1,12}$/u.test(env.POSTHOG_CLI_PROJECT_ID)) {
    return 'POSTHOG_CLI_PROJECT_ID is required; symbol upload cannot be skipped.';
  }
  if (env.POSTHOG_CLI_HOST !== euHost) {
    return 'POSTHOG_CLI_HOST must be https://eu.posthog.com; symbol upload cannot be skipped.';
  }
  return null;
}

export function redact(text, key) {
  return key ? text.replaceAll(key, '[redacted]') : text;
}

export function uploadEnvironment(env) {
  const next = {};
  for (const [name, value] of Object.entries(env)) {
    if (!dropped.has(name)) {
      next[name] = value;
    }
  }
  next.POSTHOG_CLI_HOST = euHost;
  return next;
}

export function versionEnvironment(env) {
  const next = uploadEnvironment(env);
  delete next.POSTHOG_CLI_API_KEY;
  delete next.POSTHOG_CLI_PROJECT_ID;
  return next;
}

export function cliVersionMatches(output) {
  return /(?:^|\s)0\.18\.10(?:\s|$)/u.test(output);
}

export function uploadSucceeded(kind, status, output) {
  return (
    status === 0 &&
    !/No dSYM bundles found|No dSYMs to upload|nothing was uploaded/u.test(
      output,
    ) &&
    (kind === 'hermes' || output.includes('dSYM upload complete'))
  );
}

function plist(file, key) {
  const result = spawnSync(
    '/usr/libexec/PlistBuddy',
    ['-c', `Print :${key}`, file],
    { encoding: 'utf8' },
  );
  if (result.status !== 0) {
    throw new Error('Archive Info.plist is missing release coordinates.');
  }
  return result.stdout.trim();
}

function archiveSucceeded() {
  return process.env.ARCHIVE_STEP_OUTCOME === 'success';
}

function missingEvidence(pointer) {
  if (existsSync(pointer)) {
    return false;
  }
  if (archiveSucceeded()) {
    throw new Error('Symbol upload cannot find the uploaded archive.');
  }
  return true;
}

function ignoreUnuploaded(error) {
  if (archiveSucceeded()) {
    throw error;
  }
  if (
    error instanceof Error &&
    error.message.startsWith('Refusing to upload symbols:')
  ) {
    return null;
  }
  throw error;
}

function uploadedEvidence(pointer, platform, repoRoot) {
  if (missingEvidence(pointer)) {
    return null;
  }
  try {
    return evidenceDirectory(pointer, platform, repoRoot);
  } catch (error) {
    return ignoreUnuploaded(error);
  }
}

function evidenceDirectory(pointer, platform, repoRoot) {
  const recorded = readFileSync(pointer, 'utf8').trim();
  const evidence = realpathSync(recorded);
  const artifacts = realpathSync(path.join(repoRoot, 'artifacts/testflight'));
  if (
    evidence !== artifacts &&
    !evidence.startsWith(`${artifacts}${path.sep}`)
  ) {
    throw new Error(
      'Symbol evidence is outside the TestFlight artifact directory.',
    );
  }
  const status = readFileSync(path.join(evidence, 'status.txt'), 'utf8');
  if (!status.split('\n').includes(`Uploaded: ${platform}`)) {
    throw new Error(
      `Refusing to upload symbols: ${platform} was not uploaded from this archive.`,
    );
  }
  return evidence;
}

function macosLayout(app) {
  return {
    resources: path.join(app, 'Contents/Resources'),
    binary: path.join(app, 'Contents/MacOS/UnwiredMail'),
    info: path.join(app, 'Contents/Info.plist'),
  };
}

function iosLayout(app) {
  return {
    resources: app,
    binary: path.join(app, 'UnwiredMail'),
    info: path.join(app, 'Info.plist'),
  };
}

function archiveInputs(evidence, platform) {
  const archive = path.join(evidence, `${platform}.xcarchive`);
  const applications = path.join(archive, 'Products/Applications');
  const apps = readdirSync(applications).filter((name) =>
    name.endsWith('.app'),
  );
  if (apps.length !== 1) {
    throw new Error('Expected one archived app.');
  }
  const app = path.join(applications, apps[0]);
  const layout = platform === 'macos' ? macosLayout(app) : iosLayout(app);
  return {
    bundle: path.join(layout.resources, 'main.jsbundle'),
    map: path.join(evidence, `${platform}-sources/main.jsbundle.map`),
    binary: layout.binary,
    dsym: path.join(archive, 'dSYMs', `${apps[0]}.dSYM`),
    version: plist(layout.info, 'CFBundleShortVersionString'),
    build: plist(layout.info, 'CFBundleVersion'),
  };
}

function run(command, args, env) {
  return spawnSync(command, args, {
    cwd: tmpdir(),
    encoding: 'utf8',
    env,
    maxBuffer: 10 * 1024 * 1024,
  });
}

function combinedOutput(result) {
  return `${result.stdout ?? ''}${result.stderr ?? ''}`;
}

function readOptions() {
  const { values } = parseArgs({
    options: {
      platform: { type: 'string' },
      swift: { type: 'boolean' },
      'evidence-path': { type: 'string' },
      cli: { type: 'string' },
      help: { type: 'boolean' },
    },
  });
  if (values.help) {
    process.stdout.write(
      'Upload the signed archive Hermes map and dSYM, or only the dSYM with --swift. Requires POSTHOG_CLI_API_KEY, POSTHOG_CLI_PROJECT_ID and POSTHOG_CLI_HOST=https://eu.posthog.com.\n',
    );
    return null;
  }
  return values;
}

function requireCredentials() {
  const failure = credentialFailure(process.env);
  if (failure) {
    throw new Error(failure);
  }
  return process.env.POSTHOG_CLI_API_KEY;
}

function requirePaths(values) {
  if (!values['evidence-path'] || !values.cli) {
    throw new Error('Symbol upload requires --evidence-path and --cli.');
  }
  if (!path.isAbsolute(values.cli)) {
    throw new Error('PostHog CLI path must be absolute.');
  }
}

function requireCliVersion(cli) {
  const version = run(cli, ['--version'], versionEnvironment(process.env));
  if (version.status !== 0 || !cliVersionMatches(combinedOutput(version))) {
    throw new Error(
      `PostHog CLI ${cliVersion} is required before symbol upload.`,
    );
  }
}

function prepareArtifacts(request) {
  const preparation = run(
    process.execPath,
    [
      fileURLToPath(new URL('reporting-artifacts.mjs', import.meta.url)),
      '--platform',
      request.platform,
      '--version',
      request.inputs.version,
      '--build',
      request.inputs.build,
      ...(request.swift
        ? ['--swift']
        : ['--bundle', request.inputs.bundle, '--map', request.inputs.map]),
      '--binary',
      request.inputs.binary,
      '--dsym',
      request.inputs.dsym,
      '--output',
      request.output,
    ],
    versionEnvironment(process.env),
  );
  if (preparation.status !== 0) {
    throw new Error(
      preparation.stderr?.trim() || 'Release symbol preparation failed.',
    );
  }
  return decodeManifest(
    readFileSync(path.join(request.output, 'manifest.json'), 'utf8'),
  );
}

function runUpload(cli, command, context) {
  const { 3: kind } = command;
  const result = run(cli, command.slice(1), context.env);
  const outputText = redact(combinedOutput(result), context.key);
  process.stderr.write(outputText);
  if (!uploadSucceeded(kind, result.status, outputText)) {
    throw new Error(
      `${kind === 'hermes' ? 'Hermes source map' : 'dSYM'} upload did not finish.`,
    );
  }
}

function uploadPrepared(cli, commands, key) {
  const context = { env: uploadEnvironment(process.env), key };
  for (const command of commands) {
    runUpload(cli, command, context);
  }
}

function uploadArchive(values, key, evidence) {
  requireCliVersion(values.cli);
  const inputs = archiveInputs(evidence, values.platform);
  const parent = mkdtempSync(path.join(tmpdir(), 'unwired-symbols-'));
  const output = path.join(parent, 'prepared');
  try {
    const manifest = prepareArtifacts({
      platform: values.platform,
      swift: values.swift,
      inputs,
      output,
    });
    uploadPrepared(values.cli, manifest.uploadCommands, key);
    const symbols = values.swift ? 'dSYM' : 'Hermes map and dSYM';
    appendFileSync(
      path.join(evidence, 'status.txt'),
      `Symbols: ${values.platform}; ${symbols} uploaded\n`,
    );
    process.stdout.write(
      `Uploaded ${values.platform} ${symbols} for ${manifest.appVersion} (${manifest.build}).\n`,
    );
  } finally {
    rmSync(parent, { recursive: true, force: true });
  }
}

function openEvidence(values) {
  requirePaths(values);
  if (!['ios', 'macos'].includes(values.platform)) {
    throw new Error('Symbol upload platform must be ios or macos.');
  }
  return uploadedEvidence(
    values['evidence-path'],
    values.platform,
    process.cwd(),
  );
}

function main() {
  const values = readOptions();
  if (!values) {
    return;
  }
  const evidence = openEvidence(values);
  if (!evidence) {
    process.stdout.write('No uploaded archive; symbol upload not attempted.\n');
    return;
  }
  uploadArchive(values, requireCredentials(), evidence);
}

const invoked =
  process.argv[1] !== undefined &&
  import.meta.url === pathToFileURL(process.argv[1]).href;

if (invoked) {
  try {
    main();
  } catch (error) {
    const message =
      error instanceof Error ? error.message : 'Symbol upload failed.';
    process.stderr.write(
      `${redact(message, process.env.POSTHOG_CLI_API_KEY)}\n`,
    );
    process.exitCode = 1;
  }
}
