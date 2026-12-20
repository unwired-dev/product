#!/bin/zsh
set -euo pipefail

if [[ $# -gt 1 || ( $# -eq 1 && $1 != --graft ) ]]; then
  print -u2 'Usage: mise run bootstrap [-- --graft]'
  exit 2
fi

pins=native/private-inbox/Package.resolved
lock=native/mail-client/Package.resolved
if [[ ! -e $lock && ! -L $lock ]]; then
  cp -n "$pins" "$lock"
fi
if [[ ! -f $lock ]] || ! cmp -s "$pins" "$lock"; then
  print -u2 "Review and move aside $lock before retrying. It differs from $pins."
  exit 1
fi

pnpm install --frozen-lockfile --strict-peer-dependencies
if (( $# )); then
  graft build
fi
