#!/bin/zsh
# Qualifies native crash reporting (#2819) on this Mac: each scenario crashes a disposable copy of
# an error-reporting qualification Testing build and inspects what reaches a loopback receiver.
set -euo pipefail
builtin cd -q "${0:A:h}/.."
tools=${0:A:h}/error-reporting-qualification
source_app="${1:-}"
if [[ -z "$source_app" || ! -d "$source_app" ]]; then
  print -u2 'Usage: bun run qualify:error-reporting /absolute/path/to/Testing/UnwiredMail.app [scenario...]'
  exit 1
fi
source_app="${source_app:A}"
shift
info() { /usr/libexec/PlistBuddy -c "Print :$1" "$source_app/Contents/Info.plist" 2>/dev/null || true; }
# The inserted library forwards Convex requests to the loopback receiver; the placeholder URL
# keeps a run that fails to insert it away from any deployment.
[[ $(info UnwiredErrorReportingQualification) == true && $(info UnwiredNativeErrorReportingQualified) == true &&
  $(info UnwiredConvexURL) == https://qualification-loopback.convex.site ]] || {
  print -u2 'The run requires a Testing build generated with UNWIRED_ERROR_REPORTING_QUALIFICATION=1,'
  print -u2 'UNWIRED_NATIVE_ERROR_REPORTING_QUALIFIED=1 and UNWIRED_CONVEX_URL=https://qualification-loopback.convex.site'
  exit 1
}
scenarios=(forward before-crash in-flight expired sign-out)
(( $# == 0 )) || scenarios=("$@")
artifact_root="${PWD}/../../artifacts/error-reporting-qualification"
mkdir -p "$artifact_root"
run=$(mktemp -d "$artifact_root/macos.XXXXXX")
# Suppress the crash reporter dialog during the run and restore the previous setting after it.
dialog=$(defaults read com.apple.CrashReporter DialogType 2>/dev/null || true)
restore() {
  if [[ -n "$dialog" ]]; then defaults write com.apple.CrashReporter DialogType "$dialog"
  else defaults delete com.apple.CrashReporter DialogType 2>/dev/null || true; fi
  rm -f "$run/ax" "$run/inject.dylib"
}
trap restore EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
defaults write com.apple.CrashReporter DialogType none
clang -dynamiclib -fobjc-arc -framework Foundation -framework Security "$tools/inject.m" -o "$run/inject.dylib"
swiftc -O "$tools/ax.swift" -o "$run/ax"
failed=0
for scenario in $scenarios; do
  zsh "$tools/scenario.zsh" "$source_app" "$run" "$scenario" || failed=1
done
print "Error-reporting evidence: $run"
exit $failed
