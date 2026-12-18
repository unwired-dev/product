# Legacy host removal

The inventory for [#4295](https://github.com/unwired-dev/product/issues/4295), prepared in
[#4300](https://github.com/unwired-dev/product/issues/4300). The legacy hosts are the Expo app in
`apps/mobile` and the React Native macOS app in `apps/macos`. Both stay buildable and shipped
until the owner accepts rollout in [#4294](https://github.com/unwired-dev/product/issues/4294).
Nothing here authorizes an earlier removal.

## Checks before and after

| Checks                                                                | Command or workflow                                                                          | At removal                        |
| --------------------------------------------------------------------- | -------------------------------------------------------------------------------------------- | --------------------------------- |
| Lint, boundaries, format, types and tests for `packages/*`            | `turbo run lint lint:boundaries format check-types test --filter=// --filter='./packages/*'` | Keep                              |
| Repository tooling and the Private Inbox package pins                 | `pnpm test:tooling`                                                                          | Keep                              |
| TestFlight, archive inventories, licences and notices                 | `pnpm test:distribution`                                                                     | Keep; point at the Swift archives |
| Swift client, dependency graph, Release archives, vault and reporting | [Native workflow](../.github/workflows/native.yml)                                           | Keep                              |
| Runners, builds, autolinking, Hermes and source maps                  | `pnpm test:legacy-hosts`                                                                     | Delete                            |
| Host types and component tests                                        | `turbo run check-types test` for both hosts                                                  | Delete                            |
| Expo bundle, contracts, build, journeys and visual report             | [Mobile workflow](../.github/workflows/mobile.yml)                                           | Delete                            |
| React Native macOS bundle                                             | [Mac workflow](../.github/workflows/macos.yml)                                               | Delete                            |

`main` requires **TypeScript**, **Fallow** and **Expo mobile**. `TypeScript` runs the first three
rows and the two legacy rows that follow the Swift one. Before `mobile.yml` goes, the owner must replace `Expo mobile` in the
ruleset, for example with `Swift client`. A required check that no workflow reports
blocks every pull request. Add `Native` to the triggers in
[auto-merge](../.github/workflows/auto-merge.yml) and its
[guide](agents/pull-request-babysitting.md#automatic-merge) in the same change. Update [pre-handoff](../scripts/pre-handoff.sh) with the `TypeScript` job.

## Delete with the hosts

- `apps/mobile`, `apps/macos`, `native/design` and `native/localization`. No Swift target compiles
  the last two.
- `.github/workflows/mobile.yml` and `.github/workflows/macos.yml`, with `skip-expo` in
  `scripts/ci-skip-builds.sh` and its test.
- Every file in `patches/`, with `patchedDependencies`, both app entries, the `mobile` and `macos`
  catalogs and the Expo release-age exceptions in `pnpm-workspace.yaml`.
- The `test:legacy-hosts`, `ios`, `macos`, `dev:ios`, `dev:macos`, `native:*`, `test:native:*`,
  `verify:bundle` and `visual-report` scripts in `package.json`, their tasks in `turbo.json`, and
  `visual-report.test.mjs` in `test:tooling`.
- The test files `test:legacy-hosts` names, and in `scripts/`: `mock-mail-build.cjs`,
  `mock-mail-scenarios.json` with its `turbo.json` inputs,
  `prepare-mock-app.py`, `cleanup-mock-macos.swift`, `record-host-load.sh`,
  `verify-assistance-evidence.py`, `native-build-fingerprint.mjs`, `run-zsh.mjs`,
  `oxlint-app-config.ts` and `visual-report.mjs` with its test.
- The host entries in `.fallowrc.jsonc`, `.dependency-cruiser.cjs`, `.swiftlint.yml` and
  `.gitignore`, and the host configurations in the two `oxlint-effect-*` tests.
- The Expo and React Native macOS groups in `renovate.json`, the `expo-*` skills with their
  `skills-lock.json` entries and ignore patterns, the host steps in the `audit-app` skill and
  `react-i18next` in the default catalog.
- `legacyInputs`, `legacyHostInputs` and `legacyHostBuild` in
  [RetirementTests](../native/mail-client/Tests/MailClientTests/RetirementTests.swift). The
  protected outcomes stay.

## Change first

Each of these still reads a legacy host and has no Swift replacement yet.

| Consumer                                                                               | What it needs                                                                                                                          |
| -------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| `testflight.zsh` and its workflow                                                      | Build, sign and upload the Swift archives. It generates both legacy projects and checks their JavaScript bundles.                      |
| `reporting-artifacts.mjs` and `upload-release-symbols.mjs`                             | Accept a dSYM without a Hermes bundle and map. Move the dSYM identity test out of `test:legacy-hosts` before deleting it.              |
| `third-party-notices.mjs`, `bundle-third-party-notices.sh` and the licence inventories | Read Swift packages without a source map or Pods.                                                                                      |
| `release-version.sh`, `release-tag.sh`, `release-github.sh`                            | A version and changelog owner for the Swift hosts. They read both host manifests, while `create-project.rb` fixes `1.0`.               |
| `.changeset/`                                                                          | Release or retarget pending entries that name either host, and remove the `fixed` pair. `check-changesets.mjs` rejects them otherwise. |
| `native/app-icon`                                                                      | Add the icon to the Swift targets. Only the legacy projects use it today.                                                              |

## Keep

- **Node, pnpm and Turbo.** Convex, contracts, localization, the editor and the checks above need
  them. The Swift tests also run Node against `packages/mail-core` for the
  [Archive replay](../packages/mail-core/scripts/replay-archive.ts), Graph, IMAP and Send comparisons.
- **`packages/convex` and `packages/contracts`**, with the [Convex](../.github/workflows/convex.yml)
  deployment, signing, release and workflow-permission paths.
- **`packages/localization`.** Both Swift targets bundle `catalogs.bundle`.
- **`packages/draft-editor`.** The [editor contract](architecture/draft-editor-evaluation.md#page-and-conversion-boundary)
  still selects it behind the [Tiptap gates](adr/0080-edit-the-draft-body-in-the-tiptap-page.md).
  Its tests and build keep the page offline.
- **`packages/mail-core`**, as the comparison and rollback client. After removal, run
  `pnpm fallow` to find modules with no remaining consumer.
- **`apps/apple`, `native/mail-client` and `native/private-inbox/Sources`**, with the fixture and
  direct-import checks in `check-archives.rb` and `check-graph.rb`.
- **The vault suites in `native/private-inbox/integration`**: `test.zsh`, `create-project.rb`, the
  `*Tests.swift` files it compiles and the protocol servers. RetirementTests cites them as evidence.
- **`native-build-lock.zsh` and `with-native-build-lock.zsh`**, which serialize Swift builds too.

## Protected rollback artifacts

Remove these only after #4294 accepts rollout and equivalent recovery coverage exists.

- `upgrade.zsh`, `UpgradeProbe.swift`, `history.zsh`, `GmailHistoryStore.swift` and `picker.zsh` with
  `DraftFilePickerTests.swift` in `native/private-inbox/integration`, and
  `packages/mail-core/test/upgrade.mjs`.
- `native/private-inbox/bridge`, which both legacy hosts compile and `picker.zsh` tests, with
  `synthetic` and `qualification`.
- The storage probe signing settings, compatibility readers and
  [recovery steps](architecture/swift-client-architecture.md#encrypted-upgrades-and-rollback).

## Boundary exceptions

[#3362](https://github.com/unwired-dev/product/issues/3362) owns the remaining test-through-entrypoint
exceptions. The 32 Convex ones protect backend obligations and have no host consumer. The
`mail-core` and `draft-editor` ones stay while those packages do. The contracts health fixture lost its
last consumer outside the tests with the Swift prototype, so it moved beside its test.
