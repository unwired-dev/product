#!/bin/zsh
set -euo pipefail
root=${0:A:h:h:h:h}
: "${UNWIRED_STORAGE_PROFILE:?Set the StorageHost Mac development profile}"
: "${UNWIRED_SIGNING_IDENTITY:?Set the signing identity}"
: "${UNWIRED_DEVELOPMENT_TEAM:?Set the development team}"
mkdir -p "$root/artifacts/private-inbox"
export UNWIRED_STORAGE_PROBE=$(mktemp -d "$root/artifacts/private-inbox/upgrade.XXXXXX")
cd "$UNWIRED_STORAGE_PROBE"
trap 'rm -rf DerivedData BRIDGE.app SWIFT_CLIENT.app' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
"${RUBY:-ruby}" "$root/native/private-inbox/integration/create-project.rb" macos upgrade
for runtime in BRIDGE SWIFT_CLIENT; do
  xcodebuild build -project StorageProbe.xcodeproj -scheme UpgradeProbe -configuration Debug \
    -destination platform=macOS -derivedDataPath "$PWD/DerivedData" \
    -onlyUsePackageVersionsFromResolvedFile PROBE_RUNTIME=$runtime > "$runtime.log" 2>&1 ||
    { tail -50 "$runtime.log" >&2; exit 1; }
  ditto DerivedData/Build/Products/Debug/StorageHost.app "$runtime.app"
  codesign --verify --strict "$runtime.app"
  codesign -d --entitlements - --xml "$runtime.app" > "$runtime.plist"
  group=$(plutil -extract keychain-access-groups.0 raw "$runtime.plist")
  [[ "$group" == "$UNWIRED_DEVELOPMENT_TEAM.dev.unwired.storage-probe.StorageHost" ]]
done
cmp BRIDGE.plist SWIFT_CLIENT.plist
node "$root/packages/mail-core/test/upgrade.mjs" | tee journey.log
print "Signed upgrade evidence: $UNWIRED_STORAGE_PROBE"
