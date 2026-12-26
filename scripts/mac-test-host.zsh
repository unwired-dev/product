# Sourced by the runners that launch a test app on this Mac. An app that opens a file on an
# external drive raises a privacy prompt, and an unanswered one blocks that drive (#4763).

# Prints a new directory on the internal disk for the app and every file it opens.
make_mac_test_host() {
  local base
  base=$(getconf DARWIN_USER_TEMP_DIR)
  mktemp -d "${base:A}/unwired-host.XXXXXX"
}

require_internal_disk() {
  local item
  for item; do
    [[ "${item:A}" != /Volumes/* ]] || {
      print -u2 "Refusing to run a Mac test app from a removable volume: ${item:A}"
      print -u2 'Its privacy prompt would block that volume. Use a directory on the internal disk.'
      return 1
    }
  done
}
