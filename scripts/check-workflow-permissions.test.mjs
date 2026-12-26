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
  const github = mkdtempSync(
    path.join(root, 'scratchpad/workflow-permissions-'),
  );
  t.after(() => rmSync(github, { recursive: true, force: true }));
  const dir = path.join(github, 'workflows');
  mkdirSync(dir);
  for (const [name, text] of Object.entries(files)) {
    const file = path.join(dir, name);
    mkdirSync(path.dirname(file), { recursive: true });
    writeFileSync(file, text);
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

test('fails on checkouts that keep their credentials, quoted or not', (t) => {
  assert.equal(
    check(t, {
      'double.yml': workflow({ step: `- uses: "actions/checkout@${sha}"` }),
      'plain.yml': workflow({ step: `- uses: actions/checkout@${sha}` }),
      'single.yml': workflow({ step: `- uses: 'actions/checkout@${sha}'` }),
    }),
    ['double', 'plain', 'single']
      .map(
        (name) =>
          `${name}.yml: checkout at line 12 must set persist-credentials: false\n`,
      )
      .join(''),
  );
});

test('checks the pins and checkouts of local actions', (t) => {
  const action = (uses) => `name: Probe
runs:
  using: composite
  steps:
    - uses: ${uses}
`;
  assert.equal(
    check(t, {
      'ci.yml': workflow({ step: '- uses: ./.github/actions/pinned' }),
      '../actions/pinned/action.yml': action(`pnpm/action-setup@${sha}`),
      '../actions/tagged/action.yaml': action('actions/setup-node@v7'),
      '../actions/token/action.yml': action(`actions/checkout@${sha}`),
    }),
    [
      '../actions/token/action.yml: checkout at line 5 must set persist-credentials: false',
      '../actions/tagged/action.yaml: line 5 must pin actions/setup-node@v7 to a 40-character commit SHA',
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
