#!/bin/zsh
set -euo pipefail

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
# UNWIRED_JOURNEY=testGermanStrings runs that journey instead of the scenario's.
journey=${UNWIRED_JOURNEY:-testSelectAndReplaceMessage}

base_bundle_id=$(python3 "$repo_root/scripts/prepare-mock-app.py" mobile "$source_app" "$run_dir/Mock.app")
export UNWIRED_BUNDLE_ID="$base_bundle_id"
export UNWIRED_TEST_SCENARIO=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["scenario"])' "$run_dir/ownership.json")
app_bundle="$run_dir/Mock.app"

cp "$mobile_root/native-tests/InboxTests.swift" "$run_dir/"
builtin cd -q "$run_dir"
# Use the Ruby installation that provides CocoaPods and its xcodeproj gem.
"${RUBY:-ruby}" "$mobile_root/native-tests/create-project.rb"

# Locally, cache the compiled InboxProbe bundle by source + toolchain hash so repeat runs and
# multi-appearance captures do not recompile InboxTests.swift from scratch.
probe_derived_data="$run_dir/DerivedData"
use_probe_cache=0
if [[ -z "${CI:-}" && "${UNWIRED_PROBE_CACHE:-1}" != "0" ]]; then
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

for device_type in "${device_types[@]}"; do
  for attempt in 1 2; do
    device_id=$(xcrun simctl create "Inbox bootstrap ${run_dir:t}" "$device_type" com.apple.CoreSimulator.SimRuntime.iOS-27-0)
    owned_devices+=("$device_id")
    print "$device_id" >> "$run_dir/devices.txt"
    xcrun simctl boot "$device_id"
    xcrun simctl bootstatus "$device_id" -b
    # The visual journey's status bar is the one the frames draw, so screenshots compare (#1061).
    # An ISO time also fixes the date iPad shows, in the host's time zone (#1062).
    if [[ $journey == testInboxVisual ]]; then
      status_time=$(date -j -f '%Y-%m-%d %H:%M:%S' '2026-09-28 09:41:00' +%s)
      xcrun simctl status_bar "$device_id" override \
        --time "$(date -j -u -r "$status_time" +%Y-%m-%dT%H:%M:%S.000Z)" --dataNetwork wifi --wifiMode active \
        --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState discharging --batteryLevel 100
    fi
    # A library photo for journeys that insert an image through the system Photos picker.
    xcrun simctl addmedia "$device_id" "$mobile_root/native-tests/photo.png"
    active_bundle_id="$base_bundle_id"
    export UNWIRED_BUNDLE_ID="$active_bundle_id"
    xcrun simctl install "$device_id" "$app_bundle"
    # Contacts stays denied, so typing a recipient never raises its system prompt (#2145).
    xcrun simctl privacy "$device_id" revoke contacts "$active_bundle_id"
    # A fresh device renders its wallpaper gallery after boot: for minutes dozens of PosterBoard
    # extensions saturate a CI runner's three cores, and XCUITest's launch, terminate and queries
    # stall until they fail (#2336). Start the journey once the device's processes are quiet.
    settle_start=$SECONDS
    simulator_launchd=$(pgrep -f "launchd_sim .*/Devices/$device_id/" || true)
    quiet=0
    while [[ -n "$simulator_launchd" ]] && (( quiet < 3 && SECONDS - settle_start < 300 )); do
      device_cpu=$(ps -A -o ppid=,%cpu= | awk -v launchd="$simulator_launchd" '$1 == launchd { s += $2 } END { print int(s) }')
      (( device_cpu < 30 )) && (( ++quiet )) || quiet=0
      sleep 5
    done
    (( quiet >= 3 )) && settled=settled || settled="not settled"
    print "Simulator $settled after $(( SECONDS - settle_start ))s: $device_type"

    all_passed=1
    retry_device=0
    appearance_index=0
    for appearance in "${appearances[@]}"; do
      appearance_index=$(( appearance_index + 1 ))
      if (( appearance_index > 1 )); then
        # Uninstall the previous bundle (failing on error) and install a fresh
        # disposable bundle ID so iOS Keychain state never carries across appearances.
        xcrun simctl uninstall "$device_id" "$active_bundle_id"
        appearance_dir="$run_dir/appearance-${device_id}-${appearance}-${attempt}-${appearance_index}"
        mkdir -p "$appearance_dir"
        active_bundle_id=$(python3 "$repo_root/scripts/prepare-mock-app.py" mobile "$source_app" "$appearance_dir/Mock.app")
        xcrun simctl install "$device_id" "$appearance_dir/Mock.app"
        xcrun simctl privacy "$device_id" revoke contacts "$active_bundle_id"
      fi
      export UNWIRED_BUNDLE_ID="$active_bundle_id"
      export UNWIRED_APPEARANCE="$appearance"
      if (( $#appearances > 1 )); then
        "${RUBY:-ruby}" "$mobile_root/native-tests/create-project.rb"
        result_bundle="$run_dir/${device_id}-${appearance}.xcresult"
        test_log="$run_dir/${device_id}-${appearance}.log"
        load_label="$device_type ($appearance) attempt $attempt"
      else
        result_bundle="$run_dir/$device_id.xcresult"
        test_log="$run_dir/$device_id.log"
        load_label="$device_type attempt $attempt"
      fi
      xcrun simctl ui "$device_id" appearance "$appearance"
      "$repo_root/scripts/record-host-load.sh" "$run_dir/host-load.txt" "before $load_label"
      test_exit=0
      xcodebuild test-without-building -project InboxProbe.xcodeproj -scheme InboxProbe \
        -destination "platform=iOS Simulator,id=$device_id" \
        -derivedDataPath "$probe_derived_data" -resultBundlePath "$result_bundle" \
        -only-testing:"InboxProbe/InboxTests/$journey" \
        -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO \
        > "$test_log" 2>&1 || test_exit=$?
      "$repo_root/scripts/record-host-load.sh" "$run_dir/host-load.txt" "after $load_label"
      if (( test_exit == 0 )) && grep -Eq 'Executed [1-9][0-9]* tests?, with 0 failures' "$test_log"; then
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
        break
      fi
      tail -60 "$test_log" >&2
      print -u2 "Native Inbox journey failed: $device_type (attempt $attempt); host load: $run_dir/host-load.txt"
      exit 1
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
