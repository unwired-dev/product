#!/bin/zsh
set -euo pipefail
builtin cd -q "${0:A:h}/.."
repo_root="${PWD:h:h}"
source "$repo_root/scripts/mac-test-host.zsh"
app_path=${1:-}
source_app="${app_path:A}"
export UNWIRED_APP_PATH="$source_app"
if [[ ! -d "$UNWIRED_APP_PATH" || -z "${1:-}" ]]; then
  print -u2 'Usage: bun run test:native /absolute/path/to/Testing/UnwiredMail.app [testName]'
  exit 1
fi
artifact_root="${PWD}/../../artifacts/macos-inbox"
mkdir -p "$artifact_root"
UNWIRED_TEST_ARTIFACTS=$(mktemp -d "$artifact_root/journey.XXXXXX")
export UNWIRED_TEST_ARTIFACTS
# The app, the files it opens and the test runner stay here until cleanup keeps the evidence.
host_dir=$(make_mac_test_host)
probe_dir="$host_dir/probe"
bundle_id=""
cleanup() {
  local cleanup_exit=0
  if [[ -n "$bundle_id" ]]; then
    "$host_dir/Cleanup.app/Contents/MacOS/cleanup" "$bundle_id" || cleanup_exit=$?
    # The sandbox gives each disposable identity its own container.
    if [[ "$bundle_id" =~ '^dev\.unwired\.mock\.[0-9a-f]{32}$' ]]; then
      rm -rf "$HOME/Library/Containers/$bundle_id" || cleanup_exit=1
    fi
  fi
  if [[ -n "${probe_derived_data:-}" ]]; then
    rm -f "$probe_derived_data"/Build/Products/run-"${UNWIRED_TEST_ARTIFACTS:t}".xctestrun || cleanup_exit=1
  fi
  rm -rf "$probe_dir" "$host_dir/Mock.app" "$host_dir/cleanup" || cleanup_exit=1
  if (( cleanup_exit == 0 )); then
    rm -rf "$host_dir/Cleanup.app" || cleanup_exit=1
  else
    print -u2 "Cleanup failed; retained the signed helper and ownership record: $UNWIRED_TEST_ARTIFACTS"
  fi
  keep_mac_test_host "$host_dir" "$UNWIRED_TEST_ARTIFACTS" || cleanup_exit=1
  return "$cleanup_exit"
}
trap 'run_exit=$?; cleanup || run_exit=1; print "{\"exitCode\":$run_exit,\"kind\":\"mock-mail-session\"}" > "$UNWIRED_TEST_ARTIFACTS/result.json"; exit "$run_exit"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
swiftc ../../scripts/cleanup-mock-macos.swift -o "$host_dir/cleanup"
bundle_id=$(python3 ../../scripts/prepare-mock-app.py macos "$source_app" "$host_dir/Mock.app" "$host_dir/cleanup")
# A killed run never reaches cleanup; the record then names what to recover.
cp "$host_dir/ownership.json" "$UNWIRED_TEST_ARTIFACTS/"
export UNWIRED_APP_PATH="$host_dir/Mock.app"
: > "$host_dir/lifecycle.jsonl"
export UNWIRED_TEST_SCENARIO=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["scenario"])' "$host_dir/ownership.json")
mkdir "$probe_dir"
cp native-tests/{WindowTests.swift,create-project.rb} "$probe_dir/"
builtin cd -q "$probe_dir"
"${RUBY:-ruby}" create-project.rb
journey=${2:-testIndependentWindowsCloseReopenAndQuit}
# The performance journey relaunches the app for each of its many samples; the keyboard journey
# runs accessibility audits; the Draft editor journey relaunches for each assistance round trip;
# the Mail Profile journey moves a mailbox twice through Private Sync; the IMAP folder and sidebar
# problem journeys connect a third mailbox and run accessibility audits; the IMAP Thread journey
# connects one after registering; the Gmail pause journey
# runs accessibility audits; the Edit Favorites journey
# audits and relaunches; the German strings journey relaunches after signing in and opens four
# screens; the composer recovery journey relaunches three
# times and waits out each journal write; the typing response journey connects the performance
# mailboxes first; the composer signature journey types two signatures and opens Settings four
# times; the template settings journey starts three templates and types one; the connection
# colors journey moves a mailbox to a new Profile through Private Sync; the Draft editor signature
# journey types a signature in Settings before it composes.
allowance=120
[[ "$journey" == testWarmCachePerformance ]] && allowance=1200
[[ "$journey" == testTypingResponse ]] && allowance=600
[[ "$journey" == testSwiftPilotPerformance ]] && allowance=600
[[ "$journey" == testKeyboardAndAccessibility* ]] && allowance=600
[[ "$journey" == testMailProfileIsolation ]] && allowance=600
[[ "$journey" == testImapSpamAndTrashFolders* ]] && allowance=600
[[ "$journey" == testImapThreadReader* ]] && allowance=600
[[ "$journey" == testSidebarConnectionProblem* ]] && allowance=600
[[ "$journey" == testEditFavorites* ]] && allowance=600
[[ "$journey" == testGmailPaused* ]] && allowance=600
[[ "$journey" == testGermanStrings* ]] && allowance=600
[[ "$journey" == testMessageZoom* ]] && allowance=600
[[ "$journey" == testReaderMoveToSpam* ]] && allowance=600
[[ "$journey" == testComposerRecoveryAfterForceQuit ]] && allowance=300
[[ "$journey" == testSlashCommandMenu* ]] && allowance=300
[[ "$journey" == testComposerSignature* ]] && allowance=600
[[ "$journey" == testDraftEditorSignature* ]] && allowance=300
[[ "$journey" == testTemplateSettings* ]] && allowance=600
[[ "$journey" == testConnectionColors* ]] && allowance=600
[[ "$journey" == testSavedSearches* ]] && allowance=600
[[ "$journey" == testComposerOpening ]] && allowance=600
[[ "$journey" == testLaunchAndFirstComposer ]] && allowance=600
[[ "$journey" == testSelectionChangeLatency ]] && allowance=600
[[ "$UNWIRED_TEST_SCENARIO" == registration-draft-editor ]] && allowance=900

# Build WindowProbe BEFORE taking the desktop UI-automation lock, and cache it locally by
# source + toolchain hash so repeat runs skip compiling WindowTests.swift.
zmodload zsh/system
probe_derived_data="$probe_dir/DerivedData"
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
' "$xcode_version" "$probe_dir/WindowTests.swift" "$probe_dir/create-project.rb")
  probe_cache_root="${UNWIRED_PROBE_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/unwired-mail/probes}"
  probe_derived_data="$probe_cache_root/macos-$probe_hash"
  # The full path, because any directory in it can be a link to an external drive.
  require_internal_disk "$probe_derived_data/Build/Products/Debug/WindowProbe-Runner.app"
  mkdir -p "$probe_cache_root"
fi

if (( use_probe_cache )); then
  probe_lock="${probe_derived_data}.lock"
  : >> "$probe_lock"
  zsystem flock -f probe_lock_fd "$probe_lock"
  probe_xctestruns=("$probe_derived_data"/Build/Products/WindowProbe_*.xctestrun(N))
  if [[ -f "$probe_derived_data/.built" && -d "$probe_derived_data/Build/Products/Debug/WindowProbe-Runner.app" && $#probe_xctestruns -gt 0 ]]; then
    print "Reusing cached WindowProbe build: $probe_hash"
  else
    rm -f "$probe_derived_data/.built" "$probe_derived_data"/Build/Products/WindowProbe_*.xctestrun(N)
    xcodebuild build-for-testing -project WindowProbe.xcodeproj -scheme WindowProbe \
      -destination 'platform=macOS' -derivedDataPath "$probe_derived_data" \
      CODE_SIGN_IDENTITY=- ARCHS=arm64 > "$UNWIRED_TEST_ARTIFACTS/build.log" 2>&1
    probe_xctestruns=("$probe_derived_data"/Build/Products/WindowProbe_*.xctestrun(N))
    if [[ -d "$probe_derived_data/Build/Products/Debug/WindowProbe-Runner.app" && $#probe_xctestruns -gt 0 ]]; then
      : > "$probe_derived_data/.built"
    fi
  fi
  zsystem flock -u "$probe_lock_fd"
else
  xcodebuild build-for-testing -project WindowProbe.xcodeproj -scheme WindowProbe \
    -destination 'platform=macOS' -derivedDataPath "$probe_derived_data" \
    CODE_SIGN_IDENTITY=- ARCHS=arm64 > "$UNWIRED_TEST_ARTIFACTS/build.log" 2>&1
fi

probe_xctestruns=("$probe_derived_data"/Build/Products/WindowProbe_*.xctestrun(N))
if (( $#probe_xctestruns == 0 )); then
  print -u2 "Missing WindowProbe xctestrun template in $probe_derived_data/Build/Products"
  exit 1
fi
xctestrun_plan="$probe_derived_data/Build/Products/run-${UNWIRED_TEST_ARTIFACTS:t}.xctestrun"
python3 -c '
import os, plistlib, sys
src, dst, target_name = sys.argv[1], sys.argv[2], sys.argv[3]
keys = sys.argv[4:]
with open(src, "rb") as f:
    data = plistlib.load(f)
updated = 0
def patch(entry):
    global updated
    if isinstance(entry, dict):
        env = entry.setdefault("EnvironmentVariables", {})
        for k in keys:
            env[k] = os.environ[k]
        updated += 1
if isinstance(data.get(target_name), dict):
    patch(data[target_name])
for cfg in data.get("TestConfigurations", []):
    for target in cfg.get("TestTargets", []):
        if target.get("BlueprintName") == target_name or target.get("ProductModuleName") == target_name:
            patch(target)
if updated == 0:
    sys.exit(f"No {target_name} target found in {src}")
with open(dst, "wb") as f:
    plistlib.dump(data, f)
' "$probe_xctestruns[1]" "$xctestrun_plan" WindowProbe UNWIRED_APP_PATH UNWIRED_TEST_SCENARIO

# Concurrent XCUITest runs share one desktop and time out each other's event synthesis, so one
# journey runs per user at a time. The kernel releases the lock when its owner exits.
journey_lock="$(getconf DARWIN_USER_TEMP_DIR)unwired-mac-journey.lock"
: >> "$journey_lock"
if ! zsystem flock -t 0.1 -f lock_fd "$journey_lock" 2>/dev/null; then
  print "Waiting for the Mac journey lock held by pid $(<"$journey_lock")"
  wait_start=$SECONDS
  zsystem flock -f lock_fd "$journey_lock"
  print "Waited $(( SECONDS - wait_start )) s for the Mac journey lock"
fi
# A redirection to the lock file in this shell would release the lock.
(print $$ > "$journey_lock")
"$repo_root/scripts/record-host-load.sh" "$UNWIRED_TEST_ARTIFACTS/host-load.txt" "before $journey"
test_exit=0
# XCTest ends a slow test itself; the extra 15 minutes cover its start and diagnostics.
python3 "$repo_root/scripts/run-xctest.py" "$bundle_id" $(( allowance + 900 )) \
  xcodebuild test-without-building "-only-testing:WindowProbe/WindowTests/$journey" \
  -xctestrun "$xctestrun_plan" -destination 'platform=macOS' -test-timeouts-enabled YES \
  -maximum-test-execution-time-allowance "$allowance" \
  -resultBundlePath "$UNWIRED_TEST_ARTIFACTS/WindowProbe.xcresult" \
  | tee "$UNWIRED_TEST_ARTIFACTS/xcodebuild.log" || test_exit=$?
rm -f "$xctestrun_plan"
"$repo_root/scripts/record-host-load.sh" "$UNWIRED_TEST_ARTIFACTS/host-load.txt" "after $journey"
(( test_exit == 0 )) || exit "$test_exit"
# A successful build with no executed journey is not test evidence.
/usr/bin/grep -q 'Executed 1 test, with 0 failures' "$UNWIRED_TEST_ARTIFACTS/xcodebuild.log"
print "Native evidence: $UNWIRED_TEST_ARTIFACTS"
