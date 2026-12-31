#!/bin/zsh
# Compile the Swift client's and message editor's package tests for iPhone and iPad;
# `swift test` compiles them for macOS only.
# Run after apps/apple/create-project.rb, which copies the lockfile, under the native build lock.
set -euo pipefail
cd "${0:A:h}/../native"
# CI names a fixed directory, because the compilation cache misses when the path changes.
derived=${UNWIRED_IOS_TESTS_DERIVED_DATA:-}
if [[ -z $derived ]]; then
  derived=$(mktemp -d "${TMPDIR:-/tmp}/ios-package-tests.XXXXXX")
  trap 'rm -rf -- "$derived"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
fi
for package scheme in message-editor MessageEditor-Package mail-client MailClient-Package; do
  cd "$package"
  xcodebuild build-for-testing -quiet -scheme "$scheme" \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$derived" \
    -clonedSourcePackagesDirPath "${UNWIRED_SWIFT_SOURCE_PACKAGES:-$derived/SourcePackages}" \
    -onlyUsePackageVersionsFromResolvedFile \
    CODE_SIGNING_ALLOWED=NO ARCHS=arm64 COMPILER_INDEX_STORE_ENABLE=NO
  cd ..
done
