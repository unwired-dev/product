#!/bin/zsh
set -euo pipefail
builtin cd -q "${0:A:h}/.."
repo_root="${PWD:h:h}"
app_path=${1:-}
source_app="${app_path:A}"
export UNWIRED_APP_PATH="$source_app"
if [[ ! -d "$UNWIRED_APP_PATH" || -z "${1:-}" ]]; then
  print -u2 'Usage: pnpm test:native /absolute/path/to/Testing/UnwiredMail.app [testName]'
  exit 1
fi
artifact_root="${PWD}/../../artifacts/macos-inbox"
mkdir -p "$artifact_root"
UNWIRED_TEST_ARTIFACTS=$(mktemp -d "$artifact_root/journey.XXXXXX")
export UNWIRED_TEST_ARTIFACTS
probe_dir=$(mktemp -d "$artifact_root/probe.XXXXXX")
bundle_id=""
cleanup() {
  local cleanup_exit=0
  if [[ -n "$bundle_id" ]]; then
    "$UNWIRED_TEST_ARTIFACTS/Cleanup.app/Contents/MacOS/cleanup" "$bundle_id" || cleanup_exit=$?
    # The sandbox gives each disposable identity its own container.
    if [[ "$bundle_id" =~ '^dev\.unwired\.mock\.[0-9a-f]{32}$' ]]; then
      rm -rf "$HOME/Library/Containers/$bundle_id" || cleanup_exit=1
    fi
  fi
  rm -rf "$probe_dir" "$UNWIRED_TEST_ARTIFACTS/Mock.app" "$UNWIRED_TEST_ARTIFACTS/cleanup" || cleanup_exit=1
  if (( cleanup_exit == 0 )); then
    rm -rf "$UNWIRED_TEST_ARTIFACTS/Cleanup.app" || cleanup_exit=1
  else
    print -u2 "Cleanup failed; retained the signed helper and ownership record: $UNWIRED_TEST_ARTIFACTS"
  fi
  return "$cleanup_exit"
}
trap 'run_exit=$?; cleanup || run_exit=1; print "{\"exitCode\":$run_exit,\"kind\":\"mock-mail-session\"}" > "$UNWIRED_TEST_ARTIFACTS/result.json"; exit "$run_exit"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
swiftc ../../scripts/cleanup-mock-macos.swift -o "$UNWIRED_TEST_ARTIFACTS/cleanup"
bundle_id=$(python3 ../../scripts/prepare-mock-app.py macos "$source_app" "$UNWIRED_TEST_ARTIFACTS/Mock.app" "$UNWIRED_TEST_ARTIFACTS/cleanup")
export UNWIRED_APP_PATH="$UNWIRED_TEST_ARTIFACTS/Mock.app"
: > "$UNWIRED_TEST_ARTIFACTS/lifecycle.jsonl"
export UNWIRED_TEST_SCENARIO=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["scenario"])' "$UNWIRED_TEST_ARTIFACTS/ownership.json")
cp native-tests/{WindowTests.swift,create-project.rb} "$probe_dir/"
builtin cd -q "$probe_dir"
"${RUBY:-ruby}" create-project.rb
journey=${2:-testIndependentWindowsCloseReopenAndQuit}
# The performance journey relaunches the app for each of its many samples; the keyboard journey
# runs accessibility audits; the Draft editor journey relaunches for each assistance round trip;
# the Mail Profile journey moves a mailbox twice through Private Sync; the IMAP folder and sidebar
# problem journeys connect a third mailbox and run accessibility audits; the Gmail pause journey
# runs accessibility audits; the Edit Favorites journey
# audits and relaunches; the German strings journey relaunches after signing in and opens four
# screens; the composer recovery journey relaunches three
# times and waits out each journal write; the typing response journey connects the performance
# mailboxes first; the composer signature journey types two signatures and opens Settings four
# times.
allowance=120
[[ "$journey" == testWarmCachePerformance ]] && allowance=1200
[[ "$journey" == testTypingResponse ]] && allowance=600
[[ "$journey" == testKeyboardAndAccessibility* ]] && allowance=600
[[ "$journey" == testMailProfileIsolation ]] && allowance=600
[[ "$journey" == testImapSpamAndTrashFolders* ]] && allowance=600
[[ "$journey" == testSidebarConnectionProblem* ]] && allowance=600
[[ "$journey" == testEditFavorites* ]] && allowance=600
[[ "$journey" == testGmailPaused* ]] && allowance=600
[[ "$journey" == testGermanStrings* ]] && allowance=600
[[ "$journey" == testMessageZoom* ]] && allowance=600
[[ "$journey" == testReaderMoveToSpam* ]] && allowance=600
[[ "$journey" == testComposerRecoveryAfterForceQuit ]] && allowance=300
[[ "$journey" == testSlashCommandMenu* ]] && allowance=300
[[ "$journey" == testComposerSignature* ]] && allowance=300
[[ "$journey" == testComposerOpening ]] && allowance=600
[[ "$journey" == testLaunchAndFirstComposer ]] && allowance=600
[[ "$journey" == testSelectionChangeLatency ]] && allowance=600
[[ "$UNWIRED_TEST_SCENARIO" == registration-draft-editor ]] && allowance=900
# Concurrent XCUITest runs share one desktop and time out each other's event synthesis, so one
# journey runs per user at a time. The kernel releases the lock when its owner exits.
zmodload zsh/system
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
xcodebuild test "-only-testing:WindowProbe/WindowTests/$journey" -project WindowProbe.xcodeproj -scheme WindowProbe \
  -destination 'platform=macOS' -test-timeouts-enabled YES \
  -maximum-test-execution-time-allowance "$allowance" -derivedDataPath "$probe_dir/DerivedData" \
  -resultBundlePath "$UNWIRED_TEST_ARTIFACTS/WindowProbe.xcresult" CODE_SIGN_IDENTITY=- ARCHS=arm64 \
  | tee "$UNWIRED_TEST_ARTIFACTS/xcodebuild.log" || test_exit=$?
"$repo_root/scripts/record-host-load.sh" "$UNWIRED_TEST_ARTIFACTS/host-load.txt" "after $journey"
(( test_exit == 0 )) || exit "$test_exit"
# A successful build with no executed journey is not test evidence.
/usr/bin/grep -q 'Executed 1 test, with 0 failures' "$UNWIRED_TEST_ARTIFACTS/xcodebuild.log"
print "Native evidence: $UNWIRED_TEST_ARTIFACTS"
