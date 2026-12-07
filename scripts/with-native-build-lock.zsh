#!/bin/zsh
set -euo pipefail
if (( $# == 0 )); then
  print -u2 "Usage: zsh scripts/with-native-build-lock.zsh <command> [args...]"
  exit 2
fi
source "${0:A:h}/native-build-lock.zsh"
acquire_native_build_lock
"$@"
