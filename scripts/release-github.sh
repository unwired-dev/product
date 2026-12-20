#!/usr/bin/env bash
# The Release workflow runs this after changesets/action pushed the release tag.
# The GitHub Release body is the Apple changelog section for the version. GitHub
# refuses a body over 125,000 characters, so a longer section is linked instead.
set -euo pipefail

tag=$1
notes=$(awk -v heading="## ${tag#v}" '
  $0 == heading { found = 1; next }
  found && /^## / { exit }
  found { print }
  END { if (!found) exit 1 }
' apps/apple/CHANGELOG.md) || {
  echo "apps/apple/CHANGELOG.md has no section for $tag" >&2
  exit 1
}
# Byte length, so multi-byte characters can only make the check stricter.
if (( $(printf '%s' "$notes" | wc -c) > 125000 )); then
  notes="The changelog for $tag is too long for a GitHub Release. Read it in [apps/apple/CHANGELOG.md](https://github.com/$GITHUB_REPOSITORY/blob/$tag/apps/apple/CHANGELOG.md)."
fi
printf '%s' "$notes" | gh release create "$tag" --verify-tag --title "$tag" --notes-file -
