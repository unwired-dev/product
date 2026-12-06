# Sourced by native build scripts so concurrent worktrees on a shared Mac do not
# saturate CPU and memory with overlapping xcodebuild invocations.
# Skipped in CI or when UNWIRED_NATIVE_BUILD_LOCK=0.
acquire_native_build_lock() {
  if [[ -n "${CI:-}" || "${UNWIRED_NATIVE_BUILD_LOCK:-1}" == "0" ]]; then
    return 0
  fi
  zmodload zsh/system
  local build_lock="${UNWIRED_NATIVE_BUILD_LOCK_FILE:-}"
  if [[ -z "$build_lock" ]]; then
    local temp_dir
    temp_dir=$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || print "${TMPDIR:-/tmp}")
    build_lock="${temp_dir%/}/unwired-native-build.lock"
  fi
  mkdir -p "${build_lock:h}"
  : >> "$build_lock"
  if ! zsystem flock -t 0.1 -f native_build_lock_fd "$build_lock" 2>/dev/null; then
    local holder
    holder=$(<"$build_lock")
    print "Waiting for the native build lock held by pid ${holder:-unknown}"
    local wait_start=$SECONDS
    zsystem flock -f native_build_lock_fd "$build_lock"
    print "Waited $(( SECONDS - wait_start )) s for the native build lock"
  fi
  # A redirection to the lock file in this shell would release the lock.
  (print $$ > "$build_lock")
}
