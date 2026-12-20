#!/usr/bin/env bash
# changesets/action runs this on every push to main without pending changesets.
# Reporting a tag through CHANGESETS_OUTPUT makes the action push it and set
# `published`; the workflow's next step creates the GitHub Release.
set -euo pipefail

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
version_pr=$(gh api --paginate "repos/$GITHUB_REPOSITORY/commits/$GITHUB_SHA/pulls" --jq '.[] | select(.merged_at != null and .base.ref == "main" and .head.ref == "changeset-release/main") | .number')
if [[ -z "$version_pr" ]]; then
  echo 'Only a merged version pull request releases the hosts'
  exit 0
fi
tag="v$apple"
# List through the API so a network/auth error fails rather than looking absent.
existing=$(gh api "repos/$GITHUB_REPOSITORY/git/matching-refs/tags/$tag" --jq ".[] | select(.ref == \"refs/tags/$tag\") | .object.sha")
if [[ -n "$existing" ]]; then
  if [[ "$existing" != "$GITHUB_SHA" ]]; then
    echo 'The release tag points to another commit; refusing to upload it' >&2
    exit 1
  fi
  echo "$tag is already released"
  exit 0
fi
printf '{"type":"git-tag","tag":"%s","packageName":"@private-email/apple"}\n' "$tag" >> "$CHANGESETS_OUTPUT"
