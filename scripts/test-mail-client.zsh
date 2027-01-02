#!/bin/zsh
# Runs the mail-client tests whose names match a filter. Unlike `swift test`, exits 1 when
# no Swift Testing case ran, such as after a typo or when every match was skipped.
set -euo pipefail
if (( $# != 1 )) || [[ -z "$1" ]]; then
  print -u2 "Usage: zsh scripts/test-mail-client.zsh <filter>"
  exit 2
fi
cd "${0:A:h}/.."
source scripts/native-build-lock.zsh
acquire_native_build_lock
events=$(mktemp)
trap 'rm -f "$events"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
swift test --package-path native/mail-client --force-resolved-versions "--filter=$1" \
  --experimental-maximum-parallelization-width 12 \
  --event-stream-output-path "$events" --event-stream-version 0

jq -rs '
  [.[] | select(.kind == "test" and .payload.kind == "function").payload.id] as $tests
  | [.[] | select(.kind == "event").payload] as $events
  | def having($kind): [$events[] | select(.kind == $kind).testID | select(IN($tests[]))] | unique;
  # A cancelled test also ends.
  (having("testSkipped") + having("testCancelled") | unique) as $skipped
  | (having("testEnded") - $skipped) as $ran
  | "\nRan \($ran | length):", "  \($ran[])",
    if $skipped != [] then "Skipped \($skipped | length), not evidence:", "  \($skipped[])" else empty end,
    if $ran == [] then "error: no test ran\n" | halt_error(1) else empty end
' "$events"
