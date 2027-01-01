#!/bin/zsh
set -euo pipefail

mode=$1
run_check() {
  print -r -- "Running $*"
  "$@" || { print -u2 -r -- "Failed $*"; exit 1; }
  print -r -- "Passed $*"
}

if [[ $mode == check ]]; then
  base=$(git merge-base HEAD origin/main)
  files=$(git diff -z --name-only --no-renames --diff-filter=ACMT "$base")
  untracked=$(git ls-files -z --others --exclude-standard)
  format=()
  for file in "${(@0)files}" "${(@0)untracked}"; do
    [[ -f $file ]] || continue
    case $file in
      *.swift) run_check xcrun swift-format lint --strict "./$file" ;;
      *.zsh) run_check zsh -n "./$file" ;;
      *.sh) run_check bash -n "./$file" ;;
      *.md|*.js|*.jsx|*.mjs|*.cjs|*.ts|*.tsx|*.mts|*.cts|*.json|*.jsonc|*.yml|*.yaml|*.toml) format+=("./$file") ;;
    esac
  done
  if (( ${#format} )); then run_check bun run oxfmt --check "${format[@]}"; fi
  exit 0
fi

selection=''
case $mode in
  verify) selection=$(bash scripts/ci-skip-builds.sh --local) ;;
  native|release) ;;
  *) exit 2 ;;
esac
run_check zsh scripts/doctor.zsh
if [[ $mode != native ]]; then
  run_check scripts/pre-handoff.sh
  if [[ $selection == *'skip=true'* ]]; then
    print 'Skipped Expo bundle (unaffected)'
  else
    run_check bun run --cwd apps/mobile expo install --check
    if [[ $mode == release ]]; then
      run_check bun run verify:bundle
    else
      run_check bun run --cwd apps/mobile build
      run_check bun run --cwd apps/mobile verify:bundle
    fi
  fi
fi
run_check bun run format:swift
run_check bun run lint:swift
if [[ $selection != *'skip-client=true'* || $selection != *'skip-storage=true'* ]]; then
  source scripts/native-build-lock.zsh
  acquire_native_build_lock
fi
if [[ $selection != *'skip-client=true'* ]]; then
  run_check ruby apps/apple/create-project.rb
  run_check ruby apps/apple/check-graph.rb
  run_check swift test --package-path native/message-editor
  run_check swift test --package-path native/mail-client --force-resolved-versions \
    --experimental-maximum-parallelization-width 12
  run_check zsh scripts/build-ios-package-tests.zsh
  run_check ruby apps/apple/check-archives.rb
  print 'Left to CI (Swift archives job): the registration and testing app builds in apps/apple/check-variants.rb'
  run_check zsh scripts/test-reporting.zsh
else
  print 'Skipped Swift client (unaffected)'
fi
if [[ $selection != *'skip-storage=true'* ]]; then
  run_check zsh native/private-inbox/integration/test.zsh ios
else
  print 'Skipped native storage (unaffected)'
fi
if [[ $mode == release ]]; then
  print 'Deferred to release qualification: packaged device journeys, signing, hardware and provider checks (docs/agents/native-validation.md).'
fi
