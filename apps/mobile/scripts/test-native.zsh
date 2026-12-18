#!/bin/zsh
set -euo pipefail
runner_start=$SECONDS

if [[ $# == 0 || ! -d "$1" || "$1" != *.app ]]; then
  print -u2 'Usage: pnpm test:native /absolute/path/to/Release-iphonesimulator/UnwiredMail.app [simulator device type ...]'
  exit 2
fi
source_app="${1:A}"
# Optional device types let CI run one device per job; the default covers both.
device_types=("${@:2}")
if (( $#device_types == 0 )); then
  device_types=(
    com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro
    com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5-12GB
  )
fi
mobile_root="${0:A:h:h}"
repo_root="${mobile_root:h:h}"
mkdir -p "$repo_root/artifacts/expo-bootstrap"
run_dir=$(mktemp -d "$repo_root/artifacts/expo-bootstrap/native-XXXXXX")
print "Native evidence: $run_dir"
owned_devices=()
cleanup() {
  local cleanup_exit=0
  for device_id in "${owned_devices[@]}"; do
    xcrun simctl shutdown "$device_id" >/dev/null 2>&1 || true
    xcrun simctl delete "$device_id" >/dev/null 2>&1 || cleanup_exit=1
  done
  rm -rf "$run_dir/Mock.app" "$run_dir"/appearance-*/Mock.app(N) "$run_dir/DerivedData" || cleanup_exit=1
  return "$cleanup_exit"
}
trap 'run_exit=$?; cleanup || run_exit=1; print "{\"exitCode\":$run_exit,\"kind\":\"mock-mail-session\"}" > "$run_dir/result.json"; exit "$run_exit"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Journeys run in Dark, where an Inbox surface that stops short of an edge shows; Light hides it.
# UNWIRED_APPEARANCE=light repeats them in Light; UNWIRED_APPEARANCE=light,dark (or both) runs
# both on the same booted and settled simulator with a fresh disposable bundle ID per appearance
# so iOS Keychain items never leak across appearances.
raw_appearances=${UNWIRED_APPEARANCE:-dark}
[[ "$raw_appearances" == both ]] && raw_appearances="light,dark"
appearances=("${(@s:,:)raw_appearances}")
if (( $#appearances == 0 )); then
  print -u2 "Invalid UNWIRED_APPEARANCE: $raw_appearances"
  exit 2
fi
typeset -A seen_appearances=()
for appearance in "${appearances[@]}"; do
  if [[ "$appearance" != light && "$appearance" != dark ]]; then
    print -u2 "Invalid UNWIRED_APPEARANCE entry: $appearance (expected light, dark, or light,dark)"
    exit 2
  fi
  if (( ${+seen_appearances[$appearance]} )); then
    print -u2 "Duplicate UNWIRED_APPEARANCE entry: $appearance"
    exit 2
  fi
  seen_appearances[$appearance]=1
done
export UNWIRED_APPEARANCE=$appearances[1]
# UNWIRED_JOURNEY accepts one journey or a comma-separated list (e.g.
# testSelectAndReplaceMessage,testInboxVisual) to share one booted simulator.
raw_journeys=${UNWIRED_JOURNEY:-testSelectAndReplaceMessage}
journeys=("${(@s:,:)raw_journeys}")
if (( $#journeys == 0 )); then
  print -u2 "Invalid UNWIRED_JOURNEY: $raw_journeys"
  exit 2
fi
typeset -A seen_journeys=()
for journey in "${journeys[@]}"; do
  if [[ -z "$journey" ]]; then
    print -u2 "Invalid UNWIRED_JOURNEY entry: $raw_journeys"
    exit 2
  fi
  if (( ${+seen_journeys[$journey]} )); then
    print -u2 "Duplicate UNWIRED_JOURNEY entry: $journey"
    exit 2
  fi
  seen_journeys[$journey]=1
done

base_bundle_id=$(python3 "$repo_root/scripts/prepare-mock-app.py" mobile "$source_app" "$run_dir/Mock.app")
export UNWIRED_BUNDLE_ID="$base_bundle_id"
export UNWIRED_TEST_SCENARIO=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["scenario"])' "$run_dir/ownership.json")
app_bundle="$run_dir/Mock.app"

cp "$mobile_root/native-tests/InboxTests.swift" "$run_dir/"
builtin cd -q "$run_dir"
# Use the Ruby installation that provides CocoaPods and its xcodeproj gem.
"${RUBY:-ruby}" "$mobile_root/native-tests/create-project.rb"

# Cache the compiled InboxProbe bundle by source + toolchain hash so repeat runs and CI jobs do not
# recompile the 9k-line InboxTests.swift from scratch (opt out locally with UNWIRED_PROBE_CACHE=0;
# opt in on CI with UNWIRED_PROBE_CACHE=1).
probe_derived_data="$run_dir/DerivedData"
use_probe_cache=0
if [[ "${UNWIRED_PROBE_CACHE:-}" == "1" || ( -z "${CI:-}" && "${UNWIRED_PROBE_CACHE:-1}" != "0" ) ]]; then
  use_probe_cache=1
  xcode_version=$(xcodebuild -version 2>/dev/null || true)
  probe_hash=$(python3 -c '
import hashlib, pathlib, sys
h = hashlib.sha256()
h.update(sys.argv[1].encode())
for p in sys.argv[2:]:
    h.update(b"\0")
    path = pathlib.Path(p)
    if path.exists():
        h.update(path.read_bytes())
print(h.hexdigest()[:24])
' "$xcode_version" "$mobile_root/native-tests/InboxTests.swift" "$mobile_root/native-tests/create-project.rb")
  probe_cache_root="${UNWIRED_PROBE_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/unwired-mail/probes}"
  mkdir -p "$probe_cache_root"
  probe_derived_data="$probe_cache_root/mobile-$probe_hash"
fi

if (( use_probe_cache )); then
  zmodload zsh/system
  probe_lock="${probe_derived_data}.lock"
  : >> "$probe_lock"
  zsystem flock -f probe_lock_fd "$probe_lock"
  if [[ -f "$probe_derived_data/.built" && -d "$probe_derived_data/Build/Products/Debug-iphonesimulator/InboxProbe-Runner.app" ]]; then
    print "Reusing cached InboxProbe build: $probe_hash"
  else
    rm -f "$probe_derived_data/.built"
    xcodebuild build-for-testing -project InboxProbe.xcodeproj -scheme InboxProbe \
      -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
      -derivedDataPath "$probe_derived_data" CODE_SIGNING_ALLOWED=NO \
      > "$run_dir/build.log" 2>&1
    if [[ -d "$probe_derived_data/Build/Products/Debug-iphonesimulator/InboxProbe-Runner.app" ]]; then
      : > "$probe_derived_data/.built"
    fi
  fi
  zsystem flock -u "$probe_lock_fd"
else
  xcodebuild build-for-testing -project InboxProbe.xcodeproj -scheme InboxProbe \
    -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$probe_derived_data" CODE_SIGNING_ALLOWED=NO \
    > "$run_dir/build.log" 2>&1
fi

settle_limit=${UNWIRED_SIMULATOR_SETTLE_SECONDS:-90}
settle_cpu_threshold=${UNWIRED_SIMULATOR_SETTLE_CPU:-80}

# Runs a visual-phase command within the remaining visual deadline so optional visual work can
# never starve simulator cleanup or exhaust the E2E step timeout.
run_visual_cmd() {
  local log_path=$1
  shift
  local remaining=$(( visual_deadline - SECONDS ))
  if (( remaining <= 0 )); then
    [[ -n "$log_path" ]] && print -r -- "Visual phase skipped: budget exhausted" > "$log_path"
    return 124
  fi
  python3 -c '
import os, signal, subprocess, sys, time
timeout = int(sys.argv[1])
log_path = sys.argv[2]
cmd = sys.argv[3:]
log_file = open(log_path, "wb") if log_path else None
try:
    proc = subprocess.Popen(
        cmd,
        stdout=log_file if log_file is not None else None,
        stderr=subprocess.STDOUT if log_file is not None else None,
        start_new_session=True,
    )
    try:
        sys.exit(proc.wait(timeout=timeout))
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        deadline = time.monotonic() + 1.0
        while time.monotonic() < deadline:
            if proc.poll() is None:
                time.sleep(0.05)
                continue
            try:
                os.killpg(proc.pid, 0)
            except ProcessLookupError:
                break
            time.sleep(0.05)
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        proc.wait()
        if log_file is not None:
            log_file.write(f"\nVisual command timed out after {timeout}s\n".encode())
        sys.exit(124)
finally:
    if log_file is not None:
        log_file.close()
' "$remaining" "$log_path" "$@"
}

for device_type in "${device_types[@]}"; do
  for attempt in 1 2; do
    device_id=$(xcrun simctl create "Inbox bootstrap ${run_dir:t}" "$device_type" com.apple.CoreSimulator.SimRuntime.iOS-27-0)
    owned_devices+=("$device_id")
    print "$device_id" >> "$run_dir/devices.txt"
    xcrun simctl boot "$device_id"
    xcrun simctl bootstatus "$device_id" -b
    # A library photo for journeys that insert an image through the system Photos picker.
    xcrun simctl addmedia "$device_id" "$mobile_root/native-tests/photo.png"
    active_bundle_id="$base_bundle_id"
    export UNWIRED_BUNDLE_ID="$active_bundle_id"
    xcrun simctl install "$device_id" "$app_bundle"
    # Contacts stays denied, so typing a recipient never raises its system prompt (#2145).
    xcrun simctl privacy "$device_id" revoke contacts "$active_bundle_id"
    # A fresh device renders its wallpaper gallery after boot: PosterBoard extensions can spike CPU
    # on a 3-core runner and stall XCUITest (#2336). Wait until spikes subside or the cap elapses.
    settle_start=$SECONDS
    simulator_launchd=$(pgrep -f "launchd_sim .*/Devices/$device_id/" || true)
    quiet=0
    while [[ -n "$simulator_launchd" ]] && (( quiet < 2 && SECONDS - settle_start < settle_limit )); do
      device_cpu=$(ps -A -o ppid=,%cpu= | awk -v launchd="$simulator_launchd" '$1 == launchd { s += $2 } END { print int(s) }')
      (( device_cpu < settle_cpu_threshold )) && (( ++quiet )) || quiet=0
      sleep 3
    done
    (( quiet >= 2 )) && settled=settled || settled="not settled"
    print "Simulator $settled after $(( SECONDS - settle_start ))s: $device_type"

    all_passed=1
    retry_device=0
    run_index=0
    for journey in "${journeys[@]}"; do
      isolate_visual=0
      visual_deadline=0
      if [[ $journey == testInboxVisual && "${UNWIRED_ALLOW_VISUAL_FAILURE:-0}" == "1" ]]; then
        isolate_visual=1
        visual_timeout=${UNWIRED_VISUAL_TIMEOUT_SECONDS:-420}
        visual_deadline=$(( SECONDS + visual_timeout ))
        if [[ -n "${UNWIRED_STEP_BUDGET_SECONDS:-}" ]]; then
          step_deadline=$(( runner_start + UNWIRED_STEP_BUDGET_SECONDS ))
          (( step_deadline < visual_deadline )) && visual_deadline=$step_deadline
        fi
        if (( visual_deadline - SECONDS <= 0 )); then
          print -u2 "Visual phase skipped ($device_type): remaining step budget exhausted"
          continue
        fi
      fi
      # The visual journey's status bar is the one the frames draw, so screenshots compare (#1061).
      # An ISO time also fixes the date iPad shows, in the host's time zone (#1062).
      if [[ $journey == testInboxVisual ]]; then
        status_iso=$(python3 -c 'from datetime import datetime, timezone; print(datetime(2026, 9, 28, 9, 41, 0).astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z"))')
        if (( isolate_visual )); then
          if ! run_visual_cmd "" xcrun simctl status_bar "$device_id" override \
            --time "$status_iso" --dataNetwork wifi --wifiMode active \
            --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState discharging --batteryLevel 100; then
            print -u2 "Visual status bar override failed ($device_type); visual report job will flag it"
            continue
          fi
        else
          xcrun simctl status_bar "$device_id" override \
            --time "$status_iso" --dataNetwork wifi --wifiMode active \
            --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState discharging --batteryLevel 100
        fi
      fi
      for appearance in "${appearances[@]}"; do
        run_index=$(( run_index + 1 ))
        if (( run_index > 1 )); then
          # Uninstall the previous bundle (failing on error) and install a fresh
          # disposable bundle ID so iOS Keychain state never carries across runs.
          xcrun simctl uninstall "$device_id" "$active_bundle_id"
          appearance_dir="$run_dir/appearance-${device_id}-${journey}-${appearance}-${attempt}-${run_index}"
          mkdir -p "$appearance_dir"
          if (( isolate_visual )); then
            if ! active_bundle_id=$(run_visual_cmd "" python3 "$repo_root/scripts/prepare-mock-app.py" mobile "$source_app" "$appearance_dir/Mock.app") ||
              ! run_visual_cmd "" xcrun simctl install "$device_id" "$appearance_dir/Mock.app" ||
              ! run_visual_cmd "" xcrun simctl privacy "$device_id" revoke contacts "$active_bundle_id"; then
              print -u2 "Visual app installation failed ($device_type); visual report job will flag it"
              continue
            fi
          else
            active_bundle_id=$(python3 "$repo_root/scripts/prepare-mock-app.py" mobile "$source_app" "$appearance_dir/Mock.app")
            xcrun simctl install "$device_id" "$appearance_dir/Mock.app"
            xcrun simctl privacy "$device_id" revoke contacts "$active_bundle_id"
          fi
        fi
        export UNWIRED_BUNDLE_ID="$active_bundle_id"
        export UNWIRED_APPEARANCE="$appearance"
        regenerate_project=0
        if (( $#journeys > 1 && $#appearances > 1 )); then
          regenerate_project=1
          result_bundle="$run_dir/${device_id}-${journey}-${appearance}.xcresult"
          test_log="$run_dir/${device_id}-${journey}-${appearance}.log"
          load_label="$device_type ($journey/$appearance) attempt $attempt"
        elif (( $#journeys > 1 )); then
          regenerate_project=1
          result_bundle="$run_dir/${device_id}-${journey}.xcresult"
          test_log="$run_dir/${device_id}-${journey}.log"
          load_label="$device_type ($journey) attempt $attempt"
        elif (( $#appearances > 1 )); then
          regenerate_project=1
          result_bundle="$run_dir/${device_id}-${appearance}.xcresult"
          test_log="$run_dir/${device_id}-${appearance}.log"
          load_label="$device_type ($appearance) attempt $attempt"
        else
          result_bundle="$run_dir/$device_id.xcresult"
          test_log="$run_dir/$device_id.log"
          load_label="$device_type attempt $attempt"
        fi
        if (( regenerate_project )); then
          if (( isolate_visual )); then
            if ! run_visual_cmd "" "${RUBY:-ruby}" "$mobile_root/native-tests/create-project.rb"; then
              print -u2 "Visual probe project update failed ($device_type); visual report job will flag it"
              continue
            fi
          else
            "${RUBY:-ruby}" "$mobile_root/native-tests/create-project.rb"
          fi
        fi
        if (( isolate_visual )); then
          if ! run_visual_cmd "" xcrun simctl ui "$device_id" appearance "$appearance"; then
            print -u2 "Visual appearance switch failed ($device_type); visual report job will flag it"
            continue
          fi
        else
          xcrun simctl ui "$device_id" appearance "$appearance"
        fi
        "$repo_root/scripts/record-host-load.sh" "$run_dir/host-load.txt" "before $load_label"
        test_exit=0
        if (( isolate_visual )); then
          run_visual_cmd "$test_log" \
            xcodebuild test-without-building -project InboxProbe.xcodeproj -scheme InboxProbe \
              -destination "platform=iOS Simulator,id=$device_id" \
              -derivedDataPath "$probe_derived_data" -resultBundlePath "$result_bundle" \
              -only-testing:"InboxProbe/InboxTests/$journey" \
              -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO || test_exit=$?
        else
          xcodebuild test-without-building -project InboxProbe.xcodeproj -scheme InboxProbe \
            -destination "platform=iOS Simulator,id=$device_id" \
            -derivedDataPath "$probe_derived_data" -resultBundlePath "$result_bundle" \
            -only-testing:"InboxProbe/InboxTests/$journey" \
            -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO \
            > "$test_log" 2>&1 || test_exit=$?
        fi
        "$repo_root/scripts/record-host-load.sh" "$run_dir/host-load.txt" "after $load_label"
        if (( test_exit == 0 )) && grep -Eq 'Executed [1-9][0-9]* tests?, with 0 failures' "$test_log"; then
          if [[ "$journey" == testInboxVisual && -n "${UNWIRED_VISUAL_CAPTURE_DIR:-}" ]]; then
            mkdir -p "$UNWIRED_VISUAL_CAPTURE_DIR"
            if (( isolate_visual )); then
              if ! run_visual_cmd "" xcrun xcresulttool export attachments --path "$result_bundle" --output-path "$UNWIRED_VISUAL_CAPTURE_DIR"; then
                print -u2 "Visual attachment export failed; visual report job will flag it"
              fi
            else
              xcrun xcresulttool export attachments --path "$result_bundle" --output-path "$UNWIRED_VISUAL_CAPTURE_DIR"
            fi
          fi
          continue
        fi
        if (( isolate_visual )); then
          tail -60 "$test_log" >&2
          print -u2 "Visual capture journey failed ($device_type); visual report job will flag it"
          continue
        fi
        all_passed=0
        # Assertion failures must never be hidden by an infrastructure retry.
        assertion_failed=0
        if grep -Eqi 'XCTAssert[^ ]* failed|Test Case .* failed|Executed [0-9]+ tests?, with [1-9][0-9]* failures?' "$test_log"; then
          assertion_failed=1
        fi
        if (( attempt == 1 && assertion_failed == 0 )) && {
          { (( test_exit == 0 )) && grep -Eq 'Executed 0 tests?, with 0 failures' "$test_log"; } ||
          grep -Eqi 'testmanagerd.*(socket.*(missing|not found|failed|unavailable)|failed to (connect|establish)|connection.*(invalid|interrupted|lost))|CoreSimulator.*(disconnected|connection.*invalid|service.*invalid)' "$test_log"
        }; then
          retry_device=1
          break 2
        fi
        tail -60 "$test_log" >&2
        print -u2 "Native Inbox journey failed: $device_type (attempt $attempt); host load: $run_dir/host-load.txt"
        exit 1
      done
    done

    if (( all_passed )); then
      print "Native Inbox journey passed: $device_type"
      # CoreSimulator may already have shut the device down; simctl then fails with SimError 405.
      shutdown_error=$(xcrun simctl shutdown "$device_id" 2>&1) ||
        [[ $shutdown_error == *'current state: Shutdown'* ]] ||
        { print -u2 -r -- "$shutdown_error"; exit 1; }
      break
    fi
    if (( retry_device )); then
      print -u2 "Simulator infrastructure failed; retrying once on a fresh device: $device_type"
      xcrun simctl shutdown "$device_id" >/dev/null 2>&1 || true
      continue
    fi
    exit 1
  done
done
print "Native evidence: $run_dir"
