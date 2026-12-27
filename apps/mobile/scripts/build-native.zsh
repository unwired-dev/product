#!/bin/zsh
set -euo pipefail
builtin cd -q "${0:A:h}/.."
repo_root="${PWD:h:h}"
configuration=${1:-Release}
if [[ "$configuration" != Release && "$configuration" != Debug ]]; then
  print -u2 "Usage: bun run native:build [Release|Debug]"
  exit 2
fi
artifact_root="${UNWIRED_IOS_ARTIFACT_ROOT:-$repo_root/artifacts/expo-bootstrap}"
derived_data="${UNWIRED_IOS_DERIVED_DATA:-$artifact_root/DerivedData}"
mkdir -p "$artifact_root"
export PATH="$(ruby -e 'print Gem.bindir'):$PATH"

source "$repo_root/scripts/native-build-lock.zsh"
acquire_native_build_lock

fp_before=$(node "$repo_root/scripts/native-build-fingerprint.mjs" mobile "$configuration" --with-lockfile)
inputs_before=${fp_before%% *}
lock_before=${fp_before#* }
expected_stamp="${inputs_before}:${lock_before}"
# Keep the fingerprint inside the generated workspace so switching artifact
# directories can never reuse a workspace generated for another scenario.
stamp_file="ios/UnwiredMail.xcworkspace/.unwired-build-fingerprint"
reuse_project=0
if [[ "${UNWIRED_FORCE_REGENERATE:-0}" != "1" \
  && -d "ios/UnwiredMail.xcodeproj" \
  && -d "ios/UnwiredMail.xcworkspace" \
  && -f "ios/Podfile.lock" \
  && -f "ios/Pods/Manifest.lock" \
  && -f "$stamp_file" \
  && "$(<"$stamp_file")" == "$expected_stamp" ]] && cmp -s "ios/Podfile.lock" "ios/Pods/Manifest.lock"; then
  reuse_project=1
fi

if (( reuse_project )); then
  print "Native iOS project and Pods unchanged; reusing existing workspace (set UNWIRED_FORCE_REGENERATE=1 to regenerate)"
else
  rm -f "$stamp_file"
  bun run native:generate --no-install
  # CocoaPods intermittently fails Pods project generation in symlinked workspaces
  # (CocoaPods/CocoaPods#12866); a repeat succeeds.
  pods_installed=0
  for attempt in 1 2 3; do
    (builtin cd -q ios && pod install) && { pods_installed=1; break; }
  done
  (( pods_installed )) || { print -u2 'CocoaPods installation failed'; exit 1; }
  if [[ -d "ios/UnwiredMail.xcodeproj" && -d "ios/UnwiredMail.xcworkspace" && -f "ios/Podfile.lock" && -f "ios/Pods/Manifest.lock" ]]; then
    fp_after=$(node "$repo_root/scripts/native-build-fingerprint.mjs" mobile "$configuration" --with-lockfile)
    inputs_after=${fp_after%% *}
    lock_after=${fp_after#* }
    if [[ "$inputs_after" == "$inputs_before" ]] && cmp -s "ios/Podfile.lock" "ios/Pods/Manifest.lock"; then
      print -r -- "${inputs_before}:${lock_after}" > "$stamp_file"
    elif [[ "$inputs_after" != "$inputs_before" ]]; then
      print "Generation inputs changed during native iOS build; leaving workspace unstamped"
    fi
  fi
fi

xcodebuild build -workspace ios/UnwiredMail.xcworkspace -scheme UnwiredMail \
  -configuration "$configuration" -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$derived_data" \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY="${UNWIRED_SIGNING_IDENTITY:--}" ARCHS=arm64
print "Built app: $derived_data/Build/Products/${configuration}-iphonesimulator/UnwiredMail.app"
