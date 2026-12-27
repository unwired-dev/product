#!/bin/zsh
set -euo pipefail
builtin cd -q "${0:A:h}/.."
repo_root="${PWD:h:h}"
configuration=${1:-Release}
export UNWIRED_BUILD_CONFIGURATION="$configuration"
if [[ -n "${UNWIRED_MOCK_SCENARIO:-}" && "$configuration" != Testing ]]; then
  print -u2 "Mock scenarios require Testing configuration"
  exit 2
fi
artifact_root="${PWD}/../../artifacts/macos-inbox"
mkdir -p "$artifact_root"
export PATH="$(ruby -e 'print Gem.bindir'):$PATH"

source "$repo_root/scripts/native-build-lock.zsh"
acquire_native_build_lock

fp_before=$(node "$repo_root/scripts/native-build-fingerprint.mjs" macos "$configuration" --with-lockfile)
inputs_before=${fp_before%% *}
lock_before=${fp_before#* }
expected_stamp="${inputs_before}:${lock_before}"
# Keep the fingerprint inside the generated workspace so a stale artifact stamp
# can never authorize reuse of a different generated workspace.
stamp_file="macos/UnwiredMail.xcworkspace/.unwired-build-fingerprint"
reuse_project=0
if [[ "${UNWIRED_FORCE_REGENERATE:-0}" != "1" \
  && -d "macos/UnwiredMail.xcodeproj" \
  && -d "macos/UnwiredMail.xcworkspace" \
  && -f "macos/Podfile.lock" \
  && -f "macos/Pods/Manifest.lock" \
  && -f "$stamp_file" \
  && "$(<"$stamp_file")" == "$expected_stamp" ]] && cmp -s "macos/Podfile.lock" "macos/Pods/Manifest.lock"; then
  reuse_project=1
fi

if (( reuse_project )); then
  print "Native Mac project and Pods unchanged; reusing existing workspace (set UNWIRED_FORCE_REGENERATE=1 to regenerate)"
else
  rm -f "$stamp_file"
  bun run native:generate
  # CocoaPods intermittently fails Pods project generation in symlinked workspaces
  # (CocoaPods/CocoaPods#12866); a repeat succeeds.
  pods_installed=0
  for attempt in 1 2 3; do
    bun run native:pods && { pods_installed=1; break; }
  done
  (( pods_installed )) || { print -u2 'CocoaPods installation failed'; exit 1; }
  if [[ -d "macos/UnwiredMail.xcodeproj" && -d "macos/UnwiredMail.xcworkspace" && -f "macos/Podfile.lock" && -f "macos/Pods/Manifest.lock" ]]; then
    fp_after=$(node "$repo_root/scripts/native-build-fingerprint.mjs" macos "$configuration" --with-lockfile)
    inputs_after=${fp_after%% *}
    lock_after=${fp_after#* }
    if [[ "$inputs_after" == "$inputs_before" ]] && cmp -s "macos/Podfile.lock" "macos/Pods/Manifest.lock"; then
      print -r -- "${inputs_before}:${lock_after}" > "$stamp_file"
    elif [[ "$inputs_after" != "$inputs_before" ]]; then
      print "Generation inputs changed during native Mac build; leaving workspace unstamped"
    fi
  fi
fi
# The Swift package graph Private Inbox resolved, so the host builds exactly those revisions.
mkdir -p macos/UnwiredMail.xcworkspace/xcshareddata/swiftpm
cp ../../native/private-inbox/Package.resolved macos/UnwiredMail.xcworkspace/xcshareddata/swiftpm/
xcodebuild build -workspace macos/UnwiredMail.xcworkspace -scheme UnwiredMail \
  -onlyUsePackageVersionsFromResolvedFile \
  -configuration "$configuration" -destination 'platform=macOS' \
  -derivedDataPath "$artifact_root/DerivedData" CODE_SIGN_IDENTITY="${UNWIRED_SIGNING_IDENTITY:--}" \
  DEVELOPMENT_TEAM="${UNWIRED_DEVELOPMENT_TEAM:-}" ARCHS=arm64 ENABLE_HARDENED_RUNTIME=NO
print "Built app: $artifact_root/DerivedData/Build/Products/${configuration}/UnwiredMail.app"
