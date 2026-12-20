#!/bin/zsh
set -euo pipefail

mkdir -p artifacts/error-reporting
swift test --package-path native/private-inbox --filter ErrorReportingTests \
  --cache-path "$HOME/Library/Caches/org.swift.swiftpm" \
  2>&1 | tee artifacts/error-reporting/swift-tests.log
grep -Eq 'Test run with [1-9][0-9]* tests .* passed' artifacts/error-reporting/swift-tests.log
