#!/bin/zsh
set -euo pipefail
failed=0
problem() {
  print -u2 -- "$1"
  failed=1
}

missing=$(mise ls --missing --no-header node pnpm ruby swiftlint)
if [[ -n $missing ]]; then
  problem "Run mise install for missing tools: $missing"
else
  print 'Project tools installed.'
fi
if ! gem list -i xcodeproj -v 1.28.1 >/dev/null; then
  problem 'Missing xcodeproj 1.28.1. Run mise exec -- gem install xcodeproj -v 1.28.1 --no-document.'
fi

if [[ ! -x node_modules/.bin/turbo ]] || ! cmp -s pnpm-lock.yaml node_modules/.pnpm/lock.yaml; then
  problem 'Workspace dependencies missing or stale. Run mise run bootstrap.'
else
  print 'Workspace dependencies installed.'
fi

lock=native/mail-client/Package.resolved
if [[ ! -f $lock ]]; then
  problem "Missing $lock. Run mise run bootstrap."
elif ! cmp -s native/private-inbox/Package.resolved "$lock"; then
  problem "Review and move aside $lock before running mise run bootstrap. Swift pins differ."
else
  print 'Swift pins match.'
fi

if command -v node >/dev/null; then
  node --input-type=module <<'JS'
import { existsSync, readFileSync } from 'node:fs';
import { parseEnv } from 'node:util';

const local = existsSync('.env.local') ? parseEnv(readFileSync('.env.local', 'utf8')) : {};
for (const name of [
  'UNWIRED_DEVELOPMENT_TEAM',
  'UNWIRED_SIGNING_IDENTITY',
  'UNWIRED_GOOGLE_CLIENT_ID',
  'UNWIRED_MICROSOFT_CLIENT_ID',
  'UNWIRED_CONVEX_URL',
  'CONVEX_DEPLOYMENT',
]) {
  console.log(`Optional ${name} ${(process.env[name] ?? local[name])?.trim() ? 'set' : 'missing'}`);
}
JS
fi
exit "$failed"
