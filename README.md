# Unwired Mail

Private email client and Convex backend.

The maintained clients are Expo for iPhone and iPad and native React Native macOS.
They target a
[power-user Apple launch](docs/product/power-user-launch.md)
with Gmail, IMAP/SMTP and Microsoft mail. Android and Windows remain later slices.
Google and Apple Product Sign-In replace Apple-only login.

Start with [the documentation index](docs/README.md)
for requirements, setup and validation, and
[the architecture index](docs/architecture/README.md) for design decisions.
Follow [Expo setup](docs/expo-client.md) for mobile coding conventions and commands.
Full platform qualification remains required before release; the architecture
index tracks its evidence.

## Current checkout

- `apps/mobile`: Expo client; see its [current feature guides](docs/README.md).
- `apps/macos`: AppKit React Native macOS client and windows.
- `packages/mail-core`: framework-independent mail, identity, sync and assistance logic, plus theme tokens.
- `packages/contracts`: shared API contracts and fixtures.
- `packages/convex`: Convex backend.

One root workspace and lockfile use a shared catalog and named `mobile` and `macos` catalogs under
[Expo workspace setup](docs/expo-client.md#dependencies-and-coding-rules).

## Local development

Use the mise-managed Node 24 line and exact `packageManager` version in `package.json`.
The mise-managed Ruby is required for Mac Podfile verification and tooling tests.
Expo builds need the Xcode toolchain and simulator runtime documented in
[Expo setup](docs/expo-client.md#install-and-run).

```sh
mise trust .mise.toml
mise install
mise run bootstrap
mise run doctor
```

See [development worktrees](docs/worktrees.md) for Swift pins, optional settings and
the read-only cleanup report. The Apple workflows select Xcode with the repository
variable `APPLE_DEVELOPER_DIR` and log the actual version with `xcodebuild -version`.
The fallback preserves the original runner path when the variable is unavailable.

For the app, follow [Expo installation and launch](docs/expo-client.md#install-and-run).
For Mac, follow [native Mac setup](docs/macos-client.md).

For optional [Graft](https://trailhq.com/graft) code navigation, install the CLI once and
build the ignored `graft/` cache from the repository root:

```sh
npm install --global @nanonets/graft
graft build
```

Register `graft mcp` in your own agent configuration. Avoid `graft init` here: it
writes tool instructions into `AGENTS.md`, which stays tool-neutral.
`.worktreeinclude` includes the cache when creating worktrees.

`.mcp.json` registers Figma's remote MCP server for Claude Code. Approve the
project server when Claude Code prompts, then run `/mcp`, select `figma`, and
authenticate with your Figma account.

Turborepo runs the app and backend tasks from the repository root:

| Command                                     | Runs                                                      |
| ------------------------------------------- | --------------------------------------------------------- |
| `mise exec -- pnpm ios`                     | Builds and launches the iOS development client with Metro |
| `mise exec -- pnpm dev:ios`                 | Metro for an installed iOS development client             |
| `mise exec -- pnpm macos`                   | Metro while it builds and opens the Debug Mac app         |
| `mise exec -- pnpm dev:macos`               | Metro for an existing Debug Mac app                       |
| `mise exec -- pnpm native:build:macos`      | The Release Mac app; pass `Debug` or `Testing` instead    |
| `mise exec -- pnpm dev:convex`              | Convex development against the root `.env.local`          |
| `mise exec -- pnpm build`                   | Both production JavaScript bundles                        |
| `mise exec -- pnpm verify:bundle`           | Both bundles, then their bundle and autolinking checks    |
| `mise exec -- pnpm native:generate`         | Both generated native projects                            |
| `mise exec -- pnpm test:native:ios <app>`   | The iOS native runner for a built `.app`                  |
| `mise exec -- pnpm test:native:macos <app>` | The Mac native runner for a built `.app`                  |

Arguments after the script name reach the package command, for example
`mise exec -- pnpm ios --device`. The iOS and Mac Metro servers both use port 8081, so run one
at a time. Development servers use Turborepo's terminal UI and need an interactive
terminal; non-interactive shells run the package scripts directly.

If `.env.local` does not exist, copy `.env.example` to it before starting Convex.

Follow [Expo setup](docs/expo-client.md) and [Mac setup](docs/macos-client.md) for app
environment settings and signing, and the [Apple](docs/apple-registration.md) and
[Google](docs/google-registration.md) registration guides for provider configuration. Keep
credentials and developer-specific deployment values out of source control.

## Validation

Run these from the repository root after bootstrap. Each stops at the first
failed stage. The commands below the table can also run individually.

| Command                   | Scope                                                                                                                      |
| ------------------------- | -------------------------------------------------------------------------------------------------------------------------- |
| `mise run check`          | Formatting and shell syntax on changed and untracked files                                                                 |
| `mise run verify`         | Pre-handoff, Swift formatting and lint, plus affected Expo bundle, Swift client and storage checks using the CI path rules |
| `mise run verify-native`  | Swift formatting, lint, project graph, package tests, both unsigned archives, reporting and signed iOS storage integration |
| `mise run verify-release` | Pre-handoff, both legacy bundles and all verify-native checks                                                              |

Native checks require [pilot prerequisites](docs/architecture/swift-client-architecture.md#build-the-pilot)
and an iOS Simulator runtime. Release verification covers automated checks only.
Complete the [device, signing and provider qualification](docs/agents/native-validation.md#required-release-checks)
separately before release.

```sh
mise exec -- pnpm lint
mise exec -- pnpm lint:boundaries
mise exec -- pnpm format
mise exec -- pnpm turbo run check-types
mise exec -- pnpm test
mise exec -- pnpm test:tooling
mise exec -- pnpm test:distribution
mise exec -- pnpm test:legacy-hosts
mise exec -- pnpm format:swift
mise exec -- pnpm lint:swift
mise exec -- node scripts/check-changesets.mjs
mise exec -- node --test scripts/check-changesets.test.mjs scripts/release.test.mjs scripts/auto-merge.test.mjs
```

The blocking Fallow audit is a separate comparison against a pinned commit.
For a local comparison with the latest fetched `main`:

```sh
git fetch origin main
comparison_base="$(git rev-parse origin/main)"
mise exec -- pnpm exec fallow audit --gate new-only --changed-since "$comparison_base" --format json --quiet
```

To reproduce a CI run, set `comparison_base` to that run's PR base SHA or push
predecessor SHA instead. A later `origin/main` may differ. The root `pnpm fallow`
alias is a diagnostic inventory scan; it does not run this blocking audit gate.
The [CI workflow](.github/workflows/ci.yml) owns the automated comparison.

`mise exec -- scripts/pre-handoff.sh [comparison-base]` runs the TypeScript and
Fallow job commands from that workflow, comparing against the merge-base with
`origin/main` by default, and ends with one `pre-handoff: PASS` or `FAIL` line.

`pnpm lint` and `pnpm format` run Oxlint and Oxfmt once from the root over the
whole repository; the app configurations apply to their own files. Oxlint does not
merge them with the root one, so both build theirs with `scripts/oxlint-app-config.ts`,
which adds React to the root's JSDoc, Turbo and Effect rules. Type-aware rules and
`--type-check` run on [tsrs](https://github.com/oxc-project/tsrs)'s `tsrs-lint`, with
the Effect rules patched in at install. `pnpm lint:fix`
and `pnpm format:fix` apply fixes. Turborepo caches them as the root `lint` and
`format` tasks; add `--filter=//` when filtering `turbo run` to packages.
Beyond a task's own files and its dependencies' hashes, its cache key covers
only the environment variables and root files declared for it: `turbo.json`
gives the backend secrets to `@private-email/convex#test`, the app's client IDs to `@private-email/mobile#build`, and root files such as
`tsconfig.effect.json` to the tasks that read them as `$TURBO_ROOT$` inputs.
Declare a new one on the task that reads it, not globally; Turborepo's strict
environment mode hides an undeclared variable from the task.
Run `pnpm format:fix` after `pnpm changeset` to format generated frontmatter before CI.

Use [the testing policy](docs/agents/testing.md) to select meaningful checks and
[the native validation guide](docs/agents/native-validation.md) for resource
ownership during native checks. [Isolated Mock Mail Sessions](docs/mock-mail-sessions.md) keep
deterministic mocked journeys distinct from real integration evidence.

## Working on the project

- [Agent guide](AGENTS.md)
- [Implementation and review workflow](docs/agents/implementation-review.md)
- [Product terminology](GLOSSARY.md)
- [GitHub issue workflow](docs/agents/issue-tracker.md)
- [Automated reviews and PR babysitting](docs/agents/pull-request-babysitting.md)

Record runtime or exported API changes with `mise exec -- pnpm changeset`.
Prepare package versions with `mise exec -- pnpm version-packages`. Package
publishing is not wired because the current workspace packages are private.

## Licence

Copyright (c) 2026 Unwired, s.r.o. All rights reserved; see [LICENSE](LICENSE).
