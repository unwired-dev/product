#!/bin/zsh
# Run after run.zsh, which leaves the ten measured bodies on the device.
set -euo pipefail
here=${0:A:h}
builtin cd -q "$here/../../../.."
(( $# == 3 )) || { print -u2 'Expected build directory, device ID and run name'; exit 2; }
d=${1:A}
device=$2
run="$d/$3"
bundle=dev.unwired.mock.pilot.mobile
mkdir "$run"
timeout 45 xcrun devicectl device info lockState --device "$device" | tee "$run/lock.txt"
grep -q 'passcodeRequired: false' "$run/lock.txt" || exit 1
products="$d/probe/Build/Products"
plan="$products/shown-$$.xctestrun"
trap 'rm -f "$plan"' EXIT
cp "$products"/InboxProbe_*.xctestrun "$plan"
plutil -replace InboxProbe.EnvironmentVariables.UNWIRED_BUNDLE_ID -string "$bundle" "$plan"
zsh scripts/with-native-build-lock.zsh xcodebuild test-without-building \
  -xctestrun "$plan" -destination "platform=iOS,id=$device" -parallel-testing-enabled NO -collect-test-diagnostics never \
  -only-testing:InboxProbe/InboxTests/testDeviceShown -resultBundlePath "$run/test.xcresult" \
  > "$run/test.log" 2>&1 || { tail -30 "$run/test.log"; exit 1; }
timeout 45 xcrun devicectl device copy from --device "$device" --domain-type appDataContainer \
  --domain-identifier "$bundle" --source Documents/lifecycle.jsonl --destination "$run/lifecycle.jsonl"
python3 "$here/shown.py" "$run/test.log" "$run/lifecycle.jsonl" | tee "$run/report.json"
