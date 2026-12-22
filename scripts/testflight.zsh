#!/bin/zsh
# Archive a host from the current checkout and upload it to TestFlight.
set -eo pipefail
# CI runs workflow-revision tooling against the selected source checkout.
root=${TESTFLIGHT_SOURCE_ROOT:-${0:A:h:h}}
tools=${0:A:h}
if [[ "${UNWIRED_TESTFLIGHT_ENV_LOADED:-}" != 1 ]]; then
  exec node "${0:A:h}/testflight-env.mjs" "$@"
fi
# The API key is read from its file, never inherited by project build phases.
unset UNWIRED_TESTFLIGHT_ENV_LOADED ASC_PRIVATE_KEY
# A previous job on this runner must not supply this job's symbol archive.
if [[ -n ${RUNNER_TEMP:-} ]]; then
  rm -f "$RUNNER_TEMP/current-testflight-evidence"
fi
platform=${1:-}
client=${2:---legacy}
if [[ "$platform" != ios && "$platform" != macos && "$platform" != both || $# -gt 3 ||
      "$client" != --swift && "$client" != --legacy && "$client" != --qualification ||
      $# -eq 3 && ( "$client" != --swift || "$3" != --archive-only ) ]]; then
  print -u2 'Usage: scripts/testflight.zsh ios|macos|both [--legacy | --qualification | --swift [--archive-only]]'
  exit 2
fi
# Only an explicit qualification build enables native crash reporting (#3004).
if [[ "${2:-}" == --qualification ]]; then
  export UNWIRED_ERROR_REPORTING_CHANNEL=qualification UNWIRED_ERROR_REPORTING_QUALIFICATION=1 UNWIRED_NATIVE_ERROR_REPORTING_QUALIFIED=1
  native=true
else
  export UNWIRED_ERROR_REPORTING_CHANNEL=testflight UNWIRED_ERROR_REPORTING_QUALIFICATION=0 UNWIRED_NATIVE_ERROR_REPORTING_QUALIFIED=0
  native=false
fi
if [[ -n "${UNWIRED_MOCK_SCENARIO:-}" ]]; then
  print -u2 'Mock Mail Sessions are never uploaded'
  exit 2
fi
team=${APPLE_DEVELOPMENT_TEAM:-${UNWIRED_DEVELOPMENT_TEAM:-}}
for name in ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_PATH UNWIRED_GOOGLE_CLIENT_ID UNWIRED_CONVEX_URL UNWIRED_GMAIL_PUBSUB_TOPIC; do
  if [[ -z "${(P)name:-}" ]]; then
    print -u2 "Missing $name"
    exit 2
  fi
done
# Without the topic, uploaded builds register no Gmail push routes (#1367).
if [[ ! "$UNWIRED_GMAIL_PUBSUB_TOPIC" =~ '^projects/[^/[:space:]]+/topics/[^/[:space:]]+$' ]]; then
  print -u2 'Invalid UNWIRED_GMAIL_PUBSUB_TOPIC (expected projects/<project>/topics/<topic>)'
  exit 2
fi
if [[ ! "$team" =~ '^[0-9A-Za-z]{10}$' || ! -r "$ASC_KEY_PATH" || "${ASC_KEY_PATH:A}" == "$root"/* ]]; then
  print -u2 'Missing APPLE_DEVELOPMENT_TEAM or the App Store Connect key file'
  exit 2
fi
export UNWIRED_BUILD_NUMBER=${UNWIRED_BUILD_NUMBER:-$(date -u +%Y%m%d%H%M)}
if [[ ! "$UNWIRED_BUILD_NUMBER" =~ '^[0-9]{12}$' ]]; then
  print -u2 'Invalid UTC build number (expected YYYYMMDDHHMM)'
  exit 2
fi
export UNWIRED_COMMIT=$(git -C "$root" rev-parse HEAD)
archive_only=${3:-}
# Non-ignored source inputs must match the stamped commit.
if ! changes=$(git -C "$root" status --porcelain --untracked-files=normal); then
  print -u2 'Could not inspect the worktree'
  exit 2
fi
if [[ -n "$changes" ]]; then
  print -u2 'Commit or discard tracked changes and non-ignored untracked files before uploading'
  exit 2
fi
# App Store validation rejects a Mac package whose files only the owner can read,
# so builds use the ordinary mask. mktemp keeps the evidence directory owner-only.
umask 022
mkdir -p "$root/artifacts/testflight"
artifacts=$(mktemp -d "$root/artifacts/testflight/$UNWIRED_BUILD_NUMBER.XXXXXX")
cleanup() {
  local result=${1:-$?}
  print -r -- "Exit status: $result" >> "$artifacts/status.txt"
  rm -rf "$artifacts/ios-DerivedData" "$artifacts/macos-DerivedData"
}
trap cleanup EXIT
trap 'cleanup 130; trap - EXIT; exit 130' INT
trap 'cleanup 143; trap - EXIT; exit 143' TERM
print -r -- "Source: $UNWIRED_COMMIT; build: $UNWIRED_BUILD_NUMBER; channel: $UNWIRED_ERROR_REPORTING_CHANNEL" > "$artifacts/status.txt"
authentication=(-allowProvisioningUpdates -authenticationKeyPath "${ASC_KEY_PATH:A}"
  -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
internal=$native
notes=$UNWIRED_ERROR_REPORTING_CHANNEL
if [[ "$client" == --swift ]]; then
  internal=true
  notes=swift
fi
cat > "$artifacts/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>$team</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>testFlightInternalTestingOnly</key><$internal/>
</dict></plist>
PLIST

# Xcode diagnostics can contain signing tokens. Keep raw logs local and publish
# only the fixed status evidence; never print untrusted log excerpts.
report() {
  print -u2 "Failed: $1"
  exit 1
}

# CocoaPods intermittently fails Pods project generation in pnpm workspaces
# (CocoaPods/CocoaPods#12866); a repeat succeeds.
pods() {
  for attempt in 1 2 3; do
    "$@" && return
  done
  print -u2 'CocoaPods installation failed'
  exit 1
}

upload() {
  local host=$1 workspace=$2 destination=$3 info=$4
  local archive="$artifacts/$host.xcarchive"
  local map="$artifacts/$host-sources/main.jsbundle.map"
  local derived_data="$artifacts/$host-DerivedData"
  local source_packages="${UNWIRED_SWIFT_SOURCE_PACKAGES:-$derived_data/SourcePackages}"
  local -a archive_args=(
    archive -configuration Release
    -destination "$destination" -archivePath "$archive"
    -derivedDataPath "$derived_data"
  )
  local pods="${workspace:h}/Pods" package_host=$host
  if [[ "$host" == ios ]]; then package_host=mobile; fi
  if [[ "$client" == --swift ]]; then
    local scheme=UnwiredMobile
    if [[ "$host" == macos ]]; then scheme=UnwiredMac; fi
    archive_args+=(-project "$workspace" -scheme "$scheme" -onlyUsePackageVersionsFromResolvedFile)
    map="$root/packages/draft-editor/dist/page.sources.json"
    pods=--swift
    package_host=apple
  else
    archive_args+=(-workspace "$workspace" -scheme UnwiredMail SOURCEMAP_FILE="$map")
    mkdir -p "${map:h}"
  fi
  if [[ -n "${UNWIRED_SWIFT_SOURCE_PACKAGES:-}" ]]; then
    archive_args+=(
      -clonedSourcePackagesDirPath "$UNWIRED_SWIFT_SOURCE_PACKAGES"
      "UNWIRED_SOURCE_PACKAGES=$UNWIRED_SWIFT_SOURCE_PACKAGES"
    )
  fi
  archive_args+=(
    "${authentication[@]}"
    CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM="$team"
    DEBUG_INFORMATION_FORMAT=dwarf-with-dsym "${@:5}"
  )
  print -r -- "Archiving: $host" >> "$artifacts/status.txt"
  xcodebuild "${archive_args[@]}" > "$artifacts/$host-archive.log" 2>&1 ||
    report "$artifacts/$host-archive.log"
  # Inspect the trusted archive before distribution, including its packaged code.
  local app=("$archive"/Products/Applications/*.app(N))
  if (( ${#app} != 1 )); then
    print -u2 "Refusing to upload $host: expected one archived app"
    exit 1
  fi
  # The signing wrapper names the identity it prepared; local uploads skip this.
  if [[ -n "${TESTFLIGHT_IDENTITY_SHA1:-}" ]]; then
    if ! codesign -d --extract-certificates="$artifacts/$host-certificate" "$app[1]" > "$artifacts/$host-codesign.log" 2>&1 ||
      [[ "$(ruby -ropenssl -e 'print OpenSSL::Digest::SHA1.hexdigest(OpenSSL::X509::Certificate.new(File.binread(ARGV[0])).to_der).upcase' "$artifacts/$host-certificate0" 2>/dev/null)" != "$TESTFLIGHT_IDENTITY_SHA1" ]]; then
      print -u2 "Refusing to upload $host: archive is not signed by the prepared identity"
      exit 1
    fi
    print -r -- "Signed: $host; prepared identity $TESTFLIGHT_IDENTITY_SHA1" >> "$artifacts/status.txt"
  fi
  local version
  version=$(ruby -rjson -e 'print JSON.parse(File.read(ARGV[0])).fetch("version")' "$root/apps/$package_host/package.json")
  if /usr/libexec/PlistBuddy -c 'Print :UnwiredMockScenario' "$app[1]/$info" >/dev/null 2>&1 ||
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app[1]/$info" 2>/dev/null)" != "$UNWIRED_BUILD_NUMBER" ||
       "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app[1]/$info" 2>/dev/null)" != dev.unwired.mail ||
       "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app[1]/$info" 2>/dev/null)" != "$version" ||
       "$(/usr/libexec/PlistBuddy -c 'Print :UnwiredCommit' "$app[1]/$info" 2>/dev/null)" != "$UNWIRED_COMMIT" ||
       "$(/usr/libexec/PlistBuddy -c 'Print :UnwiredConvexURL' "$app[1]/$info" 2>/dev/null)" != "$UNWIRED_CONVEX_URL" ||
       "$(/usr/libexec/PlistBuddy -c 'Print :GIDClientID' "$app[1]/$info" 2>/dev/null)" != "$UNWIRED_GOOGLE_CLIENT_ID" ||
       "$(/usr/libexec/PlistBuddy -c 'Print :UnwiredGmailTopic' "$app[1]/$info" 2>/dev/null)" != "$UNWIRED_GMAIL_PUBSUB_TOPIC" ]]; then
    print -u2 "Refusing to upload $host: unexpected archive configuration"
    exit 1
  fi
  if [[ "$(/usr/libexec/PlistBuddy -c 'Print :UnwiredNativeErrorReportingQualified' "$app[1]/$info" 2>/dev/null)" != "$native" ||
    "$(/usr/libexec/PlistBuddy -c 'Print :UnwiredErrorReportingChannel' "$app[1]/$info" 2>/dev/null)" != "$UNWIRED_ERROR_REPORTING_CHANNEL" ]]; then
    print -u2 "Refusing to upload $host: unexpected error reporting configuration"
    exit 1
  fi
  local resources="$app[1]" executable="$app[1]/UnwiredMail"
  if [[ "$host" == macos ]]; then
    resources="$app[1]/Contents/Resources"
    executable="$app[1]/Contents/MacOS/UnwiredMail"
  fi
  if [[ ! -s "$executable" || ! -s "$map" || "$client" != --swift && ! -s "$resources/main.jsbundle" ]]; then
    print -u2 "Refusing to upload $host: missing bundle or native test paths"
    exit 1
  fi
  /usr/bin/strings -a "$executable" > "$artifacts/$host-native-strings.log" 2>&1 || report "$artifacts/$host-native-strings.log"
  if /usr/bin/grep -E 'UNWIRED_LIFECYCLE_PATH|UnwiredSyntheticRegistration|SyntheticGoogleProvider' "$artifacts/$host-native-strings.log" >/dev/null; then
    print -u2 "Refusing to upload $host: native test paths"
    exit 1
  fi
  rm "$artifacts/$host-native-strings.log"
  if [[ "$client" == --swift ]]; then
    codesign --verify --deep --strict "$app[1]" > "$artifacts/$host-signature.log" 2>&1 || report "$artifacts/$host-signature.log"
  elif [[ "$host" == ios ]]; then
    pnpm --dir "$root/apps/mobile" exec node scripts/verify-bundle.ts "${map:h}/" > "$artifacts/$host-inspection.log" 2>&1 || report "$artifacts/$host-inspection.log"
  else
    # The Mac archive phase verifies dist; bind that map and bundle to this archive.
    cmp "$map" "$root/apps/macos/dist/main.jsbundle.map" &&
      cmp "$resources/main.jsbundle" "$root/apps/macos/dist/main.jsbundle" || report "$artifacts/$host-inspection.log"
  fi
  # Record the archive's privacy, permission, entitlement and encryption
  # declarations and its shipped cryptography (#1958, #1964).
  node "$tools/archive-inventory.mjs" "$archive" > "$artifacts/$host-inventory.json" 2> "$artifacts/$host-inventory.log" ||
    report "$artifacts/$host-inventory.log"
  # The editor source list and Metro source map both name their npm inputs.
  # Expo lists bundle sources from the Metro server root, the checkout.
  (builtin cd -q "$root" && node "$tools/licence-inventory.mjs" "$map") > "$artifacts/$host-licences.json" 2> "$artifacts/$host-licences.log" ||
    report "$artifacts/$host-licences.log"
  # Swift packages and, for legacy hosts, CocoaPods.
  node "$tools/native-licence-inventory.mjs" "$pods" "$source_packages" > "$artifacts/$host-native-licences.json" 2> "$artifacts/$host-native-licences.log" ||
    report "$artifacts/$host-native-licences.log"
  if [[ "$client" == --swift ]]; then
    ruby "$tools/check-swift-archive.rb" "$app[1]" "$resources" "$artifacts/$host" "$team" || report "$host Swift inventory"
    ruby "$tools/archive-symbols.rb" "$app[1]" "$archive/dSYMs" || report "$host framework symbols"
  fi
  print -r -- "Inspected: $host; production bundle, backend and native test boundary" >> "$artifacts/status.txt"
  print -r -- "Inventoried: $host" >> "$artifacts/status.txt"
  # Record what the inventories leave unresolved and the owner submissions the
  # archive still needs (#1971). Findings do not refuse the upload (#669).
  node "$tools/archive-findings.mjs" "$artifacts/$host-inventory.json" "$artifacts/$host-licences.json" "$artifacts/$host-native-licences.json" > "$artifacts/$host-findings.json" 2> "$artifacts/$host-findings.log" ||
    report "$artifacts/$host-findings.log"
  local counts
  counts=$(node -p 'const { findings, ownerSubmissions } = JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")); `${findings.length} unresolved, ${ownerSubmissions.length} owner submissions`' "$artifacts/$host-findings.json") ||
    report "$artifacts/$host-findings.json"
  print -r -- "Findings: $host; $counts" >> "$artifacts/status.txt"
  if [[ "$archive_only" == --archive-only ]]; then return 0; fi
  xcodebuild -exportArchive -archivePath "$archive" -exportPath "$artifacts/$host-export" \
    -exportOptionsPlist "$artifacts/ExportOptions.plist" "${authentication[@]}" \
    > "$artifacts/$host-upload.log" 2>&1 || report "$artifacts/$host-upload.log"
  print -r -- "Uploaded: $host" >> "$artifacts/status.txt"
  # Symbol upload reads this even when the following notes update fails.
  if [[ -n ${RUNNER_TEMP:-} ]]; then
    print -r -- "$artifacts" > "$RUNNER_TEMP/current-testflight-evidence"
  fi
  ruby "$tools/testflight-notes.rb" "$host" "$version" "$UNWIRED_BUILD_NUMBER" "$UNWIRED_COMMIT" "$notes" > "$artifacts/$host-notes.log" 2>&1 || report "$artifacts/$host-notes.log"
  print -r -- "Test notes updated: $host" >> "$artifacts/status.txt"
  print "Uploaded $host $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app[1]/$info") ($UNWIRED_BUILD_NUMBER) from $UNWIRED_COMMIT"
}

if [[ "$client" == --swift ]]; then
  source "$tools/native-build-lock.zsh"
  acquire_native_build_lock
  project="$root/apps/apple/TestFlight.xcodeproj"
  ruby "$root/apps/apple/create-project.rb" --testflight
  if [[ "$platform" != macos ]]; then
    upload ios "$project" 'generic/platform=iOS' Info.plist
  fi
  if [[ "$platform" != ios ]]; then
    upload macos "$project" 'generic/platform=macOS' Contents/Info.plist ARCHS=arm64
  fi
  print "TestFlight evidence: $artifacts"
  exit 0
fi
if [[ "$platform" != macos ]]; then
  pnpm --dir "$root" --filter @private-email/mobile native:generate --clean --no-install
  # The Podfile resolves Expo and its autolinking script from its own directory.
  (builtin cd -q "$root/apps/mobile/ios" && pods pod install)
  upload ios "$root/apps/mobile/ios/UnwiredMail.xcworkspace" 'generic/platform=iOS' Info.plist
fi
if [[ "$platform" != ios ]]; then
  unset UNWIRED_MAC_PROFILE
  export UNWIRED_BUILD_CONFIGURATION=Release UNWIRED_SIGNING_IDENTITY='Apple Development' UNWIRED_DEVELOPMENT_TEAM="$team"
  export PATH="$(ruby -e 'print Gem.bindir'):$PATH"
  pnpm --dir "$root" --filter @private-email/macos native:generate
  pods pnpm --dir "$root" --filter @private-email/macos native:pods
  upload macos "$root/apps/macos/macos/UnwiredMail.xcworkspace" 'generic/platform=macOS' Contents/Info.plist ARCHS=arm64
fi
print "TestFlight evidence: $artifacts"
