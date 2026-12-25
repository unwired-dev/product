import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const script = path.join(root, 'scripts/ci-skip-builds.sh');

const outputs = (...skipped) =>
  Object.fromEntries(
    ['skip', 'skip-expo', 'skip-client', 'skip-storage'].map((name) => [
      name,
      String(skipped.includes(name)),
    ]),
  );

let checkId = 0;
const check = (name, conclusion = 'success', id = 15_368) => ({
  id: (checkId += 1),
  name,
  conclusion,
  app: { id },
});

test('skips only the builds that a pull request cannot affect', (t) => {
  mkdirSync(path.join(root, 'scratchpad'), { recursive: true });
  const cwd = mkdtempSync(path.join(root, 'scratchpad/ci-skip-builds-'));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));
  const git = (...args) =>
    execFileSync('git', args, { cwd, encoding: 'utf8' }).trim();
  const commit = (files) => {
    for (const file of files) {
      mkdirSync(path.dirname(path.join(cwd, file)), { recursive: true });
      writeFileSync(path.join(cwd, file), `${file}\n`);
    }
    git('add', '.');
    git('commit', '-qm', files.join(' '));
    return git('rev-parse', 'HEAD');
  };
  git('init', '-q', '-b', 'main');
  git('config', 'user.email', 'ci@example.com');
  git('config', 'user.name', 'CI');
  const base = commit(['package.json']);
  const skip = (headSha, env = {}) => {
    const result = spawnSync('bash', [script], {
      cwd,
      encoding: 'utf8',
      env: {
        ...process.env,
        GITHUB_EVENT_NAME: 'pull_request',
        DRAFT: 'false',
        BASE_SHA: base,
        HEAD_SHA: headSha,
        ...env,
      },
    });
    return result.status === 0
      ? Object.fromEntries(
          result.stdout
            .trim()
            .split('\n')
            .map((line) => line.split('=')),
        )
      : `failed: ${result.status}${result.stdout}`;
  };

  const docs = commit([
    'docs/guide.md',
    'docs/image.png',
    '.agents/skills/probe/scripts/run.py',
    'README.md',
    'apps/mobile/README.md',
    '.changeset/probe.md',
  ]);
  git('update-ref', 'refs/remotes/origin/main', base);
  const local = () =>
    execFileSync('bash', [script, '--local'], { cwd, encoding: 'utf8' });
  assert.match(local(), /skip-storage=true/u);
  writeFileSync(path.join(cwd, 'untracked.swift'), 'new');
  assert.match(local(), /skip-storage=false/u);
  rmSync(path.join(cwd, 'untracked.swift'));
  writeFileSync(path.join(cwd, 'package.json'), 'edit');
  assert.match(local(), /skip-client=false/u);
  git('restore', 'package.json');
  git('switch', '-qc', 'code', base);
  const code = commit(['docs/guide.md', 'apps/mobile/src/app.ts']);
  const nested = commit(['apps/mobile/docs/notes.txt']);

  const all = outputs('skip', 'skip-expo', 'skip-client', 'skip-storage');

  assert.deepEqual(skip(docs), all);
  assert.deepEqual(skip(code), outputs('skip-storage'));
  assert.deepEqual(skip(nested, { BASE_SHA: code }), outputs('skip-storage'));
  assert.deepEqual(skip(code, { DRAFT: 'true' }), all);
  assert.deepEqual(skip(docs, { GITHUB_EVENT_NAME: 'schedule' }), outputs());
  // The workflow runs every job when detection fails.
  assert.equal(skip('0'.repeat(40)), 'failed: 128');

  for (const [files, ...skipped] of [
    [['scripts/new-helper.mjs']],
    [
      ['tools/system-category-benchmark/.mise.toml'],
      'skip',
      'skip-expo',
      'skip-client',
      'skip-storage',
    ],
    [['pnpm-lock.yaml'], 'skip-storage'],
    [['pnpm-workspace.yaml', 'pnpm-lock.yaml'], 'skip-storage'],
    [['native/private-inbox/Sources/PrivateInbox/Store.swift']],
    [['native/mail-client/Sources/Mail.swift'], 'skip-expo'],
    [['native/private-inbox/integration/test.zsh'], 'skip-expo'],
    [['.github/workflows/native.yml'], 'skip-expo'],
    [['apps/apple/iOS/App.swift'], 'skip-expo', 'skip-storage'],
    [['packages/mail-core/test/a.test.ts'], 'skip-expo', 'skip-storage'],
    [['packages/mail-core/src/a.ts'], 'skip-storage'],
    [['.github/workflows/mobile.yml'], 'skip-client', 'skip-storage'],
    [
      ['packages/convex/convex/a.ts', '.github/workflows/ci.yml'],
      'skip-expo',
      'skip-client',
      'skip-storage',
    ],
    [
      ['renovate.json', '.coderabbit.yaml'],
      'skip-expo',
      'skip-client',
      'skip-storage',
    ],
    // One path that a job reads is enough to run it.
    [['apps/apple/iOS/App.swift', 'apps/mobile/src/app.ts'], 'skip-storage'],
  ]) {
    git('switch', '-q', '--detach', base);
    assert.deepEqual(skip(commit(files)), outputs(...skipped), files.join(' '));
  }

  // Version-bump PRs from the same repository skip macOS jobs only when package.json edits are version-only.
  git('switch', '-q', '--detach', base);
  const manifestBase = commit([
    'apps/mobile/package.json',
    'apps/macos/package.json',
  ]);
  for (const manifest of [
    'apps/mobile/package.json',
    'apps/macos/package.json',
  ]) {
    writeFileSync(
      path.join(cwd, manifest),
      `${JSON.stringify(
        { name: manifest, version: '0.2.0', scripts: { build: 'a' } },
        null,
        2,
      )}\n`,
    );
  }
  git('add', '.');
  git('commit', '-qm', 'seed manifests');
  const seededBase = git('rev-parse', 'HEAD');
  for (const manifest of [
    'apps/mobile/package.json',
    'apps/macos/package.json',
  ]) {
    writeFileSync(
      path.join(cwd, manifest),
      `${JSON.stringify(
        { name: manifest, version: '0.2.1', scripts: { build: 'a' } },
        null,
        2,
      )}\n`,
    );
  }
  mkdirSync(path.join(cwd, '.changeset'), { recursive: true });
  writeFileSync(path.join(cwd, '.changeset/123-demo.md'), 'note\n');
  writeFileSync(path.join(cwd, 'apps/mobile/CHANGELOG.md'), '# 0.2.1\n');
  git('add', '.');
  git('commit', '-qm', 'Version packages');
  const versionBump = git('rev-parse', 'HEAD');
  const releaseEnv = {
    BASE_SHA: seededBase,
    GITHUB_REPOSITORY: 'unwired-dev/product',
    HEAD_REPO: 'unwired-dev/product',
    HEAD_REF: 'changeset-release/main',
  };
  assert.deepEqual(
    skip(versionBump, releaseEnv),
    outputs('skip-expo', 'skip-client', 'skip-storage'),
    'same-repo changeset-release/main version-only PR skips macOS jobs',
  );
  // A fork with the same branch name must not skip macOS jobs.
  assert.deepEqual(
    skip(versionBump, { ...releaseEnv, HEAD_REPO: 'fork-user/product' }),
    outputs('skip-storage'),
    'fork changeset-release/main PR does not skip macOS jobs',
  );
  // A script or dependency edit in package.json (even a nested "version" key) must not skip macOS jobs.
  writeFileSync(
    path.join(cwd, 'apps/mobile/package.json'),
    `${JSON.stringify(
      {
        name: 'apps/mobile/package.json',
        version: '0.2.1',
        scripts: { build: 'a', version: 'echo nested' },
      },
      null,
      2,
    )}\n`,
  );
  git('add', '.');
  git('commit', '-qm', 'add nested version script in manifest');
  const scriptChange = git('rev-parse', 'HEAD');
  assert.deepEqual(
    skip(scriptChange, releaseEnv),
    outputs('skip-storage'),
    'changeset-release/main with nested version key in package.json runs macOS jobs',
  );
  // A scheduled run on main never skips, even if release env vars were set.
  assert.deepEqual(
    skip(manifestBase, {
      ...releaseEnv,
      GITHUB_EVENT_NAME: 'schedule',
    }),
    outputs(),
  );

  // A push repeats no Swift job that passed on the merged pull request with the same files.
  const bin = path.join(cwd, 'bin');
  mkdirSync(bin);
  writeFileSync(
    path.join(bin, 'gh'),
    `#!/usr/bin/env bash
for argument; do
  case $argument in
    */commits/head/pulls) response=$HEAD_PULLS ;;
    */pulls) response=$PULLS ;;
    */git/commits/head) response=$HEAD_COMMIT ;;
    */check-runs*) response=$CHECK_RUNS ;;
  esac
done
[[ -n $response ]] && jq -r "\${@: -1}" <<<"$response"
`,
    { mode: 0o755 },
  );
  const push = ({
    tree = git('rev-parse', `${code}^{tree}`),
    merged = code,
    checks = [],
    ...env
  } = {}) =>
    skip(code, {
      GITHUB_EVENT_NAME: 'push',
      GITHUB_REPOSITORY: 'unwired-dev/product',
      GITHUB_SHA: code,
      GH_TOKEN: 'token',
      PATH: `${bin}:${process.env.PATH}`,
      PULLS: JSON.stringify([
        {
          merge_commit_sha: merged,
          base: { ref: 'main' },
          head: { sha: 'head' },
        },
      ]),
      HEAD_PULLS: JSON.stringify([
        { head: { sha: 'head' } },
        { head: { sha: 'child' } },
      ]),
      HEAD_COMMIT: JSON.stringify({ tree: { sha: tree } }),
      CHECK_RUNS: JSON.stringify({ check_runs: checks }),
      ...env,
    });
  const checks = [
    check('Swift client', 'failure'),
    check('Swift client'),
    check('Swift client', 'skipped'),
    check('Native storage checks', 'cancelled'),
    check('Native storage checks', 'success', 1),
  ];
  assert.deepEqual(push({ checks }), outputs('skip-expo', 'skip-client'));
  for (const untested of [
    { tree: 'other' },
    { merged: base },
    { PULLS: '[]' },
    { CHECK_RUNS: '' },
    { GH_TOKEN: '' },
    // Another pull request with this head could have tested a merge into another branch.
    {
      HEAD_PULLS: JSON.stringify([
        { head: { sha: 'head' } },
        { head: { sha: 'head' } },
      ]),
    },
    // Only the latest run counts, whatever order GitHub lists them in.
    { checks: [check('Swift client', 'failure'), ...checks] },
    { checks: [...checks, check('Swift client', 'cancelled')] },
    { checks: [...checks, check('Swift client', null)] },
  ]) {
    assert.deepEqual(push({ checks, ...untested }), outputs('skip-expo'));
  }
});
