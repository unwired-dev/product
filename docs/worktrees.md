# Development worktrees

Review `.mise.toml` and run `mise trust .mise.toml` in the new checkout.
Run `mise run bootstrap` to install dependencies with a frozen lockfile and
strict peer checks. It seeds the ignored `native/mail-client/Package.resolved` from
`native/private-inbox/Package.resolved`. If the files differ, review the local
copy and move it aside before retrying. To also build the optional
[Graft cache](../README.md#local-development), use `mise run bootstrap -- --graft`.

Install the project generator once with
`mise exec -- gem install xcodeproj -v 1.28.1 --no-document`.
Run `mise run doctor` before validation. Missing tools, missing or stale workspace
dependencies and mismatched or absent Swift pins fail the check. It reports only
whether optional app settings are set in the shell or root `.env.local`.
See [Expo](expo-client.md#install-and-run) and [Mac setup](macos-client.md)
for signing and native build requirements.

## Review old worktrees

Run `git fetch origin main` to refresh the comparison, then `mise run clean-worktrees`.
The report lists clean linked worktrees whose commits are reachable from the local
`origin/main`. It skips the current and primary checkouts, locked worktrees and
those with local environment files. It never removes anything. Check active
sessions and other ignored files yourself before removing any candidate.
