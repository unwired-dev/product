#!/usr/bin/env bash
# Prints the skip outputs for the Native, Mobile and Mac workflows. `skip` is true for draft pull
# requests and pull requests that change only documentation, skills and Markdown, which no build reads.
# The others also cover paths that one group of macOS jobs never reads, because few macOS runners are
# available. List a path only when nothing those jobs build or run reads it; an unlisted path runs them.
# Pushes run everything. A failure prints nothing, so the dependent jobs run.
set -euo pipefail

skip() {
  local name=$1 changed
  shift
  if [[ $GITHUB_EVENT_NAME != pull_request ]]; then
    echo "$name=false"
  elif [[ $DRAFT == true ]]; then
    echo "$name=true"
  else
    # Renames would need blobs the blobless checkout lacks; names alone only need trees.
    changed=$(git diff --no-renames --name-only "$BASE_SHA...$HEAD_SHA" -- ':!docs' ':!.agents' ':!*.md' "$@")
    echo "$name=$([[ -z $changed ]] && echo true || echo false)"
  fi
}

# The backend and the workflows that run no macOS check on pull requests.
unread=(':!packages/convex')
for workflow in auto-merge ci convex macos release stale-claims testflight; do
  unread+=(":!.github/workflows/$workflow.yml")
done

skip skip
skip skip-expo "${unread[@]}" ':!.github/workflows/native.yml' ':!apps/apple' ':!native/mail-client' \
  ':!native/private-inbox/Tests' ':!native/private-inbox/integration' ':(exclude,glob)packages/*/test/**'
# RetirementTests reads both legacy hosts, so only the backend is unread here.
skip skip-client "${unread[@]}" ':!.github/workflows/mobile.yml'
# The TypeScript job also runs this job's distribution checks, which read packages and apps.
skip skip-storage "${unread[@]}" ':!.github/workflows/mobile.yml' ':!apps' ':!packages' \
  ':!native/app-icon' ':!native/design' ':!native/localization'
