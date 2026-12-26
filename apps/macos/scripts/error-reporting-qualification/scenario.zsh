#!/bin/zsh
# One error-reporting qualification scenario from a disposable Mock Mail Session copy; run it
# through qualify-error-reporting.zsh. zsh scenario.zsh <Testing app> <run directory> <scenario>
set -euo pipefail
here=${0:A:h}
repo=${here:h:h:h:h}
source_app=$1
tools=$2
scenario=$3
out=$tools/$scenario
port=${UNWIRED_QUALIFICATION_PORT:-18787}
mkdir "$out"
log() { print -r -- "$(date -u +%H:%M:%S) $*" | tee -a "$out/run.log"; }
fail() { log "FAIL $*"; exit 1; }

swiftc "$repo/scripts/cleanup-mock-macos.swift" -o "$out/cleanup"
bundle=$(python3 "$repo/scripts/prepare-mock-app.py" macos "$source_app" "$out/Mock.app" "$out/cleanup")
container="$HOME/Library/Containers/$bundle/Data/Library/Application Support/$bundle/ErrorReporting"
: > "$out/requests.jsonl"
node "$here/receiver.mjs" "$port" "$out/requests.jsonl" &
receiver=$!
pid=
cleanup() {
  if [[ -n "$pid" ]]; then
    kill "$pid" 2>/dev/null || true
    for _ in {1..20}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.25; done
    kill -9 "$pid" 2>/dev/null || true
  fi
  kill "$receiver" 2>/dev/null || true
  rm -f "$out/crash" "$out/dump"
  # A copy whose storage could not be removed keeps its signed helper for recovery.
  "$out/Cleanup.app/Contents/MacOS/cleanup" "$bundle" || {
    print -u2 "Cleanup failed; retained the helper and ownership record: $out"
    return 1
  }
  rm -rf "$HOME/Library/Containers/$bundle" "$out/Mock.app" "$out/Cleanup.app" "$out/cleanup" \
    "$out/mock-entitlements.plist"
}
trap 'code=$?; cleanup || code=1; exit $code' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
control() { curl -sf -m 5 -X POST "http://127.0.0.1:$port/control/capture" -d "$1" > /dev/null; }
for _ in {1..40}; do control accept && break; sleep 0.25; done

ax() { "$tools/ax" "$pid" "$@" || fail "ax $*"; }
mode() { control "$1"; log "receiver capture mode $1"; }
captures() { grep -c '"arrived":"/api/error-reporting/capture"' "$out/requests.jsonl" || true; }
launches() { cat "$out/events.log" 2>/dev/null | grep -c launch; }
launch() {
  local before=$(launches)
  UNWIRED_QUALIFICATION_DIR="$out" UNWIRED_QUALIFICATION_PORT="$port" \
    DYLD_INSERT_LIBRARIES="$tools/inject.dylib" "$out/Mock.app/Contents/MacOS/UnwiredMail" \
    > "$out/app-$(date +%s).log" 2>&1 &
  pid=$!
  for _ in {1..40}; do (( $(launches) > before )) && break; sleep 0.25; done
  (( $(launches) > before )) || fail "inserted library did not load"
  "$tools/ax" "$pid" wait "Privacy & Data" 60 2>/dev/null || ax wait "Sync is on" 60
  log "launched pid $pid"
}
crash() {
  : > "$out/crash"
  for _ in {1..80}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.25; done
  kill -0 "$pid" 2>/dev/null && fail "app survived the crash trigger"
  wait "$pid" 2>/dev/null || true
  pid=
  grep -q "applied=breadcrumb,scope" "$out/events.log" || fail "sensitive values were not injected"
  log "crashed; collector files: $(find "$container/collector" -type f 2>/dev/null | wc -l | tr -d ' ')"
}
quit() {
  osascript -e "tell application id \"$bundle\" to quit" > /dev/null
  for _ in {1..80}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.25; done
  kill -0 "$pid" 2>/dev/null && fail "the app did not quit within 20 seconds"
  wait "$pid" 2>/dev/null || true
  pid=
  log "quit"
}
check() { python3 "$here/check.py" "$@"; }
# Each snapshot is written fresh by the running app; a failed Keychain read fails the run.
dump() {
  rm -f "$out/state.json"
  : > "$out/dump"
  for _ in {1..40}; do [[ -e "$out/state.json" ]] && break; sleep 0.25; done
  [[ -e "$out/state.json" ]] || fail "no state snapshot $1"
  local summary
  summary=$(check summary "$out/state.json") || fail "unreadable state snapshot $1"
  cp "$out/state.json" "$out/state-$1.json"
  log "state $1: $summary"
}
settings() { "$tools/ax" "$pid" wait "Share error reports" 1 2>/dev/null || ax press "Privacy & Data"; }
# Toggles Share error reports and confirms the stored consent. A press that misses the switch is
# repeated; a switch that changes while consent does not is a failure.
consent() {
  local stored=false shown=0
  [[ $1 == on ]] && stored=true shown=1
  settings
  for _ in 1 2 3; do
    ax press "Share error reports"
    sleep 2
    dump "consent-$1"
    grep -q "\"enabled\" : $stored" "$out/state.json" && { log "consent $1"; return; }
    [[ $(ax value "Share error reports") == "$shown" ]] && fail "the switch shows $1 but consent did not change"
    log "the press did not reach the switch; pressing again"
  done
  fail "consent did not turn $1"
}
await_capture() {
  for _ in {1..120}; do (( $(captures) >= $1 )) && return 0; sleep 1; done
  fail "no capture request"
}
clean() {
  check clean "$out/state.json" || fail "a raw crash report or queued projection remains"
  log "no raw crash report, native report or queued projection on disk"
}
off() { check off "$out/state.json" || fail "consent is on"; log "consent is off"; }
mark() { baseline=$(captures); }
quiet() {
  sleep 75
  (( $(captures) == baseline )) || fail "a capture request was sent after relaunch"
  log "no capture request since relaunch (75 s)"
}

case $scenario in
  forward)
    launch; consent on; crash
    launch; await_capture 1; dump after-capture; quit
    check forward "$out/requests.jsonl" || fail "a capture is not the expected native crash report"
    log "the capture carries only the field table's native crash fields" ;;
  before-crash)
    launch; consent on; consent off; crash
    mark; launch; dump relaunch; off; clean; quiet; quit ;;
  in-flight)
    # The receiver holds captures; the launch forward keeps Settings loading, so withdraw during
    # the retried forward.
    mode hold
    launch; consent on; crash
    launch; settings; await_capture 2
    cancelled=$(check cancelled "$out/requests.jsonl")
    consent off
    (( $(check cancelled "$out/requests.jsonl") > cancelled )) ||
      fail "withdrawal did not cancel the held capture before its 10 s timeout"
    log "withdrawal cancelled the held capture"
    quit
    mode accept
    mark; launch; dump relaunch; off; clean; quiet; quit ;;
  expired)
    launch; consent on; crash
    reports=$(find "$container/collector" -type f -path '*/Reports/*' | wc -l | tr -d ' ')
    (( reports > 0 )) || fail "no raw crash report after the crash"
    find "$container/collector" -type f -path '*/Reports/*' -exec touch -t "$(date -v-25H +%Y%m%d%H%M)" {} +
    log "aged $reports raw crash report(s) by 25 h"
    mark; launch; dump relaunch; clean; quiet; quit ;;
  sign-out)
    # The receiver asks for a retry, so the crash stays queued until sign-out.
    mode retry
    launch; consent on; quit
    launch; ax press "Continue"; ax press "Sign in with Google"
    ax wait "Approve this device" 30; ax press "Check for Approval"; ax wait "Sync is on" 30
    log "signed in"
    crash
    launch; await_capture 1; dump queued
    check queued "$out/state.json" || fail "no crash report is queued"
    ax press "Sign Out of This Device"; ax wait "Your other devices" 15
    ax press "Sign Out of This Device"; ax wait "Your mail," 15; log "signed out"
    dump signed-out; off; clean; quit
    mode accept
    mark; launch; dump relaunch; off; clean; quiet; quit ;;
  *) fail "unknown scenario $scenario" ;;
esac
check scan "$out/requests.jsonl" "$out/requests.log" || fail "a request carried an injected value or left the receiver"
log "no injected value in any request; no request outside the receiver"
log "PASS $scenario"
