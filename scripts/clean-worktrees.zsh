#!/bin/zsh
set -euo pipefail

print 'Report only. Review active sessions and ignored files before removing any candidate.'
if ! base=$(git rev-parse --verify --quiet 'refs/remotes/origin/main^{commit}'); then
  print -u2 'Missing origin/main. Run git fetch origin main and retry.'
  exit 1
fi

current=$(git rev-parse --show-toplevel)
primary=true
git worktree list --porcelain -z | while IFS= read -r -d '' field; do
  case $field in
    'worktree '*)
      tree=${field#worktree }
      protected=$primary
      primary=false
      ;;
    locked*|prunable*|bare) protected=true ;;
    '')
      [[ $protected == false && $tree != "$current" && -f $tree/.git ]] || continue
      git -C "$tree" merge-base --is-ancestor HEAD "$base" || continue
      changes=$(git --no-optional-locks -C "$tree" status --porcelain \
        --untracked-files=normal --ignore-submodules=none) || continue
      [[ -z $changes ]] || continue
      env_files=$(git -C "$tree" ls-files --others --ignored --exclude-standard -- \
        '.env' '.env.*' '*/.env' '*/.env.*' '*/.xcode.env*') || continue
      [[ -z $env_files ]] || continue
      print -r -- "Candidate: ${(q-)tree}"
      ;;
  esac
done
