# Sourced by the runners that launch a test app on this Mac. An app that opens a file on an
# external drive raises a privacy prompt, and an unanswered one blocks that drive (#4763).

# Prints a new directory on the internal disk for the app and every file it opens.
make_mac_test_host() {
  local base
  base=$(getconf DARWIN_USER_TEMP_DIR)
  require_internal_disk "$base" || return 1
  mktemp -d "${base:A}/unwired-host.XXXXXX"
}

# Moves what is left in a test host to the evidence directory and removes the host.
keep_mac_test_host() {
  local files=("$1"/*(ND))
  (( $#files == 0 )) || mv $files "$2/" || return 1
  rmdir "$1"
}

require_internal_disk() {
  local item resolved
  for item; do
    # Unlike ${item:A}, this follows a link when the path below it does not exist yet.
    resolved=$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$item") || return 1
    [[ "$resolved" != /Volumes/* ]] || {
      print -u2 "Refusing to run a Mac test app from a removable volume: $resolved"
      print -u2 'Its privacy prompt would block that volume. Use a directory on the internal disk.'
      return 1
    }
  done
}
