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
  git('switch', '-qc', 'code', base);
  const code = commit(['docs/guide.md', 'apps/mobile/src/app.ts']);
  const nested = commit(['apps/mobile/docs/notes.txt']);

  const all = outputs('skip', 'skip-expo', 'skip-client', 'skip-storage');

  assert.deepEqual(skip(docs), all);
  assert.deepEqual(skip(code), outputs('skip-storage'));
  assert.deepEqual(skip(nested, { BASE_SHA: code }), outputs('skip-storage'));
  assert.deepEqual(skip(code, { DRAFT: 'true' }), all);
  assert.deepEqual(skip(docs, { GITHUB_EVENT_NAME: 'push' }), outputs());
  // The workflow runs every job when detection fails.
  assert.equal(skip('0'.repeat(40)), 'failed: 128');

  for (const [files, ...skipped] of [
    [['scripts/new-helper.mjs']],
    [['pnpm-lock.yaml']],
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
    // One path that a job reads is enough to run it.
    [['apps/apple/iOS/App.swift', 'apps/mobile/src/app.ts'], 'skip-storage'],
  ]) {
    git('switch', '-q', '--detach', base);
    assert.deepEqual(skip(commit(files)), outputs(...skipped), files.join(' '));
  }
});
