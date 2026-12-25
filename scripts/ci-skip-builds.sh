#!/usr/bin/env bash
# Prints the skip outputs for the Native, Mobile and Mac workflows. `skip` is true for draft pull
# requests and pull requests that change only documentation, skills, standalone tools and Markdown,
# which no build reads. The others also cover paths that one group of macOS jobs never reads,
# because few macOS runners are available. List a path only when nothing those jobs build or run
# reads it; an unlisted path runs them. Version-bump pull requests (`changeset-release/main`) skip
# macOS jobs when they change only manifests, changelogs and changesets. A push skips the Swift
# jobs that passed on the merged pull request, if its head has exactly the pushed files, and leaves
# the Expo native jobs to the nightly run. Schedules and dispatches run everything.
# A failure prints nothing, so the dependent jobs run.
set -euo pipefail

local_changes=false
if [[ ${1:-} == --local ]]; then
  local_changes=true
  GITHUB_EVENT_NAME=pull_request
  DRAFT=false
  HEAD_REF=
  BASE_SHA=$(git merge-base HEAD origin/main)
fi

diff_files() {
  set -- ':!docs' ':!.agents' ':!*.md' ':!tools' "$@"
  if [[ $local_changes == true ]]; then
    git diff --no-renames --name-only "$BASE_SHA" -- "$@" || return 1
    git ls-files --others --exclude-standard -- "$@"
    return
  fi
  # Renames would need blobs the blobless checkout lacks; names alone only need trees.
  git diff --no-renames --name-only "$BASE_SHA...$HEAD_SHA" -- "$@"
}

skip() {
  local name=$1 changed
  shift
  if [[ $GITHUB_EVENT_NAME != pull_request ]]; then
    echo "$name=false"
  elif [[ $DRAFT == true ]]; then
    echo "$name=true"
  else
    changed=$(diff_files "$@")
    echo "$name=$([[ -z $changed ]] && echo true || echo false)"
  fi
}

# Version-bump PRs from the same repository only update top-level package versions, changelogs
# and changesets; Ubuntu checks still run on them, and the merge push plus TestFlight validate
# the release commit.
release_manifest_only=false
if [[ $GITHUB_EVENT_NAME == pull_request && $DRAFT != true && ${HEAD_REF:-} == changeset-release/main && -n ${GITHUB_REPOSITORY:-} && ${HEAD_REPO:-} == "$GITHUB_REPOSITORY" ]]; then
  if [[ -z $(diff_files ':!.changeset' ':!package.json' ':(exclude,glob)**/package.json') ]]; then
    release_manifest_only=true
    while IFS= read -r manifest; do
      [[ -n $manifest ]] || continue
      if ! base_json=$(git show "$BASE_SHA:$manifest" 2>/dev/null) ||
         ! head_json=$(git show "$HEAD_SHA:$manifest" 2>/dev/null) ||
         ! jq -e --argjson base "$base_json" --argjson head "$head_json" \
           '($base | type == "object") and ($head | type == "object") and ($head.version | type == "string") and (($base | del(.version)) == ($head | del(.version)))' \
           <<<'null' >/dev/null 2>&1; then
        release_manifest_only=false
        break
      fi
    done < <(git diff --no-renames --name-only "$BASE_SHA...$HEAD_SHA" -- 'package.json' ':(glob)**/package.json')
  fi
fi

# Prints the GitHub Actions jobs whose latest run passed on the pull request this push merged.
# Prints nothing unless its head and the pushed commit have the same tree, or if another pull
# request has the same head, because its checks could have tested a merge into another branch.
merged_checks() {
  local repo=repos/$GITHUB_REPOSITORY head tree sharing
  head=$(gh api "$repo/commits/$GITHUB_SHA/pulls" \
    --jq 'map(select(.merge_commit_sha == env.GITHUB_SHA and .base.ref == "main"))[0].head.sha // empty') || return 1
  [[ -n $head ]] || return 0
  tree=$(gh api "$repo/git/commits/$head" --jq .tree.sha) || return 1
  [[ $tree == "$(git rev-parse "$GITHUB_SHA^{tree}")" ]] || return 0
  sharing=$(gh api "$repo/commits/$head/pulls" --jq 'map(.head.sha)[]' | grep -Fxc "$head") || return 1
  ((sharing == 1)) || return 0
  # 15368 is the GitHub Actions app, the source the main ruleset requires. Closing the pull request
  # adds skipped runs, which say nothing about the files. A larger ID is a later run.
  gh api --paginate "$repo/commits/$head/check-runs?filter=all&per_page=100" \
    --jq '.check_runs[] | select(.app.id == 15368 and .conclusion != "skipped") | [.id, .name, .conclusion // "pending"] | @tsv' |
    sort -n | awk -F '\t' '{ latest[$2] = $3 } END { for (name in latest) if (latest[name] == "success") print name }'
}

skip_mac() {
  local name=$1
  shift
  if [[ $release_manifest_only == true ]]; then
    echo "$name=true"
  else
    skip "$name" "$@"
  fi
}

# Paths no macOS PR job reads: backend, standalone tools, repo linter/bot configs and non-macOS workflows.
unread=(
  ':!packages/convex'
  ':!.coderabbit.yaml'
  ':!renovate.json'
  ':!.fallowrc.jsonc'
  ':!.dependency-cruiser.cjs'
  ':!.dependency-cruiser-known-violations.json'
  ':!oxlint.config.ts'
  ':!oxfmt.config.ts'
  ':!skills-lock.json'
)
for workflow in auto-merge ci convex macos release stale-claims testflight; do
  unread+=(":!.github/workflows/$workflow.yml")
done

skip skip
if [[ $GITHUB_EVENT_NAME == push ]]; then
  passed=
  [[ -z ${GH_TOKEN:-} ]] || passed=$(merged_checks) || passed=
  echo 'skip-expo=true'
  for job in 'skip-client=Swift client' 'skip-storage=Native storage checks'; do
    echo "${job%%=*}=$(grep -Fxq "${job#*=}" <<<"$passed" && echo true || echo false)"
  done
  exit
fi
skip_mac skip-expo "${unread[@]}" ':!.github/workflows/native.yml' ':!apps/apple' ':!native/mail-client' \
  ':!native/private-inbox/Tests' ':!native/private-inbox/integration' ':(exclude,glob)packages/*/test/**'
# RetirementTests reads both legacy hosts, so only the backend and non-macOS configs are unread here.
skip_mac skip-client "${unread[@]}" ':!.github/workflows/mobile.yml'
# Native storage checks run only SwiftPM/Xcode and pure-Node runner tests (no pnpm or workspace packages).
skip_mac skip-storage "${unread[@]}" ':!.github/workflows/mobile.yml' ':!apps' ':!packages' \
  ':!native/app-icon' ':!native/design' ':!native/localization' \
  ':!pnpm-lock.yaml' ':!pnpm-workspace.yaml' ':!package.json' ':!turbo.json' ':!patches'
