# TestFlight builds

On-demand and nightly TestFlight builds of the iPhone/iPad and Mac hosts, for the owner's
devices. Tracked in [#724](https://github.com/unwired-dev/product/issues/724).
The qualified beta and its evidence remain
[#628](https://github.com/unwired-dev/product/issues/628): an uploaded build is
not qualification evidence.

Both hosts upload to one App Store Connect app, `dev.unwired.mail`, with the iOS
and macOS platforms. The Apple and legacy packages share a release version. The build
number is the upload's UTC time, `YYYYMMDDHHMM`. The source commit is in the
app's Info.plist as `UnwiredCommit` and in the build's English TestFlight
**What to Test** notes after App Store Connect finishes processing.

The timestamp has minute precision. Two uploads of the same host and marketing
version in one minute can collide; queue them or wait for the next minute.
CI serializes TestFlight runs across all refs; local uploads need that coordination.

## Request a build from CI

Anyone with write access can dispatch the
[TestFlight workflow](../.github/workflows/testflight.yml) for any branch in
this repository:

```sh
gh workflow run testflight.yml --ref <branch> -f platform=both
gh run watch
```

`platform` is `ios`, `macos` or `both`. The run uploads the
[Swift client](#swift-builds-for-internal-testing) unless you add
`-f client=legacy`. `--ref` selects the workflow revision;
the optional `ref` input builds another branch, tag or commit with that revision.
Without it, both hosts build the commit the run was triggered for, even if the
branch moves while the run waits in the queue.
Each host uploads from its own job, so one can be rerun without the other. A
single-host retry reuses the prepared certificate. If it has expired, rerun all
jobs to renew it before uploading. Build status evidence is attached to the run for seven days. Raw build and upload
logs stay on the runner because Xcode diagnostics may contain signing tokens.

The workflow deliberately has no approval gate. Write access and the selected
branch's code are trusted with the App Store Connect key; a read-only GitHub
token does not constrain what that code can do with the Apple credentials.

The same workflow also uploads the Swift client for both hosts from `main` every
night at 01:17 UTC, whether or not `main` changed since the previous night.
GitHub can delay scheduled runs.

Runs from `main`, including nightly and release uploads, first deploy the
triggering main commit's backend through the [Convex workflow](convex-deploy.md).
This updates functions, schema and auth configuration without resetting stored
data. The optional build `ref` does not select the backend revision: a dispatch
from `main` that builds an older tag still deploys the triggering main commit.
A failed deploy stops the upload. Runs dispatched from another branch skip the
deploy, because only `main` can read its key.

After the upload, App Store Connect processes the build for several minutes. It
then appears under **Unwired Mail** in the TestFlight app on every device of the
internal testing group.

## Swift builds for internal testing

Local runs, manual dispatches and nightly builds upload the Swift client by
default. [Versioned releases](#versioned-releases) still upload the legacy
hosts: the [cutover](https://github.com/unwired-dev/product/issues/4294) needs
its own approval, and this default does not grant it. The
[rollout plan](swift-rollout.md) covers its stages, stop signals and reversal.
Use TestFlight for observable app and provider behavior. The
[protected Debug run](qualification/swift-gmail-beta.md#prepare-the-protected-run)
still requires an isolated deployment and Xcode for counting claims and
upload attempts and interrupting delivery at breakpoints.
Both clients use the same app identifier and storage, so the newest upload
replaces the other client on a device with automatic updates. A versioned
release or a `client=legacy` upload can still replace the Swift build. Keep
automatic updates off on the test devices during the checks.

```sh
# Sign and inspect both Swift Release archives locally, without exporting.
mise exec -- zsh scripts/testflight.zsh both --swift --archive-only

# Upload from main through CI, including dSYMs.
gh workflow run testflight.yml --ref main -f platform=both

# Or upload locally from a clean checkout with the credentials below.
mise exec -- zsh scripts/testflight.zsh both
```

For an Expo-to-Swift update, use the same release workflow as the previous
build. A local upload must use exactly the same backend URL and Google client
ID. A development deployment or another client cannot open the original
registration. If an update reports R1, check those build inputs before choosing
[separate storage](private-inbox-storage.md#failure-behavior). Keep the app
installed to preserve local Drafts and Outbox messages.

Do not rely on deleting the app for a clean install on iPhone or iPad. It removes
the local files, but the [Keychain items can remain](private-inbox-storage.md#failure-behavior).
If a remaining registration names another backend or Google client, for example
from a development build, the TestFlight build opens with R1 even after a reinstall.

Select `ios` or `macos` in place of `both` for one host. Use `--legacy` or
`client=legacy` to upload the maintained clients, also when `ref` names a
commit from before the Swift TestFlight project. Swift exports set
`testFlightInternalTestingOnly` and preserve the stamped build number. The
**What to Test** notes identify the Swift client. The error reporting
qualification option always builds the legacy hosts, whichever client is
selected.

The Swift path generates `apps/apple/TestFlight.xcodeproj` with production
registration, the shared icon, app privacy manifest and push entitlements.
It uses the vault's SwiftPM pins. The script verifies the signature, team and
app identifier, Sign in with Apple, development APNs and Mac sandbox before
distribution signing. It checks all four orientations for iPad multitasking
in the archived iOS app and scans the archive for test support, fixtures and
legacy runtime files. Ordinary pilot and fixture projects keep separate IDs.

The build packages the offline editor as `Editor.html` before signing. It
generates notices from the same build's `packages/draft-editor/dist/page.sources.json`
and resolved Swift checkouts. To repeat the licence inventories, pass that
source list to `licence-inventory.mjs` and use
`node scripts/native-licence-inventory.mjs --swift <SourcePackages>`.
The app must contain matching notice entries for both inventories. No Metro
map, Hermes bundle or Pods directory is needed.

## Error reporting qualification build

The owner's signed-device and PostHog EU checks of native crash reporting
([#2820](https://github.com/unwired-dev/product/issues/2820), under
[#1050](https://github.com/unwired-dev/product/issues/1050)) run on an internal
qualification build ([#3004](https://github.com/unwired-dev/product/issues/3004)).
Dispatch it with the `qualification` input:

```sh
gh workflow run testflight.yml --ref main -f platform=both -f qualification=true
```

Locally, add `--qualification`:
`mise exec -- zsh scripts/testflight.zsh both --qualification`. A local upload
sends no Hermes maps or dSYMs, so use the workflow for the #2820 checks.

It goes through the same archive, signing, inspection, upload and
[symbol upload](#release-symbols) as any other build. It is generated with
`UNWIRED_ERROR_REPORTING_QUALIFICATION=1`,
`UNWIRED_ERROR_REPORTING_CHANNEL=qualification` and
`UNWIRED_NATIVE_ERROR_REPORTING_QUALIFIED=1`, so native crash collection is
available and its reports reach PostHog under the `qualification` channel, apart
from `testflight` reports. Reporting consent still starts off on a fresh
install. Every other upload, nightly and release included, has no such input:
it is generated with channel `testflight` and both qualification flags at `0`.
The archive inspection refuses an archive whose channel or native flag differs
from its run's.

The export sets `testFlightInternalTestingOnly`, so App Store Connect never lets
the build reach external TestFlight testers or the App Store. Like every upload,
it reaches the internal testing group by automatic distribution. Its build
number is its upload time, so the next nightly becomes the newest build: install
the qualification build by its build number in the TestFlight app, and turn off
the app's **Automatic Updates** in TestFlight during the checks so a nightly does
not replace it. Identify it and its artifacts by:

- its **What to Test** notes, which end with "Error reporting qualification
  build for internal testers only (#3004). Not for routine testing or App Store
  submission.";
- the first line of `status.txt`, which ends with `channel: qualification`
  (`channel: testflight` for other builds);
- the run's status artifact, named `testflight-qualification-<host>-<run>-<attempt>`;
- `<host>-inventory.json`, whose `reporting` records channel `qualification` and
  `nativeQualified` `true`.

## Upload from a Mac

```sh
mise exec -- zsh scripts/testflight.zsh both
```

Put the same API-key configuration used by CI in the root `.env.local`:

```dotenv
ASC_KEY_ID='<key ID>'
ASC_ISSUER_ID='<issuer ID>'
ASC_KEY_PATH='/absolute/path/outside/this/repository/AuthKey_<key ID>.p8'
APPLE_DEVELOPMENT_TEAM='<team ID>'
UNWIRED_GOOGLE_CLIENT_ID='<native client ID for dev.unwired.mail>'
UNWIRED_CONVEX_URL='https://<deployment>.convex.cloud'
# Required: the Cloud Pub/Sub topic for Gmail push wakes.
UNWIRED_GMAIL_PUBSUB_TOPIC='projects/<project>/topics/<topic>'
# Optional: the Microsoft Entra application for Microsoft mail.
UNWIRED_MICROSOFT_CLIENT_ID='<application (client) ID>'
```

The loader reads these release fields and any selected `UNWIRED_MOCK_SCENARIO`
as dotenv data. Exported environment variables override the file; unrelated
fields in the file do not enter builds. A selected mock scenario is rejected,
and so is a missing topic or one that is not `projects/<project>/topics/<topic>`:
an uploaded build without it registers no Gmail push routes.

The script needs Xcode 27 and the `xcodeproj` gem. Legacy builds also need
CocoaPods as for the [Mac host](macos-client.md). It regenerates the selected projects from
the current checkout and refuses to run while tracked changes or non-ignored
untracked files are present. Non-ignored source inputs must match the stamped
commit. `UNWIRED_DEVELOPMENT_TEAM`
is accepted in place of `APPLE_DEVELOPMENT_TEAM`. Keep the `.p8` file outside
the repository. Archives and logs are written to
`artifacts/testflight/<build number>.<run>/`. Each invocation owns its build
directory; DerivedData is removed on success, failure and interruption. Treat
the retained raw logs as private; do not attach them to a public issue or run.

## What the script does

```text
scripts/testflight.zsh ios|macos|both [--swift [--archive-only] | --legacy | --qualification]
  refuse a selected Mock Mail Session scenario or a missing Gmail push topic
  generate the native project and install Pods for legacy hosts
  xcodebuild archive        # Release, automatic signing through the API key, dSYM
  in CI, refuse an archive not signed by the prepared identity
  inspect the app, legacy source map, native test markers and Info.plist,
    including the configured Gmail push topic
  write <host>-inventory.json # privacy, permission, entitlement and encryption declarations, shipped cryptography
  write <host>-licences.json  # declared licences of bundled npm packages
  write <host>-native-licences.json # licences of CocoaPods and Swift packages
  for Swift, require a matching dSYM for every embedded framework
  write <host>-findings.json  # unresolved findings and owner submissions still needed
  stop here for --archive-only
  xcodebuild -exportArchive # cloud-managed distribution signing, direct upload
  wait for processing and record the commit in TestFlight What to Test notes
```

CI stores one RSA private key in the `testflight` environment secret
`TESTFLIGHT_SIGNING_KEY`. Before either host archives, the `certificates` job
lists Apple's development certificates and selects the newest valid certificate
whose public key matches that private key and whose team matches
`APPLE_DEVELOPMENT_TEAM`. It reuses that certificate until fewer than two hours
remain, enough for the upload jobs to finish. When no usable match exists
(including first use, expiry or manual revocation), it requests a replacement
with the same private key and uses the newly issued development certificate. The
shared workflow queue serializes this preparation before the parallel hosts.
The private key is not rotated on certificate renewal.

Only the public certificate crosses jobs as an output. Each upload imports the
identity into a temporary keychain, limits the user keychain search list to that
keychain for the build, and restores the original list and deletes the keychain
on exit. The private key and certificate are imported directly; the loose
private-key file is removed before the build starts.
The prepared identity must be valid for code signing before the build starts.
Before export, each upload compares the SHA-1 fingerprint of the archived app's
leaf signing certificate with the prepared identity, reading only public
certificate data. A mismatch or an unreadable certificate refuses that host with
a fixed message; a match adds `Signed: <host>; prepared identity <fingerprint>`
to `status.txt`.
Native signing setup failures report a fixed operation name and exit code;
cleanup failures identify search-list restoration or keychain deletion. Raw
`security` diagnostics remain suppressed because they can contain private data.
The wrapper refuses certificates with less than an hour remaining; rerun all
jobs to prepare a fresh certificate if retrying an old run. Signing helpers,
the upload runner and the What to Test notes helper come from the workflow
revision even when building an older ref, so older build refs also receive the
archive identity check. Local invocations
continue using the developer's existing Xcode signing identity and skip the
archive identity check, so their `status.txt` has no `Signed:` line.

Provisioning remains automatic. Xcode uses development signing for the archive
and cloud-managed distribution signing for export through the App Store Connect
API key. No provisioning profile is stored. We no longer revoke certificates by
display name or age: neither personal certificates nor earlier API-created
certificates are changed. If Apple's certificate quota is already exhausted,
remove verified obsolete identities in the developer portal before retrying;
the workflow fails rather than revoking another identity automatically.

Legacy Release hosts embed the production JavaScript bundle. The mobile archive
produces a source map and runs `verify:bundle` against that map. The Mac archive
phase verifies its Metro bundle, compiles that bundle to Hermes bytecode and a
composed map, then the script confirms the archived bundle and map match those
compiled outputs. Both checks reject mock modules. The archive
inspection also checks backend configuration, version, build number and source
commit, and rejects known native Mock Mail Session and external test markers.
It also refuses an archive whose error reporting channel or native
qualification flag differs from the run's: `testflight` and off, or
`qualification` and on for a [qualification build](#error-reporting-qualification-build). This checks the trusted build's packaged boundaries, not arbitrary malicious
changes to the checked-out build script.

## Release symbols

CI builds PostHog CLI 0.18.10 from the revision in
[Release symbols](telemetry.md#release-symbols), or restores that cached binary,
in a job without secrets before either host archives, and hands the binary to
each upload job as a workflow artifact. The upload jobs never build or restore
the CLI themselves. After each signed host upload, the workflow sends that
archive's dSYM to PostHog Cloud EU. Legacy builds also send the Hermes map.
iPhone and iPad share the iOS archive. The legacy Mac bundle phase compiles the
verified Metro bundle with the pod's Hermes compiler and embeds that bytecode
in the app before signing. The composed map is the build's `SOURCEMAP_FILE`,
`<host>-sources/main.jsbundle.map`, checked against that bytecode.
`scripts/reporting-artifacts.mjs`
checks any legacy bytecode and composed map, the bundle id `dev.unwired.mail`, and the
matching dSYM, then the workflow runs the manifest's upload commands. Those
commands do not pass `--force`.

The Swift hosts link Sentry's static framework into the app, so the app's dSYM
holds the symbols for its code. Xcode still embeds `Sentry.framework` for its
privacy manifest, with an empty library it creates during the archive. That
library has a new UUID and no dSYM, and matches none that Sentry publishes.
`scripts/archive-symbols.rb` creates the dSYM from the library itself before
export, so Apple's symbol upload finds one for every shipped UUID. It refuses
an embedded framework that contains code but has no dSYM, or whose dSYM lacks
the UUID of a shipped architecture. PostHog still receives only the app's dSYM.

`POSTHOG_CLI_API_KEY` is present only in that upload step, from the `testflight`
environment secret. `POSTHOG_CLI_PROJECT_ID` and `POSTHOG_CLI_HOST` are
environment variables. A missing key, a missing project id, or a host other than
`https://eu.posthog.com` fails the job. The key is not passed to the archive,
the CLI build, app bundles, or the retained status artifacts. A local
`scripts/testflight.zsh` run does not upload symbols to PostHog. A synthetic JavaScript
error and a native crash from the signed build still have to be read back from
PostHog before collection is enabled (#1050).

Before export, each host writes `<host>-inventory.json` to the evidence
directory and adds `Inventoried: <host>` to `status.txt`; a failed inventory
refuses the upload. Run it on any archive or app with
`node scripts/archive-inventory.mjs <path.xcarchive|path.app>`. The JSON records
the build identity (bundle ID, version, build number, source commit and
platform), every `PrivacyInfo.xcprivacy` in the app and its embedded code
(tracking, tracking domains, collected data types and required-reason API
reasons), the combined required-reason categories, the app's
`*UsageDescription` permission strings and the signed entitlements of the app
and each embedded framework, dylib, extension and helper. Embedded code without
its own manifest is listed under `withoutPrivacyManifest`, and code with no
signature reports `unsigned` instead of empty entitlements. An unreadable
property list fails the command. Entitlements come from the archive's signature;
export re-signs for distribution, so values such as `get-task-allow` and
`aps-environment` differ in the uploaded build. The inventory records what the archive
declares. It does not decide whether those declarations are complete, and it
is not the App Store Connect App Privacy answers, which are drafted in
[App Privacy answers](app-privacy.md). The JSON holds
only archive declarations, so CI uploads it with `status.txt`.

The inventory also records the encryption export declaration and the
cryptography the archive ships. `encryption` holds the app's
`ITSAppUsesNonExemptEncryption` and `ITSEncryptionExportComplianceCode`
(`null` when absent). Each `code` entry's `cryptography` lists the cryptography
libraries its executable links (CryptoKit, Security, CommonCrypto, OpenSSL's
`libcrypto` and `libssl`, BoringSSL or libsodium), the CommonCrypto (`CC…`) and
`SecKey…` functions it imports, and the strings it contains that mark a bundled
OpenSSL or BoringSSL (such as swift-nio-ssl's): OpenSSL's version string,
BoringSSL's `OPENSSL_internal` error strings and the `CRYPTOGAMS by
<appro@openssl.org>` banners of their assembly. Archives are stripped, so
defined symbols cannot show bundled libraries. An unreadable executable fails
the command. These are name checks. They miss cryptography reached through
other APIs, such as URLSession's TLS, or compiled in without these names, such
as libsodium, so an empty list does not show that code has none.
Each `code` entry's `googleScopes` lists the Google OAuth scopes its executable
names (`https://www.googleapis.com/auth/…` and `https://mail.google.com/`), such
as `RegistrationStore.gmailScope` and the profile scopes in GoogleSignIn. Like
the cryptography lists, this is a name check: a scope built at run time is
missed.

Both hosts set `ITSAppUsesNonExemptEncryption` to `false`
(`apps/apple/create-project.rb`, `apps/mobile/app.config.ts` and
`apps/macos/macos/UnwiredMail/Info.plist`),
which tells App Store Connect that the build uses no non-exempt encryption, so
uploads skip its export compliance questions. The inventory does not decide
whether an exemption applies, and using only TLS or standard algorithms is not
by itself evidence of one. Whether the shipped cryptography is exempt is an
owner and legal determination
([#1949](https://github.com/unwired-dev/product/issues/1949)). If it is not,
the export compliance documentation goes to App Store Connect, the approved
code is set as `ITSEncryptionExportComplianceCode`, and any territory
declarations the determination names are filed before release.

Release builds generate `ThirdPartyNotices.txt` and its hashed JSON coverage
record inside the app resources before Xcode signs the app. The mobile Expo
plugin appends this step to the JavaScript bundle phase; the Mac project
runs it after Hermes compilation. `scripts/bundle-third-party-notices.sh`
uses that build's source map, Pods and resolved Swift checkouts. It honours
`SOURCEMAP_FILE` and the optional `UNWIRED_SOURCE_PACKAGES` override; otherwise
the script searches `BUILD_DIR` ancestors for the resolved
`SourcePackages/workspace-state.json`. This supports ordinary build products
and Xcode's deeper `ArchiveIntermediates` layout.
The mobile hook preserves a failed Metro/Hermes exit status before generating
notices. Debug builds do not bundle these release resources.

`node scripts/third-party-notices.mjs <bundle.map> <Pods> <SourcePackages> <resources>`
combines installed full texts with the exact-version/revision supplements in
`scripts/third-party-licences/index.json`. Every supplement hash is checked.
Nested vendor text remains distinct from parent coverage. Unknown versions of
known composite libraries and unresolved attribution stay in the JSON's
`unresolved` list. These are coverage observations, not legal clearance.

`archive-inventory` reads the actual packaged text and verifies its hash against
the packaged JSON. `thirdPartyNotices` records its path, hash, component IDs and
unresolved obligations; a partial, malformed or tampered pair fails inventory.
An absent pair is `null`. `reporting` records only the release channel, native
qualification boolean and whether a backend URL is configured, without the URL.
These facts distinguish the native collector gate from reachable JavaScript
reporting. See the [dated engineering record](compliance/archive-review-2026-11-15.md).

Each legacy host writes `<host>-licences.json` from the archive's JavaScript source
map before export; a failed licence inventory refuses the upload. The Xcode
archive only supplies that source map; the Node script reads the packages and
owns the inventory. Run it from
the repository root, where Expo's Metro server root lists bundle sources, with
`node scripts/licence-inventory.mjs <main.jsbundle.map>`. The JSON lists each
third-party npm package with sources in the bundle: name, version, the `license`
its `package.json` declares (`null` when that is missing or not a string) and
the `LICENSE`, `LICENCE`, `COPYING` or `NOTICE` files it ships. Packages without
a declared licence are listed under `undeclared`, and packages without a
nonempty root licence or notice file under `withoutLicenceFile`. Workspace sources are not
listed. The Draft editor page `packages/draft-editor/dist/page.js` embeds a
bundle of its own, whose sources its build lists beside it in
`page.sources.json`; the inventory lists the packages there too. An unreadable
source map, `page.sources.json` or `package.json` fails the command. The
inventory records declarations. It does not decide licence compatibility or
produce the notices the build owes
([#1949](https://github.com/unwired-dev/product/issues/1949)). CI uploads it
with `status.txt`.

Native code gets its own inventory: each host writes
`<host>-native-licences.json` from any installed `Pods` folder and
the Swift packages its build resolved, and a failure refuses the upload. The
archive build only supplies those folders; the Node script reads them and owns
the inventory. Run it on macOS with
`node scripts/native-licence-inventory.mjs <Pods> <SourcePackages>`. Each pod
in the `Manifest.lock` `PODS` section is listed with its version, the licence
CocoaPods acknowledged or a path or Git pod's podspec declares (`null` when
neither does) and whether it has licence text: a nonempty CocoaPods
`FooterText` supplies it, or the pod
is installed from a local `:path:` whose folder, or a parent folder up to the
one with the npm package's `package.json`, holds a `LICENSE`, `LICENCE`,
`COPYING` or `NOTICE` file. Pods from a `:podspec:`, Git or remote source rely
on CocoaPods alone, and a missing `:path:` folder fails the command. Swift packages
declare no licence, so each resolved package lists its identity, location,
version or revision and the `LICENSE`, `LICENCE`, `COPYING` or `NOTICE` files
its checkout ships. `undeclared` lists pods without a declared licence, and
`withoutLicenceText` lists pods without acknowledged licence text and packages
without a licence file. An unreadable lockfile, acknowledgements, podspec or package
state, or a missing checkout, fails the command. Like the npm inventory, it
records declarations only. CI uploads it with `status.txt`.

Each host then writes `<host>-findings.json` from those three inventories and
adds `Findings: <host>; <n> unresolved, <n> owner submissions` to `status.txt`
([#1971](https://github.com/unwired-dev/product/issues/1971)). The archive
build only produces the inventories; the Node script derives the findings from
them and owns the record. Run it with
`node scripts/archive-findings.mjs <inventory.json> <licences.json> <native-licences.json>`;
an unreadable inventory fails the command and refuses the upload. The record
repeats the archive's build identity. Its `findings` list npm packages, pods
and Swift packages without a declared licence (`undeclared-licence`) or licence
text (`missing-licence-text`), each subject prefixed `npm`, `pod` or `swift`.
When packaged notices exist, their unresolved coverage supplies the text findings;
the raw declaration inventories stay unchanged. An absent notice pair adds
`missing-bundled-notices`. It also lists an app without its own privacy manifest
(`missing-app-privacy-manifest`), each manifest that declares tracking,
tracking domains or a data type used for tracking (`tracking-declared`), a missing
`ITSAppUsesNonExemptEncryption` (`missing-encryption-declaration`) and each
Google scope the code names outside the verified authorization
(`unverified-google-scope`).
`googleAuthorization` repeats the recorded
[Google production authorization](google-registration.md#production-authorization):
owner-verified on 2026-10-28 for `openid`, `userinfo.email`, `userinfo.profile`
and `gmail.modify` ([#1977](https://github.com/unwired-dev/product/issues/1977)).
An archive naming those scopes, or fewer, keeps that status and adds no
submission. An added scope also adds a `google-revalidation` submission listing
it. An archive cannot show changed data flows, so those follow the
[revalidation checklist](google-registration.md#remaining-owner-actions) and
never reopen the approval from this record.
`ownerSubmissions` always lists the export compliance determination, with the
code that ships cryptography as evidence; the [App Privacy answers](app-privacy.md),
with the collected data types the manifests declare; and the third-party
licence notices, with the licence inventories. Findings do not refuse a
TestFlight upload; store release gating stays with
[#669](https://github.com/unwired-dev/product/issues/669). The record never
states that the archive is compliant: with no findings, the submissions remain
for the owner and legal review. CI uploads it with `status.txt`.

The notes helper checks processing at most 40 times, 30 seconds apart, and updates or creates
the English notes for that exact platform, version and build number. A processing
or notes failure makes the script fail even if the binary upload succeeded.
After resolving processing or API access, rerun only the helper with the original
metadata and exported API-key variables:

```sh
ruby scripts/testflight-notes.rb ios <marketing-version> <build-number> <commit-sha> <channel>
```

Use `swift` for the Swift client (reporting stays on `testflight`),
`testflight` for regular legacy builds or `qualification` for a
[qualification build](#error-reporting-qualification-build).

The helper uses Ruby's standard OpenSSL and HTTP libraries. It never prints
signed API tokens or response bodies.

Run the credential-free runner and API-contract checks with
`mise exec -- bun run test:distribution`. Runner archive checks
require macOS and substitute build/upload commands; these are not native build
or live App Store Connect evidence.

## Versioned releases

The [Release workflow](../.github/workflows/release.yml) runs on every push to
`main`, tracked in [#725](https://github.com/unwired-dev/product/issues/725).

The plan job runs [`changesets/action`](https://github.com/changesets/action)
with two repository scripts, then creates the GitHub Release with a third:

```text
push to main
  pending changesets?
    yes -> scripts/release-version.sh runs `changeset version`; the action
           force-updates `changeset-release/main` and opens or updates the
           "Version packages" pull request
    no  -> scripts/release-tag.sh: merged version PR with an untagged version?
           yes -> the action pushes tag vX.Y.Z; scripts/release-github.sh
                  creates its GitHub Release from the Apple changelog, then
                  both hosts upload to TestFlight
           no  -> stop
```

The Release body is the version's section of `apps/apple/CHANGELOG.md`.
GitHub refuses a body over 125,000 characters, so a longer section (counted in
bytes) is replaced by a link to that changelog at the tag, and the
release still uploads in the same run.

Merging the version pull request is the release decision. The private
`@private-email/apple` workspace in `apps/apple` owns the version and release
notes. It forms a fixed Changesets group with the legacy hosts while they
remain. Version planning includes legacy changeset descriptions once in the
Apple changelog. Both scripts refuse mismatched versions. Private packages are versioned but not published or
tagged individually. App Store review submission stays manual in App Store Connect.
If pending changesets advance only backend packages, the version PR also
advances both hosts by a patch, so merging it still selects a new TestFlight
version. Changesets with empty headers alone do not open a version PR; they
ride along with the next non-empty changeset. The workflow removes them from
its checkout before the action runs, so one merged while a version PR is open
cannot block that PR's release.

The workflow uses the `GH_TOKEN` secret of the `main-token` environment, a
fine-grained personal access token with contents and pull-request write access
to this repository. The default workflow token would not start CI on the version
pull request. The environment's deployment branch policy admits only `main`, so
a workflow pushed to another branch cannot read the token. Keep the token out of
repository secrets, which every same-repository branch can read.

The action commits through the GitHub API, so version commits are signed and
attributed to the token owner. Version planning refuses a pushed commit that is
no longer current `main`, before changing versions or updating the version PR;
run the Release workflow for current `main` instead. Current runs rewrite the
version branch from the pushed commit, including unchanged reruns. Release runs
queue instead of replacing pending runs. The personal token is available only
to the action and Release steps; checkout and dependency installation use the
read-only workflow token. Those steps run the release scripts and
`changeset version` from the pushed commit, so code merged to `main` is trusted
with the token's contents and pull-request write access. Limiting the secret to
two steps does not isolate that code.

If an upload fails after the tag exists, rerun the failed TestFlight job of that
Release run, or dispatch the TestFlight workflow for the tag. Rerunning the plan
job finds the tag at the merge commit and stops without uploading; it refuses a
tag that points to another commit. If the tag exists but its GitHub Release does
not, the plan job failed before either upload: create the Release with
`gh release create vX.Y.Z --verify-tag`, then dispatch the TestFlight workflow
for the tag with `platform=both` and `client=legacy`.

```sh
gh workflow run testflight.yml -f platform=macos -f client=legacy -f ref=vX.Y.Z
```

Name `client=legacy` in that dispatch: releases upload the legacy hosts, while a
dispatch defaults to Swift.

## One-time setup

1. App Store Connect has an app for `dev.unwired.mail` with the iOS and macOS
   platforms, and an internal testing group with automatic distribution.
2. Create a team API key with the **Admin** role under Users and Access →
   Integrations. Cloud-managed distribution signing rejects keys with a lower
   role: the export fails with "Cloud signing permission error".
3. Store the credentials in the `testflight` GitHub environment:

   ```sh
   gh secret set ASC_KEY_ID --env testflight --body '<key ID>'
   gh secret set ASC_ISSUER_ID --env testflight --body '<issuer ID>'
   gh secret set ASC_PRIVATE_KEY --env testflight < AuthKey_<key ID>.p8
   gh variable set APPLE_DEVELOPMENT_TEAM --env testflight --body '<team ID>'
   # Run once; keep this same private key across certificate renewals.
   openssl genrsa 2048 | gh secret set TESTFLIGHT_SIGNING_KEY --env testflight
   ```

   Do not rerun key generation during ordinary releases. Replacing the secret
   changes the signing identity; the next run creates its certificate. If the
   private key is compromised, revoke its certificate in Apple Developer and
   replace this secret. Never put it in workflow artifacts or the repository.

   The workflow also reads the repository secrets `CONVEX_URL` and
   `GMAIL_OAUTH_CLIENT_ID` as the hosts' public backend configuration, and the
   required `GMAIL_PUBSUB_TOPIC` for [push wakes](gmail-inbox.md#push-wake-routes).

4. The Convex deployment accepts the hosts: `APPLE_BUNDLE_ID` is
   `dev.unwired.mail` and `GOOGLE_PRODUCT_CLIENT_IDS` includes the native
   client. See [Apple](apple-registration.md#configure-the-hosts) and
   [Google](google-registration.md#configure-the-hosts) host configuration.

## Deferred release evidence

[CI run 38431867551](https://github.com/unwired-dev/product/actions/runs/38431867551)
successfully uploaded both hosts after revoking stale development certificates.
That run used the previous certificate-per-run setup. Reuse, automatic renewal,
API failures, identity preparation and keychain cleanup have credential-free local
contracts. [Run 38550446299](https://github.com/unwired-dev/product/actions/runs/38550446299)
issued a matching Apple development certificate, but both hosts failed during
native signing setup before archiving. [Run 38552085152](https://github.com/unwired-dev/product/actions/runs/38552085152)
reused the same certificate on both hosts and isolated the failure to PKCS#12
import. The wrapper now imports the key and certificate directly. A native CI
preflight uses a synthetic self-signed identity to verify import and cleanup
before production credentials are supplied; it expects Apple's trust check to
reject that fixture.

Protected runs have since used the direct import. Checked on 2026-10-26, all five
successful runs from
[39909124832](https://github.com/unwired-dev/product/actions/runs/39909124832)
through [40278619432](https://github.com/unwired-dev/product/actions/runs/40278619432)
(one cancelled dispatch between them) logged the same `Prepared TestFlight identity` on both hosts,
`DE349E7E4B72423A15ACBFF06CBE7A7B4195BD3C`. That is Apple development certificate
`92FCKGDJ45`, which expires on 2027-10-14. Apple Developer lists no development
certificate created through the API after it. App Store Connect had processed the iOS and macOS
builds `202610260616` from run 40278619432. Both were valid, required OS 27.0,
were in internal beta testing and carried the source commit in their
**What to Test** notes. That run's status artifacts each held only
`status.txt`, which reported a production-bundle, backend and native
test-boundary inspection, an upload, a notes update and exit status 0.

Scheduled [run 40068072948](https://github.com/unwired-dev/product/actions/runs/40068072948)
deployed the backend from `5ab122843` but built `98b299120`, because `main` moved
while the run was queued. Builds now check out the triggering commit. The next
protected run from `main` without a `ref` input must show one commit in the
Convex deploy, the upload checkout, `UnwiredCommit` and the What to Test notes.

Uploads now check the archive signing certificate automatically (#1450). The
next protected run must show a `Signed:` line for each host in `status.txt`, with
the fingerprint its log printed as `Prepared TestFlight identity`.
Renewal, keychain cleanup after an interrupted upload, and installation from
TestFlight on an iPhone and a Mac remain deferred. They are required before
claiming the qualified beta in #628.

### Protected signing validation

Run these checks with the protected `testflight` environment and a runner with
Xcode 27. Local contracts substitute Apple HTTP and `security`; they do not prove
Xcode selects the imported identity or that Apple accepts the CSR.

1. Record the team's development certificate IDs and public SHA-1 fingerprints
   in Apple Developer. Dispatch both hosts, then dispatch both again after the
   first run finishes. Both hosts in both runs must log the same `Prepared
   TestFlight identity` fingerprint, and the second run must create no additional
   development certificate.
2. Download each host's status artifact. Its `status.txt` must contain
   `Signed: <host>; prepared identity <fingerprint>` with the fingerprint that
   host logged as `Prepared TestFlight identity`. The upload checks the
   development-signed archive, not the distribution-signed export, and raw
   signing logs remain on the runner.
3. At the next natural renewal, confirm a new matching certificate is issued
   and reused by the following run, without changing the stored key or deleting
   another certificate. Missing or revoked identity renewal needs an isolated
   test team or a deliberately retired CI identity; never revoke an active
   personal or CI identity merely to exercise this check. Quota refusal must fail
   preparation without deleting any certificate.
4. After success and an interrupted upload, confirm the runner's original
   keychain search list is restored and no `testflight-signing.*` keychain or
   loose signing key remains in `RUNNER_TEMP`. Download status artifacts and
   confirm they contain only the documented status files. Check both processed
   builds and TestFlight notes, then install on iPhone and Mac.

Keep the run links, public fingerprints and cleanup results with the release
evidence. These checks remain deferred until recorded.
