import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));

function makeRepo(t, { failTooling = false } = {}) {
  const dir = mkdtempSync(path.join(os.tmpdir(), 'pre-handoff-test-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const bin = path.join(dir, 'bin');
  mkdirSync(path.join(dir, 'scripts'), { recursive: true });
  mkdirSync(bin);

  cpSync(
    path.join(root, 'scripts/pre-handoff.sh'),
    path.join(dir, 'scripts/pre-handoff.sh'),
  );
  writeFileSync(
    path.join(dir, 'scripts/check-workflow-permissions.sh'),
    '#!/usr/bin/env bash\necho workflow-ok\n',
    { mode: 0o755 },
  );
  writeFileSync(
    path.join(dir, 'scripts/check-changesets.mjs'),
    'console.log("changesets-ok");\n',
  );
  for (const name of [
    'check-changesets.test.mjs',
    'release.test.mjs',
    'auto-merge.test.mjs',
  ]) {
    writeFileSync(
      path.join(dir, 'scripts', name),
      `import { test } from 'node:test'; test(${JSON.stringify(name)}, () => {});\n`,
    );
  }
  const fakeBun = `#!${process.execPath}
const args = process.argv.slice(2).join(' ');
console.log('bun ' + args);
if (${failTooling} && args === 'run test:tooling') {
  console.error('tooling-failed');
  process.exit(1);
}
`;
  writeFileSync(path.join(bin, 'bun'), fakeBun, { mode: 0o755 });

  const git = (args) => {
    const res = spawnSync('git', args, {
      cwd: dir,
      encoding: 'utf8',
      env: {
        ...process.env,
        GIT_AUTHOR_NAME: 'Test',
        GIT_AUTHOR_EMAIL: 'test@example.invalid',
        GIT_COMMITTER_NAME: 'Test',
        GIT_COMMITTER_EMAIL: 'test@example.invalid',
      },
    });
    assert.equal(res.status, 0, res.stderr);
    return res.stdout.trim();
  };
  git(['init', '-q']);
  git(['add', '.']);
  git(['commit', '-q', '-m', 'init']);
  const sha = git(['rev-parse', 'HEAD']);

  return {
    dir,
    sha,
    run(args = [sha]) {
      return spawnSync(
        'bash',
        [path.join(dir, 'scripts/pre-handoff.sh'), ...args],
        {
          cwd: dir,
          encoding: 'utf8',
          env: {
            ...process.env,
            PATH: `${bin}:${path.dirname(process.execPath)}:${process.env.PATH}`,
          },
        },
      );
    },
  };
}

test('pre-handoff runs parallel script steps and reports PASS when every check succeeds', (t) => {
  const repo = makeRepo(t);
  const res = repo.run();
  assert.equal(res.status, 0, res.stdout + res.stderr);
  assert.match(
    res.stdout,
    /[=]=> bash scripts\/check-workflow-permissions\.sh\nworkflow-ok/u,
  );
  assert.match(
    res.stdout,
    /[=]=> node scripts\/check-changesets\.mjs\nchangesets-ok/u,
  );
  assert.match(res.stdout, /[=]=> bun run test:tooling\nbun run test:tooling/u);
  assert.match(res.stdout, /pre-handoff: PASS at /u);
});

test('pre-handoff reports failing parallel steps and still completes remaining checks', (t) => {
  const repo = makeRepo(t, { failTooling: true });
  const res = repo.run();
  assert.equal(res.status, 1);
  assert.match(
    res.stdout,
    /[=]=> bun run test:tooling\nbun run test:tooling\ntooling-failed/u,
  );
  // Vite+ and fallow still ran after the parallel step failure.
  assert.match(res.stdout, /[=]=> bun run vp run --cache lint/u);
  assert.match(res.stdout, /[=]=> bun x --no-install fallow audit/u);
  assert.match(res.stdout, /pre-handoff: FAIL at .*bun run test:tooling/u);
});

test('CI runs the shared script suites without origin/main and propagates failures', (t) => {
  const repo = makeRepo(t, { failTooling: true });
  const result = repo.run(['--scripts-only']);
  assert.equal(result.status, 1);
  assert.match(result.stdout, /tooling-failed/u);
  assert.match(result.stdout, /bun run test:legacy-hosts/u);
  assert.doesNotMatch(result.stdout, /vp run|fallow audit/u);
});

test('pre-handoff fails cleanly when comparison base cannot be resolved', (t) => {
  const repo = makeRepo(t);
  const res = repo.run(['nonexistent-ref']);
  assert.equal(res.status, 1);
  assert.match(res.stdout, /pre-handoff: FAIL: no comparison base/u);
});

test('pre-handoff stops background parallel checks and their descendants when terminated', async (t) => {
  const repo = makeRepo(t);
  const started = path.join(repo.dir, 'started');
  writeFileSync(
    path.join(repo.dir, 'scripts/check-workflow-permissions.sh'),
    `#!/usr/bin/env bash\nsleep 60 &\necho $! >${JSON.stringify(started)}.tmp\nmv ${JSON.stringify(started)}.tmp ${JSON.stringify(started)}\nwait\n`,
    { mode: 0o755 },
  );
  const child = spawn(
    'bash',
    [path.join(repo.dir, 'scripts/pre-handoff.sh'), repo.sha],
    {
      cwd: repo.dir,
      env: {
        ...process.env,
        PATH: `${path.join(repo.dir, 'bin')}:${path.dirname(process.execPath)}:${process.env.PATH}`,
      },
    },
  );
  const deadline = Date.now() + 5000;
  while (!existsSync(started) && Date.now() < deadline) {
    await delay(50);
  }
  assert.equal(existsSync(started), true);
  child.kill('SIGTERM');
  // The descendant ends by itself after 60 s, so the limit stays below that.
  const [status] = await once(child, 'exit', {
    signal: AbortSignal.timeout(30_000),
  });
  assert.notEqual(status, 0);
  const descendant = Number(readFileSync(started, 'utf8'));
  // A container without a reaping PID 1 keeps the ended process as a zombie (Z).
  const running = () =>
    /^[^Z]/u.test(
      spawnSync('ps', ['-o', 'stat=', '-p', String(descendant)], {
        encoding: 'utf8',
      }).stdout.trim(),
    );
  t.after(() => running() && process.kill(descendant, 'SIGKILL'));
  const reaped = Date.now() + 2000;
  while (running() && Date.now() < reaped) {
    await delay(50);
  }
  assert.equal(running(), false);
});
