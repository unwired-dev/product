#!/bin/zsh
set -euo pipefail
here=${0:A:h}
builtin cd -q "$here/../../../.."
(( $# == 4 )) || { print -u2 'Expected build directory, device ID, pilot|mobile and run name'; exit 2; }
d=${1:A}
device=$2
case "$3" in
  pilot) bundle=dev.unwired.mock.pilot.mobile;;
  mobile) bundle=dev.unwired.mock.performance;;
  *) exit 2;;
esac
run="$d/$4"
mkdir "$run"
function device_command() {
  timeout 45 xcrun devicectl device "$@" --device "$device" --timeout 40
}
device_command info lockState | tee "$run/lock.txt"
grep -q 'passcodeRequired: false' "$run/lock.txt" || exit 1
products="$d/probe/Build/Products"
plan="$products/run-$$.xctestrun"
trap 'rm -f "$plan"' EXIT
cp "$products"/InboxProbe_*.xctestrun "$plan"
plutil -replace InboxProbe.EnvironmentVariables.UNWIRED_BUNDLE_ID -string "$bundle" "$plan"
scripts/record-host-load.sh "$run/host-load.txt" before
zsh scripts/with-native-build-lock.zsh xcodebuild test-without-building \
  -xctestrun "$plan" -destination "platform=iOS,id=$device" -parallel-testing-enabled NO -collect-test-diagnostics never \
  -only-testing:InboxProbe/InboxTests/testDeviceWarmCache -resultBundlePath "$run/test.xcresult" \
  > "$run/test.log" 2>&1 || { tail -30 "$run/test.log"; exit 1; }
scripts/record-host-load.sh "$run/host-load.txt" after
device_command copy from --domain-type appDataContainer --domain-identifier "$bundle" \
  --source Documents/lifecycle.jsonl --destination "$run/lifecycle.jsonl"
python3 "$here/report.py" "$run/test.log" "$run/lifecycle.jsonl" | tee "$run/report.json"
