import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { env as inheritedEnv } from 'node:process';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const script = fileURLToPath(new URL('test-mail-client.zsh', import.meta.url));
const suite = 'MailClientTests.Suite';
const event = (kind, testID) => ({ kind: 'event', payload: { kind, testID } });
const declared = (kind, id) => ({ kind: 'test', payload: { kind, id } });

// The records Swift 6.4 writes for one test in a suite, which itself starts and ends.
const run = (name, ...kinds) => [
  declared('suite', suite),
  declared('function', `${suite}/${name}`),
  event('testStarted', suite),
  ...kinds.map((kind) => event(kind, `${suite}/${name}`)),
  event('testEnded', suite),
];

test('test-mail-client fails unless a matching test ran', (t) => {
  const directory = mkdtempSync(path.join(tmpdir(), 'test-mail-client-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const swift = path.join(directory, 'swift');
  writeFileSync(
    swift,
    `#!/bin/sh
while [ "$1" != --event-stream-output-path ]; do shift || exit 2; done
printf '%s' "$EVENTS" > "$2"
exit "$STATUS"
`,
  );
  chmodSync(swift, 0o755);
  const focused = (records, status = 0) =>
    spawnSync('/bin/zsh', [script, 'name'], {
      encoding: 'utf8',
      env: {
        __ETC_ZSHENV_SOURCED: '1',
        EVENTS: records.map((record) => JSON.stringify(record)).join('\n'),
        PATH: `${directory}:${inheritedEnv.PATH}`,
        STATUS: String(status),
        UNWIRED_NATIVE_BUILD_LOCK: '0',
      },
    });

  const passed = run('passes()', 'testStarted', 'testEnded');
  const skipped = run('skips()', 'testSkipped');
  const cancelled = run(
    'cancels()',
    'testStarted',
    'testCancelled',
    'testEnded',
  );

  const mixed = focused([...passed, ...skipped]);
  assert.equal(mixed.status, 0, mixed.stderr);
  assert.match(
    mixed.stdout,
    /Ran 1:\n {2}\S+\/passes\(\)\nSkipped 1, not evidence:\n {2}\S+\/skips\(\)/u,
  );

  for (const records of [
    [event('runStarted'), event('runEnded')],
    skipped,
    cancelled,
  ]) {
    const empty = focused(records);
    assert.equal(empty.status, 1, empty.stdout);
    assert.match(empty.stderr, /no test ran/u);
  }

  // A compiler or test failure keeps Swift's own status.
  assert.equal(focused(passed, 3).status, 3);
});
