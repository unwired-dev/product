import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { test } from 'node:test';

function fixture(t) {
  const root = mkdtempSync(path.join(tmpdir(), 'worktrees-'));
  t.after(() => rmSync(root, { force: true, recursive: true }));
  function write(name, data, mode = 0o644) {
    const file = path.join(root, name);
    mkdirSync(path.dirname(file), { recursive: true });
    writeFileSync(file, data, { mode });
  }
  const run = (script, args = [], cwd = root) =>
    spawnSync(
      'zsh',
      ['-f', path.join(import.meta.dirname, `${script}.zsh`), ...args],
      {
        cwd,
        env: { PATH: `${root}:${process.env.PATH}` },
        encoding: 'utf8',
      },
    );
  return { root, run, write };
}

const lock = 'native/mail-client/Package.resolved';
const pins = 'native/private-inbox/Package.resolved';

test('bootstrap installs strictly, builds Graft only on request and preserves edited pins', (t) => {
  const { root, run, write } = fixture(t);
  write('native/mail-client/Package.swift', '');
  write(pins, 'pins');
  for (const command of ['pnpm', 'graft']) {
    write(command, `#!/bin/sh\necho ${command} "$@"\n`, 0o755);
  }
  const install = 'pnpm install --frozen-lockfile --strict-peer-dependencies\n';
  assert.equal(run('bootstrap').stdout, install);
  assert.equal(readFileSync(path.join(root, lock), 'utf8'), 'pins');
  assert.equal(run('bootstrap', ['--graft']).stdout, `${install}graft build\n`);
  write('pnpm', '#!/bin/sh\nexit 7\n', 0o755);
  assert.equal(run('bootstrap', ['--graft']).status, 7);
  write(lock, 'local edits');
  assert.equal(run('bootstrap').status, 1);
  assert.equal(readFileSync(path.join(root, lock), 'utf8'), 'local edits');
});

test('doctor explains missing setup and reports optional settings without exposing values', (t) => {
  const { run, write } = fixture(t);
  write('mise', '#!/bin/sh\necho ruby\n', 0o755);
  write('gem', '#!/bin/sh\nexit 1\n', 0o755);
  write('.env.local', 'UNWIRED_DEVELOPMENT_TEAM=private-value\n');
  const missing = run('doctor');
  assert.equal(missing.status, 1);
  assert.match(missing.stderr, /mise install.*ruby/u);
  assert.match(missing.stderr, /dependencies.*mise run bootstrap/u);
  assert.match(missing.stderr, /gem install xcodeproj/u);
  assert.match(missing.stderr, /Package\.resolved.*mise run bootstrap/u);
  assert.match(missing.stdout, /UNWIRED_DEVELOPMENT_TEAM set/u);
  assert.doesNotMatch(`${missing.stdout}${missing.stderr}`, /private-value/u);

  write('mise', '#!/bin/sh\nexit 0\n', 0o755);
  write('gem', '#!/bin/sh\nexit 0\n', 0o755);
  write('node_modules/.bin/turbo', '', 0o755);
  write('pnpm-lock.yaml', 'deps');
  write('node_modules/.pnpm/lock.yaml', 'deps');
  write(pins, 'pins');
  write(lock, 'pins');
  assert.equal(run('doctor').status, 0);
  write(lock, 'local edits');
  assert.equal(run('doctor').status, 1);
});

test('cleanup reports only clean merged worktrees and leaves them intact', (t) => {
  const { root, run, write } = fixture(t);
  const git = (...args) =>
    execFileSync('git', args, { cwd: root, encoding: 'utf8' });
  git('init', '-q', 'primary');
  const primary = (...args) => git('-C', 'primary', ...args);
  primary('config', 'user.email', 'test@example.com');
  primary('config', 'user.name', 'Test');
  primary('config', 'commit.gpgsign', 'false');
  write('primary/.gitignore', '.env*\n');
  primary('add', '.gitignore');
  primary('commit', '-qm', 'base');
  for (const name of [
    'current',
    'clean tree',
    'dirty',
    'locked',
    'configured',
    'ahead',
  ]) {
    primary('worktree', 'add', '-q', '--detach', path.join(root, name));
  }
  const report = () => run('clean-worktrees', [], path.join(root, 'current'));
  assert.match(report().stderr, /git fetch origin main/u);
  primary('update-ref', 'refs/remotes/origin/main', 'HEAD');
  write('dirty/untracked', 'edits');
  primary('worktree', 'lock', path.join(root, 'locked'));
  write('configured/apps/mobile/.env.local', 'private-value');
  git('-C', 'ahead', 'commit', '-q', '--allow-empty', '-m', 'ahead');

  const before = primary('worktree', 'list', '--porcelain');
  const result = report();
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /active sessions and ignored files/u);
  const candidates = result.stdout.match(/^Candidate: .*$/gmu);
  assert.equal(candidates?.length, 1);
  assert.match(candidates[0], /clean tree/u);
  assert.equal(primary('worktree', 'list', '--porcelain'), before);
});

test('verification honors CI exclusions and stops on a failed native stage', (t) => {
  const { run, write } = fixture(t);
  write('scripts/doctor.zsh', '');
  write('scripts/pre-handoff.sh', '#!/bin/sh\nexit 0\n', 0o755);
  write('pnpm', '#!/bin/sh\nexit 0\n', 0o755);
  write(
    'scripts/ci-skip-builds.sh',
    'echo skip=true skip-expo=true skip-client=true skip-storage=true',
  );
  const docs = run('verify', ['verify']);
  assert.equal(docs.status, 0, docs.stderr);
  assert.match(docs.stdout, /Skipped Expo bundle/u);
  assert.match(docs.stdout, /Skipped Swift client/u);
  assert.match(docs.stdout, /Skipped native storage/u);
  write('scripts/native-build-lock.zsh', 'acquire_native_build_lock() { :; }');
  write('ruby', '#!/bin/sh\nexit 1\n', 0o755);
  // A Swift client edit skips the Expo native build but still requires the JS bundle.
  write(
    'scripts/ci-skip-builds.sh',
    'echo skip=false skip-expo=true skip-client=false skip-storage=false',
  );
  const swift = run('verify', ['verify']);
  assert.match(
    swift.stdout,
    /Passed pnpm --filter @private-email\/mobile verify:bundle/u,
  );
  const native = run('verify', ['native']);
  assert.equal(native.status, 1);
  assert.match(native.stderr, /Failed ruby apps\/apple\/create-project.rb/u);
  assert.doesNotMatch(native.stdout, /check-archives/u);
});
