import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const script = path.join(root, 'scripts/check-workflow-permissions.sh');
const sha = '73e46992e05b19abd31f2f3c20e0e7370d762115';

const workflow = ({ job = 'build', jobPermissions = '', step }) => `name: Probe
on: push
permissions:
  contents: read
jobs:
  ${job}:
${jobPermissions}    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@${sha} # v7
        with:
          persist-credentials: false
      ${step}
`;

const check = (t, files) => {
  mkdirSync(path.join(root, 'scratchpad'), { recursive: true });
  const dir = mkdtempSync(path.join(root, 'scratchpad/workflow-permissions-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  for (const [name, text] of Object.entries(files)) {
    writeFileSync(path.join(dir, name), text);
  }
  const result = spawnSync('bash', [script, dir], { encoding: 'utf8' });
  return result.status === 0 ? 'ok' : result.stderr.replaceAll(`${dir}/`, '');
};

test('accepts SHA-pinned external actions and local workflows', (t) => {
  assert.equal(
    check(t, {
      'ci.yml': workflow({ step: `- uses: pnpm/action-setup@${sha} # v6.1.1` }),
      'call.yaml': workflow({ step: '- uses: ./.github/actions/probe' }),
    }),
    'ok',
  );
});

test('fails on unpinned external actions in .yml and .yaml workflows', (t) => {
  assert.equal(
    check(t, {
      'ci.yml': workflow({ step: '- uses: actions/setup-node@v7' }),
      'other.yaml': workflow({ step: "- uses: 'pnpm/action-setup@v6' # v6" }),
      'short.yml': workflow({ step: '- uses: actions/cache@55cc834' }),
    }),
    [
      'ci.yml: line 12 must pin actions/setup-node@v7 to a 40-character commit SHA',
      'short.yml: line 12 must pin actions/cache@55cc834 to a 40-character commit SHA',
      'other.yaml: line 12 must pin pnpm/action-setup@v6 to a 40-character commit SHA',
      '',
    ].join('\n'),
  );
});

test('fails on job-level permissions the allowlist does not name', (t) => {
  const step = '- run: true';
  assert.equal(
    check(t, {
      'ci.yml': workflow({
        job: 'fallow',
        jobPermissions:
          '    permissions:\n      contents: read\n      security-events: write # SARIF\n',
        step,
      }),
      'stale-claims.yml': workflow({
        job: 'sweep',
        jobPermissions: '    permissions:\n      contents: write\n',
        step,
      }),
      'escalate.yaml': workflow({
        jobPermissions: '    permissions: write-all\n',
        step,
      }),
    }),
    [
      'stale-claims.yml: job sweep permissions "contents: write" are not in the allowlist',
      'escalate.yaml: job build permissions "write-all" are not in the allowlist',
      '',
    ].join('\n'),
  );
});
