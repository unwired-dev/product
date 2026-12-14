# Deterministic Mock Mail Sessions

Setup, coding rules, validation and observable requirements remain in this file.
Architecture notes live in the separate [architecture companion](architecture/mock-mail-sessions.md).

[#595](https://github.com/unwired-dev/product/issues/595) provides test-only
synthetic identity, mail and assistance providers and external native runners.
Both hosts run the existing application runtime, views and native AES-GCM Inbox
store for the open, mark-read and relaunch journey. Opening a message leaves it
unread; marking it read commits storage; relaunch restores the committed state.
Selection is not persisted.

## Boundaries and scenarios

A Mock Mail Session accepts only a fixed scenario name. It cannot accept
credentials, mailbox addresses, Product Account IDs, URLs, network clients or
provider adapters. Its identity is a literal synthetic identity with an invalid
email domain. No provider contacts Gmail, Convex, a sign-in service or
an assistance service, and mock scenario builds refuse every remote image fetch. There is no token or backend-authority representation.

The factory offers `open-read-relaunch`, `identity-unavailable`,
`mail-unavailable`, `assistance-unavailable` and `assistance-disabled`. Its
[Mail Assistance Enablement](message-summaries.md#mail-assistance-enablement)
reports the synthetic account's Default Profile as enabled, except in
`assistance-disabled`. Native builds of the preview Inbox have no Product Account
and always offer assistance. Identity and mail failures use
the real application's unavailable-state path; assistance failure leaves mail
available. The assistance provider follows the native
[message summary](message-summaries.md#native-binding) contract: it reports the
model as available and returns a fixed synthetic summary, and the
[Draft rewrite and reply](draft-assistance.md#native-binding) fixed synthetic texts,
or, in `assistance-unavailable`, reports the model as not ready. Its translation
provider follows the [translation](message-translation.md#native-binding) contract:
it lists two synthetic target languages and returns a fixed synthetic translation,
or, in `assistance-unavailable`, reports the language as not installed. The
rendered reader tests use them for the summary and translation journeys. Identity currently has provider-contract
coverage, not a sign-in UI journey. Later feature slices extend these contracts
when their application paths exist. Native builds for every selected mock scenario
compile a synthetic assistance answer with the same fixed summary, rewrite,
reply, translation and language list instead of running Apple's model or Translation,
except the assistance qualification build below. The open, mark-read and relaunch journey also explicitly
summarizes a message through this synthetic native binding.

Native builds can select `open-read-relaunch` or `mail-unavailable` using
`UNWIRED_MOCK_SCENARIO`. Unselected bundles exclude all mock-provider code;
source-map checks enforce that boundary and reject backend sources. Unknown
scenario names fail the build. Native XCTest accepts `open-read-relaunch` and the registration scenarios
described in [Google registration](google-registration.md#deterministic-evidence),
[Apple registration](apple-registration.md#deterministic-evidence),
[linked sign-in](linked-sign-in.md#deterministic-evidence),
[sign-out and deletion](account-removal.md#deterministic-evidence), the
[Tiptap Draft editor evaluation](draft-editor-evaluation.md), the
[Thread view](catch-up.md#thread-view), the
[Mac performance journey](native-journeys.md#mac-performance-journey) and the
[Mac keyboard and accessibility journey](native-journeys.md#mac-keyboard-and-accessibility-journey).
The registration journeys use the real native vault, Keychain and encrypted Inbox store.
At each provider and backend seam, the vault asks a relay compiled only into the
selected registration build (`native/private-inbox/synthetic/`). The synthetic Effect
layers in `packages/mail-core/src/testing/synthetic-*.ts`, bundled only for that
build, answer as Google, Apple, Microsoft and Convex would.
The synthetic Google layer also answers the [Gmail Inbox](gmail-inbox.md#deterministic-evidence)'s
requests from a synthetic mailbox of three Inbox messages over two list pages, one
label with an archived message, and a trashed message, listing each view as Gmail
does, each with a synthetic HTML or plain-text body for the reader, applying label
changes for the rest of the launch. Journeys that confirm setup with a connected
mailbox open that synchronized Inbox, open a message, star, archive and undo,
relaunch from its encrypted cache and return to the account page. On the Mac the
journey first types a letter into the opened HTML message, which the page leaves
unhandled, and checks the app keeps running ([#1217](https://github.com/unwired-dev/product/issues/1217)). The shared
registration journey's two relaunches, during setup and with a connected mailbox,
also fail if Welcome shows before the saved account's page. A synthetic
Microsoft mailbox answers the [Microsoft mail](microsoft-mail.md) Graph requests
with one message, its folders and search, applying read-state changes and moves
for the rest of the launch; `registration-apple` connects it before adding Gmail
and holds the journey's Work report send for a minute, so the message is still in
Work's Outbox when the Primary Profile is checked
([#1912](https://github.com/unwired-dev/product/issues/1912)).
In `registration-performance` the synthetic Convex refuses the second Color save of a
connection's display record once, and the second save of an order once, for the Mac
and the iPhone and iPad connection colors journeys
([#3802](https://github.com/unwired-dev/product/issues/3802),
[#3891](https://github.com/unwired-dev/product/issues/3891),
[#3997](https://github.com/unwired-dev/product/issues/3997)).
Its synthetic [Private Sync](private-product-sync.md#deterministic-evidence)
backend keeps the run's encrypted records in the same Keychain service, so new
accounts present a Recovery Key and relaunches keep their keys. Like Convex, it
admits only the device that created an account's keys; any other device waits as a
Pending Device without Gmail authorization until it is admitted. In
`registration-enrollment`, a synthetic trusted device, listed as an iPad, already
holds the account keys, an encrypted mailbox and its own activity report, which
native code sealed with those keys. It approves the app's request with the code the
relay reads from that Keychain, standing in for a person typing it on another
device. It seals the approval in TypeScript with pure JavaScript HPKE
(`@noble/*`, bundled only into Mock Mail Session builds), which the native
vault opens with CryptoKit.
In `registration-recovery`, the same synthetic device is lost and never approves.
The journey types the account's fixed synthetic Recovery Key instead, which the
backend checks against the account's Recovery Key verifier. Its recovery envelope,
verifier and encrypted mailbox are fixed values that native code sealed for that key.
In `registration-revocation`, the new account also has a synthetic iPad with its
own encryption key. The journey prepares removing it, cancels, prepares again,
confirms the replacement Recovery Key's last four characters, and relaunches
without it. The synthetic backend activates the removal only against the account's
current key epoch, with an envelope for this device alone. In `registration-revoked`, another device removes this one after its first
sign-in. The relaunch purges the account. Signing in again mints a new device
identifier, which waits for approval as a Pending Device, and the journey signs
out of that gate.

The rendered mobile and Mac registration journeys run the real registration flow over
the same scenarios as presets of the synthetic native vault
(`packages/mail-core/src/testing/registration-scenarios.ts`). Its controls add a second
removable device and lose this installation's encryption key. They cover successive
removals, the ready presentation after native adoption, renewed Pending Device
enrollment and recovery only with the latest confirmed key. The two-Profile session,
`createTwoProfileRegistration`, connects alex@example.invalid in the Default
Profile and other@example.invalid in a published Work Profile, for the Profile
Switcher journeys. Native builds cannot select it yet. The native registration
journey opens the Profile Menu and creates a **Work** Mail Profile. In Settings › Mail
Profiles it checks that the Primary Profile's Color and Icon are read-only, chooses
Blue and Airplane for Work from their menus, audits the page, and samples Work's blue
monogram there, in the Profile Menu and in the switcher
([#1800](https://github.com/unwired-dev/product/issues/1800)). The page's audit
permits no unlocated text in Light or Dark
([#1825](https://github.com/unwired-dev/product/issues/1825)). On iPhone it
then opens Settings from the Mailboxes header's Account, returns with the list's Back
to Mailboxes, and closes a New Message started there back to Mailboxes. Creating
and switching after relaunch remain deferred under [#1188](https://github.com/unwired-dev/product/issues/1188)
because Profile writes need this launch's verified Product Sign-In. A relay test
covers the synthetic Convex Profile fence and atomic Profile writes for an account
whose devices all run this build. These controls exist only
in the shared test fixture; hosted native tests separately prove multi-epoch
cryptographic catch-up and reenrollment on the same Keychain installation.

In `registration-removal`, the Mac journey first narrows its window to the 760pt
minimum and checks that Sign In's Google action stays inside it. The journey saves and
confirms its Recovery Key, then
signs out and relaunches with nothing kept.
Signing in again leads to an approval request. It then deletes the account, but
the deletion's reply is lost. After relaunch, **Confirm account deletion** retries
it and reports the account deleted. A further relaunch finds signing in refused
as deleted.
In `registration-draft-editor`, the journey signs in like Google registration, then
types a new Draft into the Tiptap evaluation editor, rotates or resizes it, closes it
and reopens it after relaunch. It is the only registration scenario whose
JavaScript differs from production: its bundles substitute the packaged editor page.
In `registration-thread`, the synthetic Gmail mailbox also lists one Thread of six
plain-text messages from Crew 1 to Crew 6, each body taller than a screen, and a
field guide whose HTML body is taller than a screen. The journey signs in like
Google registration, recovers a force-quit New Message
([composer recovery journey](native-journeys.md#iphone-and-ipad-composer-recovery-journey)),
then cold-opens the Thread view at Crew 3 through its
`unwired-mail://thread/<id>?mailbox=<connection>` deep link. It checks that the
opened message starts in the upper half of the screen, then drags into its text
while Crew 4's body reply is held. Releasing that reply must retain the visible
text position. It also checks that Crew 6's body unmounts once it lies more than a
screen away, and that scrolling back to Crew 6 mounts it again. On iPhone, the
cold-opened Thread's Back then shows the Inbox, which opens Crew 6, then the field
guide, in the reader. After scrolling into each body, a leading-edge swipe released
early keeps the reading position, and a completed one returns to the Inbox.
Reopened, each reader's scroll view reaches the window's bottom edge, its Reply ends
38pt above it and New Message 40pt (48pt and 44pt buttons in 52pt glass, 2pt above
the 34pt safe area), and the body's end scrolls clear of them. In
Settings, a swipe from Account & Devices returns to the list of destinations, and
another to Mailboxes. Open Inbox from Account & Devices then shows the Inbox with
the Thread's row, and Account reopens Settings on its list of destinations. On
iPad, which the journey starts in Portrait, Mailboxes stays hidden beside the 391pt
list; the flat Thread scrolls to Crew 5, the list opens Crew 6 under the reader's
toolbar, Reply All docks a 442×720pt reply beneath it (#2411), a search for
"Trail" shows Crew 6 directly under Top Results, above the date divider, in Portrait
and Landscape (#2372), and Show Sidebar leads to Settings, each captured for
the iPad frames (#2361). Rotating to Landscape and back keeps Crew 5 on
screen in the Thread, and keeps Crew 6 selected in the list with its reader
scrolled to note 20. Landscape shows Mailboxes beside the list; back in Portrait
each returns to its place and Mailboxes hides. A reply typed
before each rotation continues after it, its text and focus kept, and back in
Portrait the list returns to the window's edge (#2414). CI does not run this
scenario; it is local native
evidence.
In `registration-performance`, the synthetic Gmail and Microsoft mailboxes each
also list 125 older Inbox Threads of one message, Gmail update 001 to 125 and
Outlook update 001 to 125, each with its own body. Every other Gmail body is HTML.
Its Gmail mail server search for `zzqx` answers after 30 seconds, so the German
strings journeys capture Searching.
The Mac [performance journey](native-journeys.md#mac-performance-journey)
connects both mailboxes and times its interactions over them; the Mac
[keyboard and accessibility journey](native-journeys.md#mac-keyboard-and-accessibility-journey)
drives them by keyboard. The Expo native journey connects the Microsoft mailbox and
[drives it by hardware keyboard](native-journeys.md#iphone-and-ipad-keyboard-and-accessibility-journey)
on iPhone and iPad. CI runs none of them.
Every `registration-` session connects any IMAP and SMTP login to a synthetic server.
It lists INBOX with Sam Rivera's Welcome to IMAP, Sent Messages, the only folder it marks
(`\Sent`), Bulk Mail with Unwanted offer and Deleted Messages with Old receipt. It accepts
changes and submissions and discards them. The password `unreachable` connects, then
the server cannot be reached; `expired` connects, then the server refuses it. The
[Mac IMAP Spam and Trash folder journey](native-journeys.md#mac-imap-spam-and-trash-folder-journey)
connects it in `registration-performance`, and the
[iPhone and iPad journey](native-journeys.md#iphone-and-ipad-imap-spam-and-trash-folder-journey)
in `registration-imap-folders`, whose INBOX also lists Morgan Lee's Conference recording,
larger than a message read allows, so it opens without its body
([#2942](https://github.com/unwired-dev/product/issues/2942)).
In `registration-forward`, that INBOX also lists Jordan Park's Site photo, with a
48×48 `site.png` attached, for Download, **Open** and Forward over IMAP
([#2815](https://github.com/unwired-dev/product/issues/2815)).
In `registration-unsubscribe`, the synthetic Gmail Inbox also lists three newsletters,
from Trail Notes, Market Weekly and City Bulletin, each with a one-click
[unsubscribe offer](unsubscribe.md), received a day before the session started, so
each banner [counts](unsubscribe.md#counting-the-lists-messages) one message
([#3555](https://github.com/unwired-dev/product/issues/3555)). Its synthetic Microsoft Inbox
lists Field Notes' newsletter the same way, so a Microsoft mailbox connected by hand
shows the count too ([#3581](https://github.com/unwired-dev/product/issues/3581)).
That newsletter carries the Outlook categories Newsletters and Reading, which its row
shows before the preview unless the Mac's Preview lines setting is None
([#3608](https://github.com/unwired-dev/product/issues/3608)).
Every mock build's one-click request answers
with the last segment of its URL (`sent`, `failed` or `uncertain`), and `failed`
for any other URL, without reaching a server.
In `registration-forward`, the synthetic Gmail Inbox also lists Priya Natarajan's
Q4 budget, whose 3.1 MB `budget.csv` attachment Gmail serves over 30 seconds, reporting its
progress each second, so a [forward](drafts.md#replies-and-forwards) of it opens while the
file is still downloading
([#3119](https://github.com/unwired-dev/product/issues/3119),
[#3181](https://github.com/unwired-dev/product/issues/3181)).
In `registration-sync-status`, the synthetic Gmail mailbox downloads its history
slowly: Gmail reports the mailbox's message count, lists two messages, then holds
the next page for two minutes and fails it once with a server error before listing
the rest. The Expo native journey signs in like Google registration and audits the
Inbox's [Sync Status Capsule](gmail-inbox.md#sync-status-capsule) while it shows
progress, then after the failure, when it asks for attention. After the first audit,
whose Dynamic Type check changes the text size and returns it, the iPhone Command
Palette hint's **Dismiss** must still be on screen
([#3263](https://github.com/unwired-dev/product/issues/3263)). Try Again downloads
the rest and hides the capsule. CI does not run this scenario; it is local native
evidence for iPhone and iPad in Light and Dark (`UNWIRED_APPEARANCE`).
In `registration-invitation`, the synthetic Gmail mailbox also lists Lena Fischer's
[meeting invitation](invitation-responses.md) to the mailbox's own address, its
newest Inbox message. The Expo native journey signs in like Google registration,
opens it, and checks that its card offers **Accept**, **Maybe** and **Decline**.
**Accept** then shows **Accepted** with Gmail's confirmation, and **Decline** then
shows **Declined**; the journey keeps a capture of each. Below it, Lena Fischer's
other invitations show an invitation for another address, a cancelled meeting, a
weekly series, one meeting of that series, an update that names one meeting but
carries the whole series, and a daily series Unwired can't read; the journey opens
each, checks its status and whether it offers **Accept**, and keeps a capture of
each card. Last, the Q4 roadmap review's revision at a new time names the declined
answer; the journey captures it, accepts it, captures the original as an older
version and follows **Show Latest** back to the revision. Synthetic Gmail fails
each response to the supplier walkthrough in turn: as offline, refused, with
delivery unknown and, after **Respond Again**, needing a sign-in; its Sent search
waits five seconds and finds nothing, so **Check Again** shows that it is checking.
The journey captures each of these states. The synthetic Microsoft mailbox's message is then Jordan Lee's meeting request
to its address, read from its MIME, for a Microsoft mailbox connected by hand
([#2703](https://github.com/unwired-dev/product/issues/2703)). The Mac journey
([#1915](https://github.com/unwired-dev/product/issues/1915)) signs in the same way
and, relaunched in Dark, opens the Q4 roadmap review, checks its three buttons and
captures the card, then accepts and declines it, capturing each confirmed answer.
Relaunched in Light, it captures the kept **Declined** answer, accepts again and
declines once more. In each appearance it then opens Lena Fischer's other invitations
and captures each card ([#1921](https://github.com/unwired-dev/product/issues/1921)).
In Light it last captures the revision, which names the declined answer, accepts it, captures the
original as an older version, follows **Show Latest**, and captures each supplier
walkthrough failure. CI
does not run this scenario; it is local native evidence for the Mac, iPhone and iPad
in Light and Dark.
The `assistance-qualification` build reuses the `open-read-relaunch` mailbox, but
compiles Apple's model and Translation into its native binding and runs the
[assistance qualification](assistance-qualification.md) corpus at launch. It has no
native journey; its evidence is the corpus run's JSON lines.

The native runners reject builds without a supported test marker. Selection is never
an app route, URL scheme, runtime setting, control server or reset operation.

## Mobile entry point

Use the pinned root toolchain and the native prerequisites in
[Expo setup](expo-client.md#install-and-run). Set the selection when generating
native projects; it is retained as an Xcode build setting for packaged bundles.
Use task-owned DerivedData and at least 6 GiB free space:

```sh
UNWIRED_MOCK_SCENARIO=open-read-relaunch \
mise exec -- pnpm --filter @private-email/mobile native:build
mise exec -- pnpm --filter @private-email/mobile test:native \
  "$PWD/artifacts/expo-bootstrap/DerivedData/Build/Products/Release-iphonesimulator/UnwiredMail.app"
```

`native:build` runs `native:generate --no-install`, retries `pod install` up to
three times, holds the per-user native build lock outside CI, reuses the
generated workspace and `Pods/` when native inputs are unchanged
(`UNWIRED_FORCE_REGENERATE=1` forces regeneration), and prints `Built app: <path>`.
Pass `UNWIRED_APPEARANCE=light,dark` (or `both`) to `test:native` to run both
appearances on one settled simulator with a fresh disposable bundle ID per
appearance so iOS Keychain state never carries across appearances.

The runner copies the marked app, assigns a random `dev.unwired.mock.<run>`
bundle identifier and ad-hoc signs the copy. The original app is unchanged.
It creates fresh iPhone and iPad 27 simulators with independent containers and
Keychains. A new invocation is a reset and replay using another namespace and
fresh devices. Relaunch within the journey preserves its encrypted store.

## Native Mac entry point

Build the `Testing` configuration; Release excludes the lifecycle probe and
mock marker. Follow [Mac setup](macos-client.md#build-and-run):

```sh
UNWIRED_MOCK_SCENARIO=open-read-relaunch \
mise exec -- pnpm --filter @private-email/macos native:build Testing
UNWIRED_SIGNING_IDENTITY='Apple Development' \
UNWIRED_MOCK_PROFILE='/absolute/path/to/mock-only.provisionprofile' \
mise exec -- pnpm --filter @private-email/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app"
```

The runner requires a Mac development profile covering `dev.unwired.mock.*`
or the profile's wildcard identifier. The application and Keychain identifiers
use the profile's App ID prefix, which may differ from its team ID. The runner
does not create portal resources or request provisioning updates. The disposable app and external cleanup helper
use an application identifier and Keychain access group for that exact random
run ID. They never inherit the original app's Keychain access groups. Both run in
the App Sandbox, as signed hosts do. The session's only extra entitlement is
write access to its own evidence directory, where the runner creates
`lifecycle.jsonl` for it. An ad-hoc
Mac app cannot access the Data Protection Keychain and is insufficient evidence.
If this profile is unavailable, native Mac E2E remains deferred before release;
compilation, bundles, deterministic application tests and runner contracts still
run. Signing credentials are build prerequisites, never synthetic provider inputs.

The journey also preserves existing multi-window, last-window-close, reopen and
Quit coverage. The original desktop app and its data remain untouched.

A disposable identity has never decided Apple Contacts access, so the first
character a Mac journey types into a recipient field raises the system's Contacts
prompt. The journey declines it, keeping Recipient Suggestions synthetic and
leaving no prompt on screen ([#2198](https://github.com/unwired-dev/product/issues/2198)).

## Ownership, evidence and cleanup

Each invocation records `ownership.json` before copying the app. It records the
scenario, host, exact generated app path and bundle identifier, with no credentials
or message content. Mobile also records owned simulator UDIDs in `devices.txt`.
`result.json` records the exit code. XCTest logs and xcresults contain the
visible journey. Mobile includes screenshot attachments; Mac includes lifecycle
attachments. Results live under
`artifacts/expo-bootstrap/native-*` or `artifacts/macos-inbox/journey.*`.

Exit, failure and interrupt traps delete only run-owned app copies, probes and
simulators. The Mac helper requires the recovery argument to match its own
bundle identity before touching another process or storage. It terminates only
that generated identity,
deletes every item in its exact database and registration Keychain services, including
Private Sync keys and synthetic records, and removes its Application Support
directory. The runner then removes that identity's sandbox container. Cleanup failure fails the run. If Mac cleanup fails, the signed cleanup helper
is retained with the ownership record for retry. Evidence remains for diagnosis.
No system can guarantee trap execution after SIGKILL or power loss; retained
ownership records identify resources for explicit recovery. Never use global
simulator deletion or shared mailbox reset.

Zero selected tests is failure. Mobile retries recognized Simulator infrastructure
failures or zero-test success once on a fresh owned device. Assertion failures
never receive an infrastructure retry. Mac fails immediately on XCTest failure
or missing journey results.

## Verification and limits

```sh
mise exec -- pnpm test:native-runner
mise exec -- pnpm exec turbo run lint format check-types test --filter=// \
  --filter=@private-email/mobile... --filter=@private-email/macos...
```

CI runs synthetic provider/application tests and both native runner contracts
on Linux. Tool stubs prove orchestration, ownership, failure handling and cleanup;
they are not native execution. The existing Expo native CI jobs build the
selected synthetic scenario and exercise real storage on iPhone and iPad 27.
Mac execution requires the profile and a logged-in macOS 27 desktop with UI-test
permission, so it is not added to an unsigned hosted runner.

Run normal and selected exports with their matching `verify:bundle` commands.
[Private Inbox storage integration](private-inbox-storage.md#verification)
separately qualifies CryptoKit and Keychain. Native mock journeys do not qualify
real Gmail authorization or transport, assistance engines, delivery (synthetic Gmail
accepts every send), physical-device
lock behavior or approval between two real devices. Keep that evidence distinct under
[ADR 0060](adr/testing.md#adr-0060-pair-mocked-mail-journeys-with-real-integration-evidence).
No legacy tests are retired by this slice. See the
[qualification record](qualification/expo-react-native-client.md) for available
and deferred execution.
