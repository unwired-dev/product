#!/usr/bin/env bash
# Runs the TypeScript and Fallow job commands from .github/workflows/ci.yml
# locally and prints one verdict line. The CI scripts job uses --scripts-only
# after checking workflow permissions, with a shallow checkout.
# Usage: mise exec -- scripts/pre-handoff.sh [--baseline] [comparison-base]
# The comparison base defaults to the merge-base with origin/main. --baseline
# runs the checks on HEAD in a detached worktree, so edits made meanwhile in
# this checkout cannot change the result.

set -uo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." || exit 2
if [ "${1:-}" = --baseline ]; then
  shift
  tmp=$(mktemp -d) || exit 2
  trap 'git worktree remove --force "$tmp/base"; rm -rf "$tmp"' EXIT
  git worktree add --detach --quiet "$tmp/base" HEAD || exit 2
  cd "$tmp/base" && pnpm install --frozen-lockfile --silent && scripts/pre-handoff.sh "$@"
  exit
fi
if [ "${1:-}" != --scripts-only ] && ! base=$(git rev-parse --verify --quiet "${1:-$(git merge-base HEAD origin/main)}^{commit}"); then
  printf '\npre-handoff: FAIL: no comparison base (pass one or fetch origin/main)\n'
  exit 1
fi
logs=$(mktemp -d) || exit 2
failed=()
par_labels=()
par_pids=()
par_logs=()

stop_parallel() {
  local pid
  for pid in ${par_pids[@]+"${par_pids[@]}"}; do
    kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
  done
  local deadline=$((SECONDS + 2))
  for pid in ${par_pids[@]+"${par_pids[@]}"}; do
    while kill -0 -- "-$pid" 2>/dev/null && [ "$SECONDS" -lt "$deadline" ]; do
      sleep 0.05
    done
    kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  par_pids=()
}

cleanup() {
  stop_parallel
  rm -rf "$logs"
}

trap cleanup EXIT
trap 'stop_parallel; exit 130' INT
trap 'stop_parallel; exit 143' TERM

step() {
  printf '\n==> %s\n' "$*"
  "$@" || failed+=("$*")
}

# Run the independent script and contract suites concurrently in their own
# process groups so interruption stops descendants cleanly, then replay logs
# in deterministic order.
run_parallel() {
  local idx=${#par_labels[@]}
  local log="$logs/step-$idx.log"
  par_labels+=("$*")
  par_logs+=("$log")
  set -m
  "$@" </dev/null >"$log" 2>&1 &
  par_pids+=("$!")
  set +m
}

wait_parallel() {
  local idx
  for ((idx = 0; idx < ${#par_pids[@]}; idx++)); do
    local status=0
    wait "${par_pids[$idx]}" || status=$?
    printf '\n==> %s\n' "${par_labels[$idx]}"
    cat "${par_logs[$idx]}"
    if [ "$status" -ne 0 ]; then
      failed+=("${par_labels[$idx]}")
    fi
  done
  par_pids=()
}

[ "${1:-}" = --scripts-only ] || run_parallel bash scripts/check-workflow-permissions.sh
run_parallel node scripts/check-changesets.mjs
run_parallel node --test scripts/check-changesets.test.mjs scripts/release.test.mjs scripts/auto-merge.test.mjs
run_parallel pnpm test:distribution
run_parallel pnpm test:tooling
run_parallel pnpm test:legacy-hosts
wait_parallel
if [ "${1:-}" = --scripts-only ]; then
  [ ${#failed[@]} -eq 0 ]
  exit
fi

step pnpm exec turbo run lint lint:boundaries format check-types test --continue=dependencies-successful \
  --filter=// \
  --filter='./packages/*'
step pnpm exec turbo run check-types test --continue=dependencies-successful \
  --filter=@private-email/mobile \
  --filter=@private-email/macos
step pnpm exec fallow audit --gate new-only --changed-since "$base" --format json --quiet

head=$(git rev-parse --short HEAD)
[ -z "$(git status --porcelain)" ] || head="$head+uncommitted"
if [ ${#failed[@]} -eq 0 ]; then
  printf '\npre-handoff: PASS at %s (base %s)\n' "$head" "$(git rev-parse --short "$base")"
else
  load_note=$(uptime 2>/dev/null | sed -n 's/.*load averages\{0,1\}: //p')
  if [ -n "$load_note" ]; then
    printf '\npre-handoff: FAIL at %s (base %s) [load %s]: %s\n' "$head" "$(git rev-parse --short "$base")" \
      "$load_note" "$(IFS=';'; printf '%s' "${failed[*]}")"
  else
    printf '\npre-handoff: FAIL at %s (base %s): %s\n' "$head" "$(git rev-parse --short "$base")" \
      "$(IFS=';'; printf '%s' "${failed[*]}")"
  fi
  exit 1
fi
