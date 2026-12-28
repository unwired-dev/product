#!/bin/zsh
set -euo pipefail
root=${0:A:h:h:h:h}
stage_runner=(python3 -I -S "${0:A:h}/run-stage.py")
SECONDS=0
# Leave cleanup and upload time inside the verification step and job limits.
readonly verification_limit=3000
unused_jobs=(${(f)"$(<"${0:A:h}/unused-simulator-jobs.txt")"})
startup=${UNWIRED_STORAGE_STARTUP_SECONDS:-720}
[[ "$startup" == <1-720> ]] || exit 2
run_stage() {
  local stage=$1
  shift
  $stage_runner "$stage" "$(( verification_limit - SECONDS ))" "$startup" "$@"
}

platform=${1:-ios}
case "$platform" in
  ios) device_type=iPhone-18-Pro ;;
  ipad) device_type=iPad-Pro-11-inch-M5-12GB ;;
  macos) ;;
  *) print -u2 'Expected ios, ipad or macos'; exit 2 ;;
esac
# Only the supervised test command receives forwarded TEST_RUNNER_ credentials.
forwarded=(${(k)parameters[(I)TEST_RUNNER_*]})
for name in $forwarded; do typeset +x $name; done
build_volume=$root
[[ "$platform" != macos ]] || build_volume=$(getconf DARWIN_USER_TEMP_DIR)
(( $(df -k "$build_volume" | awk 'NR == 2 {print $4}') >= 6 * 1024 * 1024 ))
mkdir -p "$root/artifacts/private-inbox"
# A caller may pass the empty integration evidence directory it created for this run.
if (( $# > 1 )); then
  [[ -d "$2" && -r "$2" && "${2:A}" == "$root/artifacts/private-inbox/integration."* && -z "$(ls -A "$2")" ]] ||
    { print -u2 'Expected an empty integration evidence directory'; exit 2; }
  export UNWIRED_STORAGE_PROBE=${2:A}
else
  export UNWIRED_STORAGE_PROBE=$(mktemp -d "$root/artifacts/private-inbox/integration.XXXXXX")
fi
derived="$UNWIRED_STORAGE_PROBE/DerivedData"
host_dir=''
if [[ "$platform" == macos ]]; then
  # StorageHost runs from its build products. run-stage.py finds it by the probe's name.
  source "$root/scripts/mac-test-host.zsh"
  host_dir=$(make_mac_test_host)
  derived="$host_dir/${UNWIRED_STORAGE_PROBE:t}"
fi
owned_device=''
imap_server=''
smtp_server=''
dispose_device() {
  [[ -n "$owned_device" ]] || return 0
  # Split the time through minute 56, leaving four minutes for process stops,
  # DerivedData cleanup and shell overhead. Cap each simctl call at five minutes.
  local outcome=0 limit=$(( (verification_limit + 360 - SECONDS) / 2 ))
  (( limit <= 300 )) || limit=300
  if ! $stage_runner "shutdown-$attempt" "$limit" 0 xcrun simctl shutdown "$owned_device"; then
    print -u2 'Failed to shut down the storage simulator. Attempting deletion.'
    # Deletion can recover an already stopped device, but cannot prove a
    # timed-out shutdown command and its descendants are gone.
    grep -Eq " shutdown-$attempt (exited |process group stopped)" "$UNWIRED_STORAGE_PROBE/progress.log" || outcome=1
  fi
  if ! $stage_runner delete "$limit" 0 xcrun simctl delete "$owned_device"; then
    print -u2 "Failed to delete the storage simulator $owned_device"
    outcome=1
  fi
  # The exit trap must not spend the disposal budget again after a failed retry setup.
  owned_device=''
  return "$outcome"
}
cleanup() {
  local outcome=$?
  for server in "$imap_server" "$smtp_server"; do
    if [[ -n "$server" ]]; then
      kill -TERM "$server" >/dev/null 2>&1 || true
      wait "$server" >/dev/null 2>&1 || true
    fi
  done
  dispose_device || outcome=1
  $stage_runner cleanup 120 0 rm -rf "${host_dir:-$derived}" || {
    print -u2 'Failed to remove storage probe DerivedData'
    outcome=1
  }
  rm -f "$UNWIRED_STORAGE_PROBE/imap/ca.key" "$UNWIRED_STORAGE_PROBE/imap/server.key" || outcome=1
  exit "$outcome"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if [[ "$platform" != macos ]]; then
  mkdir "$UNWIRED_STORAGE_PROBE/imap"
  node "$root/native/private-inbox/integration/imap-server.mjs" "$UNWIRED_STORAGE_PROBE/imap" \
    > "$UNWIRED_STORAGE_PROBE/imap/server.log" 2>&1 &
  imap_server=$!
  for ready in {1..100}; do
    [[ -s "$UNWIRED_STORAGE_PROBE/imap/port" ]] && break
    kill -0 "$imap_server" || { cat "$UNWIRED_STORAGE_PROBE/imap/server.log" >&2; exit 1; }
    sleep 0.1
  done
  export UNWIRED_IMAP_TLS_TEST_PORT=$(cat "$UNWIRED_STORAGE_PROBE/imap/port")
  [[ "$UNWIRED_IMAP_TLS_TEST_PORT" == <1-65535> ]]
  # The SMTP fixture reuses the IMAP fixture's synthetic certificate and adds an untrusted one.
  node "$root/native/private-inbox/integration/smtp-server.mjs" "$UNWIRED_STORAGE_PROBE/imap" \
    > "$UNWIRED_STORAGE_PROBE/imap/smtp.log" 2>&1 &
  smtp_server=$!
  for ready in {1..100}; do
    [[ -s "$UNWIRED_STORAGE_PROBE/imap/smtp-ports" ]] && break
    kill -0 "$smtp_server" || { cat "$UNWIRED_STORAGE_PROBE/imap/smtp.log" >&2; exit 1; }
    sleep 0.1
  done
  export UNWIRED_SMTP_TLS_TEST_PORTS=$(cat "$UNWIRED_STORAGE_PROBE/imap/smtp-ports")
  [[ "$UNWIRED_SMTP_TLS_TEST_PORTS" == <1-65535>,<1-65535>,<1-65535>,<1-65535>,<1-65535> ]]
fi
run_stage project "${RUBY:-ruby}" "$root/native/private-inbox/integration/create-project.rb" "$platform"
xcodebuild=(xcodebuild -project "$UNWIRED_STORAGE_PROBE/StorageProbe.xcodeproj" -scheme StorageProbe
  -onlyUsePackageVersionsFromResolvedFile -derivedDataPath "$derived")
destination='platform=macOS'
[[ "$platform" == macos ]] || destination='generic/platform=iOS Simulator'
# Build before booting the simulator. Retry only a SwiftPM binary download timeout,
# keeping the first log and reusing this probe's package checkouts.
log="$UNWIRED_STORAGE_PROBE/build.log"
for attempt in 1 2; do
  if run_stage "build-$attempt" $xcodebuild build-for-testing -destination "$destination" ARCHS="$(uname -m)" > "$log" 2>&1; then
    break
  fi
  if (( attempt == 2 )) || ! grep -Eq 'failed downloading .* required by binary target .*downloadError\("The request timed out\."\)' "$log"; then
    tail -60 "$log" >&2
    exit 1
  fi
  print -u2 'SwiftPM binary download timed out. Retrying the storage build once.'
  mv "$log" "$UNWIRED_STORAGE_PROBE/build-1.log"
done
print 'Built the storage suite'

retryable_session() {
  # Swift Testing prints the run banner even when it selects zero tests.
  # Recheck the final log for individual starts and unfinished runs.
  awk -v result="$result" '
    /Test Case .* started/ { exit 1 }
    /◇ Test .* started/ && !/◇ Test run started/ { exit 1 }
    /Test run started/ { unfinished = 1 }
    /Test run with 0 tests .*passed/ && result == 0 { unfinished = 0 }
    END { if (unfinished) exit 1 }
  ' "$log" || return 1
  if (( result == 124 )); then
    # Preserve the watchdog status even if cleanup failed. Only positive
    # confirmation that the old group is gone permits reusing the build.
    grep -Fq " test-$attempt process group stopped" "$UNWIRED_STORAGE_PROBE/progress.log"
    return
  fi
  (( result == 0 )) && return 0
  grep -Fq " test-$attempt exited " "$UNWIRED_STORAGE_PROBE/progress.log" || return 1
  if grep -Fq 'xcodebuild: error: Unable to find a device matching the provided destination specifier:' "$log" &&
    grep -Fq "id:$owned_device }" "$log"; then
    return 0
  fi
  grep -Eqi 'testmanagerd.*(socket.*(missing|not found|failed|unavailable)|failed to (connect|establish)|connection.*(invalid|interrupted|lost))|CoreSimulator.*(disconnected|connection.*invalid|service.*invalid)' "$log"
}

frozen_session() {
  # StorageHost reports when the system stopped running it, so even a test failure
  # says nothing about the code. Only a confirmed exit permits reusing the build.
  grep -Fq " test-$attempt exited " "$UNWIRED_STORAGE_PROBE/progress.log" || return 1
  grep -Eq 'StorageHost did not run for [0-9]+ seconds' "$log" && return 0
  # When only the Mac was held up, every failed test must have hit its time limit (#4580).
  # A test case is its name and arguments. Only its issues after the limit are the
  # result of the cancellation.
  grep -Eq " test-$attempt host did not run for [0-9]+ seconds" "$UNWIRED_STORAGE_PROBE/progress.log" &&
    awk '
      /Test Case .* failed|XCTAssert[^ ]* failed|unexpected exit, crash/ { other = 1 }
      /recorded an issue/ {
        name = $0
        sub(/ at [^ ]+\.swift:[0-9]+:[0-9]+: .*/, "", name)
        if (/\.swift:[0-9]+:[0-9]+: Time limit was exceeded: /) found = limited[name] = 1
        else if (!(name in limited)) other = 1
        next
      }
      /Expectation failed|Caught error:/ { other = 1 }
      END { exit !found || other }
    ' "$log"
}

simulator() {
  local remaining=$(( simulator_deadline - SECONDS ))
  if [[ "$1" == bootstatus ]] && (( startup < remaining )); then
    remaining=$startup
  fi
  $stage_runner "$1-$attempt" "$remaining" 0 xcrun simctl "$@"
}

setup_simulator() {
  local simulator_deadline=$(( SECONDS + 720 ))
  (( simulator_deadline <= verification_limit )) || simulator_deadline=$verification_limit
  owned_device=$(simulator create "Private Inbox ${UNWIRED_STORAGE_PROBE:t}" "com.apple.CoreSimulator.SimDeviceType.$device_type" com.apple.CoreSimulator.SimRuntime.iOS-27-0) || return 1
  [[ -n "$owned_device" ]] || return 1
  local runtime
  runtime=$(simulator list runtimes -j | jq -er '.runtimes[]
    | select(.identifier == "com.apple.CoreSimulator.SimRuntime.iOS-27-0").runtimeRoot') || return 1
  simulator boot "$owned_device" || return 1
  # The simulator's own services can hold a hosted runner at a load of 500 without
  # any test running. Unload them first: until then every command here takes minutes.
  # simctl boot --disabledJob does not stop them (#4580).
  # Keep com.apple.nanoregistryd off the list: CoreSimulatorBridge queries it during
  # boot, and unloading it too early can stop the boot from finishing (#4700).
  simulator spawn "$owned_device" launchctl unload -w \
    "$runtime/System/Library/LaunchDaemons/"${^unused_jobs}.plist || return 1
  simulator bootstatus "$owned_device" -b || return 1
  # Only this run's disposable simulator trusts the generated synthetic CA.
  simulator keychain "$owned_device" add-root-cert "$UNWIRED_STORAGE_PROBE/imap/ca.pem" || return 1
  if [[ -n "${UNWIRED_STANDARDS_CA:-}" ]]; then
    simulator keychain "$owned_device" add-root-cert "$UNWIRED_STANDARDS_CA" || return 1
  fi
  destination="platform=iOS Simulator,id=$owned_device"
}

# Pipe NUL-delimited values straight to the child that execs xcodebuild.
# No credentials in watchdog arguments, environment, temporary files or logs.
test_command=($xcodebuild)
if (( $#forwarded )); then
  test_command=(/bin/zsh -fc '
    while IFS= read -rd "" name; do
      IFS= read -rd "" value || exit 1
      export "$name=$value"
    done
    exec "$@"
  ' storage-test $xcodebuild)
fi

readonly failures='Expectation failed|Caught error:|recorded an issue|Test run .* failed|Test Case .* failed|XCTAssert[^ ]* failed'
for attempt in 1 2; do
  result=0
  log="$UNWIRED_STORAGE_PROBE/test-$attempt.log"
  if [[ "$platform" != macos ]] && ! setup_simulator > "$UNWIRED_STORAGE_PROBE/simulator-$attempt.log" 2>&1; then
    cat "$UNWIRED_STORAGE_PROBE/progress.log" >&2
    exit 1
  fi
  for name in $forwarded; do print -rN -- "$name" "${(P)name}"; done |
    run_stage "test-$attempt" $test_command test-without-building -destination "$destination" \
      -resultBundlePath "$UNWIRED_STORAGE_PROBE/result-$attempt.xcresult" -parallel-testing-enabled NO \
      -test-timeouts-enabled YES -maximum-test-execution-time-allowance 120 > "$log" 2>&1 || result=$?
  failed=0
  if grep -Eq "$failures" "$log"; then
    failed=1
  fi
  if (( result == 0 && ! failed )) && grep -Eq 'Test run with [1-9][0-9]* tests .* passed' "$log"; then
    if [[ -n "$imap_server" ]]; then
      kill -TERM "$imap_server" "$smtp_server"
      wait "$imap_server"
      wait "$smtp_server"
      imap_server=''
      smtp_server=''
      [[ -f "$UNWIRED_STORAGE_PROBE/imap/result.json" ]]
      [[ -f "$UNWIRED_STORAGE_PROBE/imap/smtp-result.json" ]]
    fi
    if [[ "$platform" == macos ]]; then
      # A process keeps the installation it opened until it ends, so these need one each.
      for name in originalInstallationReachesSignIn separateStorageLeavesARunningOwnerAlone; do
        log="$UNWIRED_STORAGE_PROBE/test-$name.log"
        run_stage "test-$name" env TEST_RUNNER_UNWIRED_OWN_PROCESS=1 $xcodebuild test-without-building \
          -destination "$destination" -only-testing:"StorageProbe/PrivateInboxTests/$name()" \
          -test-timeouts-enabled YES -maximum-test-execution-time-allowance 120 > "$log" 2>&1 &&
          grep -q "Test $name() passed" "$log" || { tail -60 "$log" >&2; exit 1; }
      done
    fi
    print "Private Inbox integration evidence: $UNWIRED_STORAGE_PROBE"
    exit 0
  fi
  if [[ "$platform" != macos && "$attempt" == 1 ]] && (( SECONDS < verification_limit )) &&
    { frozen_session || { (( ! failed )) && retryable_session } }; then
    # Keep the first attempt's freeze and failures in the job output. The tests that ran after them
    # can fill any tail of the log.
    grep -E -m 60 "StorageHost did not run|$failures" "$log" >&2 || true
    grep -E " test-$attempt (host did not run|no test output|test session)" "$UNWIRED_STORAGE_PROBE/progress.log" >&2 || true
    dispose_device || exit 1
    (( SECONDS < verification_limit )) || exit 1
    print -u2 'Storage test infrastructure failure. Retrying once on a fresh simulator.'
    continue
  fi
  tail -60 "$log" >&2
  tail -10 "$UNWIRED_STORAGE_PROBE/progress.log" >&2
  # A test can still start while the watchdog stops Xcode.
  if (( result == 124 && ! failed )) &&
    ! grep -E '◇ Test .* started|Test Case .* started' "$log" | grep -Fv 'Test run started' > /dev/null; then
    print -u2 'No storage test ran in this attempt: Xcode never started the session. Rerun the job.'
  fi
  exit 1
done
