#!/usr/bin/env bash
# changesets/action runs this to prepare the version pull request.
set -euo pipefail

# A successful no-op would still let the action force-update the version branch.
main=$(gh api "repos/$GITHUB_REPOSITORY/git/ref/heads/main" --jq '.object.sha')
if [[ "$main" != "$GITHUB_SHA" ]]; then
  echo 'Refusing stale version planning; run the Release workflow for current main' >&2
  exit 1
fi

# Fixed groups share versions, but only named packages receive the description.
# Include each legacy host changeset once in the Apple changelog.
node --input-type=module <<'NODE'
import { writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
const require = createRequire(import.meta.url);
const cliRequire = createRequire(require.resolve('@changesets/cli/package.json'));
const { readChangesets } = cliRequire('@changesets/read');
for (const { id, releases, summary } of await readChangesets(process.cwd())) {
  if (releases.some(({ name }) => name === '@private-email/apple')) continue;
  const legacy = releases.filter(({ name }) =>
    name === '@private-email/mobile' || name === '@private-email/macos');
  const bump = ['major', 'minor', 'patch'].find(type => legacy.some(r => r.type === type));
  if (!bump) continue;
  const header = releases.map(({ name, type }) => `${JSON.stringify(name)}: ${type}`);
  header.push(`"@private-email/apple": ${bump}`);
  writeFileSync(`.changeset/${id}.md`, ['---', ...header, '---', '', summary, ''].join('\n'));
}
NODE

previous=$(node -p "require('./apps/apple/package.json').version")
bun run version-packages
# Backend-only changesets still need a new TestFlight version.
if [[ "$(node -p "require('./apps/apple/package.json').version")" == "$previous" ]]; then
  printf '%s\n' '---' '"@private-email/apple": patch' '---' '' 'Release the workspace changes in both TestFlight hosts.' > .changeset/release-hosts.md
  bun run version-packages
fi
apple=$(node -p "require('./apps/apple/package.json').version")
if [[ ! "$apple" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo 'Apple must carry a numeric release version' >&2
  exit 1
fi
for host in mobile macos; do
  [[ -f "apps/$host/package.json" ]] || continue
  legacy=$(node -p "require('./apps/$host/package.json').version")
  if [[ "$legacy" != "$apple" ]]; then
    echo "$host must carry the Apple release version $apple" >&2
    exit 1
  fi
done
