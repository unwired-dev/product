#!/bin/zsh
set -euo pipefail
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
# The next ordinary build must not reuse a workspace generated with this scenario.
rm -f apps/mobile/ios/UnwiredMail.xcworkspace/.unwired-build-fingerprint
pnpm --dir apps/mobile native:generate --no-install
(builtin cd -q apps/mobile/ios && pod install)

# Restore the generated projects even when a build fails. No normal build links the probe.
function build_device_target() {
  local project=$1
  shift
  zsh scripts/with-native-build-lock.zsh ruby "$here/instrument.rb" "$project" \
    xcodebuild -destination generic/platform=iOS -allowProvisioningUpdates \
    DEVELOPMENT_TEAM="$UNWIRED_DEVELOPMENT_TEAM" CODE_SIGN_STYLE=Automatic "$@"
}
build_device_target apps/apple/PilotTesting.xcodeproj \
  -project apps/apple/PilotTesting.xcodeproj -scheme UnwiredMobile -configuration Debug \
  -derivedDataPath "$d/pilot" -onlyUsePackageVersionsFromResolvedFile \
  SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule \
  GCC_OPTIMIZATION_LEVEL=s ENABLE_TESTABILITY=NO build
build_device_target apps/mobile/ios/UnwiredMail.xcodeproj \
  -workspace apps/mobile/ios/UnwiredMail.xcworkspace -scheme UnwiredMail \
  -configuration Release -derivedDataPath "$d/mobile" build

cat "$here/../InboxTests.swift" "$here/WarmCache.swift" > "$d/runner/InboxTests.swift"
root=$PWD
builtin cd -q "$d/runner"
UNWIRED_BUNDLE_ID=dev.unwired.mock.pilot.mobile UNWIRED_TEST_SCENARIO=$UNWIRED_MOCK_SCENARIO \
  UNWIRED_APPEARANCE=light ruby "$here/../create-project.rb"
zsh "$root/scripts/with-native-build-lock.zsh" xcodebuild build-for-testing \
  -project InboxProbe.xcodeproj -scheme InboxProbe -configuration Debug \
  -derivedDataPath "$d/probe" -destination generic/platform=iOS -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$UNWIRED_DEVELOPMENT_TEAM" CODE_SIGNING_ALLOWED=YES \
  CODE_SIGN_STYLE=Automatic PRODUCT_BUNDLE_IDENTIFIER=dev.unwired.mock.inboxprobe
