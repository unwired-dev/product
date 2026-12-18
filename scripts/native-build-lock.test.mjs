import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { env as inheritedEnv } from 'node:process';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));

test('with-native-build-lock serializes standalone generators and allows re-entry when already held', async (t) => {
  const directory = mkdtempSync(path.join(tmpdir(), 'native-build-lock-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const lockFile = path.join(directory, 'native-build.lock');
  const lockWrapper = path.join(root, 'scripts/with-native-build-lock.zsh');
  writeFileSync(lockFile, '');

  // Re-entrant nested call under an already-held lock succeeds immediately without deadlocking.
  const nested = spawnSync(
    '/bin/zsh',
    [lockWrapper, '/bin/zsh', lockWrapper, 'print', '-r', '--', 'nested-ok'],
    {
      encoding: 'utf8',
      timeout: 5000,
      env: {
        __ETC_ZSHENV_SOURCED: '1',
        PATH: inheritedEnv.PATH,
        UNWIRED_NATIVE_BUILD_LOCK_FILE: lockFile,
      },
    },
  );
  assert.equal(nested.status, 0, nested.stderr);
  assert.equal(nested.stdout.trim(), 'nested-ok');

  // Standalone generator blocks while another process holds the build lock (S15).
  const holder = spawn('zsh', [
    '-c',
    'zmodload zsh/system; zsystem flock -f fd "$1"; (print $$ > "$1"); print held; read -r',
    'holder',
    lockFile,
  ]);
  const holderClosed = once(holder, 'close');
  await once(holder.stdout, 'data');

  const standalone = spawn(
    '/bin/zsh',
    [lockWrapper, 'print', '-r', '--', 'generated'],
    {
      env: {
        __ETC_ZSHENV_SOURCED: '1',
        PATH: inheritedEnv.PATH,
        UNWIRED_NATIVE_BUILD_LOCK_FILE: lockFile,
      },
    },
  );
  let stdout = '';
  let stderr = '';
  standalone.stdout.on('data', (chunk) => {
    stdout += chunk;
    if (stdout.includes('Waiting for the native build lock')) {
      holder.stdin.end();
    }
  });
  standalone.stderr.on('data', (chunk) => {
    stderr += chunk;
  });
  let status = null;
  try {
    [status] = await once(standalone, 'close');
  } finally {
    holder.stdin.end();
    await holderClosed;
  }
  assert.equal(status, 0, stderr);
  assert.match(stdout, /Waiting for the native build lock/u);
  assert.match(stdout, /generated/u);
});
