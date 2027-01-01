#!/bin/zsh
set -euo pipefail
setopt POSIX_TRAPS # Run the cleanup trap on failures inside build_device_target too.
here=${0:A:h}
builtin cd -q "$here/../../../.."
: ${UNWIRED_DEVELOPMENT_TEAM:?Set the development signing team}
(( $# == 1 )) || { print -u2 'Expected a benchmark build directory'; exit 2; }
d=${1:A}
mkdir -p "$d/runner"
export UNWIRED_MOCK_SCENARIO=registration-performance
export PATH="$(ruby -e 'print Gem.bindir'):$PATH"
source scripts/native-build-lock.zsh
acquire_native_build_lock

ruby apps/apple/create-project.rb --testing
# Keep the mock workspace out of Expo's ordinary device builds, even if interrupted.
# The Expo plugins resolve native packages two levels above the app.
mkdir -p scratchpad
mobile=$(mktemp -d "$PWD/scratchpad/mobile.XXXXXXXX")
trap 'rm -rf -- "$mobile"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
rsync -a --exclude=/ios --exclude=/node_modules apps/mobile/ "$mobile/"
ln -s "$PWD/apps/mobile/node_modules" "$mobile/node_modules"
bun run --cwd "$mobile" native:generate --no-install
(builtin cd -q "$mobile/ios" && pod install)

# Restore the generated projects even when a build fails. No normal build links the probe.
function build_device_target() {
  local project=$1
  shift
  zsh scripts/with-native-build-lock.zsh ruby "$here/instrument.rb" "$project" \
    xcodebuild -destination generic/platform=iOS -allowProvisioningUpdates \
    DEVELOPMENT_TEAM="$UNWIRED_DEVELOPMENT_TEAM" CODE_SIGN_STYLE=Automatic "$@"
}
# The synthetic mailbox needs DEBUG. Keep $(inherited): packages set conditions of their own.
build_device_target apps/apple/PilotTesting.xcodeproj \
  -project apps/apple/PilotTesting.xcodeproj -scheme UnwiredMobile -configuration Release \
  -derivedDataPath "$d/pilot" -onlyUsePackageVersionsFromResolvedFile \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG' build
# Outside the workspace Metro reports sources relative to the app.
build_device_target "$mobile/ios/UnwiredMail.xcodeproj" \
  -workspace "$mobile/ios/UnwiredMail.xcworkspace" -scheme UnwiredMail \
  -configuration Release -derivedDataPath "$d/mobile" SOURCEMAP_FILE="$mobile/Unwired-main.jsbundle.map" build

cat "$here/../InboxTests.swift" "$here/WarmCache.swift" "$here/Shown.swift" > "$d/runner/InboxTests.swift"
root=$PWD
builtin cd -q "$d/runner"
UNWIRED_BUNDLE_ID=dev.unwired.mock.pilot.mobile UNWIRED_TEST_SCENARIO=$UNWIRED_MOCK_SCENARIO \
  UNWIRED_APPEARANCE=light ruby "$here/../create-project.rb"
zsh "$root/scripts/with-native-build-lock.zsh" xcodebuild build-for-testing \
  -project InboxProbe.xcodeproj -scheme InboxProbe -configuration Debug \
  -derivedDataPath "$d/probe" -destination generic/platform=iOS -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$UNWIRED_DEVELOPMENT_TEAM" CODE_SIGNING_ALLOWED=YES \
  CODE_SIGN_STYLE=Automatic PRODUCT_BUNDLE_IDENTIFIER=dev.unwired.mock.inboxprobe
