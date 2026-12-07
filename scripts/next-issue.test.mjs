import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import {
  existsSync,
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

import * as Predicate from 'effect/Predicate';
import * as Schema from 'effect/Schema';

const parseJson = Schema.decodeUnknownSync(Schema.UnknownFromJsonString);
const script = fileURLToPath(new URL('next-issue', import.meta.url));

// A read-only fake `gh` over a JSON store; it logs every call and serves two
// issues and one blocker per page, so later pages need --paginate.
const fakeGh = String.raw`#!/usr/bin/env node
const fs = require('node:fs');
const { execFileSync } = require('node:child_process');
const store = JSON.parse(fs.readFileSync(process.env.FAKE_GH_STORE, 'utf8'));
const args = process.argv.slice(2);
fs.appendFileSync(process.env.FAKE_GH_LOG, JSON.stringify(args) + '\n');
const out = (value) => {
  const json = JSON.stringify(value);
  const filter = args.includes('--jq') ? args[args.indexOf('--jq') + 1] : undefined;
  process.stdout.write(filter ? execFileSync('jq', ['-r', filter], { input: json }) : json + '\n');
};
const pages = (items, size) => {
  const all = [];
  for (let i = 0; i < items.length; i += size) all.push(items.slice(i, i + size));
  if (!args.includes('--paginate')) return all[0] ?? [];
  return args.includes('--slurp') ? all : process.exit(1);
};
const [resource, query] = (args.slice(1).find((arg) => !arg.startsWith('-')) ?? '').split('?');
const blocked = resource.match(/^repos\/owner\/repo\/issues\/(\d+)\/dependencies\/blocked_by$/);
if (args[0] === 'repo') {
  if (store.repoError) {
    process.stderr.write(store.repoError.stderr, () => {
      process.exit(store.repoError.code);
    });
  } else {
    out({ nameWithOwner: 'owner/repo' });
  }
}
else if (args[0] === 'pr' && args[1] === 'list') {
  if (store.prWaitFile) {
    const deadline = Date.now() + 5000;
    const poll = () => {
      if (fs.existsSync(store.prWaitFile) || Date.now() >= deadline) {
        process.stdout.write(JSON.stringify(store.prs ?? []) + '\n', () => {
          if (store.prDoneFile) fs.writeFileSync(store.prDoneFile, '1');
          process.exit(0);
        });
      } else {
        setTimeout(poll, 5);
      }
    };
    poll();
  } else {
    out(store.prs ?? []);
  }
}
else if (args[0] !== 'api' || args.includes('--method') || args.includes('-X')) process.exit(1);
else if (resource === 'orgs/owner/issue-fields') {
  if (store.fieldsError) {
    process.stderr.write(store.fieldsError.stderr, () => {
      process.exit(store.fieldsError.code);
    });
  } else {
    out(store.fields);
  }
}
else if (resource === 'repos/owner/repo/issues' && query.startsWith('state=open&labels=ready-for-agent&')) out(pages(store.issues, 2));
else if (resource === 'repos/owner/repo/issues' && query.startsWith('state=all&sort=updated&')) out(store.recent ?? []);
else if (blocked) {
  if (store.rawBlockers && blocked[1] in store.rawBlockers) out(store.rawBlockers[blocked[1]]);
  else out(pages(store.blockers?.[blocked[1]] ?? [], 1));
}
else process.exit(1);
`;

const priorityField = {
  id: 10,
  name: 'Priority',
  data_type: 'single_select',
  options: [
    { id: 102, name: 'High', priority: 2 },
    { id: 104, name: 'Low', priority: 4 },
    { id: 103, name: 'Medium', priority: 3 },
    { id: 101, name: 'Urgent', priority: 1 },
  ],
};
const fields = [
  { id: 9, name: 'Effort', data_type: 'single_select', options: [] },
  priorityField,
];

// An open ready-for-agent issue as the REST list returns it.
function issue(
  number,
  { labels = [], option, created = '2026-01-01', blockers = 0, ...rest } = {},
) {
  return {
    number,
    title: `Issue ${number}`,
    html_url: `https://github.com/owner/repo/issues/${number}`,
    created_at: `${created}T00:00:00Z`,
    labels: ['ready-for-agent', ...labels].map((name) => ({ name })),
    issue_field_values: option
      ? [{ issue_field_id: 10, data_type: 'single_select', value: option }]
      : [],
    issue_dependencies_summary: { total_blocked_by: blockers },
    ...rest,
  };
}

const blocker = (number, state, stateReason = null) => ({
  number,
  state,
  state_reason: stateReason,
  repository_url: 'https://api.github.com/repos/owner/repo',
});

// Runs the real script; only the GitHub CLI is a fake boundary.
function run(t, store, ...args) {
  const lastArg = args.at(-1);
  const extraEnv = Predicate.isObject(lastArg) ? args.pop() : {};
  const directory = mkdtempSync(path.join(os.tmpdir(), 'next-issue-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  writeFileSync(path.join(directory, 'gh'), fakeGh, { mode: 0o755 });
  const storeFile = path.join(directory, 'store.json');
  const log = path.join(directory, 'calls.log');
  writeFileSync(storeFile, JSON.stringify({ fields, ...store }));
  writeFileSync(log, '');
  const result = spawnSync(script, args, {
    cwd: directory,
    encoding: 'utf8',
    env: {
      ...process.env,
      FAKE_GH_STORE: storeFile,
      FAKE_GH_LOG: log,
      PATH: `${directory}:${process.env.PATH}`,
      ...extraEnv,
    },
  });
  const calls = readFileSync(log, 'utf8')
    .split('\n')
    .filter(Boolean)
    .map((line) => parseJson(line));
  return {
    ...result,
    calls,
    output: result.status === 0 ? parseJson(result.stdout) : undefined,
  };
}

const ranking = (output) =>
  output.candidates.map(({ number, priority, priority_source }) => [
    number,
    priority,
    priority_source,
  ]);

test('ranks the most urgent signal first, unprioritized last, then oldest', (t) => {
  const result = run(
    t,
    {
      issues: [
        issue(1, { created: '2026-01-01' }),
        issue(2, { labels: ['priority: low'], created: '2026-01-01' }),
        issue(3, { option: 102, created: '2026-03-01' }),
        // The label is more urgent than the field, so the label wins.
        issue(4, {
          option: 104,
          labels: ['priority: high'],
          created: '2026-02-01',
        }),
        issue(5, { option: 101, created: '2026-05-01' }),
        issue(6, { labels: ['priority: high'], created: '2026-02-01' }),
      ],
    },
    '--limit',
    '10',
  );
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(ranking(result.output), [
    [5, 'Urgent', 'field'],
    [4, 'High', 'label'],
    [6, 'High', 'label'],
    [3, 'High', 'field'],
    [2, 'Low', 'label'],
    [1, null, 'unset'],
  ]);
  assert.equal(result.output.control, null);
  assert.match(result.stderr, /^#5 Urgent \(field\) 2026-05-01 Issue 5$/mu);
});

test('excludes claimed, human, test, wontfix, pull request and open-PR issues', (t) => {
  const result = run(t, {
    issues: [
      issue(1, { labels: ['in progress'] }),
      issue(2, { labels: ['ready-for-human'] }),
      issue(3, { labels: ['ready-for-test'] }),
      issue(4, { labels: ['human needed'] }),
      issue(5, { labels: ['wontfix'] }),
      issue(6, { pull_request: { url: 'pr' } }),
      issue(7, { option: 101 }),
      issue(8, { option: 102 }),
    ],
    prs: [
      {
        number: 40,
        closingIssuesReferences: [
          { url: 'https://github.com/owner/repo/issues/7' },
        ],
      },
    ],
  });
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(ranking(result.output), [[8, 'High', 'field']]);
  assert.deepEqual(result.output.skipped, [
    { number: 7, reason: 'open PR #40' },
  ]);
});

test('an open blocker on a later page skips the issue; closed ones are reported', (t) => {
  const result = run(
    t,
    {
      issues: [
        issue(1, { option: 101, blockers: 2 }),
        issue(2, { option: 102, blockers: 1 }),
        issue(3, { option: 103 }),
        issue(4, { option: 104 }),
      ],
      blockers: {
        1: [blocker(20, 'closed', 'completed'), blocker(21, 'open')],
        2: [blocker(22, 'closed', 'not_planned')],
      },
    },
    '--limit',
    '2',
  );
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(ranking(result.output), [
    [2, 'High', 'field'],
    [3, 'Medium', 'field'],
  ]);
  assert.deepEqual(result.output.candidates[0].blockers, [
    { issue: 'owner/repo#22', state: 'closed', state_reason: 'not_planned' },
  ]);
  assert.deepEqual(result.output.skipped, [
    { number: 1, reason: 'open blocker owner/repo#21' },
  ]);
  // Issues without blockers and past the limit cost no dependency read.
  const dependencyReads = result.calls.filter((call) =>
    call.some((arg) => arg.includes('/dependencies/')),
  );
  assert.equal(dependencyReads.length, 2);
});

test('follows every page of the issue list and only reads', (t) => {
  const issues = Array.from({ length: 5 }, (_, index) => issue(index + 1));
  issues.push(issue(6, { option: 104 }));
  const result = run(t, { issues }, '--limit', '1');
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(ranking(result.output), [[6, 'Low', 'field']]);
  for (const call of result.calls) {
    assert.ok(['api', 'repo', 'pr'].includes(call[0]), call.join(' '));
  }
});

test('an all-unset backlog passes the control when a recent issue reads a priority', (t) => {
  const result = run(t, {
    issues: [
      issue(2, { created: '2026-02-01' }),
      issue(1, { created: '2026-03-01' }),
    ],
    recent: [issue(9), issue(8, { state: 'closed', option: 102 })],
  });
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(result.output.control, {
    number: 8,
    priority: { name: 'High', rank: 2, source: 'field' },
  });
  assert.deepEqual(
    result.output.candidates.map(({ number }) => number),
    [2, 1],
  );
});

test('a control that also reads unset reports priority unknown', (t) => {
  const result = run(t, { issues: [issue(1)], recent: [issue(9)] });
  assert.equal(result.status, 1);
  assert.match(result.stderr, /treat priority as unknown/u);
  assert.equal(result.stdout, '');
});

test('a priority label with no matching option stops the ranking', (t) => {
  const result = run(t, {
    issues: [issue(1, { labels: ['priority: someday'] })],
  });
  assert.equal(result.status, 1);
  assert.match(
    result.stderr,
    /`priority: someday` on #1 names no Priority option/u,
  );
});

test('bounded parallel lookahead preserves ranked order and never reads blockers past the limit', (t) => {
  const result = run(
    t,
    {
      issues: [
        issue(1, { option: 101, blockers: 1 }),
        issue(2, { option: 101, blockers: 1 }),
        issue(3, { option: 102, blockers: 1 }),
        issue(4, { option: 102, blockers: 1 }),
        issue(5, { option: 103, blockers: 1 }),
      ],
      blockers: {
        1: [blocker(101, 'closed', 'completed')],
        2: [blocker(102, 'open')],
        3: [blocker(103, 'closed', 'completed')],
        4: [blocker(104, 'closed', 'completed')],
        5: [blocker(105, 'open')],
      },
    },
    '--limit',
    '3',
    { NEXT_ISSUE_CONCURRENCY: '4' },
  );
  assert.equal(result.status, 0, result.stderr);
  assert.deepEqual(ranking(result.output), [
    [1, 'Urgent', 'field'],
    [3, 'High', 'field'],
    [4, 'High', 'field'],
  ]);
  assert.deepEqual(result.output.skipped, [
    { number: 2, reason: 'open blocker owner/repo#102' },
  ]);
  const dependencyReads = result.calls.filter((call) =>
    call.some((arg) => arg.includes('/dependencies/')),
  );
  // Issues 1, 2, 3, 4 are visited to fill 3 candidates; issue 5 is past the limit.
  assert.equal(dependencyReads.length, 4);
  assert.ok(
    !dependencyReads.some((call) =>
      call.some((arg) => arg.includes('/issues/5/')),
    ),
  );
});

test('rejects invalid NEXT_ISSUE_CONCURRENCY', (t) => {
  const result = run(t, { issues: [] }, { NEXT_ISSUE_CONCURRENCY: '0' });
  assert.equal(result.status, 2);
  assert.match(result.stderr, /NEXT_ISSUE_CONCURRENCY/u);
});

test('fails closed on malformed blocker or PR responses without printing candidates', (t) => {
  const badBlocker = run(t, {
    issues: [issue(1, { option: 101, blockers: 1 })],
    rawBlockers: { 1: { message: 'not an array' } },
  });
  assert.equal(badBlocker.status, 1);
  assert.equal(badBlocker.stdout, '');
  assert.match(badBlocker.stderr, /invalid blocked_by/u);

  const unknownBlockerState = run(t, {
    issues: [issue(1, { option: 101, blockers: 1 })],
    blockers: { 1: [blocker(99, 'unknown')] },
  });
  assert.equal(unknownBlockerState.status, 1);
  assert.equal(unknownBlockerState.stdout, '');
  assert.match(unknownBlockerState.stderr, /invalid blocked_by/u);

  const badPrs = run(t, {
    issues: [issue(1, { option: 101 })],
    prs: { message: 'not a list' },
  });
  assert.equal(badPrs.status, 1);
  assert.equal(badPrs.stdout, '');
  assert.match(badPrs.stderr, /invalid open PR list/u);
});

test('preserves base exit codes and stderr for missing --limit and gh failures', (t) => {
  const emptyLimit = run(t, { issues: [] }, '--limit', '');
  assert.equal(emptyLimit.status, 1);
  assert.match(emptyLimit.stderr, /--limit needs a value/u);

  const missingLimit = run(t, { issues: [] }, '--limit');
  assert.equal(missingLimit.status, 1);
  assert.match(missingLimit.stderr, /--limit needs a value/u);

  const ghFail = run(t, {
    issues: [],
    repoError: { code: 4, stderr: 'gh: authentication required' },
  });
  assert.equal(ghFail.status, 4);
  assert.equal(ghFail.stdout, '');
  assert.equal(ghFail.stderr, 'gh: authentication required');

  const silentGhFail = run(t, {
    issues: [],
    repoError: { code: 4, stderr: '' },
  });
  assert.equal(silentGhFail.status, 4);
  assert.equal(silentGhFail.stdout, '');
  assert.equal(silentGhFail.stderr, '');

  const largeStderr = 'x'.repeat(1024 * 1024);
  const largeGhFail = run(t, {
    issues: [],
    repoError: { code: 17, stderr: largeStderr },
  });
  assert.equal(largeGhFail.status, 17);
  assert.equal(largeGhFail.stdout, '');
  assert.equal(largeGhFail.stderr.length, largeStderr.length);
  assert.equal(largeGhFail.stderr, largeStderr);
});

test('concurrent schema failure during backpressured stderr drain does not truncate stderr or override exit code', async (t) => {
  const directory = mkdtempSync(path.join(os.tmpdir(), 'next-issue-drain-'));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  const fakeGhPath = path.join(directory, 'gh');
  const storePath = path.join(directory, 'store.json');
  const logPath = path.join(directory, 'calls.jsonl');
  const prWaitFile = path.join(directory, 'release-pr');
  const prDoneFile = path.join(directory, 'pr-done');
  const largeStderr = 'x'.repeat(1024 * 1024);

  writeFileSync(fakeGhPath, fakeGh, { mode: 0o755 });
  writeFileSync(
    storePath,
    JSON.stringify({
      fields,
      issues: [],
      fieldsError: { code: 17, stderr: largeStderr },
      prs: { message: 'not a list' },
      prWaitFile,
      prDoneFile,
    }),
  );
  writeFileSync(logPath, '');

  const child = spawn(process.execPath, [script], {
    stdio: ['ignore', 'pipe', 'pipe'],
    env: {
      ...process.env,
      PATH: `${directory}:${process.env.PATH ?? ''}`,
      FAKE_GH_STORE: storePath,
      FAKE_GH_LOG: logPath,
    },
  });
  const closed = once(child, 'close');
  let stdout = '';
  child.stdout.on('data', (chunk) => {
    stdout += chunk.toString('utf8');
  });

  // Pause stderr consumption until the primary gh failure fills the pipe, then
  // release the malformed PR response while stderr is still backpressured (S4/S16).
  await once(child.stderr, 'readable');
  writeFileSync(prWaitFile, 'go');
  const deadline = Date.now() + 5000;
  while (
    !existsSync(prDoneFile) &&
    child.exitCode === null &&
    Date.now() < deadline
  ) {
    await delay(5);
  }
  assert.equal(existsSync(prDoneFile), true, 'expected gh pr list to finish');
  // Wait for next-issue to process the malformed PR response while stderr stays
  // paused; racing against `closed` fails fast if a premature exit regresses.
  await Promise.race([closed, delay(150)]);
  assert.equal(
    child.exitCode,
    null,
    'child exited prematurely before stderr finished draining',
  );

  let stderr = '';
  child.stderr.on('data', (chunk) => {
    stderr += chunk.toString('utf8');
  });
  child.stderr.resume();

  const [status] = await closed;
  assert.equal(status, 17);
  assert.equal(stdout, '');
  assert.equal(stderr.length, largeStderr.length);
  assert.equal(stderr, largeStderr);
});
