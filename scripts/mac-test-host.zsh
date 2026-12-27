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
  # The volume, not the path, because /Volumes has other names. A path that does not exist
  # yet will be on the volume of its nearest parent.
  python3 -c '
import os, sys
for item in sys.argv[1:]:
    path = os.path.realpath(item)
    while not os.path.exists(path):
        path = os.path.dirname(path)
    if os.stat(path).st_dev != os.stat("/var").st_dev:
        sys.exit(f"Refusing to run a Mac test app outside the internal disk: {os.path.realpath(item)}\n"
                 "Its privacy prompt could block that volume. Use a directory on the internal disk.")
' "$@"
}
