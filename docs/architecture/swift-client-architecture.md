# Swift client architecture

**[Port approved](../adr/platform.md#adr-0081-port-the-apple-clients-to-one-swift-engine) · 15 December 2026.**
One shared Swift engine owns mail on iPhone, iPad and Mac.
Two application targets own platform behavior. A window
can ask the engine to send a message; closing the window cannot cancel delivery
or cause another window to send it again.

The [pilot build](#build-the-pilot) implements the target graph and entry
points. The [mailbox adapter](#pilot-mailbox-access) implements the first vault
operations and the [Inbox worker](#pilot-inbox-worker) uses them for Gmail, [Microsoft mail](#microsoft-mail) and [IMAP](#imap-and-smtp) synchronization and durable actions.
The [session coordinator](#product-sign-in-and-removal) runs registration and
account removal. The [message reader](#bounded-message-reads) shares MIME and resource policy.
The remaining runtime contracts and feature folders are proposals. The
[migration specification](native-apple-client.md) owns scope, approvals,
dependency selection, estimates and cutover. Use the maintained clients and
tests at the [approved pilot baseline](https://github.com/unwired-dev/product/issues/4267#issuecomment-7694298598).
This is not an ADR or a change to the [launch requirements](../product/power-user-launch.md).

## System overview

```text
 iPhone and iPad                    Mac
 SwiftUI + UIKit                    SwiftUI + AppKit
 scenes, split view, keyboard       windows, menus, responder chain
            │                            │
            └─────────────┬──────────────┘
                          ▼
                MailPresentation
          commands ↓             ↑ snapshots
                   MailEngine ────────────────► MailContent
          operations ↓           ↑ results      pure transformations
                   AppleAdapters ─────────────► Apple system services
                          ▼
                    PrivateInbox
            ┌─────────────┼────────────────┐
            ▼             ▼                ▼
     Keychain and     Mail providers    Convex
     encrypted files  Gmail, Graph,     account, sealed sync,
                      IMAP/SMTP         claims, push relay
```

This is the **runtime call path**, not the import graph. The engine calls
capabilities declared in `MailDomain`. The app supplies their implementations.
System events also enter the engine directly through the application lifecycle;
they do not need a mounted view. HTML mail and the optional bundled editor run
in separate WebKit views outside the engine. Neither can call a provider.

## Build the pilot

The [client package](../../native/mail-client/Package.swift) has five production
library targets and one test-support target. Among library targets only `AppleAdapters` depends on the
existing [PrivateInbox package](../../native/private-inbox/Package.swift).
The [message editor package](../../native/message-editor/Package.swift) depends on no other package, so
it builds and runs its tests without the rest of the client. `MessageDocument` holds the document types
and editing rules, without UIKit or AppKit, and `MessageEditor` holds the text view. The editor reads and
changes its document through `DocumentEditorHost`, which the composer implements in
[ComposerDocument](../../native/mail-client/Sources/MailPresentation/ComposerDocument.swift).
The ordinary app builds have no admitted account. They have separate pilot identifiers
(`dev.unwired.pilot.mobile` and `dev.unwired.pilot.mac`), no production service
configuration and no credentials, push or shared Keychain entitlements.
The maintained clients remain the path for versioned releases. The separate
[Swift TestFlight projects](../testflight.md#swift-builds-for-internal-testing)
use the production identity for internal testing and are the default TestFlight
upload.

Use Xcode 27 and the repository Ruby with the same `xcodeproj` gem (1.28.1)
as the maintained hosts. Run from the repository root. Regenerate after
adding app sources or updating the vault's dependency pins. The generator
copies the vault's lockfile into both build roots. The apps need neither Pods
nor Metro. The package tests also run the maintained engine with Node 24, so
install the [workspace dependencies](../../README.md#local-development) first.

```sh
mise exec -- ruby apps/apple/create-project.rb
mise exec -- ruby apps/apple/check-graph.rb
zsh scripts/with-native-build-lock.zsh swift test --package-path native/message-editor
zsh scripts/with-native-build-lock.zsh swift test --package-path native/mail-client --force-resolved-versions \
  --experimental-maximum-parallelization-width 12
zsh scripts/with-native-build-lock.zsh zsh scripts/build-ios-package-tests.zsh
zsh scripts/with-native-build-lock.zsh ruby apps/apple/check-archives.rb

for scheme in UnwiredMobile UnwiredMac; do
  destination='generic/platform=iOS Simulator'
  if [ "$scheme" = UnwiredMac ]; then destination='platform=macOS'; fi
  zsh scripts/with-native-build-lock.zsh xcodebuild \
    -project apps/apple/UnwiredMail.xcodeproj -scheme "$scheme" \
    -configuration Release -destination "$destination" \
    -derivedDataPath "$PWD/apps/apple/DerivedData" \
    -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO build || exit 1
done
```

The [graph check](../../apps/apple/check-graph.rb) compares the SwiftPM
manifests, generated app memberships and link phases with the
[allowed imports](../../apps/apple/imports.json). The macOS package test
asks the Swift compiler for direct imports in Debug and Release for macOS,
iOS devices and the iOS Simulator, defining `SWIFT_PACKAGE` for library sources.
The [archive check](../../apps/apple/check-archives.rb) builds unsigned Release
archives for iOS devices and Mac and scans each app's paths and bytes for the
scenario module, test bundles and Archive fixture. The ordinary project leaves
out code inside `#if REGISTRATION` and `#if PILOT_TESTING`, so the
[variant check](../../apps/apple/check-variants.rb) also compiles both apps with
`--registration` in Release and with `--testing --mobile-fixtures=inbox` in Debug,
unsigned and without running them. These checks run in the Native workflow.
`mise run verify` leaves only the variant check to CI. Signed storage, distribution signing and device measurements
remain separate qualification steps.

```text
apps/apple/
  UnwiredMail.xcodeproj                    generated, ignored
  Shared/                                  bootstrap sources in both app targets
  iOS/                                     UnwiredMobile: iPhone and iPad
  macOS/                                   UnwiredMac: Mac
native/mail-client/
  Package.swift
  Sources/
    MailDomain/                            identities, contracts and values
    MailContent/                           safe message conversion
    MailEngine/                            workflows and durable state transitions
    AppleAdapters/                         implementations of platform capabilities
    MailPresentation/                      shared screen models and SwiftUI views
    MailScenarios/                         testing configurations only
  Tests/                                   integration and contract suites
native/message-editor/
  Sources/
    MessageDocument/                       document types, validation and editing rules
    MessageEditor/                         the text view for iPhone, iPad and Mac
  Tests/MessageEditorTests/                document and editor suites
native/private-inbox/                      existing package; extend in place
  Sources/PrivateInbox/                    privileged operations
  Tests/PrivateInboxTests/                 storage, protocol and custody evidence
```

### Product Sign-In and removal

[SessionCoordinator](../../native/mail-client/Sources/MailEngine/Session/SessionCoordinator.swift)
serializes registration commands across windows. [AppleSession](../../native/mail-client/Sources/AppleAdapters/AppleSession.swift)
supplies the initiating window for both link prompts, translates vault failures to
fixed codes and accepts Google redirects. [SessionVault](../../native/private-inbox/Sources/PrivateInbox/SessionVault.swift)
keeps the identity, mailbox grant, link ticket and device proof. The maintained
bridge uses the same [providers](../../native/private-inbox/Sources/PrivateInbox/RegistrationProviders.swift),
[Convex transport](../../native/private-inbox/Sources/PrivateInbox/RegistrationBackend.swift)
and Keychain record. The Swift package pins GoogleSignIn 10.0.0. Expo and React
Native macOS still compile those sources with their existing Pod.

- A Google restart renews the stored identity. Apple checks the system grant
  and needs another interaction to finish an interrupted first sign-in.
  [Linking](linked-sign-in.md) verifies the saved subject first and commits
  only the providers Convex confirms for that account.
- A Pending Device cannot authorize or open mail. An admitted device chooses its
  first mailbox separately. Existing grants are rechecked with their providers.
  If Product Sign-In cannot be confirmed before consent, the vault clears
  mailbox access and keeps setup resumable. An offline attempt with another
  usable mailbox leaves its access unchanged.
  A failed verification can leave a previously usable Inbox available from cache
  during an outage. A provider refusal requires consent again.
- [Removal](account-removal.md) saves intent before the remote operation.
  An unanswered request permits only a retry of the same removal. Acknowledged
  cleanup resumes without another prompt. The vault deletes registration last.

The ordinary pilot remains unconfigured. For a build that exercises the callback
wiring, use the [host configuration keys](../google-registration.md) with a
disposable client and deployment. The following example is for compilation only.

```sh
UNWIRED_GOOGLE_CLIENT_ID=native.apps.googleusercontent.com \
UNWIRED_CONVEX_URL=https://example.convex.cloud \
  mise exec -- ruby apps/apple/create-project.rb --registration
```

Build both schemes as above. Check each app's Info.plist for the configured
`GIDClientID` and its reversed URL scheme. The host forwards only
`<reversed-client-ID>:/oauth2callback` to the SDK for state validation.
This configuration adds Sign in with Apple entitlements. Each activation
rechecks the saved session, including after unlocking. An activation during
another command waits for it to finish. A mailbox's removal waits for an activation
too, but [ends its provider requests](../outbox.md) as if offline. The other mailboxes
then open from their saved access, before their providers are asked again. A mailbox that
already opens and whose provider takes over ten seconds to confirm its access, then or
before a message is sent, counts as offline until the next attempt, so that it does not
hold up the others. Renewing a Google Product Sign-In without a prompt has the same limit.
A command that
changes the mailboxes during an activation [starts it
again](../../native/mail-client/Sources/MailEngine/Background/ForegroundActivation.swift)
once the messages being sent have their answers, or after five seconds without them,
when its [Outbox](../outbox.md) takes over those still to come. The [mobile
host](#iphone-and-ipad-interactions) and [Mac host](../../apps/apple/macOS/MacSetup.swift) present
registration.

On Mac, [the launch decision](../../native/mail-client/Sources/MailPresentation/MacRegistration.swift)
uses the saved registration independently of Inbox workers. Only an empty
registration starts at Welcome, also after sign-out. From there, Settings offers only
Privacy & Data with the [error reporting](telemetry.md#swift-client) choice. A failed read shows its cause
and code with **Try Again**, and [separate storage](../private-inbox-storage.md#failure-behavior)
when the installation did not open. A pending
removal resumes only that operation, without Settings. One Inbox window owns setup and presents
Apple or Google sign-in. A Pending Device can check for approval or use its
Recovery Key. If its saved sign-in stops renewing, the same provider can
authenticate again without replacing the enrollment. Before the first mailbox
connection, an admitted account can confirm its first
Recovery Key and grant Gmail access separately. Once a mailbox is connected,
the normal Mac windows open against the matching account and mailbox scopes.
If the first Recovery Key is still unconfirmed, the focused first Inbox offers
a key button beside New Message. It opens a dismissible backup sheet. Both go
once a sync finds that another device replaced the key. Removing
the last mailbox keeps the Inbox runtime available for local Drafts and recovery.
The internal Gmail build does not offer new IMAP or Microsoft connections here.

This configuration cannot run with the synthetic pilot.
Regenerate without the flag to return to the ordinary configuration.

The [hosted replay](../../native/private-inbox/integration/SessionTests.swift)
uses the [storage probe](../private-inbox-storage.md#verification) with real
Keychain operations and controlled SDK and Convex responses. It reopens the
record through the vault projection used by the maintained emitter. The hosted
suite does not run React Native or the TypeScript flow. Live authorization,
signed redirects and provider qualification still require matching client
registrations and signing profiles. [#4282](https://github.com/unwired-dev/product/issues/4282)
owns the Gmail beta journey and [#4293](https://github.com/unwired-dev/product/issues/4293)
owns release qualification. Keep the TypeScript flow, bridge, Pod integration,
comparison fixtures and tests for both maintained clients until the last-consumer
audit and rollout gates in [ADR 0081](../adr/platform.md#adr-0081-port-the-apple-clients-to-one-swift-engine)
permit retirement under [#4295](https://github.com/unwired-dev/product/issues/4295).

### Trusted devices, Private Sync and Profile assignment

Both Swift targets use the same session command gate for sign-in, synchronization
and removal. Sign-in, restore and mailbox consent attempt a refresh. Explicit
commands name the Product Account. [AppleSession](../../native/mail-client/Sources/AppleAdapters/AppleSync.swift)
supplies the vault operations and the transient Enrollment Code or Recovery Key
prompt. The [existing protocol](private-product-sync.md) is unchanged. The one added Convex
query, `productSync:isRecoveryKeyReplaced`, tells a device whether the account has a
verifier that differs from its first Recovery Key's.

- [TrustCoordinator](../../native/mail-client/Sources/MailEngine/PrivateSync/TrustCoordinator.swift)
  replaces the enrollment, recovery and revocation flow in
  [product-sync-devices.ts](../../packages/mail-core/src/product-sync-devices.ts).
  A later sign-in requests admission. Only a sealed approval or Recovery Key
  proof can supply missing keys. PrivateInbox saves the ring before admission
  or rotation acknowledgement. A submitted removal survives a lost reply.
  Recovery Key replacement requires fresh Product Sign-In, then shows a key.
  A newly generated key is neither saved nor sent, so leaving changes nothing,
  and the previous key works until the final group of the new one is entered.
  It carries the revision of the stored wrapper it was prepared at; if that
  has changed by confirmation, the new key is dropped. PrivateInbox then
  saves the proposed key, wrapper and expected revision in the device-only
  Keychain before submitting the wrapped existing ring and verifier. After a
  lost response, seeing the old revision still leaves the proposal pending.
  An authenticated retry reads the winner or repeats the same conditional
  write. An older proposal without a revision can resume against its
  original confirmed wrapper only. An unconfirmed first key ends when another
  device replaces it. Catching up deletes the key in the Keychain write that
  adopts a removal's ring, or once the published wrapper and its verifier both belong to
  another key.
  A device missing its encryption key
  can recover an exact winner after fresh sign-in and device proof, but
  cannot publish a replacement. Until the request is settled, the same saved
  and possibly sent key is shown again and no new one is generated.
  The Trusted Devices list takes membership and registration dates from
  the roster. Only [sealed device reports](../adr/devices.md#adr-0079-report-a-trusted-devices-kind-and-last-activity-in-sealed-records)
  supply another device’s kind and last activity. Each device refreshes
  its own report after recovery and on sync after 15 minutes or if missing,
  unreadable or reporting a different kind. An unreadable report keeps
  its revision for repair and does not hide the rest of the roster.
- [SyncCoordinator](../../native/mail-client/Sources/MailEngine/PrivateSync/SyncCoordinator.swift)
  takes the descriptor reconciliation rules from
  [product-sync.ts](../../packages/mail-core/src/product-sync.ts). The vault
  derives the same first-epoch addresses. The coordinator checks the consent
  and connection epoch before adopting a competing write and purges a grant
  when read-back shows a later incarnation.
- [ProfileDirectory](../../native/mail-client/Sources/MailEngine/PrivateSync/ProfileDirectory.swift)
  takes assignment from [mail-profiles.ts](../../packages/mail-core/src/mail-profiles.ts).
  A move names the current owner and live descriptor epoch. It writes ownership
  and the destination definition together, except that Default has no definition.
  The protected registration retains authenticated winners and version floors.
  Mailbox handles recheck ownership after suspended work. A local move waits
  for the connection's action queue to drain. If another device moves it first,
  the destination can read cached Inbox rows without projecting or dispatching
  the former Profile's pending actions. Those actions remain encrypted until
  ownership returns. Retry and Discard require the original Profile too.

The [hosted replay](../../native/private-inbox/integration/SyncTests.swift)
uses independent Keychain services and controlled transport. Keep the maintained
flows, settings and fixtures on both hosts through qualification and rollback.
The Settings service below shares the same session gate.

### Settings, language and diagnostics

[WritingSettings](../../native/mail-client/Sources/MailPresentation/WritingSettings.swift)
shares the signed-in account’s Settings with its composers. Signatures belong to
sendable primary addresses and use the encrypted mailbox signature record.
Saving checks the displayed revision and mailbox generation. A new message or
change of sender can apply a signature without replacing one the person edited.
[TemplateStore](../../native/mail-client/Sources/MailEngine/Composition/TemplateStore.swift)
opens the encrypted Mail Template collection by Profile, preserves recipients
when editing and retries pending writes on activation. A concurrent edit can
produce a conflict copy. The Settings editor keeps failed exit saves in memory
for that account. On Mac, replacing mailbox workers keeps the template editor
attached to the same account. If the editor disappears during a refresh, its
Profile retains the edit and original revision for an explicit save.

Appearance follows the device or overrides it locally with the existing
`UnwiredAppearance` preference. Each window reads its Profile's Inbox settings.
On Mac a Profile without a preview length follows the default Profile. Choosing
a length in Settings updates all Profiles. A window closing cannot cancel
another window's shared read.

[PreferenceStore](../../native/mail-client/Sources/MailEngine/Preferences/PreferenceStore.swift)
binds account-wide preview length and per-Profile Inbox, reading, hidden suggestion and
[blocked sender](../../native/mail-client/Sources/MailEngine/Preferences/BlockedSenders.swift)
edits to the account that opened Settings. The
[adapter](../../native/mail-client/Sources/AppleAdapters/ApplePreferences.swift) reuses the
protected registration for pending Profile names and styles, the maintained encrypted
documents and the existing opaque Private Sync identifiers. Opening a destination
reads locally. Foreground activation in the registration build retries publication after
it opens the mailboxes, so saved mail does not wait for each Profile's settings files.
Lists, Quiet and notifications use the saved settings until that pass ends. A list
without an open message reads again if the pass changes which mailboxes it shows, and
scheduled reminders follow the new Quiet Schedule. A mailbox that moved to another
Profile gets a new runtime. That ends the old Outbox, so delivery resumes only
after the pass. A message that was already on its way when the pass started is not covered.
File transfers release the session gate during network waits and recheck the local
revision before saving. A conflicting write defers that step while other files
continue. Profile names and styles publish last, because that holds the session gate.
Registration commands wait for restoration and the settings pass to finish.

[MarkReadSettings](../../native/mail-client/Sources/MailPresentation/MarkReadSettings.swift)
shares each Profile’s Mark as Read choice across the account’s windows on iPhone,
iPad and Mac. It shows an edit immediately, retries a refused local write only on
**Try Again**, and shows pending publication until Private Sync settles it. The
[next opening](#message-actions) waits for admitted local edits to that Profile
before reading the saved choice. It never waits for publication. Concurrent edits to this
field alone follow the [Mark as Read amendment](../adr/product-sync.md#amendment--2026-12-20-mark-as-read).

Different fields merge independently. Under [ADR 0022](../adr/product-sync.md#adr-0022-save-workflow-preferences-offline-with-explicit-conflicts),
a divergent edit normally keeps both choices locally. Resolving it requires the latest
pair of choices, including for preview length. The encrypted record carries the chosen value and timestamp.
New Quiet edits also include the device kind (`iphone`, `ipad` or `mac`) inside that
field. Whether the editing device was offline stays local. Older fields without a
kind appear as **Other Device** when they conflict. A client that republishes
only the value and timestamp leaves the edit unchanged. A [Profile](../adr/profiles.md)
name, color or icon can likewise conflict.
Uncontested fields still publish. Resolving a conflict requires saving against the
latest pair of choices. Choosing a Profile name, color or icon, also the same one again,
settles only that field. Editing a Profile keeps open mail
and Drafts valid; moving a mailbox or removing its Profile does not. Hidden suggestions retain their timestamp rule. Sender and domain unblocks
win timestamp ties. Move receipts, counts and the Badge and sound switch stay local.

Both Swift targets copy the [shared catalogs](../localization.md). The installation's
[reporting policy](telemetry.md#swift-client) is independent of Product Sign-In.
The hosted [two-device test](../../native/private-inbox/integration/SyncTests.swift)
exercises the account and Profile boundary. [Settings tests](../../native/mail-client/Tests/MailClientTests/SettingsTests.swift)
exercise regional and plural fallback and withdrawal during capture. The [mobile host](#iphone-and-ipad-interactions) exposes notification and assistance choices. [#4290](https://github.com/unwired-dev/product/issues/4290)
and [#4291](https://github.com/unwired-dev/product/issues/4291) own interactive host
parity and [#4292](https://github.com/unwired-dev/product/issues/4292) owns rollback qualification.

### Downloaded copies

The Swift storage service counts encrypted message bodies and downloaded
attachments by mailbox. It leaves out markers for messages without a stored
body. Attachments that are open count as stored, but clearing leaves them.
A mailbox that waits for reauthorization counts in the totals and is cleared
with the rest, but **By Mailbox** lists only connected mailboxes.
Search uses the existing mailbox and body stores without a separate index, so
**Search Index** shows the size of the saved message lists and history, which
clearing never removes.

Clearing requires the inventory the person confirmed. The vault checks the
account, connection generations, mailbox owners and files again under the
registration gate and storage lock. A stale inventory requires another look.
Only downloadable copies are removed. Message lists, Pins, pending changes,
Drafts and the Outbox stay on the device. If mail was downloaded while the
question was on screen,
[StorageModel](../../native/mail-client/Sources/MailPresentation/StorageModel.swift)
counts again and clears those copies too, at most three times.

### Export cached mail

The [launch amendment](../adr/0069-expand-the-apple-launch-to-power-user-mail.md#export-cached-mail-on-the-device-2026-12-17)
limits **Export Synced Data** to mail already on the device.
[CachedMailExport](../../native/mail-client/Sources/MailEngine/Queries/CachedMailExport.swift)
reads the encrypted mailbox windows, saved history and locally available
message bodies. It checks account and mailbox ownership on each read. The
registration gate covers the final ownership checks and the move together.
These local reads make no network
requests, including provider authorization or device status checks.

An export writes the message lists of the chosen mailboxes as they were when it
started. Mail or a mailbox that appears later waits for the next export. Removing, replacing or signing out of
a mailbox still fails it. While the device is locked, the export waits and then
repeats the message it was writing.

The person chooses the mailboxes and the format: one MBOX file per mailbox, or
a folder per mailbox with one numbered EML file per message. The JSON manifest
maps mailbox addresses and folders to those files, counts their messages and
lists the messages for which only a preview was available. Files contain readable
text and selected message headers. Only original To and Cc headers identify
recipients. The searchable recipient list can include blind recipients.
Files omit raw HTML, attachments, remote content, credentials and key material.
[LocalMailExport](../../native/mail-client/Sources/AppleAdapters/LocalMailExport.swift)
requires confirmation that the files will be unencrypted. It stages the set
privately and, once the manifest is written, moves it to a new
`Unwired Mail Export {yyyy-MM-dd}` folder in the app’s on-device Documents
directory. A second export on the same day gets a number. There is no picker,
because external document providers can upload local files. Cancelling keeps
the files written so far, and the manifest marks the export incomplete. A full
disk or an invalidated mailbox discards the staging directory. Startup and
mailbox removal also clear abandoned staging files.

On iPhone and iPad, Files shows the Documents directory as **On My iPhone** or
**On My iPad › Unwired Mail**. Only exports belong there: databases, keys and
downloaded copies stay in the private store. An export keeps running while the
person uses the rest of the app, for as long as iOS allows in the background,
and continues when they come back. The export reads message text only, so its
confirmation shows the size of the saved message bodies without attachments.

### On-device assistance and translation

The registration host shares one device consent store across its windows.
[AssistanceSession](../../native/mail-client/Sources/MailEngine/Assistance/AssistanceSession.swift)
owns each reader, composer or Settings request. Its
[Apple adapter](../../native/mail-client/Sources/AppleAdapters/AppleAssistance.swift)
uses the existing account and Profile Keychain choice. A failed read leaves
assistance off. Withdrawal cancels that Profile’s work before the write, even
if the write fails. The account handle checks device and Profile ownership
again before showing or accepting a result.

Only an explicit request supplies [bounded local text](../../native/mail-client/Sources/MailEngine/Assistance/AssistanceInput.swift).
Summaries use the open message. Writing tools edit the selection or authored body,
Generate uses only the prompt, and Suggest Reply adds redacted To and Cc names
and a bounded local quote. The [shared Apple providers](../../native/private-inbox/Sources/PrivateInbox/LocalMailModels.swift)
run a fresh on-device session or translate with an installed language pair.
No request fetches mail, downloads languages, saves a preview or falls back to a server.
The reader cancels on navigation. A Draft edit, editor teardown or Send retires the
preview. Only accepting the current result can make an undoable editor change.

For Writing tools, [DraftDetailCheck](../../native/mail-client/Sources/MailEngine/Assistance/DraftDetailCheck.swift)
compares the captured text and proposed edit on the device using the
[detail rules](../draft-assistance.md). It uses the editor’s replacement logic
to check links behind the selected words. If the text is identical, the editor
keeps every original link. Hidden destinations stay out of the model input.
Only the open preview holds the comparison.

The open composer scopes review actions to the displayed request and phase.
Editing the body while a text tool is running or awaiting acceptance discards
its output and keeps the tool choice for Rewrite Again. A clarification has
no output to discard. Edit Draft returns focus to the editor without asking
the model again. Acceptance uses the editor’s Undo stack, and a later edit
retires the shortcut to undo that replacement.

The [synthetic cases](../../native/mail-client/Tests/MailClientTests/AssistanceTests.swift)
and [hosted Keychain check](../../native/private-inbox/integration/SyncTests.swift)
are separate from [physical qualification](../assistance-qualification.md).
On iPhone and iPad the [Writing tools menu](../../native/mail-client/Sources/MailPresentation/WritingTools.swift)
and [slash menu](../../native/mail-client/Sources/MailPresentation/SlashMenu.swift)
use the same commands. On the Mac the format bar's
[menu](../../native/mail-client/Sources/MailPresentation/MacWritingTools.swift) is an
`NSMenu` of those commands with a **Translate To** submenu, and Generate a Draft
opens an `NSPopover` below the button. The session keeps the original range and retry input
until the request ends. The [iPhone and iPad card](../../native/mail-client/Sources/MailPresentation/DraftReview.swift)
and the [Mac card](../../native/mail-client/Sources/MailPresentation/MacDraftReview.swift)
share the Draft's scroll view, text and actions. Changing languages on iPhone and iPad keeps
the range. On the Mac, each choice in **Translate To** captures the current selection, and Try
Again reuses the range of the request that failed. Each
phase gets a new identity so an earlier button cannot accept a later result.
Keep both maintained hosts, their TypeScript assistance and translation stores,
Draft detail checks, bridge, corpus and tests for comparison and rollback through
[#4295](https://github.com/unwired-dev/product/issues/4295).

### Pilot mailbox access

The [Swift adapter](../../native/mail-client/Sources/AppleAdapters/AppleAdapters.swift)
takes a [provider-bound mailbox handle](../../native/private-inbox/Sources/PrivateInbox/GmailMailboxAccess.swift)
issued inside the vault for an admitted Product Account and an authorized
connection. The signed storage probe supplies the registration and controlled
provider. The pilot apps have no production sign-in or second writer.

| Maintained entry point                                | Swift capability                 | Shared implementation                                                                                                                                                              |
| ----------------------------------------------------- | -------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `UnwiredPrivateInbox` store setup                     | The registration's mail cache    | `PrivateInboxStore.applicationStore()` owns the host directory and Keychain service. The probe substitutes a disposable namespace.                                                 |
| `UnwiredRegistration.openMailbox` and `commitMailbox` | `MailboxStore.read` and `commit` | `RegistrationStore` checks revocation, generation and access. `PrivateInboxStore` checks the revision under the file lock and seals the same document.                             |
| `UnwiredRegistration.gmailRequest` and `gmailModify`  | `GmailTransport.request`         | The vault calls `gmail` for profile, labels, listings, history, metadata and body parts, and `gmailModify` for label changes. The adapter accepts no arbitrary URL or credentials. |

Each revision carries the account, connection, epoch and generation it was
read from. A commit to a different scope fails before file access. A refused
Gmail grant requires mailbox authorization. A revoked device instead triggers
the vault’s account cleanup and a distinct device-revoked result, even when that
cleanup fails.

A changed registration, connection incarnation or Profile ownership
invalidates a handle. A change to the Default Sending Identity refreshes
open windows without retiring their mailboxes or Drafts. A cache-only connection can read but cannot commit or
reach the provider. The Swift pilot refuses another provider subject's or address's
cache even at the current revision. The maintained clients keep their existing
replacement flow, which sees an empty document and can replace it. The
[hosted test](../../native/private-inbox/integration/MailboxAdapterTests.swift)
compares both paths on the same encrypted files. Run it with the
[storage probe](../private-inbox-storage.md#verification).

The React entry points still serve Expo and React Native macOS. Their removal
belongs to [#4295](https://github.com/unwired-dev/product/issues/4295) after
rollout and retirement approval. The worker owns Profile selection, document
decoding, retry and reconciliation.

### Microsoft mail

The same worker opens Microsoft connections through `AppleSession.mailbox`.
The saved grant selects the provider. Only the [vault](../../native/private-inbox/Sources/PrivateInbox/GraphMailbox.swift)
renews tokens and authenticates requests. The [Graph reader](../../native/mail-client/Sources/MailEngine/Graph/GraphReader.swift)
maps folder IDs to roles, validates continuations and looks up the current placement
of each changed immutable ID. A folder listing and its delta round share the
[maintained document format](microsoft-mail.md#synchronization-and-identity).
A losing revision discards the response. A rejected cursor restarts that folder.
Each folder, including the Inbox, has its own limit of 200 delta pages per refresh.
The [history pass](../../native/mail-client/Sources/MailEngine/Graph/GraphHistory.swift)
uses the worker's encrypted segment writes and keeps the previous pass readable
during replacement.

Use the snapshot's `graphRoles` to offer available destinations and `labels`
for custom folder paths. A folder in `failedFolders` keeps its cached rows
while the worker refreshes other folders. The queue checks moves by destination
and edits the message's latest categories. A refused mail grant leaves the
intent pending. The separate Outlook category list requires mailbox settings
permission. Its edits run in order and return Graph's saved value or deletion.
Online search is transient. File downloads recheck the descriptor before saving through
the same protected file boundary as IMAP. The [reader](#bounded-message-reads)
sanitizes HTML before resolving inline images.
Complete encrypted bodies reopen locally with admitted inline images and file
descriptors. An incomplete read retries on the next online open. A search
result outside the saved views cannot authorize a body write.
An offline copy without an attachment list, or with one saved before Graph
attachment IDs, does not say which files the message has. The same holds when
the provider refuses or throttles the list. The text stays readable, and a
notice in the reader says that the attachments could not be loaded. Try Again
reads the list while the text and its reader stay. The reader that brings the
list then takes over: what the first one still does, such as sending a response
to an invitation, ends as usual. A Gmail invitation on the screen stays if that
read could not load it, but not if the read found that it is not the message's
own. An Outlook read that could not load the invitation shows none, because the
[saved one can belong to another file](../invitation-responses.md).
A read that finds an invitation takes over even while the files are missing.
When the mailbox needs a
sign-in or a password, the notice opens it, on Mac with the same
[MailboxSignIn](../../apps/apple/macOS/MailboxSignIn.swift) as Settings and Sync
Status. A mailbox that signing in cannot repair keeps Try Again. The list also loads by itself once the
mailbox can be read again; other messages of the Thread take their turn as they
come near the screen. Forward refuses the message meanwhile; on iPhone and
iPad an alert says that the attachments could not be checked. A known list,
even an empty one, shows no notice. It still forwards offline, unless the
invitation did not load: Forward then waits until it does.

The [Outbox](#gmail-outbox) also owns Microsoft delivery. It freezes a Message-ID
and follows the [two request paths](microsoft-mail.md#sending-and-uncertain-outcomes).
A preparation can be replaced before handoff. After handoff an inconclusive
outcome permits only a Sent Items check. One complete match confirms delivery.
The [shared Graph fixture](../../native/mail-client/Tests/MailClientTests/GraphTests.swift),
[delivery tests](../../native/mail-client/Tests/MailClientTests/SendTests.swift)
and [signed storage probe](../../native/private-inbox/integration/MailboxAdapterTests.swift)
exercise these boundaries. The [8 December waiver](../microsoft-mail.md#certification-status)
leaves the listed personal Outlook.com checks unrun, including live Message-ID
preservation. Work and school tenants also lack live qualification. Neither Swift
host adds a separate Graph client or changes release routing.

### IMAP and SMTP

For a new connection, bind the reviewed endpoints and transient form passwords
with `AppleSession.imapLogin`. Pass that operation and the expected Product
Account to `SessionCoordinator.connectIMAP`. The admitted device rechecks
Product Sign-In and verifies both logins before saving either credential.
Only a refusal of the iCloud address’s local part on the reviewed server
permits one retry with the full address. When no usable mailbox exists,
the session remembers the setup failure across restarts. An unclassified
server failure after sign-in uses `imap-offline`. An existing connection
requires explicit password repair: read its saved endpoints with
`AppleSession.imapRepair`, bind the new password to them with `imapLogin` and pass
that to `SessionCoordinator.repairIMAP`. On iPhone and iPad, **Add a Mailbox** opens
the iCloud Mail or Other IMAP Account form. **Enter the Password…** in Email
Accounts opens the [repair form](../imap-mailboxes.md#first-mailbox-and-provider-choice) on every
platform. On Mac the form is a sheet on the Settings window.
`SessionMailbox.access` is what the last restoration saved. `RefreshCoordinator.access`
adds what synchronization and the Outbox learned since, so Email Accounts reads that.
`SessionCoordinator.refusals` keeps which messages a provider refused for the mailbox's
permission or password and which of them signing in again answered, because runtimes come and go
while the account stays. A restoration checks only reading, so a Microsoft 365 permission that can
read but not send still needs sign-in, also when signing in again grants no more than that. A
message that was being sent meanwhile was sent with the old permission, so its refusal is answered
too. The end of the account clears it.
The login is refused unless the saved mailbox still equals the `IMAPRepair` the form showed.
On Mac, **Sign In…** beside a Gmail or Microsoft 365 mailbox asks its provider for permission
again. [MailboxSignIn](../../apps/apple/macOS/MailboxSignIn.swift) runs both for every window.

Open the assigned Profile through `AppleSession.mailbox`. The shared worker
uses [IMAPReader](../../native/mail-client/Sources/MailEngine/IMAP/IMAPReader.swift)
with the existing [PrivateInbox sessions](../../native/private-inbox/Sources/PrivateInbox/ImapSessions.swift).
The vault owns passwords, connection generations, verified TLS and the
[exact dependency pins](imap-mailboxes.md#library-evaluation-and-decision).
After password repair, reopen the handle even if the connection ID stayed
the same. Use the row’s `imapID` with the [bounded message reader](#bounded-message-reads).

The encrypted [v1 mailbox](../../packages/mail-core/src/imap-model.ts) retains
the Inbox and eight recent folder windows of up to 200 envelopes each.
[History](../../native/mail-client/Sources/MailEngine/IMAP/IMAPHistory.swift)
commits up to 500 rows with each cursor and checks saved UIDs for expunges.
Some servers, such as Seznam, count UIDs once for the whole account, so a moved
message keeps its UID and arrives below the UIDNEXT its new folder last reported.
History therefore reads the UID that COPYUID names. Where the server gave none, the next read
of the folder or of its history finds the message by Message-ID, sender and subject. History
also reads the folder again,
newest UID first, when the server counts more messages than were saved. It
remembers a count that the server never lists, unless the folder changed during
the reread. The
reread keeps its range apart from the shared cursor, so the maintained client,
which reads only above UIDNEXT, does not download the folder twice after a
rollback. Counts cannot show another client's move into a folder that lost as
many messages since its last read.
A UIDVALIDITY change retires that folder’s old windows and history. Online
search reads pages of at most 50 matches in each of 50 selectable folders outside
Junk and Trash. The next page takes the folders left out first, then the older
matches of the folders already read, by UID. A folder whose UIDVALIDITY changed
between two pages fails that page. Use the connection’s saved folder choices only for roles
the server leaves unassigned. A combined Sent and All Mail folder never
supplies recipient history. Search uses its live folder listing through
projection, even when the cached roles differ. Check `searchLimited` before presenting a complete result.
The active connection owns one cancellable `watchIMAP()` task. Cancel it
on background or removal. Keep foreground refresh and polling available
when the server lacks IDLE.

The [action queue](../../native/mail-client/Sources/MailEngine/IMAP/IMAPActions.swift)
checks the current destination role and the source generation and UID.
Only a MOVE or COPY whose outcome remains unknown after the receipt
lookup needs a decision. Retry checks both folders’ UIDVALIDITY and the
destination UID against the receipt for that intent. An unproven mapping
leaves the move stopped. A verified COPYUID lets the worker resume source
deletion without another COPY. Discard checks for a receipt before dropping
an unresolved intent.
The vault keeps the connection generation's latest move reply in memory
so the originating Profile can settle it after a handle change. A confirmed
MOVE without a mapping ends Undo. Only an unattempted move or a known
destination UID permits Undo.
With UIDPLUS the worker saves COPYUID before checking the destination and
deleting just the source UID. It verifies the source is gone after UID
EXPUNGE before recording a move. Reopening this step cannot repeat COPY.
If the source is gone and the saved UID is live in its folder, the worker records the move, also when
that folder has lost its role since, so Undo can return the message. Without that proof it records no
move. A folder that the server no longer lists gives no proof, because its name can open a folder of
another namespace. A folder that the worker cannot open or read gives none either. The queue
waits for it only while the worker may still delete the source. A move, such as an Undo, also never
takes a message from a folder that the server does not list, even if the list only skipped it. It is
refused, and the user can move the message later. A message whose copy is uncertain is reported, also
when Delete covers several.
If the destination disappears and the source still has `\Deleted`, the
worker keeps the receipt pending. It cannot safely clear another client's
flag or expunge the source without proof of a surviving copy.
If deletion is refused and the source is confirmed undeleted, later actions
can proceed. The encrypted cache keeps the COPYUID separately. An explicit
retry by the original Profile to the same folder rechecks the copy before
resuming source deletion. Missing UIDVALIDITY during EXAMINE leaves the
result uncertain. A change of destination UIDVALIDITY invalidates the UID
without proving the copy is gone. Both clients keep the receipt in that
case. With the source confirmed undeleted, only a missing UID in the
original destination generation permits a fresh COPY on explicit retry.
Folder refresh and queue settlement update affected history segments in
the same commit as the cache. A refresh carries read, star and `\Draft` changes
into history and retires confirmed departures. When a segment is unavailable,
the folder checkpoint keeps the departed UIDs hidden until the worker can
rewrite that segment. A synchronization reads the Inbox and the folders that
windows list, which history alone would not keep current. The worker also reads
another folder each time a person opens it, also when they choose the open
folder again. After a move it reads the destination, whether or not that folder
was opened before, so the message shows there and Undo has the new UID. These
reads take turns with synchronization and history, and windows that open the
same folder share one. The read after a move starts once the queue stops, also
when a later change failed, so a batch of moves reads its destination once. No
new change waits for it. Mail that kept an old UID can be below the folder's
newest messages, so history then reads that UID at once. A failed read keeps the
saved mail listed, marks the folder until the next synchronization, and is not
reported as a failed move. After a move it retries on reconnect without repeating
the move. Storage that locks during a read withdraws the mail as usual.
Swift and the maintained client preserve each action’s Profile and connection
binding. Swift permits cached display only for a queue with missing or
mismatched ownership. The maintained worker reopens on Profile changes
and refuses a revision bound to another owner before projecting its queue.

The [Outbox](#gmail-outbox) freezes the Message-ID and all recipients.
Admission can use the cached listing offline. A verified sender needs a
unique selectable Sent folder at handoff. When another device removes the connection, its
accepted copy is retired and unsent mail stays editable. [Removing it on this
device](../outbox.md) discards both after asking.
SMTP receives To, Cc and Bcc in the envelope and no Bcc header.
Acceptance commits `filing` before a Sent lookup and optional APPEND of the
original MIME. If APPEND loses its reply, the next pass searches first.
Supply the account’s worker through `OutboxProcessor.activeMailbox` so
a saved Sent folder refreshes before the Outbox removes the row. A failed
refresh after confirmed filing never repeats APPEND.
An uncertain SMTP outcome permits only a Message-ID lookup and requires
exactly one match to confirm delivery. Keep the
[controlled and provider checks](../imap-mailboxes.md#validate)
and [signed storage probe](../../native/private-inbox/integration/MailboxAdapterTests.swift)
through rollback qualification.

### Scoped mail and search

Create a [SearchCoordinator](../../native/mail-client/Sources/MailEngine/Queries/SearchCoordinator.swift)
for each window with the account, active Profile and shared workers. Close it before
changing Profile or replacing the account. The pilot hosts bind their lists and
reader to [MailboxProjection](../../native/mail-client/Sources/MailEngine/Queries/MailboxProjection.swift)
row IDs. The Swift engine owns row identity and coverage for both Apple pilots.
The maintained clients keep their TypeScript policy under
[ADR 0082](../adr/platform.md#adr-0082-separate-swift-mail-policy-from-vault-operations).
A row combines the account, Profile, [Mailbox Connection](../domain/mailboxes.md)
ID and epoch, registration generation, Thread, message ID and receipt time.
The epoch distinguishes a recreated connection that reuses the same ID.
The read-only All Inboxes comparison uses the real workers too. IMAP groups
replies by their resolved conversation. Use the row's `pin` for storage so
an existing UIDVALIDITY, UID and folder still identify the pinned message.

Use `project` for All Inboxes, one connection's folder, a unified role or Pins.
Read each connection's coverage alongside its rows. An empty folder list means
the connection could not supply that role. A dropped folder returns to the Inbox
for browsing and fails closed for a search. Keep an unreadable folder or a
failed connection visible alongside the other results. If the device is revoked,
discard the whole account's results and close its windows. Download progress describes
metadata. Checked and saved body counts describe the messages selected by the
query's fields. A missing body, a prefetch exclusion and a failed read provide
no body text. The last also sets `bodyFailure`. Readable metadata still matches.

A Gmail or Microsoft row starts with the provider's own preview, which can include text the
sender hid, such as a preheader. Opening the message replaces it with the start of the text the
reader shows when the two differ ([#4853](https://github.com/unwired-dev/product/issues/4853)).
A rich message's image descriptions are left out, whether an image is shown or not. A message whose
layout the reader refuses lists the plain text it shows instead.
When Try Again brings no files, the text on the screen stays, and so does its preview, also when an
invitation comes without them. The text also stays when the files come without one,
or with only images and no plain alternative, also when the images have descriptions or the reader
refuses the layout. The plain text that shows because a document failed stays too.
Only the text of a Microsoft draft, or of a saved copy that does not say, gives way to Microsoft's answer.
The open windows show it at once, also in search results and loaded history. List `Row.preview`:
the row's message, and every change queued for it, keep the provider's preview. The mailbox document
keeps it by message ID in `previews` while a cached view lists the message, so a later
synchronization does not bring the provider's preview back. The next commit saves it, or the
closing of the last window, unless the mailbox is cache-only. It gets no commit of its own on
opening, because a new revision withdraws search rows from the reader that just opened. An app that
quits before either recovers it from the saved body if the message is among the
[recent bodies](#recent-bodies), and otherwise lists the provider's preview until the message is
opened again. Other rows, also those that newer mail moved out of the cached views, keep it in
memory while the app runs. A draft keeps the provider's preview, because Microsoft keeps its message
ID when it is [edited and sent](#bounded-message-reads).

[Saved mail](../../native/mail-client/Sources/MailEngine/Queries/SavedMail.swift)
checks cached views, downloaded segments, the replacement pass and pending
changes without fetching bodies or changing cache eviction order. It searches
readable text from both alternatives in memory. It asks Unwired's server about this device once to
list the saved bodies, then `readTexts` reads those of the messages that do not match by sender,
address or subject, without asking again. It reads five at a time and keeps only their searchable
text before it reads the next, so that a lock can drop what it has, and another operation on the
mailbox, such as the first list of a new search, waits for five at most. The bodies of those that do
match come last, because an entry can also say that the message has no saved body. Never read one
body per message there: each separate read asks the server
([#4927](https://github.com/unwired-dev/product/issues/4927)).
The worker keeps the readable text in memory for the next search until the mailbox locks, the iPhone
or iPad locks, this device is removed or its runtime retires, as when the person signs out or
removes the mailbox. A locked Mac screen does not drop it. Any operation on the mailbox can be the
first to find that this device has no access: each checks that first, and the provider can refuse
it. The private-inbox package tells of it where it finds it
([`AccessLosses`](../../native/private-inbox/Sources/PrivateInbox/AccessLosses.swift)), also when
the operation was cancelled or its caller learns only that it failed, and the worker then drops the
text. Each request to a provider goes through `asking` or `mailReply`, which tell of a refusal before
the request waits for the registration gate, because a sign-in can hold that for as long as it stays
open, and from the status alone when the answer's text is cut off. A refusal that arrives after the
operation stopped waiting for it still counts. An answer that names another
account and a renewed grant without the mail count as refusals. Each use of the registration's
Keychain goes through `RegistrationKeychain`, because a write can be the first to find the lock. A
caller must not drop the text itself. A lock or a removed device concerns every mailbox, and a provider's refusal only its own. A
refusal of Microsoft's categories or import is not one. An open search of a mailbox that stays can
read the text again.
`RefreshCoordinator.lock` drops it synchronously, because iOS can suspend the app right after. The
text of a body that the cache no longer holds goes with the next search, and at once when the
person clears the downloads (`downloadsCleared`). A read that finds no body tells only the open
searches that list that message (`bodiesGone`), and they keep what they know of the others: a search
that cannot list the saved bodies would otherwise read them all again without end. All mailboxes share the cache's
limit, so an open search also checks its bodies after another mailbox of the account saved one, and
its next list after any attempt to save one (`BodyWrites`), such as one that failed or read ahead.
Bodies read ahead are announced together once the pass ends or is stopped (`announceSavesAhead`). A
reader that finds no saved body where a search had read one ends that match too.
That of a Microsoft draft is read again after a body was saved, and that of any body after it was
saved again, for example with an alternative that Gmail had not sent before.
Pass connectivity with the query.
Online, the saved callback precedes the separate provider results. Another request supersedes the earlier one.
A window's list observes its search instead, and `observe` asks each shown mailbox's server itself
once half a second passes after the last edit
([#4504](https://github.com/unwired-dev/product/issues/4504)). Every mailbox first lists what
matches by sender, address and subject in its cached views, with the changes that its history has
recorded. For this list nothing asks Unwired's server whether this device was removed: opening the
mailboxes, their saved state, the held message and the check of Undo use `readLocally`, which keeps
the local ownership, protected-data and known-removal checks. The next read of the same search asks.
Only a Microsoft mailbox's history knows all its drafts, which offer fewer commands, also no answer
or forward on the Mac. Until it is read, each of its messages could be a draft
(`MailboxProjection.mayBeDraft`), and a search of Pins, which leave drafts out, waits for it. While
the history of any folder cannot be read, all of the mailbox's messages stay possible drafts. Only
then does each search its downloaded history, whose matches join newest first, and read its saved
bodies, newest first and beside the window's updates, so that a server's answer does not wait for
them. The lists that follow use the same history and the same list of saved bodies again
(`SavedScan`), until the mailbox commits a change or its bodies are checked again. When the saved
bodies cannot be listed, the search reads the body of every message instead, and trusts no text that
it read before that change or check. Another window that is reading bodies then reads them again. A
match that is already listed for its text stays: when that text is forgotten, as after another save
of the body, the list reads it again first. A search also reads once itself what another window
failed to read (`MailboxProjection.failedBodies`). An answer that
comes before the first list waits for it. `list` reads the bodies of the server's matches too, but
while the search still reads the saved ones it leaves out those that are not known yet, and lists
the answer again once they are. A body that could not be read is tried again by the next search, or
once it is saved again. Two searches of one mailbox read bodies in turn, so that neither decrypts
what the other has read. A mailbox that locks while its bodies are read withdraws, and is searched
again once it can be read. What the bodies add waits until every mailbox has read its history, and
moves no listed match: it joins below the other saved ones, in place of the same match from a
server, or, once servers' matches show, below them under **Saved on this device**
(`Row.belowServers`). Once every mailbox is read, a server match whose body gets saved, as when it
is opened, joins the saved matches. Until all is read `Coverage.searchPending` keeps the search
reading as Searching. Before the first matches, `InboxModel.displayed` stands in for the list, which
then already reads as Searching. `MailboxProjection.online` holds the server's matches that saved
mail does not list and the saved ones listed among them, and each connection's `server` coverage
says whether its answer is still to come, complete, limited or failed. The answers stay in memory,
follow each mailbox commit and leave with a query change, a closed search or a mailbox that locks. A
reply to an earlier request is discarded. Such a match opens in the reader, but offers actions and
automatic reading only through a saved copy. Show **No Results** only when `SearchStatus.noResults`
is true: nothing saved matches, no history or saved body is still to be read, every server has
answered that nothing does, and every mailbox has listed its mail once (`Coverage.listed`). Until
that first listing arrives the search reads as Searching, and when it fails the mailbox offers Try
Again, also while other servers have still to answer. `searchAgain` asks the servers that failed,
and each one that ended its answer early without a next page while none of that mailbox's mail is
shown. `searchMore`, behind **More from Mail Servers**, asks each server with another page for it,
one request at a time per mailbox. The new matches join that server's answer, and a failed page
keeps the answer and its place, so `searchMore` asks for that page again while `searchAgain` starts
from the first page. A server that is asked again for another reason sends as many pages as it had,
and one of them that fails leaves those before it
([#4574](https://github.com/unwired-dev/product/issues/4574)). `observe` asks a server again when
its answer can have missed a change: the mailbox replaced its expired history, folded its saved
changes, or changed before its first page of history downloaded. The search reads as Searching until
that server answers. An IMAP match that another client removes leaves once the folder's cached
window shows it gone, or with the next search. Pins never ask a server.

The server's answer decides which online matches are listed. For a Gmail search that requires
`is:unread`, a match read since then leaves the list, except while it is open. If Gmail has to be
searched again meanwhile, mainly just after a mailbox is added or after its history has expired,
its new answer no longer names the read message, or the search fails, and the open match leaves the
list too. The message stays open in the reader while this window holds its saved copy. Without one
the reader closes: for a server match that this device never saved, and for a match opened from the
saved results whose cached body is evicted after that. The owner accepted both limits on 23 December
2026 ([#4504](https://github.com/unwired-dev/product/issues/4504), amending
[#3683](https://github.com/unwired-dev/product/issues/3683)). A match keeps the place where the
search first found it, in saved mail or in an answer, so one archived since does not return when
the server finds it again. In a Gmail label's view that place is the label, so a match moved out of
it leaves too. An IMAP move is followed only when the server names the message's new
UID; without one, a later answer can list the message in its new folder. A mailbox
that locks withdraws its saved, online and open mail in the same update. IMAP and Microsoft receive
`is:unread` as search text, so their read matches stay. This was not checked against a live server.
Gmail sends the original query as the existing messages.list
[`q` parameter](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/list)
and keeps the continuation after each 50 results for the next page. Opening an
uncached Gmail arrival or search result requests the [full message](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/get)
and any separately stored [text part](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages.attachments/get).
Windows opening the same Gmail result share the request and cache write.
Only messages retained in a cached view can enter the encrypted body cache.
Gmail and Graph writes protect the [recent Inbox working set](../../packages/mail-core/src/message-body.ts)
from eviction.
See [bounded message reads](#bounded-message-reads) for attachment and offline behavior.
Graph reports the 1,000-result ceiling as limited, without a next page. Pins list saved mail only.

[MailCollections](../../native/mail-client/Sources/MailEngine/Queries/MailCollections.swift)
opens the maintained [Saved Searches](../../packages/mail-core/src/saved-searches.ts)
and [Pins](../../packages/mail-core/src/pins.ts) through the account's encrypted
vault. Commit locally first. Run `synchronize()` after edits, on activation
and on reconnect. A conflicting rename keeps a copy, a stale deletion fails
and an Unpin wins a timestamp tie. No search index or result is synchronized.

[Snoozes](../../native/mail-client/Sources/MailEngine/Queries/Snoozes.swift) share that store and
its sync pass, which sends each of them also when another cannot be read. Each Thread has one sealed record with its Profile, its connection and that
connection's epoch, the Thread, its newest message, Gmail's history ID and the Thread's other Inbox
messages, which Gmail can still report as added, the due instant, or none when it waits for a reply,
and the time and the identity of the change. A mailbox that is added again, or that moves to another
Profile, therefore starts without Snoozes. A connection that adopts the published epoch remembers
its earlier ones, so that Snoozes saved before then move along. The later change wins on every
device, the greater identity decides between two of the same moment, and ending a Snooze keeps the
record as ended. A new time also keeps the newest message and the history ID of the Snooze it
replaces, because another device can have chosen that one with mail that this device did not read
yet. The worker hides an active Snooze's Thread from the Inbox and lists it in Snoozed, also after
its last Inbox message was archived, and its search and folders keep it. A draft offers no Snooze,
and a snoozed message that becomes one takes no new time but can still return to the Inbox.
Mail in a Drafts, Spam or Trash folder does not stand for the Thread there, nor does its copy in a server's `\All` folder.
The mailbox's own document keeps the snoozed mail that newer mail pushes
out of the 200 newest messages of the Inbox, for every provider, and what the provider says of
it later. Once older mail is read, it still keeps all Inbox mail that is snoozed and the 200 newest
messages whose Snooze ended, because the first list of the Inbox and the badge read no older mail. A
message that was snoozed from the older mail, and that the document never had, returns there and the
badge does not count it, as before its Snooze. When their change history expired, a new list does not say whether that mail still exists,
so the sync asks for each snoozed message that the Inbox, the opened folders or that document list,
and corrects all of them and the downloaded mail. Mail that a list dropped before its Thread was
snoozed is kept until the next step, which asks for it too. A snoozed message that only the downloaded older mail has is corrected when that
mail is downloaded again, as in All Mail. The sync also asks Microsoft where a snoozed message went
that left an opened folder, and keeps it when that is another folder except Junk or Trash, opened or not.
When Microsoft's list of folders does not have that folder, such as one that another client made
during the sync, the message is missing from Snoozed, and each later sync asks for it again until its
folder is listed, it moved on or its Snooze ended. The list has at most 250 folders. The same goes
for a snoozed message about which Gmail or Microsoft does not answer, and new mail does not wait for
that answer. Snoozed lists it as it was meanwhile. What is known to have left its Microsoft folder is
missing until Microsoft says where it is, and what is known to have left Gmail's Inbox does not
return there. A new list tells that only of mail as new as the 200 messages that it has, so an older
message that left can still return to the Inbox until the provider answers. Leaving it out instead
could hide mail that is due. What
the sync reads of a message also takes it out of an opened folder that cannot be read and still lists
it. The React Native app keeps none of this mail in the mailbox's document, so after a rollback to it,
Snoozed can miss such mail until older mail is downloaded again. It does keep the ended Snoozes and
Gmail's latest arrivals described below, which no download brings back, but adds none: a reply that
both comes and goes while that app runs does not end a Snooze. The sync also keeps snoozed mail that another client moves to an
opened Microsoft folder and that its 200 newest messages leave out, then or later, or whose folder
gives up its place among the eight cached ones. Junk and Trash keep none, and a deleted folder's mail
goes with it, also what was downloaded as older mail. What was read of a message in its new folder
stays when the list that it left, which can be read later, has no more place for it. An action on
this device can push mail out too, and so can newer mail in Gmail's saved lists. IMAP mail that moves to a folder which this device has not opened is missing from Snoozed
until older mail is read, and Microsoft mail that moves on from such a folder is corrected then. Other mail that a commit pushes out is kept until the next commit, because it can be
snoozed while the first one is being saved, and until the Snoozes were read once. Lists leave it out unless it is snoozed, also when a
Snooze of it cannot be saved. The snoozed mail includes mail whose Snooze ended before newer mail
took its place, such as while the app was closed. Every view and search reads it as saved mail, and
the Inbox lists and counts it once its Snooze ends. Snoozed lists IMAP mail that waits to move to
another folder, but offers no change of it until it moved, nor of its copy in the `\All` folder. It
then lists the message under the UID that the server gave it, also before the new folder is read.
Where the server gave none, opening the message finds it by Message-ID, sender and subject
until then. An IMAP
Thread that only a UID names stays snoozed under the UID that this device's move gave it. A change
is listed at once, before it is saved. It belongs to the mail that was saved at that moment, later
changes wait for it, and one that cannot be saved is taken back alone, in the badge too. The mailbox
saves nothing else until then, so that a reply cannot come and leave the Inbox without being seen.
When the Snooze document cannot be read, the last one stays in force, the mailbox reports the
failure, and the next refresh reads it again. Until it was read once, the mailbox has no badge
count. The worker publishes again, and counts the badge again, at the next due instant, also of a
change that is still being saved. The badge counts this device's files alone, and a list that only a
Snooze changed is read from them too, so neither a Snooze nor a due instant waits for the server
check of a refresh. A newer message in the Inbox, or another one of the same moment, ends the Snooze
at once, and so does mail that Gmail adds later with an earlier date. An IMAP message that returns
to the Inbox gets another UID and can get a later date, so the record keeps a hash of the
Message-ID, sender and subject of each of the Thread's saved Inbox messages, and one that matches is
not new. The Message-ID alone can name another message. A returning message without a Message-ID, or
whose Message-ID this device did not know when it was snoozed, ends the Snooze when it returns: it
cannot be told from a reply, which must not stay hidden. The commit that saves such a message also
notes the end in the mailbox's
own document, even when only history keeps the message. The note stays until the Snooze document has
the end, and the next sync sends it. A Snooze can also reach a device after its answer. The worker
therefore compares each new Snooze once with all saved Inbox mail, and repeats that when it could
read only some of it, or when mail was being saved as the Snooze came. A commit can take a reply out
of the Inbox that another process saved. Each commit therefore first compares the Snoozes with
exactly the saved mail that it replaces, unless that was compared before. The worker saves an end found this way in
the Snooze document also while the mailbox waits for a new sign-in and cannot be written. The Gmail
document keeps the history ID of the last message that Gmail added to each Thread in the Inbox, for
at most 1,000 Threads, and not for messages that the first listing or the recovery of an expired
history found, because that message can leave the Inbox before the Snooze arrives, or have an
earlier date. A message that another client archived before this device read it counts when Gmail's
history says that it left the Inbox. A message that Gmail lists as sent never ends a Snooze, also
when the person addressed it to themselves. The Inbox copy that other providers keep of such a
message does. A draft that another client keeps in the Inbox ends none. A reply that a Mail Rule files
as it arrives still ends the Snooze. Other providers give no such order, so there, and for a Gmail Thread beyond those
1,000, a Snooze that arrives after its reply has left the Inbox stays. Older mail that returns to
the Inbox does not end a Snooze. The mail provider never learns of a Snooze, and nothing notifies
the person when one is due yet ([#851](https://github.com/unwired-dev/product/issues/851)).

Bulk selection uses scoped IDs. Apply Archive, Trash or the read toggle once
per connection. Each worker saves its intents together before reporting success.
Read the changed count and failures separately. The initiating window can undo
removals from the Inbox while the receipts are current. A later move of any
message in a group invalidates that group's Undo, including across windows.
Actions on unrelated messages in another window leave it available. Each edit of
a search opens a new coordinator, so the window keeps its latest Undo in one
[WindowUndo](../../native/mail-client/Sources/MailEngine/Queries/WindowUndo.swift)
and passes it to each of them. Give another window, mailbox or Profile its own.
A search cannot make a change until the one before it is saved, or the older one
could replace the newer one's Undo. An Undo given before a search replaced the list
still runs, and the scene's notices report its failure.

A change has two waits, and only the first holds back the next command:

1. **Saving on this device.** The list shows the change at once through
   `MailboxProjection.previewing`, over whatever the mailbox publishes meanwhile.
   Every entry point withdraws its commands. After 300 ms the list says
   **Saving the change on this device…**. A failed save returns the message, reopens the
   reader that closed with it unless the person opened another message, and reports the
   failure. Nothing has reached the provider.
2. **Sending it.** Once the window shows the saved list, Undo and the other
   commands return. `SearchCoordinator.send` then reconnects the mailboxes
   that saved the change, and reports their failures once all have answered. A stopped change
   that the person retried or discarded meanwhile has nothing left to report. A later change or Undo queues
   behind it. Undo takes an IMAP move, or a Gmail or Microsoft Spam or Move to Inbox, that
   was never attempted out of the queue, and the rest is still sent. The reply can replace the list a command was given on: the mailbox
   refuses that command as `invalidated` or `conflict`, and the coordinator runs it again
   on the new list if the message still offers it, also when that list no longer shows the
   message or a search has closed the list. A refusal returns only its own message.
   Another save can also overtake a read the mailbox makes while it sends. The mailbox then
   reads again and keeps sending, so the change neither fails nor waits for the next refresh.
   A move to Spam, or a move or Undo that takes mail out of Spam or Trash, first asks the provider
   for the message again. It leaves a Draft alone, and Not Spam, Move to Inbox and Undo of either
   Spam change also leave mail that another client has moved.
   A move to another connection is the exception: it cannot queue behind the message's
   own unsent change, so its first wait also covers sending that change.

#### Recent bodies

[`prefetchStep`](../../native/mail-client/Sources/MailEngine/Reader/BodyPrefetch.swift) reads recent
Inbox mail before anyone opens it, so that its row lists the same text
([#4855](https://github.com/unwired-dev/product/issues/4855),
[ADR 0012](../adr/local-mail.md#amendment--2026-12-29)). After every synchronization, the account
runtime reads one message per step, in the lane that also downloads history and before the rest of
that history. It selects the messages of the last 30 days among the newest 200 cached Inbox rows of a
Gmail or Microsoft connection. It skips a message that a cached Junk or Trash view also lists, or
that the Inbox history has seen leave: Microsoft's folders are read one after another, so a message
that moves meanwhile keeps its Inbox row until the next synchronization. An entry in `previews` says that a message was read, also when its
text equals the provider's preview, so neither a relaunch nor an evicted body causes another
download. A body that is already saved is used without a request, except a Microsoft body that was not
saved as a sent message, which [is read again](#bounded-message-reads).

A step starts only while nobody waits for a body, and leaves two of the account's four loads free.
It waits for a free load and for the lane without holding either, so neither a synchronization nor an
open waits for a step that has not started. A push continues these steps, but not a history pass that
stopped. The worker keeps that state, so the next account runtime continues the steps alone, also
after a synchronization that the replaced one started. A poll continues both.
Inbox mail that opening another Gmail folder finds is read after the next push or poll.
The saved body leaves out Inline Images, and also the attachment list or invitation when those need
a request of their own. Opening the message that is being read waits for that read, and then asks
only for what is missing. Opening it later asks the provider for the message again.
Until then, a message that shows only Inline Images lists no text, not its plain alternative.

The steps end until the next synchronization when no message is left or a read failed. A refused
sign-in and Gmail's usage limit are shown and pause the mailbox as for any other request. When
Microsoft asks to wait, that is shown as a failed synchronization. All three stop history too. Any
other failure is not shown, and the row keeps the provider's preview. A message that failed goes after the
others and is given up after three failures until the app restarts. Text read this way is saved with
the mailbox once, when the steps end, or with an earlier commit. The open lists show it after every
20 messages and at the end, because a search or folder window asks Unwired's server about this
device each time it reads its mail again.

#### Saved history and sync status

Both pilot apps use one [InboxModel](../../native/mail-client/Sources/MailPresentation/MailPresentation.swift)
per window. It passes the selected view and Pins to `SearchCoordinator.observe`.
At the end of the list, pass the projection’s `nextPage` back to `showOlder`.
Each token advances just that subscription once. Each step reads up to one more
saved segment per routed folder. A segment can overlap the recent list or
contain no matches. Keep requesting pages while the end remains visible.
While the list has no rows, `MailWindow` requests pages itself, because SwiftUI does not run the
task of a zero-height view at the end of an empty list
([#4906](https://github.com/unwired-dev/product/issues/4906)).
A new revision rebuilds the revealed range with the latest changes. Gmail and
Graph keep the displayed pass while its replacement downloads. IMAP checks
the folder and UIDVALIDITY. Search and Pins scan saved history independently
of scrolling. A missing segment leaves the other results and reports a gap.

The worker derives one coverage record for the scheduler, list and search.
The projection combines only the shown connections. Following the
[Sync Status Capsule](../gmail-inbox.md#sync-status-capsule), a failure replaces
progress. Show a Gmail pause only when every affected connection is waiting
for Gmail. Show its retry time for a single pause. Locked or failed storage
beside a pause keeps the attention summary on all three platforms. Count
each affected connection once. A failed storage read withdraws that
connection’s rows until it can be read again. For progress, count connections
checking mail or downloading history and combine downloaded counts against
known positive totals for incomplete passes. A completed pass adds no weight.

The worker uses the same Gmail deadline for status and request admission.
Following [Gmail’s usage limit](../gmail-inbox.md#gmails-usage-limit), a future
time from Gmail blocks manual and automatic retries. Without a future time,
automatic wakes, queued changes and backfill wait one minute, doubling after
each consecutive limit up to 30 minutes. A limit during backfill keeps that
sequence until the pass finishes, and so does one while recent bodies are read. A limit on queued
changes keeps it until the queue drains. A manual Inbox refresh can retry earlier without resetting
any of these sequences. A refused grant ends the pause and needs attention.
The account runtime keeps each connection's wait, so a worker that replaces another
keeps Gmail's time. Until then, registration verification skips that connection,
push watch renewal waits, and a queued move from or to it spends no attempt.
Removing the connection, or a grant it needs again, ends its wait.
The local delay stays out of the displayed status. A superseded storage read retries once
and leaves newer rows visible if commits continue to overtake it.

The Swift Mac, iPhone and iPad hosts show that summary in the capsule and its
details ([#845](https://github.com/unwired-dev/product/issues/845)), with these
differences from the maintained clients:

- The maintained mobile summary can hide a storage failure beside a Gmail
  pause. The Swift hosts follow the documented rule above.
- The details are plain rows. They become an inset group with bold titles and
  green checkmarks while Gmail pauses a shown connection, as the frames draw them.
- On Mac the details open in the system popover, which has an arrow.
- At the accessibility text sizes **Try Again** moves below its text, and iPhone's
  paused capsule sits above the search bar instead of in Filter's place.
- For a refused grant, **Allow Gmail Access**, named for its provider, closes the details
  and asks the provider for access again. **Enter the Password…** opens Email Accounts in
  Settings, on Mac with the password form. On Mac both move below an address that is too long
  to stay beside them.
- On Mac the capsule says **Sign In…** instead of **Try Again** when signing in can repair every
  problem. For one mailbox it does the same as the action in the details, and for several it
  opens the details. A refused mailbox that signing in cannot repair, such as an IMAP mailbox
  without SMTP settings, keeps **Try Again**.

A pull, **Refresh** (⌘R) and **Try Again** call `InboxModel.synchronize`. It asks
the chosen connections at once, skips those waiting for a time that Gmail named,
and counts the rest as updating until their attempt ends. Other connections in the
window keep their queue, history and notices. Each connection's host closure calls
`ApplicationSession.retry`, which confirms only that connection's access if a start
without a network left it unconfirmed. `RefreshCoordinator.retry` then runs one manual
pass, and restarts a history pass that stopped while the app is active. A person who
joins a pass already asking the provider shares its result, and one still waiting for its
turn becomes manual. A provider signal during the manual pass is automatic work, so it
keeps Gmail's wait. When one connection's attempt replaces the runtime, unchanged
mailboxes keep their workers, so their requests finish and their failures stay reported.
The next runtime joins those passes and can cancel them. It resumes only the
history that was running, and the window keeps its notices. An activation that was
under way starts again with that runtime. An open composer's last text is journaled for
recovery, and a Mac window that reopens a label or folder reads it only if it was never
read and its mailbox has no failure or wait. Workers made because the account changed ask
their mailboxes automatically.
[Window and scheduler traces](../../native/mail-client/Tests/MailClientTests/QueryTests.swift)
exercise the shared adapter, including repeated message IDs, Profile changes,
storage recovery and one Archive effect across two windows.

#### Categories and Mail Views

After each synchronization, history download, opened folder and correction, the worker [categorizes](../../native/mail-client/Sources/MailEngine/Categorization/CategoryAssignments.swift)
saved mail received since the connection's first one began. Earlier mail stays
Uncategorized, as do Drafts, sent mail, Spam and Trash. The pass covers the saved
windows and each history page once, so mail in a folder nobody opened is included. The
[rules](../../native/mail-client/Sources/MailEngine/Categorization/RuleClassifier.swift)
behind [ADR 0007](../adr/categories.md#adr-0007-classification-engine-interface)
read the sender, subject, preview and whether a mailing-list header is present, in
English and Czech. When those are not enough they read a body that is already saved.
No body is fetched and no server is asked, not even for the device check that opening a
body makes. Such a message is tried again after a body is saved. IMAP rows
have no preview and only opened IMAP bodies are saved, so more of that mail stays
Uncategorized.

The [Category file](../private-inbox-storage.md#gmail-mailbox-cache) keeps System
Categorization, added Categories and removed Categories apart for each message. The
rules here never categorize a message that has an entry again; only a correction or
Private Sync changes it. `SearchCoordinator.correct`
records only the Categories the person changed from what the row showed. A write that
loses a conflict is applied again to the document that won, where a removal the person
had not seen wins over adding that Category. Each synchronization reads the file again
to show another process's corrections. An unreadable file is reported in the
connection's coverage as `categoryFailure` and is never replaced. An IMAP
message is named by its folder and UID, so copies with one Message-ID stay apart. Its
Categories follow a move that the server confirmed with a new UID, as does a correction
made on a row that had not caught up. When that UID is
missing, or another client moved the message out of the Inbox, a correction follows it to
the only saved copy with its Message-ID outside the Inbox.

Passes run one at a time beside mail work, so an opened folder or a correction never
waits for Private Sync. Only `refresh` waits, after its own work is done. Through
[CategorySync](../../native/mail-client/Sources/MailDomain/Categories.swift) a pass:

1. Loads the sealed records of new mail, of unsent changes, of the messages a window
   has shown and of mail that left the IMAP Inbox, each also under the identities it had
   before a move. It compares the newest
   100 shown messages, and the last 200 that another app or device took out of the Inbox,
   every time. It compares the others, and moves whose destination the server did not name,
   once they are known, at most 400 a pass. Each pass also compares again the 100 of them it
   compared longest ago. A correction made on another device to such mail can thus take
   several refreshes to appear.
2. Merges them by the Category Conflict Rule. The first System Categorization stands,
   changes to different Categories merge, and a removal wins over adding that Category
   until a choice made knowing the removal replaces it.
3. Categorizes the new mail that has no record.
4. Writes each unsent change over the record it read. A write that another device beat
   stays unsent and merges in the next pass.

When Private Sync cannot be reached, new mail is still categorized here, and the
conditional write later keeps the record that was stored first. Each removal has an
identity, and both the Category file and the record keep the ones a later choice replaced.
The merge therefore needs only the two copies, so a stored write whose reply was lost
undoes no later correction on any device. A record that does not open is never replaced.
It leaves new mail Uncategorized and withdraws a System Categorization made here before
the record was read, also after the message moved. The connection's Category file remembers each move, so a correction
that another device stored under the earlier identity joins the message where it is now.
Records of messages that moved or left stay in Private Sync. A record belongs to the
connection's epoch, so a mailbox that is removed and added again starts without the
earlier ones, and an unpublished connection does not synchronize Categories yet. A pass that learns
this device was removed closes the account's windows, as a provider read does. It also
does when other work found the removal first, and whether or not the purge succeeded or could
start, as on a locked iPhone, unless another device has signed in to the account since.

[MailViews](../../native/mail-client/Sources/MailEngine/Queries/MailViews.swift) holds
the ordered views and Important's Categories. Filter the window's projection with
`filtered(by:in:)` and keep requesting pages while the end of the list is visible,
because an older page can add a match. For the counts, call
`SearchCoordinator.savedMail` and then `unreadThreads(in:)`, so scrolling does not
change them. That call reads every saved page of both history passes, so make it after changes settle. When
a connection's coverage is incomplete, its count is not a total. Keep the selected
view in the window, start on `.all` and pass it through `resolved` when the
configuration changes. `MailboxSelection` is the mailbox scope, not a Mail View.
`PreferenceStore.mailViews(profile:)` reads the Profile's configuration from its Inbox
preferences. Change it with `selection`, through `.importantCategories` or
`.mailViewSlots`, which sync and conflict like the other fields.

#### Aggregation workload

Run the 250-Thread workload separately from the other tests. It reads five
warm encrypted files with 50 messages each across Gmail, Graph and IMAP,
including repeated IDs. Release reports 50 samples of aggregation and Thread
labelling plus the longest interval between main actor probes. Compare with
the [local budgets](../agents/native-validation.md#performance-qualification).
This does not measure rendered interaction or qualify a physical device.

```sh
zsh scripts/with-native-build-lock.zsh swift test --package-path native/mail-client --force-resolved-versions -c release --filter unifiedInbox250Threads
```

### Background execution and notifications

The opt-in registration builds retain one [RefreshCoordinator](../../native/mail-client/Sources/MailEngine/Background/RefreshCoordinator.swift)
for the current account and its workers. Activation, the five-minute poll,
IMAP IDLE and system refreshes share work per connection. A Gmail push
supplies only its opaque route. The coordinator resolves it again before
refreshing and reads all saved Inboxes again for the badge. Each connection's
progress uses the same [coverage and status](#saved-history-and-sync-status)
as the window observing its worker.

The coordinator also decides when [Drafts synchronize](../drafts.md#continuing-on-another-device),
so both apps do it at the same times: on activation, each poll, a person's retry, a
replaced runtime, and the move to the background. The apps only report those events.
Opening Drafts asks the shared `DraftRepository` directly. A request made during a pass
starts another after it, because suspension can make the running pass fail.

A quarantined connection, whose Mail Profile is missing or being removed, keeps a
worker that syncs, sends and takes push wakes, as the
[ADR](../adr/profiles.md#replacement-connection-bound-routing-amendment--2026-10-17)
requires. Its scope has no Profile, and the coordinator's public `workers` leave it
out, so windows, badges and alerts never show its mail. Settings still lists it, so that it can
be removed. Its queued changes keep the
assigned Profile, so they continue when the Profile returns. Each activation or poll
restores the session until then. A push keeps the warm runtime. A registration that
cannot be read still fails.

[NotificationPolicy](../../native/mail-client/Sources/MailEngine/Background/NotificationPolicy.swift)
receives unread arrivals after each provider commit. The vault opens the
connection rule and checks ownership against Private Sync. The device credential
alone reads those records, so an alert needs no current Product Sign-In: a warm
runtime keeps an expired one, and Sign in with Apple has none after a relaunch
([ADR 0062](../adr/outbox.md#notification-rules-amendment--2026-12-30)). A hidden mailbox,
unreadable policy or stale generation suppresses the alert. The Profile’s
Quiet Schedule uses local wall-clock minutes, including the start and
excluding the end. Equal times quiet the whole day. A quiet period in either
the local or published encrypted preferences suppresses new mail alerts.
Local reminder scheduling checks the due time against saved quiet periods.
Mail refresh and badge counts continue. Show Sender and
Subject follows [ADR 0077](../adr/0077-remove-friction-that-privacy-does-not-require.md).
Archive and Mark as Read resolve the listed message in the current connection
incarnation and use the worker's durable queue. Only locally owned reminders
for listed Drafts enter the system schedule, at their saved instants, and only
while the reminder's Profile still owns the Draft's connection, so a quarantined
connection's Drafts post none. Locked stores leave the schedule and incomplete
badge count alone. An owner that cannot be read leaves the schedule alone too.
One refused request doesn't stop the others in its batch. Refusals go to
[error reporting](telemetry.md#swift-client).

The Mac application owns execution through last-window close. Its poll
survives a locked Keychain and restores the account after unlock. Mobile
drops the poll on suspension. Only activation and bounded delivery time
resume the [Outbox](#gmail-outbox).
Expiry pauses new handoffs before returning time. It ends only the time of the
runtime that took it, not that of one that replaced it. A push or Inbox task
cannot start delivery. If one replaces the runtime while the app is open, the
new runtime continues delivery and observation. The host reuses the maintained
[refresh](../../apps/mobile/src/freshness.ts) and [delivery](../../apps/mobile/src/delivery.ts)
task identifiers. A refused background task request or APNs registration is
made again at the next foreground or launch. A failed relay step stays due,
so the next activation or poll registers it again.

Set the existing `UNWIRED_GMAIL_PUBSUB_TOPIC` when generating
a registration project with development push entitlements. Sign both hosts
for the shared sandbox bundle ID `dev.unwired.pilot.mail`. Use a separate
development deployment with its relay's `APNS_TOPIC` set to that same ID.
Leave the release deployment on `dev.unwired.mail`. Distribution
signing and live APNs still need [qualification](https://github.com/unwired-dev/product/issues/4293).
The ordinary pilot has no push entitlement. The platform steps
[#4290](https://github.com/unwired-dev/product/issues/4290) and
[#4291](https://github.com/unwired-dev/product/issues/4291) own permission UI,
window navigation and composer interactions, including typed replies.

### Gmail Outbox

Retain one [OutboxProcessor](../../native/mail-client/Sources/MailEngine/Delivery/OutboxProcessor.swift)
per account from `DraftRepository.outbox()`. Give `admit(_:profile:)` the
acknowledged Save from that repository. If Save adopted a different version
from another window, show the new version before accepting a new Send.
[MailContent](../../native/mail-client/Sources/MailContent/OutgoingMessage.swift)
renders the semantic Draft once. Admission exchanges the unchanged Draft for
its MIME segments, verified asset references, connection epoch and ten-second
Undo deadline in one encrypted revision. Undo restores that Draft. After a
claim request or once sync may have retired the original Draft, Edit uses a
fresh ID so a delayed deletion cannot remove the restored message. Editing
an unknown outcome requires explicit acknowledgement.

Call `resume()` on permitted execution, mailbox readiness or a retry opportunity
and `pause()` on expiry. Keep this lifetime independent of window subscriptions.
Each queued retry waits 30 seconds or until activation. One message’s timer
cannot shorten another’s delay or repeat an inconclusive Sent check.
The processor rechecks verified mailbox access before requesting the opaque
Convex claim. That check waits while a Draft sync or session command holds the
registration, so contention does not skip its device revocation query. The
vault rechecks device trust, the Gmail grant and execution permission at
submission. A lost claim reply repeats the claim. A durable handoff without a
saved answer goes to [Sent reconciliation](../../native/mail-client/Sources/MailEngine/Delivery/DeliveryReconciler.swift).
The same processor keeps a live answer in memory after a refused write and
retries saving it without another submission. It knows the message of that answer only
by a fingerprint, so an answer that arrives after a removal or a sign-out keeps no mail
in memory. Why Try Again did not send a message is kept the same way. The repositories of one account share the Drafts and Outbox that they last saw, which
answer when storage cannot be read after a lost reply. The commit that discards a removed mailbox's
messages replaces them, and a sign-out drops them. A Sent check waits with only the identifiers that it looks for, and after a
sign-out no late answer is kept. `SessionCoordinator.outbox`
keeps this processor for the next runtime, also after a failed restoration.
Adding, removing or moving a mailbox ends its access. Its replacement takes over
the answers that it cannot save, also one that is still to come. Until that answer,
the message stays Sending without a Sent check or Try Again. A handoff with no live
submission or answer, such as one that a quit app left, becomes unknown. Saving
an unknown outcome also triggers its first Sent check. [Scheduled Send](../adr/outbox.md#adr-0076-deliver-scheduled-sends-from-any-trusted-device-or-the-provider)
has separate authority and cannot execute this queue.

The [interruption tests](../../native/mail-client/Tests/MailClientTests/SendTests.swift)
compare provider effects with controlled storage, claims and Gmail. The
[hosted test](../../native/private-inbox/integration/DraftRepositoryTests.swift)
exercises encrypted storage, credential renewal, expiry and device revocation.
The [maintained Outboxes](../outbox.md) still serve release and rollback.

### Gmail beta qualification

For [#4282](https://github.com/unwired-dev/product/issues/4282), record each
host, build revision, OS, toolchain, date and result separately for these checks.
Keep failures and skipped steps visible. A safety failure blocks sign-off.

1. Run the [package tests](#build-the-pilot) for deterministic Archive replay,
   interrupted claims, lost replies and conflicting Sent matches.
2. Run the [hosted storage suite](../private-inbox-storage.md#verification)
   on iPhone and iPad Simulators and a development-signed Mac. Verify
   [gmailFromRegistrationThroughDelivery](../../native/private-inbox/integration/GmailBetaTests.swift)
   ran on each. It uses the Keychain, encrypted files and native text control.
   Google, Convex and Gmail replies are synthetic. A failed refresh restores
   cache-only access. A miss cannot renew credentials or fetch mail. After
   verification, search finds the history arrival and the reader fetches its
   separate text part and lists a file before Download. Offline restore reads
   both body and file metadata from the encrypted cache. After verification,
   Archive survives a Gmail outage and restart.
   Undo restores the Draft. Reopening after a claim outage permits one MIME
   upload with To, Cc, Bcc, both alternatives, the final edit and attachment
   bytes. After a lost reply, the next session matches the uploaded boundary
   in Sent. Another restart must retain one receipt without a second upload.
   These restarts rebuild services in the same process.
3. Keep the [signed Inbox journey](../native-journeys.md#swift-inbox-pilot)
   separate for visible WebKit and process relaunch checks. The Debug
   `--testing` build and its Archive trace still serve that comparison.
   `UNWIRED_LIFECYCLE_PATH` selects the warm-cache workloads on
   [mobile](../../apps/mobile/native-tests/performance/WarmCache.swift) and
   [Mac](../native-journeys.md#swift-mac-warm-cache-comparison). Retire those
   fixtures and switches only when the replacement hosts cover the same
   comparisons and the [last-consumer audit](https://github.com/unwired-dev/product/issues/4300)
   clears them. The separate `--registration` build owns real callbacks.
4. An authorized operator runs the [signed Gmail checklist](../qualification/swift-gmail-beta.md)
   on each integrated host. Only this step can verify real consent, physical
   lock and unlock, process death during delivery, recipient copies and Gmail
   Sent evidence. Record the results against [#4282](https://github.com/unwired-dev/product/issues/4282).

### Pilot Inbox worker

The account supplies one [MailboxWorker](../../native/mail-client/Sources/MailEngine/MailboxWorker.swift)
per admitted Gmail connection and its resolved Profile. Each window opens its own
subscription and closes it before changing Profiles. Its rows belong to that
subscription, and its Undo receipt to the window. Closing the last window leaves the durable queue
available to the account. A Profile reassignment invalidates the vault handle.

The worker opens the [v1 document](../../packages/mail-core/src/mailbox-document.ts)
before asking Gmail. `refresh` on a new connection captures the profile history ID
before listing. The [reader](../../native/mail-client/Sources/MailEngine/GmailReader.swift)
fetches at most four metadata records at a time. Each 50-message Inbox page
commits its rows, seen IDs and continuation together. The newest 200 stay
in the document. An interrupted or expired listing keeps unverified cached
rows until the replacement fills the cache or finishes.

History advances to the last record on intermediate pages and to the mailbox
history ID on the last page. The worker reports unread Inbox additions only
after committing their metadata and notification boundary. A 404 starts a
new listing from the profile. The prior All Mail pass and its frozen changes
stay readable until the replacement completes.

The account can pause historical work between steps with `allowBackfill`.
Each [All Mail step](../../native/mail-client/Sources/MailEngine/GmailHistory.swift)
lists 100 messages or folds changes into at most 20 existing segments.
`GmailHistoryStore` uses the vault's existing encrypted segment commit and
read operations. A lost revision race retries from the winning document at
most twice. If other saves still come first, the step ends without a failure and
the account runtime tries again after 2 seconds, doubling after each such step
up to about a minute. Windows share foreground refreshes. Background work yields to
refreshes and explicit body reads. Cancelling the last caller of a refresh or
backfill step cancels its work, and the next one starts after that work ends.
A caller cancelled while it waits in a queue leaves it at once. Identical body
opens share the worker's load, with two body reads per connection and four per
account.
The hosted [history test](../../native/private-inbox/integration/HistoryTests.swift)
interrupts and resumes Gmail, Microsoft and IMAP history over one encrypted store.

The [queue](../../native/mail-client/Sources/MailEngine/ActionQueue.swift)
saves each intent before publishing its projection. The account calls
`reconnect()` after intake and on network recovery. Cache-only access can
display pending work but cannot change it. One head per connection dispatches
in this process. It checks message and Thread identity, verifies user label IDs
and records each attempt before sending. A label recreated under the old name
cannot receive that action. A lost reply leaves the attempt durable for
reconciliation. Permanent refusal is saved before restoring provider labels
and projecting the remaining queue. After five attempts, only reconciliation
or explicit Retry or Discard can release the head. Recovery uses its ID and
retains the attempt history. A manual Retry permits one more attempt.
Failure, even offline, leaves the original stop in force so Discard is
immediately available. The [replays](../../native/mail-client/Tests/MailClientTests/GmailTests.swift)
cover both choices and the queued edits that follow.

The [Mac Inbox](../../native/mail-client/Sources/MailPresentation/RecoveryNotice.swift)
lists each stopped queue head and cross-provider move for its Profile, even
in a window listing one folder. The worker publishes the command token,
operation and subject with the mailbox coverage. Windows share the worker’s
in-flight state. The notice disables both actions while retrying. Discard
of a cross-provider move removes only the source’s pending move, so the
message returns and any destination copy stays in place. See
[ADR 0015](../adr/providers.md#adr-0015-queue-provider-mail-actions-optimistically)
and the [approved states](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3608-62410).

Expo and React Native macOS still use [the maintained store](../../packages/mail-core/src/inbox-store.ts)
and its Gmail reader, history and action modules. Keep both paths and their
provider checks through [qualification](https://github.com/unwired-dev/product/issues/4293)
and [retirement](https://github.com/unwired-dev/product/issues/4295).

### Compare Archive across restarts

The [versioned trace](../../native/mail-client/Tests/Fixtures/archive-v1.json)
defines two synthetic Gmail connections with the same provider message ID,
their commands, replies and independent expected outcomes. One loses connectivity
before Archive takes effect. The other loses both the Archive and Undo replies
after Gmail applies each change. A cache-only restart must preserve pending
work. Reconnection must reconcile an applied change before trying it again.

Run the package test above to compare the
[maintained store](../../packages/mail-core/scripts/replay-archive.ts) and
[Swift worker](../../native/mail-client/Sources/MailEngine/MailboxWorker.swift).
At each command the [test](../../native/mail-client/Tests/MailClientTests/ArchiveTests.swift)
compares visible, saved and provider Inbox membership for the target, pending
actions and attempt times, action revisions, mutation requests and effective
changes. A revision counts a commit that changes the queue, excluding unrelated
history and freshness writes. At restart the Swift test rebuilds the worker
and reopens a temporary file containing only synthetic data. The separate
[hosted test](../../native/private-inbox/integration/GmailBetaTests.swift)
reopens a queued Archive through the encrypted vault with controlled Gmail
replies. Neither test qualifies live Gmail or the signed device workload.

Only the tests and the [signed test apps](#signed-inbox-pilot) select the trace. The maintained adapter reuses
`testing/gmail-mailbox.ts` for Gmail and its cache. The build and journey lists
in [mock-mail-scenarios.json](../../scripts/mock-mail-scenarios.json) still
serve the maintained hosts. Their preview seeds, registration relay, native
storage and provider checks cover different boundaries. Keep those fixtures
through [host retirement](https://github.com/unwired-dev/product/issues/4295).

### Signed Inbox pilot

Generate a separate Debug project for [#4273](https://github.com/unwired-dev/product/issues/4273).
Use an installed Mac development profile covering `dev.unwired.mock.pilot.mac` and
the signing team from [Mac signing setup](../private-inbox-storage.md#native-wiring-and-signing).
The Simulator app uses `dev.unwired.mock.pilot.mobile`. Keep signing on for both.
The ordinary project, Release archives and maintained apps do not select a scenario.

```sh
UNWIRED_MAC_PROFILE="<installed profile path>" UNWIRED_DEVELOPMENT_TEAM="<team>" \
  mise exec -- ruby apps/apple/create-project.rb --testing
for scheme in UnwiredMobile UnwiredMac; do
  destination='generic/platform=iOS Simulator'
  if [ "$scheme" = UnwiredMac ]; then destination='platform=macOS'; fi
  mise exec -- zsh scripts/with-native-build-lock.zsh xcodebuild \
    -project apps/apple/PilotTesting.xcodeproj -scheme "$scheme" \
    -configuration Debug -destination "$destination" \
    -derivedDataPath "$PWD/apps/apple/DerivedData" \
    -onlyUsePackageVersionsFromResolvedFile build || exit 1
done
```

[The test composition](../../apps/apple/Shared/PilotScene.swift) substitutes registration
and Gmail. It seeds two isolated encrypted mailboxes from the Archive trace, with
50 synthetic messages and cached bodies each. Only the controlled provider's synthetic
membership and counters live outside the vault. Each connection owns a worker.
[MailPresentation](../../native/mail-client/Sources/MailPresentation/MailPresentation.swift)
subscribes per window. It clears the selection when the message leaves the Inbox or
the subscription ends. The worker checks the subscription before and after the
encrypted body read. Only [MailContent](../../native/mail-client/Sources/MailContent/MailContent.swift)
output reaches the [nonpersistent reader host](../../apps/apple/Shared/IsolatedDocument.swift).
The view never navigates. [MessageLinks](../../native/mail-client/Sources/MailPresentation/MessageLinks.swift)
gives each link an address that means something only to the app, and opens the
destination outside the view as [Links and blocked remote content](../gmail-inbox.md#links-and-blocked-remote-content)
describes. A link's access check reads only this device, so the backend learns of no
link that a person points at or opens. Remote images load as
[below](#remote-images). On Mac, once a document
loads, the pilot prepares one blank view with a fresh nonpersistent store.
The next selection takes it only when ready. A view that displayed mail is
never reused. The [Mac benchmark](../native-journeys.md#swift-mac-warm-cache-comparison)
measures the cost across both connections.

The interactive iPhone pilot includes a [Reading UI test](../../apps/apple/Tests/PilotReadingTests.swift).
Generate the project with `--testing` alone. On a fresh iPhone simulator the
test opens the same unread message twice, first with Personal set to Manually
and then to Immediately. It checks the Inbox row after each opening.
The [link UI test](../../apps/apple/Tests/PilotLinkTests.swift) runs on iPhone and iPad. It opens
a link by touch and from its menu, then cancels and proceeds past a suspicious one.
Safari opens, but the destinations are synthetic.
The [slash menu UI test](../../apps/apple/Tests/PilotSlashMenuTests.swift) runs
on iPhone and iPad. It moves through every command with the arrow keys, rotates
the device and filters, and checks that the highlighted command stays in view.
The [sign-in UI test](../../apps/apple/Tests/PilotSignInTests.swift) runs on
iPhone and iPad. It returns from Sign In to Welcome, then signs in and checks that
Add This Device replaces Sign In. It launches with `-MobileFixture signin`, which
opens the `signin` fixture below without another project. With `-MobileFixture password`
it also enters a new password for a refused IMAP mailbox. The fixture contacts no server and
always shows a refusal. With `-MobileFixture removal` it checks what **Remove…** asks for a
mailbox with and without unsent messages, and that **Review Work** opens the Outbox. The
fixture removes nothing. The [launch test](../../apps/apple/Tests/PilotLaunchTests.swift) keeps
the CPU busy with 150 threads and checks that the Inbox opens on iPhone within six seconds of the
launch, and that the iPad sidebar opens within ten in five launches. On iPhone and iPad it ends the app while a message is on screen and checks that the
message reopens. It also checks that the iPhone command hint keeps its close button 8pt inside its
card, at the default and the largest text size.
The [composer accessibility test](../../apps/apple/Tests/PilotComposerAccessibilityTests.swift)
audits the composer for controls without a name, before and after it has a recipient.
The [Settings text size test](../../apps/apple/Tests/PilotSettingsTextSizeTests.swift) checks
that Settings icons keep their default size at the largest text size, on iPhone and iPad. It checks
the same for the bottom bar's round buttons, and on iPad for the two Back buttons in Settings.
It also checks that Verify Alias shows a long address on several lines at the largest text size,
and on one line at the default size. That check launches with `-MobileFixture alias`, whose
mailbox can verify one.
Another check turns on a filter and checks that the two lines of its summary fit in their capsule.
The [editor accessibility test](../../apps/apple/Tests/PilotEditorAccessibilityTests.swift)
runs on iPad only. It audits Delete in Signatures and New Template in Templates for touch
size and contrast, in Light and Dark.
The [form keyboard test](../../apps/apple/Tests/PilotFormKeyboardTests.swift) runs on iPad
only. In landscape it checks that every text field and button of Other IMAP Account and the
new password form can be reached above the on-screen keyboard while it stays open.
It also rotates the iPad with Other IMAP Account open and checks the 28pt below the buttons.
The [search test](../../apps/apple/Tests/PilotSearchTests.swift) runs on iPad only. In portrait
it checks the place of the Search button, that it closes Mailboxes and that the field takes typing at
once. In landscape it checks the field's height at the largest text size.
The [unsubscribe test](../../apps/apple/Tests/PilotUnsubscribeTests.swift) runs on iPhone
and iPad. It chooses Undo eleven seconds after an unsubscribe request and checks that an alert
reports the failure, in portrait and on iPad also in landscape. It launches with `-MobileFixture unsubscribe`,
which opens a mailing list message over the app's own Outbox. Nothing leaves the process.
The [invitation tests](../../apps/apple/Tests/PilotInvitationTests.swift) launch with a fixture.
On an 11-inch iPad only, `-MobileFixture invitation` checks in both orientations that the organizer's
time and the response address wrap to a second line under a short message. On iPhone and iPad,
`-MobileFixture response` answers the invitation from an iCloud mailbox through the app's own Outbox.
Its in-memory mail server takes Accept, never confirms Maybe and refuses Decline.
With `-DeviceCalendarFixture device` another test allows access in the system's alert, adds the
invitation to the simulator's own calendar and opens it in Calendar.
A third refuses access and checks that the card says so and still takes a response.
The [folder test](../../apps/apple/Tests/PilotFolderTests.swift) runs on iPhone and iPad.
It launches with `-MobileFixture folder` and checks that an iCloud folder lists a message that
only its saved history holds.
The [calendar test](../../apps/apple/Tests/PilotCalendarTests.swift) runs on iPhone and iPad.
It opens an event from Calendar and returns to the Inbox, connects a first calendar, and signs in
again for an expired one. `-CalendarFixture` chooses the [state](../google-calendar.md#checks).
Run one test with `-only-testing:PilotReadingTests/<class>`, the
[native validation guide](../agents/native-validation.md) and the simulator's
UDID in `DEVICE_ID`.

```sh
mise exec -- zsh scripts/with-native-build-lock.zsh xcodebuild \
  -project apps/apple/PilotTesting.xcodeproj -scheme PilotReadingTests \
  -destination "id=$DEVICE_ID" -derivedDataPath "$PWD/apps/apple/DerivedData" \
  -onlyUsePackageVersionsFromResolvedFile -parallel-testing-enabled NO test
```

When you build or restyle a screen, compare it with its frame after the first
layout pass, before you add behavior and tests. Render its preview, or capture
the pilot, at the frame's size in Light and Dark. Run
`mise exec -- bun run design-judge:diff --frame <frame.png> --app <app.png> --out <dir>`
on each pair, with `--scale-frame` and `--scale-app` when their pixels per point
differ, and fix the position, size, type and color differences. This early
check does not replace the [design judge](../agents/design-judge.md), which
needs captures of the running app.

The testing project has whole-screen previews for the
[Mac](../../apps/apple/macOS/Previews.swift) and for
[iPhone and iPad](../../apps/apple/iOS/Previews.swift), over the pilot's
synthetic mail. Generate it with `--testing --mobile-fixtures=inbox` to get the
Inbox frames' mail. In Xcode, open the project, select the `UnwiredMac` scheme
with My Mac or the `UnwiredMobile` scheme with a simulator, and open that
platform's `Previews.swift`. Show the canvas with Editor > Canvas, resume the
preview if it is paused, pick the screen's tab and choose Light or Dark under
Canvas Device Settings. An agent can render a preview
through `xcrun mcpbridge`: open the project with `XcodeOpenWorkspace`, select
the platform's scheme and call `RenderPreview` in `interactive` mode, with its
`Color Scheme` variant for Light or Dark. Xcode asks a person to approve each
new agent and folder. Reopen the project after generating it again. Xcode's
preview builds skip the native build lock, so run the agent's command through
`scripts/with-native-build-lock.zsh`. Add a preview with sample data for each
new screen or state.

For populated mobile fixtures, generate the testing project with
`mise exec -- ruby apps/apple/create-project.rb --testing --mobile-fixtures=inbox`
or replace `inbox` with `search`, `reading`, `thread`, `invitation`, `series`,
`meeting`, `ambiguous` or `move`. Build the same Debug simulator scheme.
Each variant appends its name to the mock mobile bundle identifier.
Start with a fresh install to reset the local dates and encrypted mailbox.
The Inbox variant gives Personal two mailboxes with nine and three unread
messages. Choose All Inboxes to see both in Filters.
Open Ana’s Lisbon message for Commands, or open “Signing the lease
on Thursday” in Drafts for the local PDF. The unsent draft resets at launch.
Search for `lisbon` in the Search variant for four matches. The iPhone has a
second mailbox for widening the search. The iPad uses one mailbox for the
scope-free search state. In the Reading variant, open Lindqvist Studio’s
“Invoice 2026-114” and choose Message Zoom from More. Starting at 100%, three
Zoom In steps reach the approved 150% panel. The Thread variant saves the five
messages before Ana’s Lisbon message, one of them sent, so opening it shows the
approved six-message Thread. In the Invitation variant, open
Lena Fischer’s “Invitation: Q4 roadmap review” in All Inboxes. The cached
meeting names the Gmail address alone. The reader formats the Lisbon time
on the device. Choosing a response reports offline without queuing mail.
The Series, Meeting and Ambiguous variants show that invitation as a weekly
series, one meeting in a series, and an update that names no one meeting.
The Move variant gives Personal the Mac design's Gmail mailbox, with Receipts
and Travel, and its in-memory iCloud mailbox. Open Ana’s Lisbon message and
choose Move to… in Commands to see both mailboxes' folders.
Every Gmail fixture, on Mac too, answers a server search after six seconds. Only `timetable` and
`ferry` find messages there, which no fixture saves: one, and another behind More from Mail Servers.
Other words without a saved match end in No Results. The exception is the Move variant's All Inboxes,
where the iCloud mailbox fails a search for `tram` or `ferry`, so the list names the failure and offers
Try Again.
No variant supplies registration, provider
delivery or access to personal files.

The same testing flag accepts `settings`, `pending`, `signin`, `connect` and `recovery`.
Each has its own mock bundle identifier. Settings starts over the populated
Inbox and uses sample devices and connections. In the Settings pilot, launch
with `-QuietFixture pending`, `schedule`, `profile`, `expired`, `confirmed` or
`menu` to open Notifications with two waiting rows, competing schedule ends,
competing Work Quiet values, two expired Work end times, confirmed edits or
an active Work Quiet period. The two simulated devices use the same preference
merge as registered devices. Each launch starts the selected scenario again. Pending shows the design
example’s approval code and the empty Recovery Key field. Recovery shows the
design example’s first Recovery Key; enter `9GFA` to open the Inbox. These builds do
not contact an identity provider, request notification permission or submit
enrollment or removal commands. Use the registration configuration for live
account operations. Without the permission, **Preview** in the pilot's
Notifications ends in its failure alert.

For the [approved mobile retry and notification states](https://github.com/unwired-dev/product/issues/4290#issuecomment-7805982824),
use `unavailable` to open Inbox Unavailable and retry into the local Inbox.
Use `signout` or `deletion` for the two unconfirmed removal states. Each
offers only Try Again because the user already confirmed the operation.
Use `offer` for the notification alert over a single Gmail Inbox. Neither
button is the default. Only registration builds can enable notifications.

Run the [signed journey](../native-journeys.md#swift-inbox-pilot) separately from the
package replay. The controlled session does not qualify live authorization, release
performance or an upgrade. Retain the maintained lists, reader hosts, WebView dependencies,
bridges and comparison builds for rollback through #4295.

### Bounded message reads

[MessageReader](../../native/mail-client/Sources/MailEngine/Reader/MessageReader.swift)
owns one explicit open. For Gmail, the worker reads the
[version 2 cache](../../packages/mail-core/src/body-document.ts) first. On a
miss, only a verified connection can request the message. The
[Gmail decoder](../../native/mail-client/Sources/MailContent/GmailPart.swift)
uses the same MIME selection rules as the raw reader. It checks declared and
decoded sizes, resolves only sanitized inline references and lists received
files by MIME path. Download rereads the message and checks the descriptor
before fetching that part. The vault checks the Profile across each request
and checks the mailbox revision before sealing the body and descriptors.
Attachment bytes stay out of the body cache. If an inline image or invitation
is unavailable or requires renewed authorization, the reader still saves
readable text for offline use while the vault permits access. A later online
open retries missing data. A copy whose invitation did not load keeps the list
of files under `listed` instead of `attachments`, so that a React Native app
that opens it after a rollback reads the message again, with its invitation: an
earlier one beside `listed` can be out of date. Once the invitation loads, that
app adds the files in `listed` that it does not find itself. Until then, it
keeps the merged list under `listed` too. Outlook files that it lists have no
provider identifiers, so the Swift reader does not show them before it reads
the message again. It leaves out the inline images that such a list has, which
are not files there.
A [body read ahead](#recent-bodies) that leaves out only the invitation does the same. If Gmail lists a file without its body metadata,
the reader also keeps the text available and blocks Forward until it can
verify the full attachment list. A list that an earlier copy had, complete or
under `listed`, does not count as verified then, so the reader shows the
notice and the copy keeps that list under `unconfirmed`. A React Native app
moves the list in the same way, also when it reads the message only for its
inline images, and adds it to the files that it finds itself. An unnamed
invitation without body metadata is not a file, so its copy keeps the list
under `listed`. So does the copy of an Outlook message that Graph says has no
files, while the metadata of its inline images does not load. The Swift reader
adds such a list to a saved copy without one. Every Gmail read
that lists the files adds those that only the earlier copy lists. Microsoft Graph's own list
replaces an earlier one, because a draft can lose files before it is sent. For the same reason,
when Graph cannot list the files, the saved list counts as known only if its copy is not of a draft. A retry does not read the copy of
a draft at all. When a React Native app completes an Outlook copy, it reads the whole message again
and keeps nothing of the copy, except that one with `settled` and a complete list only gets its
images. The Swift reader adds at most the list of files to a copy that does
not say whether it is a draft's, and nothing to one that is. A Try Again that brings nothing to show
drops the text of a sent draft from the screen. A copy that does not say stays only if it shows the
same, without the headers of the sent message. So nothing of a draft goes beside the
sent message's recipients. A saved copy opens
with any number of files, because a list of either app, or both together, can pass the 500 of
one read. Gmail quota responses during an open or download pause background work
for that connection.

A Microsoft draft keeps its message ID when it is edited and sent, so its saved body can be out of
date ([#4858](https://github.com/unwired-dev/product/issues/4858)). The body records Graph's
`isDraft` as `draft`. Only a complete body that says `false` opens without a request. Any other,
also one saved before `draft` was recorded, is read again on an online open. If Microsoft does not
answer, the saved text opens and the row keeps the provider's preview. A complete body without
`draft` then also keeps its file list, so Forward still works. Once Microsoft has answered,
the draft's text never stands in for the current text: the sent text replaces it on the device even
when the attachment list cannot be read, and a late answer about the draft replaces no sent text.
If the sent text cannot be saved, an entry without a body replaces the draft's, so the message is not
readable offline.
Reading ahead asks again too. An answer without the files keeps a saved copy that has the same text,
but drops a file list that Microsoft's `hasAttachments` contradicts, and the list of a draft's copy
when the message has files, so Forward waits for the new one. When a React Native app finds, while it
completes an open Microsoft message, that its text, headers or files changed, every reader closes
that body, with its downloads and its permission for remote images, and offers Try Again. Its
downloads also end when only its images came, and a forward adds then only the files that it already
held, also after its own Try Again. Neither happens to a copy with `settled`, which the React Native
apps save for a message that was not a draft; they leave `draft` to the Swift apps, because a copy
of theirs can lack an invitation. A print or export ends, and a summary goes away, when another
reader replaces that of a draft.

For IMAP, obtain an `AppleMessageSource` from the
session for the assigned Profile. The [vault handle](../../native/private-inbox/Sources/PrivateInbox/IMAPMailboxAccess.swift)
checks the account, device, connection incarnation, generation and Profile
before and after the provider wait. The [existing transport](../../native/private-inbox/Sources/PrivateInbox/ImapMailbox.swift)
checks the selected folder's UIDVALIDITY, the UID, literal limit and actual
bytes, which may exceed the advertised size but not fall short of it. Only the
maintained bridge converts the result to base64. The engine rechecks the
reference before parsing.

[MailContent](../../native/mail-client/Sources/MailContent/MIMEMessage.swift)
walks slices of the original bytes. It refuses messages above 40 MiB, depth
above 32, more than 10,000 parts or more than 256 KiB of headers in an entity.
Repeated dispositions, media types and Content-IDs participate in selection.
Only the chosen text, referenced inline images or explicitly requested parts
need decoding. Calendar extraction skips unrelated payloads. A download rereads
the same message and checks the locator, safe name, type, decoded length and
25 MiB limit before saving to protected storage. A late save is discarded.
Neither raw source nor attachment bytes belong in a reader snapshot.

Gmail and IMAP use the same passive document, local link
inspection and raster checks. Only sanitized CID occurrences may become local
images. A host supplies the saved device policy, connection override, allowed
sender addresses and nearby occurrence indexes. Unknown settings block requests.
Never withdraws consent. Ask requires a grant for this open or an exact allowed
sender. The first authorized request creates one `AppleRemoteImages` transfer
with a shared deadline and byte budget. Closing the reader or losing the rich
view must call `close()` to cancel requests and reject late results.
No provider credentials, cookies or referrers go to image hosts.

The signed pilot still opens synthetic cached mail. Shared allocation across live
windows remains with the corresponding migration step.
Keep the [maintained reader contract](../gmail-inbox.md#mime-inline-images)
and [IMAP recovery behavior](../imap-mailboxes.md#reading) for qualification.

#### Remote images

[RemoteContentSettings](../../native/mail-client/Sources/MailPresentation/RemoteContent.swift)
reads and writes the device-local value the Expo client saved, including each
mailbox's own choice. **Ask** is the default, and missing or unreadable settings
ask. On iPhone and iPad, Privacy & Data offers **Ask**, **Never** and **Always Load** for
the device. The Mac follows the saved choice; its Settings gain Privacy & Data in
[#4431](https://github.com/unwired-dev/product/issues/4431).
Under Ask, the reader explains what loading reveals before it offers
**Load Images**. That permission covers one opening of one message. Choosing
Never in any window ends it.

`RemoteImageHost` runs app code in WebKit's isolated world while page scripts
stay off. It reports placeholders within one viewport of the visible range and
replaces them with validated `data:` images, six sources at a time. Never
restores the descriptions. Images are kept only while the message is open. The
Authorized Remote Content Cache, **Clear Remote Content** and printed remote
images are not migrated yet. Sender trust and the per-mailbox controls belong to
[#4372](https://github.com/unwired-dev/product/issues/4372).

### Thread reader

Opening a message shows its whole saved Thread on iPhone, iPad and Mac, newest
first in one scroll. `MailboxWorker.companions(of:in:)` in
[SavedMail](../../native/mail-client/Sources/MailEngine/Queries/SavedMail.swift)
reads the other messages from every saved folder and page of the same connection
and Profile, by the provider's Thread identity and never by subject. A message
opened outside Spam and Trash leaves out the Thread's messages there, and one
opened from Spam or Trash shows only that folder's, even when an IMAP server has
several for one role or gives one folder both. Drafts stay out, as does everything in an
IMAP Drafts folder, and copies of one IMAP message in several folders count once. A copy saved
without its Message-ID, as the React Native app saves all, counts as at most one other message,
of the same time, until the client has
[read the ID](../imap-mailboxes.md#historical-metadata-backfill). An IMAP
folder missing from the server's last folder list has no known role, so mail of the Thread
saved only there makes the Thread unreadable rather than shorter.

A server's `\All` and `\Flagged` folders can repeat what is in Spam, Trash or Drafts. A
message found only there counts when the last folder list was complete, all mail of Spam,
Trash and Drafts is saved, up to the newest known, and no saved draft and nothing in those
folders, or on its way to them, is the same message, under any Thread. The mailbox
keeps what this device moved or copied into a folder until that folder's window or whole history
is read again, or the folder is gone, so a failed read does not bring that message back. It keeps
no recipients. A message already gone when its move ran counts as moved only if the server
confirmed a copy. A window that an older app read does not prove that all of a folder is saved,
since that app kept no such record. A Gmail or Microsoft message saved both in Trash or Spam and elsewhere, because
one of them was not read since it moved, counts as in Trash or Spam. A Microsoft message that
one saved folder has as a draft stays out in all of them, unless Sent has it as sent. When a search opens a
message of an IMAP folder that the server has made anew, what was saved of the old one stays out.

A Gmail or Microsoft message whose Archive still waits to be sent stays in the Thread. One moved
between IMAP folders returns once its new folder is saved. Nothing is asked of the server.

[`InboxModel`](../../native/mail-client/Sources/MailPresentation/MailPresentation.swift)
holds one `ThreadMessage` for each message. The open message's body loads first.
The others join it then, and each loads its body once it is within one screen of the
visible part. Bodies on the screen are read first, all at once. Those near it follow one
at a time, nearest first, and stop when a body or missing files on the screen have to be
read, also after **Try Again**. The open message keeps its read. A read that began on the screen may finish away from it otherwise. A body that cannot be read says so and offers **Try Again** in its
place, while the rest stays readable. If any of the saved Thread cannot be read, the
open message shows alone. A read that finds the mailbox locked withdraws the whole
Thread with the mailbox's rows. Each mailbox commit reads the Thread again and keeps
the loaded messages, whose bodies are not read again. The actions of a message away
from the screen follow the mailbox once it comes near again. The toolbar, Commands,
shortcuts, Message Zoom and marking read act on the open message.

On iPhone the Thread opens with its newest three messages, or with every message
down to the open one, and an “N earlier messages” button shows the rest. A reply that
arrives hides none of those already shown. iPad shows every message at any width.

The messages of one Thread share one image budget, `SharedImageBudget`: 20 MiB and
32 Mi pixels, inline and remote images together. An image that does not fit leaves its
description until another message returns its room. A message with images other than
the open one gives up its body once it is more than one screen away, keeps its height,
and reads the body again when it comes near. A body still being read there stops. Its
`RemoteImageAllowance` lasts as long as the Thread stays open: the transfers it made
count toward the message's limit, and up to 20 MiB of the images of messages away from the
screen, nearest first, are kept so that scrolling back transfers nothing again. A message
whose images are given up asks again before it loads them. All messages share twelve
transfers at a time, and each checks the permission and the mailbox again when its
turn comes. Under **Ask**, an image that arrives without room to show it is kept, so that
one permission asks its sender once. An inline image that finds room, or that comes with files that loaded later, waits while
its message crosses the top of the screen, because it would move the text being read. For the
same reason a notice, an invitation or an image prompt that comes or goes above the text moves
it only while it is on the screen itself.

Each formatted body has its own isolated web view, which exists only within that
one-screen margin and takes its document's whole height, so only the reader scrolls
up and down. `DocumentViewport` tells the document which part of it is on the screen,
for remote images and zoom, and tells the reader how far its text moved. The reader
then keeps in place the body of the message at the top of the screen, while bodies and
images above it load or a newer message arrives. When an image loads, the document measures
how far the text at the top of the screen moved, because an image in a table can take room
that its row already has. If that message leaves the Thread, the
next one takes its place.
When another read changes only where links lead, the web view stays and takes the new
destinations. A choice that began with the old ones ends, and a link still under the pointer
names its new destination.

### Message actions

[MessageReader](../../native/mail-client/Sources/MailEngine/Reader/MessageReader.swift)
binds actions to the open row, window and connection. It forwards organization
commands to the same worker as the Inbox. The native host supplies the
confirmation, export and print panels. Export rechecks a downloaded attachment
and releases the protected copy when the panel finishes or cancels. When a message
repeats an attachment name, each of those menu rows adds its size and its position
among them, such as “4 KB · 1 of 2”: iOS shows menu rows that look the same as one.
Print uses
the passive reader document or escaped text without fetching resources.
On iPad, Print and Export as PDF share one presentation across windows.
Both use the plain alternative when the reader falls back to text. Export
renders the page in memory. The host rechecks the reader and its displayed
alternative before offering a protected, subject-named copy to the
system Save to Files panel. Closing the panel removes the copy. Startup
clears abandoned files from the same directory as the maintained client.

Settings → Reading on Mac also controls Message Zoom and Fit Wide Messages.
Mac uses the same isolated layout as iPhone and iPad for both.

On iPhone and iPad, Message Zoom scales only the displayed formatted document.
It stays dimmed for plain text and after a WebKit fallback. Changing or closing
the selection drops that window’s override. Use for All Messages stores the
level in `UnwiredMessageZoom` on this device. Settings → Reading uses the same
levels and stores Fit Wide Messages to the Screen in `UnwiredFitWideMessages`
(default on). After navigation, app-owned layout code in WebKit’s isolated client
world scales wide content to the viewport and keeps the top character or the
same point in an image visible on zoom. Page scripts stay disabled. Layout
failure falls back to readable text. The stored document, Print, PDF and Draft
content stay unchanged. On iPhone the Reply menu holds the
message actions, leaving Message Zoom in More.

Opening an unread message reads it as its Mail Profile's **Mark as Read** choice
says, as [Gmail Inbox](../gmail-inbox.md) describes for every provider.
[`InboxModel`](../../native/mail-client/Sources/MailPresentation/MailPresentation.swift)
reads the choice through [`ReadOnOpen`](../../native/mail-client/Sources/MailPresentation/ReadOnOpen.swift)
at each opening and, once the reader has loaded, makes a quiet `.read` change on
the open row's worker. For a row pinned to a mailbox revision, as in search,
Pins, a folder or a paged list, the reader follows every later commit: it
validates its actions against the new row while reusing the parsed message. In
an `is:unread` search, an automatic read or
**Mark as Read** in the reader leaves the open result in place with its current
read state. It still has to match the view and, as a saved result, all other
search terms. The live search above describes when a match that only Gmail
lists leaves earlier. Closing
the reader, opening another message or changing the search ends that exception.
Each window follows the row's revision independently. If a commit overtakes
the initial body request, the window restarts it from the current row.
For an open message, the reader retries a transient validation failure once
against the latest row without downloading the body again. If it still cannot
validate the message, it keeps the selection and offers **Try Again** in place
of the stale body and actions.
The automatic read carries the shared document's `quiet` flag, so a refusal is not
announced and the window keeps its latest Undo. A change the person makes while
the read is saved waits for it, but not for the provider's reply. If the provider
then refuses the read, a Mark as Read chosen meanwhile has the mailbox send it once more,
unless a later change already sets the read state. The queued read saves that choice as
`claimed` in place of `quiet`, so it also survives a restart. That keeps the Undo of a
later change, and a second refusal is reported unless the app restarted meanwhile. Both
count towards the read's five attempts. Several windows can choose it: `claims` has the ID of each
choice that was saved, and only those windows hear of the refusal. A read
refused on its fifth attempt is reported at once and not sent again. The
TypeScript client drops `claimed` and `claims`, so there the read is an ordinary Mark as Read, whose
first refusal is announced.
After 2 seconds counts only time with the app active, and returning starts it again.
While Drafts or the Outbox cover the Mac reader, `MacInbox` sets the model's
`readerCovered`: the list stays observed, but the opening waits and starts over, its delay included,
when the reader is back. An opening ends once it marks or sees the message read, in any
window. Selecting the open message again keeps it, so Mark as Unread stands. A message
that returns because its change could not be saved is not opened again, so it stays as it is.
The interactive synthetic pilot follows the choice in Reading for the rest
of the session. On iPhone and iPad, open Settings from Mailboxes or
command palette. Design, fixture and performance mailboxes keep their seeded
read state.

[Invitation responses](../../native/mail-client/Sources/MailEngine/Reader/InvitationResponses.swift)
use the [maintained revision key](../invitation-responses.md). Swift preserves
the original UID and decodes calendar addresses once for matching and delivery.
The mobile reader shows the meeting and response above the message body.
A different organizer zone adds a second time. Responses use the open
mailbox only, including in All Inboxes. Changing the selection invalidates
the old card’s actions. Reading an invitation or responding requires no Calendar access.
[InvitationCalendar](../../native/mail-client/Sources/MailEngine/Calendars/InvitationCalendar.swift)
[adds an invitation](../invitation-responses.md#add-to-calendar) when the person asks. One per
account serves all its windows and adds one event at a time, so that two windows cannot add a
meeting twice. Only
[AppleDeviceCalendars](../../native/mail-client/Sources/AppleAdapters/AppleDeviceCalendars.swift)
uses EventKit. Automatic organizer changes are #1281.
As in the maintained reader, a cancellation without a meeting start falls back
to the unreadable invitation state and offers no reply. A newer IMAP answer
supersedes unsent older revisions of the same occurrence. Gmail and Graph
save an unknown result before submitting the reply directly. Check Again
looks for the frozen boundary in Gmail Sent or the Message-ID in Sent Items.
IMAP needs SMTP and an unambiguous Sent folder. Its replies and
[emailed unsubscribe requests](../../native/mail-client/Sources/MailEngine/Delivery/MessageRequests.swift)
use the existing Outbox claim, Undo window and recovery. Their rows are never
editable Drafts. One-click requests use the vault's isolated
[unsubscribe transport](../unsubscribe.md) only after confirmation.
The Swift engine owns unsubscribe policy in the pilot. The maintained clients
use [mail-core](../../packages/mail-core/src/unsubscribe.ts) on device.
Under [ADR 0044](../adr/inbox.md#adr-0044-isolate-standards-based-unsubscribe-actions),
the TypeScript backend never receives the unsubscribe URL, request body,
recipient or provider request.
When Sent confirms an earlier request, Swift saves its time on that chain's
unknown retry as optional `predecessorSentAt`. Both runtimes use it for the
14-day window after the original leaves Sent history. The retry stays available
for Check Again.

[Google calendars](../google-calendar.md) follow the mail layers.
[CalendarAccess](../../native/private-inbox/Sources/PrivateInbox/CalendarAccess.swift)
owns the grants inside the vault and returns only Google's answers.
[CalendarLibrary](../../native/mail-client/Sources/MailEngine/Calendars/CalendarLibrary.swift)
decodes them and keeps the cache. All windows of an account share one
[Calendars](../../native/mail-client/Sources/MailPresentation/Calendars.swift), so
they show one selection and run one read of the same days. Each window has its own
`CalendarPage` for its Profile and day. While the calendar shows, the window treats
its reader as covered, as for the Outbox.

[Swift replays](../../native/mail-client/Tests/MailClientTests/MessageActionTests.swift)
exercise these operations with synthetic providers. Native panels, signed
live-account journeys and upgrade and rollback qualification remain separate
from the engine tests. The maintained readers still own the shipping controls.

### Draft persistence

For [#4279](https://github.com/unwired-dev/product/issues/4279), share one
[DraftRepository](../../native/mail-client/Sources/MailEngine/Composition/DraftRepository.swift)
per Product Account across windows. Obtain its device-bound storage and sync
operations from `AppleSession.drafts(account:)`. Replace the handle when the
registration, connection incarnation or Profile assignment changes. List and
open Drafts only for the current Profile. A Drafts or Outbox list reads each
connection's owner once and keeps no answer for the next list. It leaves out a
quarantined connection's messages, and fails when an owner cannot be read, so an
empty list means that the Profile has no messages to show. Local reads work
without a live provider or Private Sync session.

Each
[DraftSession](../../native/mail-client/Sources/MailEngine/Composition/DraftSession.swift)
keeps its starting version. Continuous typing checkpoints the latest unsaved
edit every two seconds in the encrypted local recovery journal. Call
`checkpoint()` on foreground return to retry a refused write. On the Mac,
`RefreshCoordinator.becomeActive()` retries every open composer and includes
text that only its editor holds. An autosave that is still due for an unsaved
edit writes that text itself, as after typing. After an undo, the due autosave
only cleans up, so all retries wait for it. They then collect the text of every
open editor before the first of them writes. Typing after that has its own
autosave, so the retry of that window gives way. Before a retry replaces or
removes a record, it asks its own editor and the other editors of the Draft
again, because the person can type and a window can open meanwhile. An editor
that cannot report its text then, for example during a Save, keeps the record.
Text that an editor reports only then is not new typing and follows the rules of
a retry. When the person types while a retry writes, the window writes the new
text right after it, by the same rules. A retry has no new typing, so it writes
only when the Draft has no recovery record or that record is the window's own.
It leaves its own record alone while another open window of the Draft has typed
the same text, also after a move to a conflict copy. A window that has no
unsaved edit but still has a record, because storage refused to remove it, tries
that again on activation, by the same rules. When the device locks right after a
record is written, `journal` throws its token in `LockedRecord`, and the window
treats the record like one whose reply was lost. `forget` also works while the
device is locked. When it cannot read the record, it stores an empty folder
named by the record and its token in `composer-forgotten`, and the next read of
the records removes the record before anything uses it. So closing the window of
an undone edit succeeds while the records cannot be read, and no restart offers
the edit. When storage keeps a record but its reply is lost, the window looks
for that record before its next write,
Save or Close. It removes the record afterwards, or leaves it to another open
window with the same unsaved text. Restore keeps the original editing base. Save
returns the acknowledged file revision and the actual stored Draft, including
its new identity on conflict. On Undo or Close, only a window holding the same
unsaved correction keeps its checkpoint. An unchanged window cannot keep an
undone edit recoverable. A Save records the digest of the encrypted checkpoint
it consumed in the local file revision. This keeps a committed conflict from
resurfacing after a crash and leaves another window’s newer checkpoint alone.
A Save does not consume a checkpoint that another open window with the same
unsaved correction still needs. That window takes it over after the commit.
Retry an interrupted attachment completion with the same descriptor and bytes.
Explicit discard removes only the unchanged stored version. A repository that
replaces another waits for an editor’s Discard still in progress before it
offers unsaved edits. Repositories share the tokens of checkpoints that the
recovery question discards, so none of them offers one back. If that Discard
fails, the question still offers the checkpoint. If storage can have kept a text without a
reply, a Discard first looks for that record, and fails while storage cannot be read. A Restore waits for a retry that
is storing the same text, so the retry cannot offer the text again afterwards.

The repository reads the [maintained v1 document](../../packages/mail-core/src/drafts.ts)
on every transaction. Delivery transitions use the same revision check and
asset retention set. Private Sync carries only Drafts, sealed tombstones and
verified chunks. Request `synchronize()` on opening and lifecycle changes.
The repository also schedules it after local commits. A failed transfer leaves
the local version available and the next pass reconciles an uncertain reply.
When Discard preserves a peer’s edit, Swift includes the source publication
version in the conflict ID suffix. Only a unique, unchanged copy of that
publication can become the editor’s new Discard target. Older or ambiguous
copies remain available for explicit selection. If the app quits during the
move, Restore can still save the last checkpoint as a separate conflict.
The [hosted replay](../../native/private-inbox/integration/DraftRepositoryTests.swift)
uses separate Keychains and the synthetic Product Sync service.

The [maintained composers](../drafts.md) still serve release and rollback.
Host interaction belongs to [#4280](https://github.com/unwired-dev/product/issues/4280)
and Send admission belongs to the [Gmail Outbox](#gmail-outbox).
Provider-hosted migration remains separate under [ADR 0074](../adr/drafts.md#adr-0074-use-provider-hosted-drafts-for-cross-client-editing).

### Native composer

Create a [ComposerModel](../../native/mail-client/Sources/MailPresentation/ComposerModel.swift)
for one open DraftSession. The host supplies the sending identities and templates
of its current Profile. Use `Draft.Sender.message()` for a new message or
`response` with the receiving identity, lowercase header names and the reader’s
plain alternative. For a forward, pair each new file descriptor with its original
source before editing and use `importForwardedFile` to complete it. Failed or
removed imports cannot silently become sendable attachments.

Install [composer](../../native/mail-client/Sources/MailPresentation/Composer.swift)
above size-dependent navigation and give it the reading column’s width.
The opening size class determines sheet or overlay for the life of the editor.
Mac expansion hands the saved revision to the window owner. Host exits use
`perform(.close)` and wait for `closed`. Closing an empty composer leaves the
stored Draft in place while another window needs it for recovery, even if the
other window was torn down. The store checks checkpoint ownership under the
same lock as deletion. The last editor retires only checkpoints it owns.
Invalidate the model on account replacement.
The [native control](../../native/message-editor/Sources/MessageEditor/DocumentEditor.swift)
accepts plain text. A pending input method composition or a missing control
cannot acknowledge the body. On the Mac it also draws the semantic document's
marks, text styles, lists and links, which the
[format bar](../../native/mail-client/Sources/MailPresentation/MacComposer.swift)
changes through one undoable edit each. A mark chosen with no selection is the
exception: it only sets the style of the next typed text. The text view never
stores styles itself: every change goes to the Draft first. An empty line
between two written lines draws as the gap between paragraphs. On iPhone and
iPad, typing `/` at the start of a block opens [Slash commands](../../native/mail-client/Sources/MailPresentation/SlashMenu.swift)
at the caret. The native text view keeps focus. A Basic Block choice removes
the query and changes the block kind in one undoable edit. Attach File removes
the query before opening the same file picker as the toolbar. Neither action
replaces the formatting of adjacent text. Tables and inline images stay in the semantic
document and require the maintained editor for body editing and sending.
[ADR 0080](../adr/0080-edit-the-draft-body-in-the-tiptap-page.md) still governs
a page editor. The Swift composer uses no page, HTML or reader bridge.

At the accessibility text sizes the iPhone composer's title stays small,
on up to two lines, because the header's controls leave no room for more. Touching
and holding it shows it in the system's Large Content Viewer. At those sizes the
iPhone and iPad recipient addresses wrap after "@" and "." and take no hyphen.

On iPhone and iPad, Return after an address in To, Cc or Bcc adds the recipient
and keeps the keyboard for the next address. In an empty field, Return closes it.

Send is bound to the Draft ID the composer opened. If a competing edit or removal
would require a conflict copy, Send leaves the composer open. An explicit Save
can still preserve those edits as a separate Draft. If synchronization moves
an open editor to a conflict copy, reopen that copy to review
it before starting another delivery.
Send passes an exact saved Draft revision to the host’s admission operation
([#4281](https://github.com/unwired-dev/product/issues/4281)). Return success
only after durable admission. Throw on refusal. A later delivery failure belongs
to the Outbox. The [component checks](../../native/mail-client/Tests/MailClientTests/ComposerTests.swift)
exercise that boundary without submitting mail. Application routing, platform
commands, design comparison and assisted input journeys belong to
[#4290](https://github.com/unwired-dev/product/issues/4290) and
[#4291](https://github.com/unwired-dev/product/issues/4291). Keep both maintained
composers, evaluation hosts, page assets and their tests for release, comparison
and rollback through [retirement](https://github.com/unwired-dev/product/issues/4295).

### Mac windows and commands

[Step 25](https://github.com/unwired-dev/product/issues/4291) moves Mac window
ownership from the SwiftUI pilot scene to AppKit. `UnwiredMac` owns Inbox windows,
one Settings window and the independent editors. `MacRuntime` uses the process
session’s workers and Outbox. Closing the last window ends its subscriptions
while delivery continues. Dock reopen focuses the first Inbox or creates one.
Quit checks each editor’s final native text before it retires the runtime. It also
saves the text of composers that a mailbox removal closed. That save waits for the
removal’s synchronization, whose requests give up after 30 seconds without an answer.
If the text still cannot be saved, for example because the Outgoing Content Store is
full or the Mac became a Pending Device, Quit asks before it drops the text. Saved text
whose unsaved sender was removed goes back to its Draft’s saved sender and signature.
Text whose Draft another window discarded or sent is still offered, and Save keeps it as a new Draft.
Text that this Draft once had is not, whatever its sender: `DraftRepository` keeps a fingerprint of each
saved text that a commit replaced or removed, until the account or the app’s process ends. A signature that
nobody edited does not make a text different, nor does a shown Bcc field, an entered address, a recipient’s
name or Keep Edited Signature. The commit that saves such a text or ends its Draft also consumes
each recovery record that would offer it without the Draft, so a relaunch right after that commit cannot offer
it. Restoring a text makes it new again. When a Draft ends while a window has other unsaved text, that window
writes its recovery record again, which then offers the text without the Draft also after a relaunch.
When storage does not answer a commit, only a read that starts after
it tells what storage holds. An older read neither updates the windows nor ends the background time.

Each `DesktopWindow` binds a `MacInbox` to one Profile. Menu validation and
dispatch resolve the key window again for each action. The reader and Command
Palette share that window’s selection. A selection change withdraws the
open palette’s message commands and keeps its Draft commands. Reply uses the receiving mailbox, even when All Inboxes has a
different default sender. The Swift Mac composer quotes plain text. Forward
requires a complete attachment list and is unavailable for messages with
resolved inline images. The reader checks again after loading response
metadata so a newly resolved image cannot disappear from the forwarded copy.
Move checks the destination against the receiving mailbox again before
enqueueing. A message outside the Inbox can move too, except from Drafts, Spam
and Trash. An IMAP message is offered every other selectable folder, including the
Inbox, and leaves its own. Gmail and Microsoft offer their own labels and folders, not
the Inbox ([#4926](https://github.com/unwired-dev/product/issues/4926)). A move to
another connection is still offered only in the Inbox. Draft commands use the window’s active editor.

A docked composer covers the Search bar, which keeps its text. Search from the
Command Palette or ⌘F closes the Draft first, with the same question as a mailbox change.
The menus, Command Palette, More menu and Keyboard Shortcuts sheet list only
supported commands. [#4369](https://github.com/unwired-dev/product/issues/4369),
[#4370](https://github.com/unwired-dev/product/issues/4370) and
[#4380](https://github.com/unwired-dev/product/issues/4380) track what the approved
frames show beyond them in the composer, Settings and message commands.

**Select** in the header of the Inbox, Drafts and Outbox lists picks several rows for one change
([#4436](https://github.com/unwired-dev/product/issues/4436)). The keys are those of the [Mac
client](../macos-client.md), and Extend Selection works in Drafts and the Outbox too.
[ListSelection](../../native/mail-client/Sources/MailPresentation/ListSelection.swift) holds the
picked rows, and drops one that leaves its list. The pane in the reader's place, the toolbar, the
menus and the Command Palette all ask `MacInbox.allows`, which offers a change only when every
picked message takes it. A search also picks the mail servers' matches, which take only Pin.
`SearchCoordinator` asks each mailbox once for its own messages and offers one Undo for all that
changed. A mailbox that refuses leaves the others' changes and their Undo. If storage
refuses all of them, the change before keeps its Undo. If one mailbox's storage does not say
whether it saved its part, nothing can be undone, not even the parts that others saved: Undo would return
only some of the messages. A save that never reached storage, such as one in a mailbox that can only be
read, counts as refused. If a search closes the
list before a mailbox has saved its part, the change goes on over all saved mail of the same view.
A picked message that only leaves the list still changes: `is:unread` loses one once it is read, and new
mail can push one off the first page. A
provider that permanently refuses one of the messages later ends the toast and reports its mailbox,
except for a message that Delete finds already gone. Edit ▸ Undo then still returns the others, also if
another device found that out, even while Undo itself is being saved. A
stopped change that the person discards ends the toast in the same way, and so does an Undo that one
of the mailboxes refuses. When the reply to a save is
lost, the mailbox reads its document again and goes on if it finds its own save. A save that ends a
change with a refusal or a discard also adds its own ID to the document's `endings`, which keeps the
latest 100. A newer document then shows whether it was saved, also when others have followed it.
Mark as Read skips messages that were already read
and, like Pin, has no Undo; its toast says how many messages it changed. If the automatic read of a
picked message is still being sent, Mark as Read takes it over, as it does for one message. If that
same read was refused while the list still showed the message as read, Mark as Read sends it again.
VoiceOver hears the count and what the picked messages take whenever either changes, and then what
the change did or that it failed. A window that shows another Profile by then, or is no longer the main
window, stays silent, because that text can name a message.

Deleting several Drafts asks once and removes only those still as they were when the person picked
them, even if the list has shown a later edit since. The Outbox
offers what every picked message allows: Move to Drafts, Try Again when all of them failed, and
Delete. A message whose delivery is unknown can be sent again only by itself, because each needs
its own check. One question covers the whole selection. If storage refuses some messages, those
stay picked, and the pane says why. A deletion, Move to Drafts or Send whose reply is lost counts
once saved storage shows it, at the latest when the list is read again after the action. If Send
refuses several, the first that no other window has opened or edited since opens in the composer
with the reason, and each of the others gives its own once it opens from Drafts, also one whose Send
storage could not confirm at first. Such a Send counts only once the Outbox shows that attempt. One
undone while the others are still being checked does not count, also if its Draft is then sent from
the composer. Try Again first returns the message to Drafts. If storage cannot confirm that step, the
message is not sent, and its Draft says so once storage shows it. A message that another window
returned to Drafts meanwhile, also under a new ID, does not count as deleted. A selection made while
an action asks or runs stays as it is.

The reader's More menu is an `NSMenu`. Export as PDF… saves the page that Print… prints:
the system save panel opens as a sheet, then the offscreen WebKit view writes a
temporary PDF without loading anything, which then replaces the chosen file at once. A
failed save shows one alert and leaves an existing file as it was. An export keeps the
message it was asked for when another one opens. Move to Spam offers Undo like Archive,
in the toast above the Search bar, or over the list while a Draft is docked, and in
Edit ▸ Undo. The Command Palette's full list
follows the frames and leaves it out, so only typing finds it. Message Zoom… shows the
current level and opens a popover that runs the same zoom commands as the View menu,
whose shortcuts also work while the popover has the focus. Any other menu command
closes it first. Zoom In, Zoom Out and Actual
Size are dimmed at 300%, 50% and 100% in all of them, and in the Command Palette, which
leaves them out for plain text.

Show Original Message, in More, View and, once typed, the Command Palette, opens the
message's Raw Message Source in its own window
([#4437](https://github.com/unwired-dev/product/issues/4437)).
[MacMessageSource](../../native/mail-client/Sources/MailPresentation/MacMessageSource.swift)
downloads it from the provider each time a window opens and keeps it only in that window's
memory. A plain text view shows it, so nothing in it is rendered, linked or loaded. Bytes
that are not UTF-8 show as Latin-1. Copy Source copies that text, and the unchanged bytes as
an email message. A failed download, offline included, offers Try Again, which works after
the Inbox shows another message. Asking again for the same message brings its window
forward. Closing the window drops the source. Signing out, replacing the mailboxes or
removing this device closes it, and it is not restored at the next launch. The message commands and ⌘K are
off while it has the focus.

The Profile menu is an `NSMenu` under the Profile Switcher, with each Profile's monogram,
providers, unread count and sign-in state. Every Inbox window and Settings share one
`MacProfiles`, so an edit shows in all of them. Edits run in turn, and each is saved in the
vault before it is published. A failed publication keeps the edit for the next activation.
The Default Profile has no record, so its name, color and icon cannot change. The pilot
keeps its edits in memory until it quits.

Expand and Return pass a saved revision
to a new editor. A refused transfer leaves the source editable and Retry
repeats the transfer. Zoom belongs to the selected message in that window.

The Inbox and Settings sidebars are the frames' inset glass panel
([#4411](https://github.com/unwired-dev/product/issues/4411)). No `NavigationSplitView`
or `NSSplitViewItem` option insets the system's column, so `sidebarPanel` draws the panel
behind it. It draws the frames' rim and edge highlights itself, as the system glass's differ.
On the Mac it masks the sidebar's content to the panel below the window buttons, because the
title bar's scroll edge effect would blur the rim. `windowButtons(at:)` moves the window's close, minimize and zoom buttons onto
the panel, outside full screen. AppKit resets them when it lays out the title bar, so
the modifier follows their frames. The Inbox hides its sidebar when the window is at
most 900pt wide, and widening the window brings the sidebar back. Show Sidebar then sits
beside the window buttons. The iPad Inbox draws the same panel below the status bar. Its
sidebar hides the navigation bar, as the list does, and draws Hide Sidebar itself.

The sidebar follows the approved Populated Inbox frames
([#4353](https://github.com/unwired-dev/product/issues/4353)): Favorites lists All
Inboxes, Snoozed, Pins and the Unified Mailboxes Sent, Archive, All Mail, Spam and Trash; each
Mailbox Connection has a section with its Inbox, folders or labels and, for Gmail,
Archive; Saved Searches follow. Each section collapses per window. On the Mac the list
scrolls above Drafts and Settings, which stay below it at every window height. A row that
takes the keyboard focus or becomes the window's view scrolls into sight, and choosing one
replaces only the list and the reader
([#4479](https://github.com/unwired-dev/product/issues/4479)). Only the Mac's rows carry a
focus binding: on iPad it made SwiftUI redraw the list without end at launch
([#4961](https://github.com/unwired-dev/product/issues/4961)). The engine counts
each mailbox's unread mail in its coverage, and a window follows the mailboxes it does
not list too, so every count stays current: each Inbox counts its saved mail, and a
Gmail label or Microsoft folder its saved view, as the React Native sidebar does; All
Mail, Spam, Trash, Archive and IMAP folders show none. Opening a Gmail label, Gmail's
Archive or a Microsoft folder lists its saved rows first, then saves its view as the
most recently opened and reads it from the provider unless the connection is cache-only,
as React Native's `openView` does
([#4475](https://github.com/unwired-dev/product/issues/4475)). The read is a
synchronization of the connection, so it joins a refresh under way rather than running
beside it. Each connection keeps every Gmail or Microsoft view its windows show,
including the folders shown together in a Unified Mailbox. It fills the remaining
places up to eight with the most recently opened views. If windows
show more than eight distinct views, the next synchronization after a window closes or
changes views drops any extras. Synchronization updates the saved views without changing
their opening order
([#4480](https://github.com/unwired-dev/product/issues/4480)). A folder whose
last read failed shows a warning triangle in place of its count until a later list or
synchronization reads it, keeps its saved rows readable, and the next Inbox
synchronization clears every mark. An IMAP section lists the
selectable folders, with or without MOVE, less the Inbox and the folders Favorites
lists ([#4402](https://github.com/unwired-dev/product/issues/4402)). The window place
keeps the view in the maintained `MailViewSchema`, which has no Saved Search, so a window
that showed one reopens in All Inboxes. Refresh is in the View menu (⌘R), as the
frames have no toolbar button. With Mail Assistance on for the Profile, the reader
offers Summarize for a local body and shows the Summary card; All Inboxes scopes the
request to the selected message’s mailbox.

All Inboxes uses the Profile’s [Default Sending Identity](../drafts.md#composing)
independently of the selected message. The sidebar opens saved Drafts and
the Profile’s pending Outbox entries, whose row follows Sent while a message is
in it. Undo returns the message to Drafts
before opening the editor. The [Draft](../drafts.md#drafts-in-the-swift-mac-client)
and [Outbox](../outbox.md#outbox-in-the-swift-clients) guides describe their lists
and readers. On launch the key Inbox offers Restore or Discard
for unsaved changes in its Profile. New Message stores an empty Draft before its
first edit, so Discard removes that Draft with the record in one commit, unless
another window has it open or a change from another device has reached it. A
change still on its way returns as a conflicting copy, as after an empty Close
([#4386](https://github.com/unwired-dev/product/issues/4386)). Adding, removing or moving a mailbox replaces
the Mac runtime and closes every open composer. Their last text stays in memory
until a runtime of the same account journals it, even if the device locks or further
changes replace that runtime first, and the key Inbox offers it in the
same way. If storing it fails for another reason, it is offered from memory, and is lost if the
app ends before a later write succeeds. Signing out drops it, and a Draft is not offered again
once its Discard completes.
Other windows observe the same committed
changes without starting another delivery processor. Removing the Profile’s
last mailbox leaves local Drafts and recovery available. The editor keeps
the original From address and requires a usable sender before Send.

AppKit restores Inbox windows by opaque UUID. The Product Account’s encrypted
[window places](../../packages/mail-core/src/profile-windows.ts) keep at most
32 entries. A missing Profile leaves its saved place intact. The Swift Inbox
restores All Inboxes, Snoozed, Pins, a Unified Mailbox, or a mailbox's Inbox, folder, label or Gmail
Archive. A view it cannot show opens All Inboxes without the selection. It checks the
connection and message identity against local rows before restoring a selection.

For a populated comparison, run the signed Mac pilot with
`UNWIRED_MAC_DESIGN=1`. Its Personal Profile also has the frames' iCloud
mailbox, an in-memory IMAP server whose Inbox and Family folders take moved
messages, and the Gmail alias the From menu frames show. Its Gmail Inbox has nine unread
messages, and Travel a saved view with two, as the frames' sidebar counts. The pilot's
scripted Gmail answers no listing or history, so its workers keep the seeded views
instead of reading an opened label. Set `UNWIRED_MAC_APPEARANCE=light` or
`UNWIRED_MAC_APPEARANCE=dark` to change only the pilot’s appearance.
For the [blocked changes](https://github.com/unwired-dev/product/issues/4451),
set `UNWIRED_MAC_DESIGN` to `recovery-archive`, `recovery-transfer`,
`recovery-imap` or `recovery-several` for all three. Each mode has a separate
encrypted mailbox store. Retry on the archive waits six seconds and fails,
leaving both buttons available. Discard persists across relaunches.
For the larger text pair, `recovery-larger` opens the same blocked transfer
with SwiftUI’s `dynamicTypeSize` set to `xxxLarge` in the pilot. Mac Text Size
settings only target supported apps.

Field Notes Weekly's message has the Remote Content frames' image. **Load Images** shows a
sample picture there, and no pilot build with synthetic mail contacts an image's host.

The Lisbon message below has the Original Message frames' source. With
`UNWIRED_MAC_DESIGN=original-offline`, Personal's Gmail source downloads for six seconds
and then fails.

Select Ana Kovač’s Lisbon message in Personal, open
a second window and switch it to Work. For the palette’s No Selection state,
launch with `UNWIRED_MAC_DESIGN=no-mail` and press ⌘K in the empty connected
Inbox. Use `UNWIRED_MAC_DESIGN=delivery` on an empty store for Draft reminders and an Outbox
whose messages fail, stay unknown and wait, or `UNWIRED_MAC_DESIGN=removal` for the messages that
the frames' Remove Mailbox question names. Use `UNWIRED_MAC_DESIGN=thread` to open
Ana’s message with the approved six-message Thread, and `UNWIRED_MAC_DESIGN=empty` to
leave Work without a mailbox and check Manage Profiles. `UNWIRED_MAC_DESIGN=invitation` opens the
iPad invitation frames' Gmail mailbox, and `-DeviceCalendarFixture` picks the
[device calendar's state](../invitation-responses.md#add-to-calendar). With `UNWIRED_MAC_DESIGN=sign-in`
the iCloud mailbox's server refuses the password, and Email Accounts also lists a refused IMAP and a
refused Microsoft mailbox. The password form refuses every password. The pilot uses synthetic provider
responses and the encrypted local Draft and Outbox stores. It does not send
mail to a provider. Test real restoration with macOS set to retain windows
on Quit and without the journey runner’s `-ApplePersistenceIgnoreState YES`.

### iPhone and iPad interactions

[UnwiredMobile](../../apps/apple/iOS/UnwiredMobile.swift) creates one
[MobileWindow](../../apps/apple/iOS/MobileWindow.swift) per SwiftUI scene.
Use the registration configuration for an enrolled account. The ordinary
configuration still admits no account. The separate Debug testing application
uses the same scene with synthetic workers and an in-memory Draft repository.
It cannot submit messages or import personal files.

Adding, removing or moving a mailbox replaces the runtime and closes every open
composer. [MobileScenes](../../native/mail-client/Sources/MailPresentation/MobileScenes.swift)
retires all windows together and keeps their last text in memory until a runtime of the
same account journals it, even if the device locks or further changes replace that
runtime first. Each window then offers the unsaved Drafts of
its Profile. Of two windows on one Draft, the newest text is offered, but text that the
Draft has or had gives way to text that it never had. An open window with only such text,
for example after its signature was deleted or Bcc was shown, also leaves the record to
another window with new text, and writes its own once that window saves, closes, undoes it
or has stored it under its conflict copy. Text that a window undid before it closed is not
offered, unless its editor held input that it could not report. The older recovery records of
the closed windows, also those of a Draft that a window moved from, are removed only once the
last text of these windows is stored. That includes the record of another window with a text that
one of them had recorded or tried to record. It counts as the same text when only the sender, a shown
Bcc field or an address that became a recipient differs. Until then, text that the original Draft has or had leaves
such a record alone too. A window that moved to a conflict copy needs the record of the
original only until the copy has one. Until then, another window that no longer needs that record
leaves it to the moved window. A window whose record was replaced by newer text of another window
writes its own again once that one saves, closes, undoes it or leaves the record to it, and so does a
window whose write storage refused. If storage refused newer text of two windows that recorded the same text, the newest
one replaces that record at the next retry. The newest text also goes first when a relaunch would
offer no record of the Draft, and the older one waits until it is stored. A Save, Discard or write
that is still running when a removal closes the windows leaves the other ones the record that they
need, and a text that it saved or discarded is not offered. A Save or Discard consumes every record of its window that no other window needs, in the same commit, also one
that storage kept without a reply. It first asks the other editors for text that they did not report
yet, and leaves its last record to a window whose editor cannot report its text, for example while an
input method composes. An autosave of a window without text that the Draft never had, also of that
window itself, leaves such a record alone too. That holds too for input that starts
while the autosave reads what storage kept. It asks again every two seconds until the editor can
report its text. If the Draft ends meanwhile, the text of the record that storage has is stored again
as text without its Draft, also when another window wrote that record. Against newer or older text
of another window, the newest record of such an editor counts as its text, also one that storage kept
without a reply or input that starts while the retry of the other window reads. When a removal closes
such a window, the last text that it gave to storage is stored and ranked like the text of any other
closed window, with the time at which this window typed it, also if storage refused it or did not
reply. Older text that the window replaced is then not offered, also after a move to a conflict copy
or when another window saved the last text. A Discard that fails during the removal offers the text
that the window still has, and none if the person had undone it. Text that a window gives back only
after the removal does not replace newer text that is already stored, and waits while storage cannot
be read to compare them, or while an open window of that Draft is storing its own. An editor that opened too
late for its window leaves newer text of an open window alone, also when storage fails meanwhile,
and offers nothing without unsaved text
of its own. If the person has undone that newer text, its own text is kept, also
when the removal has closed that window and its text is still to be stored. If the open window moved to
a conflict copy, that window stores its text with the copy first, and both texts are kept. Once the person discards an
offered text, an open window of that Draft stores its own again, also the same text. A text that the person undoes before such input, while its own write still reads, is not stored,
also when the person goes back to an older unsaved text. After a move to a conflict copy, the next
retry stores the recorded text with the copy, because the original can end. An edit is never dated before the last one of its Draft, also when the clock was set back, so
the newest text is the one typed last. If storage cannot be read
then, Quit counts that text as not saved, and the next retry of an autosave or look at the recovered Drafts tries again. If storage refuses to remove a record of a closed window, nothing
offers it while the app runs, and the next change of a Draft or retry of an autosave removes it,
unless an open window needs it. If storing the last text fails for another reason than a
lock or a registration change, it is offered from memory. If the app then ends before a later
write succeeds, that text is lost and the next launch offers the older record. Signing out
drops the text, and text that its Draft already had goes when that Draft does.

A mailbox's removal deletes its credential and its mail from the device's storage, and does
not wait for a provider that does not answer. Work that waits for such an answer keeps what
it was working on in memory until the request ends: a refresh its saved mail, a delivery
check or a submission its message, and each request the credential it was sent with. For
Gmail and Graph, a renewal of access is sent with the saved credential, and every other
request with an access token only. The removal cancels refreshes, which ends their HTTP
requests at once. Any other HTTP request ends after 30 seconds without data, and an IMAP
command at its own timeout. A renewal of Gmail access is the exception: Google's SDK sends
it, does not pass the cancellation on, and ends it after 60 seconds without data. The result
is dropped.

| Expo responsibility                                                                                                                                                  | Swift owner                                                                                                                                                                                                                                                                                                                                                                                                 |
| -------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [Root layout](../../apps/mobile/app/_layout.tsx), [native intents](../../apps/mobile/app/+native-intent.tsx) and [scene place](../../apps/mobile/src/scene-place.ts) | The window receives OAuth callbacks, mailto and unwired-mail links. Notification taps wait for the addressed scene and registration. [MobileScene](../../native/mail-client/Sources/MailPresentation/MobileScene.swift) checks the account and mailbox incarnation before revealing a notification. A mailto link opens a reviewable Draft from the startup Profile.                                        |
| [Inbox](../../apps/mobile/src/inbox.tsx) and [command palette](../../apps/mobile/src/command-palette.tsx)                                                            | [MobileInbox](../../native/mail-client/Sources/MailPresentation/MobileInbox.swift) keeps selection, search, commands and navigation in the window. Use Command-K, swipe down on the phone header or use Commands on iPad. Command-F focuses saved mail search. Long press a message for actions.                                                                                                            |
| [Composer](../../apps/mobile/src/composer.tsx) and cancellation                                                                                                      | One [composer host](../../native/mail-client/Sources/MailPresentation/Composer.swift) surrounds the compact stack and regular columns. It keeps the editor across size changes. The app target supplies its first-responder call and the sheet's guard, which turns a downward swipe into Close. A route out of an edited Draft asks to save, discard or keep editing. Checkpoints use the account journal. |
| Account and system permission presentation                                                                                                                           | [MobileAccount](../../apps/apple/iOS/MobileAccount.swift) anchors sign-in and consent in the initiating window. Device notification authorization and the encrypted choice for each mailbox are separate. [Message actions](../../native/mail-client/Sources/MailPresentation/MobileMessageActions.swift) present native sharing and printing.                                                              |

A notification tap or an `unwired-mail://` message or thread link opens saved
mail in its connection's Inbox. A Thread link prefers the newest listed message
of that Thread. If the destination is missing from the list,
[`SearchCoordinator.hold`](../../native/mail-client/Sources/MailEngine/Queries/SearchCoordinator.swift)
looks across the connection's saved folders for the message by ID or the
Thread's newest saved message. It keeps that message even if the Thread grows.
For IMAP moves completed on this device it follows the new UID, including when
the original UID named the Thread. A link's `folder` is only a locator.

For an external move, the worker matches the departed Inbox message's own
RFC Message-ID to exactly one visible saved message in another folder.
Replies can share a Thread, so its ID cannot establish that match. The
encrypted Inbox window keeps the last 200 departure identities for its
UIDVALIDITY, including messages that left before backfill. Saved history
also supplies the identity while it retains the departed row. A confirmed
expunge retires the UID from the folder window and history together.
The lookup opens nothing if the original Message-ID is unknown, a history
segment is unreadable, a retained folder was skipped or multiple copies match.

The window holds the row outside the list without paging the Inbox. When the
connection changes, it looks up the row again and revalidates the reader's
actions against the new revision while keeping the parsed message on screen.
Archive, Delete, Spam and Move close it as they close a listed message.
Selecting another message or losing the held message ends the hold. Unreadable
protected storage withdraws it with the list.

A later selection, navigation or scene retirement supersedes a pending lookup
and its alert. A current request for missing or ambiguous mail still shows
**Couldn’t open mail**.

Settings opens in the iPhone navigation stack or in an iPad workspace
with a searchable sidebar. Account & Devices shows the signed-in identity,
the trusted device roster and account removal controls. Open a device
to see when it joined. Sign out to remove the current installation.
Removing another device requires fresh Product Sign-In and confirmation
of a new Recovery Key. Each window confirms or cancels only the proposal
it showed. A submitted removal survives a lost reply. A temporary roster
change can reject a retry while the original request can still commit.
Keep the original proposal until a receipt settles it or a change makes
it impossible to commit. The receipt and adopted epoch determine whether
the confirmed key is still current.
If restoration discovers that another key has superseded it, the account
keeps that warning through reenrollment until Account & Devices displays
it. A vanished device
or a Cancel from an outdated window refreshes the list without removing
another device or discarding a newer proposal.
Email Accounts shows mailbox access, verified sending addresses and
consent actions. **Remove…** [removes a mailbox](../gmail-inbox.md#gmail-mailboxes):
[SessionCoordinator](../../native/mail-client/Sources/MailEngine/Session/SessionCoordinator.swift)
discards its Outbox messages, removes it from the vault, then synchronizes when it can. It changes
nothing when those messages are not the ones that the person was told of, and the app asks again.
When another device removed the mailbox meanwhile, it discards only the messages the person was told
of. The write that discards them also saves a `ConfirmedRemoval`, which names the connection and its
epoch. While it is there, that connection admits no message, and restoration finishes the removal.
A removal that fails while the app runs deletes it again, because the person is told that the
mailbox stays. When it cannot be deleted, or restoration cannot finish the removal,
`AccountSession.mailboxRemovalPending` is true, and **Try Again** or a sign-out finishes it. **Try
Again** also renews an expired Product Sign-In. While the saved removals cannot be read,
`mailboxRemovalsUnread` is true: Settings says that it could not check, and sign-out waits, unless
the record is damaged, because that never reads again. An unsupported Draft beside them does not
hide them. Before the vault removes a verified mailbox, it tries to delete their Outlook
drafts. A failure does not stop the removal, as [Outbox](../outbox.md) says.
`mailboxRemovalPending` also stays true until the saved mail is deleted, the other devices can learn
of the removal and the server has dropped the mailbox's push registration.
[MailboxRemoval](../../native/mail-client/Sources/MailPresentation/MailboxRemoval.swift)
holds the question that every device asks. The native picker checks the active Profile, mailbox
incarnation, primary address, access and prior choice before committing
the encrypted default. A conflicting choice is read back for review.
The Swift alias service reads accepted Gmail Send As addresses. For
Microsoft and SMTP, it sends a single message from the proposed address
to itself. Both sending the code and publishing the address require an
unexpired Product Sign-In for this account, including after Google renewal.
A code is valid on the requesting device for up to ten minutes
and five attempts. Sending another code on the same connection
invalidates the old one. Only the verified address and mailbox binding
enter encrypted Product Sync. The verification message bypasses Drafts
and the Outbox so it cannot be retried on another device.
A save that fails or gets no reply keeps the code, so the same entry can
finish it.

On iPhone and iPad, **Verify…** under Sending Identities opens that check. Send
With lists the active Profile's connections that are signed in and are not Gmail;
the row is hidden without one.
[AliasVerificationModel](../../native/mail-client/Sources/MailPresentation/AliasVerificationModel.swift)
holds the sheet's steps and failures. It renews an expired Product Sign-In once for
the message and once for the save. Closing the sheet cancels the code. If a save
got no reply, the app then reads the aliases again.

On iPhone and iPad, From groups the active Profile's sending addresses
by mailbox and shows the provider and default. Manage Sending Identities
opens Email Accounts after the usual Draft close decision. Replies and
forwards match the original To and Cc within the receiving mailbox.
The registration remembers earlier addresses for that mailbox incarnation
before attempting Product Sync. A matching live alias supplies the current
spelling, including when only the capitalization has changed.
A remembered address can identify an unavailable sender, but cannot
authorize delivery. Gmail requires a current accepted Send As address.
For Microsoft and SMTP, an authenticated pull replaces the manual proofs in
the device Keychain, including withdrawals. After relaunch without Product
Sign-In, the client can use those proofs only after a fresh trusted-device
check for the same account and mailbox incarnation.

On the Mac, the account's windows share one
[MacSenders](../../native/mail-client/Sources/MailPresentation/MacSenders.swift). It
reads each mailbox's aliases when the mail runtime starts and at each activation or
reconnect. Refresh and Try Again read them again only for the mailboxes they ask. The
same rules apply to New Message, From, replies, forwards and the Draft warnings. A failed read keeps the last list. Until a read succeeds, From lists
the aliases this Mac remembers. A reply waits only for the first read to end. From has no
**Manage Sending Identities…** until Mac Settings lists them
([#4430](https://github.com/unwired-dev/product/issues/4430)).

The Mac's From menu is an `NSMenu`, `MacSenderChoices` in
[MacComposer.swift](../../native/mail-client/Sources/MailPresentation/MacComposer.swift),
because SwiftUI's `Menu` ignores a color on a section heading, keeps a second line's
color on the highlighted row and places itself. Attributed titles give both lines `text/secondary`, and the menu's delegate turns
the highlighted row's second line white, which AppKit does only for text without its own
color. The menu opens 2pt below From, or 2pt above it when it does not fit below and there
is more room above.

The Outbox checks that a selected alias still belongs to the original
mailbox when accepting a Draft, claiming it and handing it to the provider.
The Outbox stores the mailbox address separately from From. A rename stops
a queued send even if the old address now appears as an alias.
Gmail authorization refusals stop the send. Usage limits remain retryable.
The message keeps its From header. Ordinary SMTP delivery uses the
connection address on the envelope. If the alias is withdrawn before
submission, the Outbox stops and keeps the Draft available for editing.
If the provider already accepted the message, Sent filing and uncertain
delivery checks continue against that mailbox without resending.
Notifications separates device authorization from mailbox choices. On
iPhone and iPad, the active Profile owns the Quiet Schedule. The start,
end and switch sync independently. A Profile row opens its Quiet menu.
[QuietSettings](../../native/mail-client/Sources/MailPresentation/QuietSettings.swift)
reads all rows from one local revision. An edited row shows **Waiting to sync**
until a matching pull or a confirmed write, even across an offline restart.
When two devices change the same field, compare the devices, values and edit
times above and inside its group. Either Keep action checks the displayed edits
before saving the choice for all devices. A stale choice reloads the latest pair.
[ADR 0050](../adr/profiles.md#amendment--2026-12-18-unresolved-quiet-conflicts)
applies to both new mail and reminders. Each version uses its own values for
all contested fields and the merged values elsewhere. Either can hold an alert
back, leaving the gap between disjoint schedules open.
Settings waits for local registration access. Private Sync releases that
access during network requests and checks the initiating trusted device
before accepting a result or handling revocation. A successful pull saves
remote choices and conflicts even if publishing local edits fails.
A mail wake, including an IMAP IDLE change, refreshes
the preferences of Profiles with reminders owned by this device before
reconciling their alerts. New mail checks quiet hours again at each alert.
Privacy & Data holds the error reporting and on-device assistance controls. On iPhone and iPad,
[RecoveryKeyStep](../../apps/apple/iOS/RecoveryKeyStep.swift) covers the window from the
first mailbox until the first Recovery Key is confirmed or a sync finds it replaced, and
Account & Devices replaces a confirmed one.
[RecoveryKeyReplacement](../../native/mail-client/Sources/MailPresentation/RecoveryKeyReplacement.swift)
decides whether a failed request keeps or drops the key on screen.
[StorageExport](../../apps/apple/iOS/StorageExport.swift) shows Storage & Export on
iPhone and iPad, and
[StorageModel](../../native/mail-client/Sources/MailPresentation/StorageModel.swift)
holds its logic.
The remaining [Settings qualification](https://github.com/unwired-dev/product/issues/4373)
blocks the
[cutover](https://github.com/unwired-dev/product/issues/4294). While a device is pending,
the approval code is available only in the active scene. Leaving the scene
clears the Recovery Key entry. A cold signed-out start opens Welcome, which leads to Sign In
and to Privacy & Data; both have a Back control. A completed sign-out from first mailbox setup and
an interrupted sign-in open Sign In over Welcome.

Filter starts with unread mail. Tap **Filtered by** to edit Unread and Only
Mail from Today, then apply the choices or dismiss to cancel. The list uses
the device’s local day. Search starts with the device's Recent Searches, or
**Search Mail** while there are none, in Current Mailbox or across the visible
mailboxes when opened from All Inboxes.
All Mailboxes reads the Profile’s Inbox preferences before searching saved
mail in its visible connections. Results name their mailbox, appear newest
first and bypass the filter. Replies use the mailbox that owns the result.
Refreshing the same visible mailboxes preserves selection and Undo. Close
Search restores the original mailbox and filter. The unread count covers
the entire mailbox. On iPad, an Inbox heading adds how long ago its mailboxes
were last brought up to date, taking the oldest of them. It leaves the time
out until each has synchronized once, and while Sync Status reports one that is
updating, paused or failing. Mobile rows use the device’s local calendar to show
the time today, Yesterday, the weekday or a short date. VoiceOver gets
the full date and time, including in Search without day dividers.

On iPhone, Previous Message and Next Message in the reader’s navigation bar
open the message above or below in the list, as the filter or Search shows it.
Each is unavailable where the list ends. A message that leaves the Unread
filter when it opens keeps its place for the next step. At the last loaded
message the reader loads older mail, except in Search. After either, Back
returns to the message that was open last or, once it left the list, to the
nearest one still there. A message held outside the list has neither. Nor has
a wide iPhone, whose list stays beside the reader and does not move when the
reader closes.

The reader’s More menu and row accessibility actions offer Move to Spam
only for writable messages outside Spam and Trash. The action includes
eligible saved messages in the same Thread and mailbox, even when Search
matches only one. Drafts are excluded, including on replay. Microsoft must
report a Junk folder and IMAP must support moving to a single resolved Junk
folder. Undo withdraws unsent moves and restores each moved member to its
original folder or Gmail labels. Undo also checks for newly marked Drafts.
Mail in Trash or Spam offers Move to Inbox instead, named Not Spam in the
reader’s More menu (Reply menu on iPhone) for mail in Spam. Not Spam includes the Thread’s other
messages in Spam and offers Undo, which returns them to Spam but leaves any
that another client had already moved out. Move to Inbox from Trash moves one
message and offers none. Both exclude Drafts, including on replay, and report a
permanent refusal to the initiating window. On iPhone and iPad a row's menu offers them
too. On iPhone the reader then closes, which for Not Spam shows the toast with Undo. Microsoft must report an Inbox
folder and IMAP must support moves
([#845](https://github.com/unwired-dev/product/issues/845)).
IMAP keeps a copied message pending while deletion of its source is uncertain.
The initiating window receives a permanent refusal of either operation even
if Search changed or closed before the next reconnect. The same goes for a
refused move to another connection and for a refused Undo of any change
([#4591](https://github.com/unwired-dev/product/issues/4591)).

New Message in the Inbox requires its mailbox to support sending. A reader
covering the list prefers its own mailbox. For receive-only mail it uses
the Profile default, or the first usable sender if no default is set. A
default awaiting authorization stays in From and blocks Send until the
user selects a usable sender. During Search only the covering iPhone reader
offers New Message.

[MobileMailboxes](../../native/mail-client/Sources/MailPresentation/MobileMailboxes.swift)
lists the same [destinations](../../native/mail-client/Sources/MailPresentation/Sidebar.swift)
as the Mac sidebar, except Saved Searches, which
[#847](https://github.com/unwired-dev/product/issues/847) owns. On iPhone it is
the page before each list, with Drafts as its last row and Settings in its header. On iPad it
is the sidebar. Where three columns do not fit, Show Sidebar puts it in the list's place, and
choosing a mailbox or rotating brings the list back. The Profile Switcher lists the Profiles
that own a mailbox. Choosing one opens its All Inboxes. The window also follows the mailboxes
it does not list, so their counts and failed folders stay current
([#4476](https://github.com/unwired-dev/product/issues/4476)). Opening a Unified Mailbox reads
each Gmail or Microsoft mailbox's view from its provider, as opening a label does. Microsoft's
All Mail shows saved mail only, because it spans every folder.

The Outbox row follows Sent while the active Profile has an outgoing message or its Outbox could
not be read ([#4688](https://github.com/unwired-dev/product/issues/4688)). Every window's `MobileScene`
and `MacInbox` use the same [Outgoing](../../native/mail-client/Sources/MailPresentation/Outgoing.swift)
model, which decides what each message offers, asks before an action that could lose or repeat a
message, and reloads after `RefreshCoordinator.outgoingChanged`. Only the
[views](../../native/mail-client/Sources/MailPresentation/MobileOutgoingViews.swift) differ. The
window's saved place keeps the Outbox, so a relaunch reopens it, or All Inboxes once it is empty. Run
the synthetic app with `create-project.rb --testing --mobile-fixtures=outbox` for a failed, an unknown
and a waiting message. Its provider answers by the recipient's domain and sends nothing.

The All Inboxes command opens the current Profile’s visible Inboxes.
Filters offers Include Mail From when more than one mailbox is visible.
The checklist affects the list without changing Search or the Profile’s
default sender. If fewer than two mailboxes remain visible, Filters clears
mailbox exclusions and keeps any Unread or Today filter. Inbox returns to
the individual mailbox. Switching Inboxes within the same Profile keeps
Undo Send available until its original deadline.

The regular iPad palette follows the
[approved wide input](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T/Unwired-Mail?node-id=113-32785).
It shows ⌘K in the Inbox heading and anchors commands to the input that
opened them. The regular composer card places Commands between New Message
and From without a ⌘K key cap. With a
message selected and no field focused, Delete moves it to Trash and
Shift-Command-U toggles its read state when the mailbox permits. Shift-L,
the reader toolbar, the row menu and Commands toggle the selected Thread’s
Pin. Windows share Pins within one account runtime. Registration stores
edits in the encrypted collection before syncing. Windows serialize local
Pin edits and share a sync pass. An edit during that pass requests another
pass, and foreground polling retries offline edits across all Profiles.
The synthetic pilot keeps
Pins in memory. On iPhone and iPad the reader's toolbar and Commands open the same
Move picker, as V does on iPad. Where the list shows beside the reader, the open
message's row menu offers it too, while the button is enabled. The button is disabled while a Draft is open, or when
the message has no folder or Archive and its mailbox cannot give it to another
connection. Snooze offers its times in the iPad toolbar's menu and the iPhone's sheet,
which leaves Tonight to its calendar.
On every platform a Snooze that cannot be saved opens its message again, unless the person opened
another one or left the list meanwhile.
The pilot has no delivery service or access to personal files.

Each iPhone and iPad window saves its place when it changes, in the encrypted
[`window-places.enc`](../private-inbox-storage.md) that the Mac windows use. iOS writes scene
storage only when the app leaves the screen, so a crash would lose the place
([#4930](https://github.com/unwired-dev/product/issues/4930)). A window has one place, which
names its Profile and opens only among that Profile's mailboxes. The place holds the
mailbox's identifier and digests for its folder and the selected message. All
Inboxes, Snoozed, Pins and a Unified Mailbox reopen without a selection if the
reader’s mailbox disappears. A Unified Mailbox saves its
role, and an open message the number of older pages its list showed, so a relaunch pages back to
it. Restoration matches the digests only against the current workers, their saved
folders and visible rows. A folder that is gone reopens its mailbox's Inbox. Saved mail that
cannot be read offers Try Again and keeps the place. Search text,
Draft content and authorization callbacks are not saved. When a new account runtime replaces
the window's, the window hands its place over itself, because the last save may not have
finished. The pilot saves places only with the launch argument `-MobilePlaces YES`. Cold
routes take precedence over a saved selection. A link to a message outside
the loaded Inbox cannot reveal it. A thread link selects its matching Inbox
row. The registration screen supports Gmail consent. To offer Microsoft mail, set
`UNWIRED_MICROSOFT_CLIENT_ID` to the public application UUID and register
`msauth.<bundle-id>://auth` for each generated bundle ID, including any
push override. After the first mailbox connects, accepting the alert enables
its encrypted switch and requests system authorization. Keep the
maintained client for first-time IMAP setup.

The [legacy host inventory](../legacy-host-removal.md) lists what the Expo release and
rollback build still consumes, what outlives it and the checks that replace it. Keep
every listed item through rollout acceptance in [#4294](https://github.com/unwired-dev/product/issues/4294).
[#4295](https://github.com/unwired-dev/product/issues/4295) owns removal after the final
fallback and comparison runs retire.

### Encrypted upgrades and rollback

[Step 26](https://github.com/unwired-dev/product/issues/4292) protects both maintained
hosts and the Swift registration builds. Start the selected binary only after
stopping the previous app and its background triggers. Keep the bundle ID,
signing team, sandbox, Keychain groups, Google client ID and Convex deployment
unchanged. Use a bridge build with the ownership check for the reverse transition.
Earlier builds that ignore the lock cannot participate.

Both registration paths and the fixture bridge open
[one installation](../../native/private-inbox/Sources/PrivateInbox/PrivateInboxStore.swift).
The runtime is selected once per process across windows, account switches and
background tasks. On Mac the first opener also takes a nonblocking exclusive
lock on `writer.lock` in Application Support until exit. Never unlink the file
to force a handoff. On iOS and iPadOS the OS runs one app process for its private
container. The process retains the selection through suspension without holding
an idle file lock. Moving this store to an App Group or adding an extension
writer requires a new exclusion mechanism before sharing it. On all platforms
`store.lock`, generation checks and expected revisions protect individual
operations, including adoption of the old single mailbox.

Once exclusive, the opener clears abandoned plaintext exports, picks and
attachments even if startup subsequently fails. Registration checks the saved
version, deployment and client. Only an acknowledged removal for that identity
can resume keyless mailbox cleanup. The receipt stays until the remaining
[account cleanup](../account-removal.md) succeeds. The opener checks the database
key and authenticates the current Drafts and mailbox heads before publishing a
writable store. A refusal starts no account worker. No copy or conversion is needed.

Only after an unsuccessful open, the person can confirm
[separate storage](../private-inbox-storage.md#failure-behavior). The Swift
client records this choice in a device-only Keychain item. It uses a separate
directory, registration service and database key on subsequent opens. The
bundle ID, OAuth audience and bridge namespace do not change. The choice cannot
race an outstanding open or replace a running writer. On Mac, separate
storage takes the original installation's `writer.lock`, because both share
temporary files and notifications. So one process owns both, and the choice
cannot be made while another copy runs. Until a process opens an installation,
each attempt reads the choice again, because another process can have saved it.
It never adopts the old
Outbox or changes an existing credential to match another deployment.

| Durable state                                                        | Maintained readers and writers                                                       | Swift readers and writers                                                                                                                                     |
| -------------------------------------------------------------------- | ------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Registration v1, device proof, Private Sync and provider credentials | `UnwiredRegistration` and `RegistrationStore`                                        | `SessionVault` uses the same registration and device-only Keychain services.                                                                                  |
| Mailbox v1, scoped actions, encrypted segments and cached bodies     | Gmail, Graph and IMAP stores through the registration bridge and legacy cache reader | `AppleMailbox` and `MailboxWorker` use the same connection IDs, epochs, revisions and authenticated contexts.                                                 |
| Drafts v1, sync floors, tombstones, composer recovery and assets     | `createDrafts`, recovery reader and asset operations through the bridge              | `DraftRepository`, `DraftSession` and `DraftAccess` share the account document, checkpoints, asset IDs and digests.                                           |
| Frozen sends, claims, cleanup and Sent receipts                      | Maintained Outbox and Drafts store                                                   | `OutboxProcessor` updates that same document. The original device retains delivery ownership. Convex claims and provider reconciliation remain authoritative. |

Run the [signed transition](../../native/private-inbox/integration/upgrade.zsh)
with the [Mac storage probe signing settings](../private-inbox-storage.md#native-wiring-and-signing).

```sh
mise exec -- zsh scripts/with-native-build-lock.zsh zsh native/private-inbox/integration/upgrade.zsh
```

The runner signs two test binaries as `dev.unwired.storage-probe.StorageHost`
and compares entitlements. Each [journey](../../packages/mail-core/test/upgrade.mjs)
uses a fresh sandbox subdirectory and Keychain services across launches.
The bridge seeds synthetic Gmail and outgoing mail. Swift archives offline, edits
the Draft and recovers an interrupted handoff as unknown. The maintained
TypeScript stores reopen that revision and save a Draft edit and an uncertain
Invitation Response. Swift then verifies the edit, attachment and pending action.
Both binaries must reject overlap, a changed deployment, future mailbox or
Draft versions and a missing database key. Refusals preserve ciphertext while
clearing abandoned exports. A separate interruption after sign-out checks that
only a matching, acknowledged removal can resume without the database key.
The runner removes its fixtures and builds. Keep the build logs and `journey.log` in `artifacts/private-inbox/upgrade.*`.
This exercises the two storage paths in signed Mac probes. It does not qualify
distribution binaries, physical devices or live providers.

**Recovery.** Pause rollout and stop writes, delivery and background triggers
on a mismatch, lost state, unexpected traffic, isolation failure or duplicate
submission. After unlock or a clean process exit, retry the same binary.
For missing Private Sync keys use [trusted-device approval or recovery](../private-product-sync.md).
Never replace a missing database key. Rehearse the exact pair on isolated
synthetic installations with the command above and repeat the
[hosted vault suites](../private-inbox-storage.md#native-wiring-and-signing).
Only switch back if the fallback can read and update the latest durable state
without losing any field. Keep uncertain sends in reconciliation. Never restore
a backup queue or replay an external effect. If either check fails, keep writes
paused and ship a forward repair. #4300 must retain the probe generator, signing
setup, fixtures, compatibility readers and recovery commands. #4295 may remove
the bridge and comparison builds only after #4294 accepts rollout, #4300 confirms
the last consumer and equivalent recovery coverage is in place.

### Swift migration checklist

For each port, extend the [baseline ledger](https://github.com/unwired-dev/product/issues/4267#issuecomment-7694298598)
on [#4266](https://github.com/unwired-dev/product/issues/4266). Link the entry in the PR.
Keep the comparison revision at `420990da9` and record subsequent safety fixes on both paths.

- Name the scope, platforms, providers and observable behavior, including privacy,
  failure and recovery. Record known differences and deferred evidence.
- Map each entry point and bridge operation to one shared owner. Identify the
  host-specific work and justify each new dependency or architecture exception.
- Update the [executable references](../../native/mail-client/Tests/MailClientTests/RetirementTests.swift).
  Keep each protected outcome until its risk is gone. One scenario can cover
  several outcomes. When consolidating tests, identify the surviving assertions
  and drop references to redundant cases in the same change.
- Run the [package tests](#build-the-pilot), the affected maintained suites and
  any required signed or provider checks. Attach the revision, commands,
  results and gaps. Inspect assertions and callers in review. The package checks
  source references and declared coverage, so a renamed test needs an update
  and a passing reference check alone cannot prove equivalent behavior.
- Trace remaining consumers of code, tests, fixtures, build tasks and dependencies.
  Remove each item after its last use and unique risk are gone, or name the
  owner, rollback need and earliest removal gate. Check the recovery path too.

The pilot covers synthetic Gmail on iPhone, iPad and Mac. Both maintained hosts
still need these paths for comparison and rollback. [#4295](https://github.com/unwired-dev/product/issues/4295)
owns their retirement after the last consumer moves, [#4294](https://github.com/unwired-dev/product/issues/4294)
accepts rollout and [#4300](https://github.com/unwired-dev/product/issues/4300) separates the remaining builds and checks.

| Ledger entry              | Last consumers to check                                                                                                                 | Shared owner and evidence to keep                                                                                                                                                                                                                                                                     |
| ------------------------- | --------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| iPhone and iPad           | Expo Router, mobile account, Inbox and composer hosts, native journeys and release plugins                                              | [Swift scene owners and fallback inventory](#iphone-and-ipad-interactions). Keep notification, route, interrupted edit, layout and accessibility coverage.                                                                                                                                            |
| Mac registration          | React Native macOS `registration-onboarding.tsx` and `registration-gate.tsx`                                                            | [Mac setup](#product-sign-in-and-removal) uses SessionCoordinator and the same vault. Signed startup, pending-device and Gmail replay tests protect the routing decisions. Keep both maintained hosts and their tests for rollback through #4294 and retirement under #4295.                          |
| Mac desktop               | React Native macOS `window.tsx`, desktop composer routing, `AppDelegate.mm`, command, sidebar, text editor, file drop and print bridges | [AppKit windows](#mac-windows-and-commands) and shared presentation cover independent selection and editor handoff. Keep the Pod and Metro builds, `verify-native.ts` and `WindowTests.swift` for fallback through #4300 and #4294. #4295 owns removal.                                               |
| Reader actions            | Both maintained invitation cards, unsubscribe banners, Outbox rows and native print and export bridges                                  | [Message actions](#message-actions). Keep malformed input, interrupted response, confirmation, Undo, cancellation and connection replacement tests.                                                                                                                                                   |
| On-device assistance      | Both maintained readers, composers, Settings and the qualification runner                                                               | [Shared session and Apple providers](#on-device-assistance-and-translation). Keep consent, stale result, input privacy, installed-language and Undo checks.                                                                                                                                           |
| Settings and reporting    | Both maintained Settings hosts, localization bundle, reporting bootstrap and collector                                                  | [Shared owners and evidence](#settings-language-and-diagnostics). Keep native projection and cancellation checks.                                                                                                                                                                                     |
| Private Sync and Profiles | Expo and React Native macOS registration, devices and Profile settings                                                                  | [Shared coordinators](#trusted-devices-private-sync-and-profile-assignment) and hosted Keychain scenarios cover admission, recovery, rotation, stale reads and ownership conflicts. Keep vault and older-ciphertext tests.                                                                            |
| Installation handoff      | Expo and React Native macOS registration, Drafts and Outbox, plus Swift foreground and background activation                            | [Signed transition](#encrypted-upgrades-and-rollback) checks single ownership and latest-state rollback. Keep the lock-aware fallback and probes through #4300 and #4295.                                                                                                                             |
| Encrypted Inbox           | Both maintained Inbox stores and registration bridges                                                                                   | [AppleMailbox](#pilot-mailbox-access) shares the vault. The signed mailbox probe compares scope, revisions and locked storage. Keep the underlying vault.                                                                                                                                             |
| Offline Archive and Undo  | Both Inbox stores and the maintained replay adapter using synthetic Gmail                                                               | [MailEngine](#compare-archive-across-restarts) replays the same trace across restart and checks effective changes. Keep the trace for Swift and the separate Gmail backfill regression for lost label replies.                                                                                        |
| MIME and reader resources | Both maintained Inbox stores still use mail-core MIME selection, attachments, remote settings and the native bridge.                    | [MessageReader](#bounded-message-reads) and [MIMETests](../../native/mail-client/Tests/MailClientTests/MIMETests.swift) cover bounded bytes, header conflicts, explicit downloads, CID scope, link inspection and withdrawal. Retain the vault, TLS fixtures and host recovery tests through rollout. |
| Cached reader             | Both message views use the sanitizer and remote consent policy. Both composers also import `react-native-webview`.                      | `MailContent.readerBody` and `ReaderTests` cover passive output and plain fallback. Keep consent tests and each host's WebView dependency through its last importer. The [signed pilot](#signed-inbox-pilot) exercises WebKit and the scoped reader.                                                  |
| Background execution      | Both maintained hosts, freshness.ts, notifications.ts, send-reminders.ts and their native bridges                                       | [Shared scheduling and policy](#background-execution-and-notifications) cover coalescing, expiry, action isolation, alert privacy and device-owned reminders. Keep both hosts and rollback fixtures until #4295 after #4292–#4294 and #4300.                                                          |
| Gmail beta                | Both maintained registration bridges, Inbox stores, composers and Outboxes                                                              | [Hosted journey](#gmail-beta-qualification) joins SessionCoordinator, MailboxWorker, ComposerModel and OutboxProcessor. Retain the signed pilot, warm-cache comparison and maintained authorization and recovery tests through qualification and rollback.                                            |
| IMAP and SMTP             | Expo and React Native macOS IMAP Inbox, history, actions, Outbox and the controlled and certification servers                           | [IMAP and SMTP](#imap-and-smtp) keep UID identity, IDLE cancellation, move recovery, envelope privacy and separate Sent filing. Retain the shared SwiftMail engine.                                                                                                                                   |
| Microsoft mail            | Expo and React Native macOS Inbox, search, attachments and Outbox, plus the synthetic Graph provider                                    | [Graph reader and shared worker](#microsoft-mail) cover expiry, moves and stale pages. Keep the provider, vault and delivery recovery tests through rollout and rollback qualification.                                                                                                               |
| Unified mail and search   | Both hosts’ mailbox-folders, sync-status, mailbox-views, saved-body-search, Saved Searches, Pins and bulk actions                       | [Scoped mail and search](#scoped-mail-and-search) owns cross-connection identity, coverage and grouped Undo. Keep maintained readers, vault bridges and tests for rollback through #4294 and the #4300 audit before #4295.                                                                            |
| Comparison builds         | Expo and React Native macOS release and journey runners                                                                                 | Retain each host's `native:build` and the `open-read-relaunch` build and journey fixture. Keep synthetic selection outside distribution builds.                                                                                                                                                       |

### Allowed direct imports

The table lists first-party imports, not transitive dependencies or system
frameworks. Expose only the products the app targets consume. `MailContent` is
internal to the client package. `MailScenarios` is a separate test-support
product, not part of any production product. Test bundles can import the
implementation under test and the scenario product.

| Target                        | Direct imports                                                  | Responsibility                                                                                                |
| ----------------------------- | --------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| `MessageDocument`             | None                                                            | The semantic document, its validation and editing rules. No UIKit or AppKit.                                  |
| `MessageEditor`               | `MessageDocument`                                               | The text view for iPhone, iPad and Mac. No Draft, engine or catalog.                                          |
| `MailDomain`                  | `MessageDocument`                                               | Shared values and narrow interfaces. No UI, storage or SDK types.                                             |
| `MailContent`                 | `MailDomain`                                                    | Bounded transformations. No network, file I/O, credentials or WebKit.                                         |
| `MailEngine`                  | `MailDomain`, `MailContent`, `MessageDocument`                  | Decide what to load, persist, submit, retry and publish.                                                      |
| `PrivateInbox`                | None                                                            | Own secrets, file protection and authenticated operations. No dependency on the new package.                  |
| `AppleAdapters`               | `MailDomain`, `PrivateInbox`                                    | Implement engine capabilities, convert types, connect cancellation and translate errors.                      |
| `MailPresentation`            | `MailDomain`, `MailEngine`, `MessageDocument`, `MessageEditor`  | Present scoped state and issue commands. No adapter or vault imports.                                         |
| `UnwiredMobile`, `UnwiredMac` | `MailPresentation`, `MailEngine`, `AppleAdapters`, `MailDomain` | Construct the runtime, own platform UI and handle OS callbacks. Only test configurations add `MailScenarios`. |
| `MailScenarios`               | `MailDomain`                                                    | Deterministic clock, external responses and controlled failures. No production entry point.                   |

The critical rule is that **`MailEngine` never imports `AppleAdapters`**. For
example, the engine specifies the storage operation it needs; the adapter
implements it using the vault. The vault does not import the engine's models.
Only `Shared/` constructs the production graph. A scene receives a scoped client,
not the adapter collection. No service locator, process-wide mutable view model
or generic bridge taking a function name and an untyped payload.

## Module contracts

### MailDomain

Define the values crossing module boundaries, not all the app's types. Use
distinct Swift types for Product Account, Mail Profile, Mailbox Connection,
provider folder, Thread, message, Draft and delivery identifiers. Include the
connection incarnation in references to provider data. Include folder identity
and UIDVALIDITY for IMAP UIDs. An email address, row index or bare provider ID
is never sufficient to select an owner.

Declare one as [`Identifier`](../../native/mail-client/Sources/MailDomain/Identifier.swift)
of its owner, as `Draft.ID` and `MailboxScope.Connection.ID` do. It is never
empty and is encoded as the bare string, so stored documents and Private Sync
records keep their format. Use its `rawValue` only where a value leaves the
typed code: the vault, a notification's `userInfo`, a digest, or a document or
composite key.

Keep safe display values and immutable, `Sendable` snapshots here. A Draft holds
the semantic document, whose types come from [`MessageDocument`](#messagedocument-and-messageeditor). Keep SDK objects, credential-bearing transport envelopes, private
keys, provider tokens and mutable reference graphs out. Define capabilities only at boundaries
that really vary, such as a durable store, provider transport, clock or system
notification service. Internal feature helpers need no protocol.

For a [scoped IMAP read](#bounded-message-reads), `MIMEInput` holds the message
reference and its original, untrusted bytes. Preserve the [native read checks](../../native/private-inbox/Sources/PrivateInbox/ImapMailbox.swift)
on UIDVALIDITY, UID, advertised minimum size and actual byte count. `AppleAdapters`
returns `MIMEInput` only if the bytes fit the 40 MiB limit. `MailEngine`
rechecks the active scope and passes the input to `MailContent` for bounded
parsing, as in the [maintained reader](../../packages/mail-core/src/imap-inbox.ts).
Never include the raw input in UI snapshots or diagnostics.

### MessageDocument and MessageEditor

`MessageDocument` owns the semantic document: its stored types, validation and
every editing rule. `MailDomain` names the types `Draft.Block`, `Draft.Span` and
`DraftAsset`. `MessageEditor` owns the text view, with its drawing, selection,
input methods and Undo stack. Neither knows a Draft, an account, assistance or
the interface catalog. What the editor needs from its composer goes through
`DocumentEditorHost`.

### MailContent

Implement one conversion path for both hosts. A parser consumes bounded input
and produces values or a specific refusal; it never fetches a missing resource.

| Operation | Input                                                           | Output                                                                                            |
| --------- | --------------------------------------------------------------- | ------------------------------------------------------------------------------------------------- |
| Read      | Gmail parts, Graph body or scoped `MIMEInput`                   | Body parts, attachment descriptors, scoped inline references and invitation data                  |
| Present   | Selected body and display policy                                | Sanitized local markup, plain-text fallback, inspectable links and unresolved resource references |
| Import    | Draft markup                                                    | Semantic document plus unsupported-format information, never a silently degraded save             |
| Compose   | Validated semantic document, headers and attachment descriptors | Frozen MIME segments, calculated size and verified-asset insertion points, never editor HTML      |

The engine decides whether an external resource may be fetched. The vault
supplies verified asset bytes at handoff. Keep syntax libraries behind this
target. The reader parses HTML and CSS with its own Swift code; the
[parser assessment](../research/native-message-processing.md#styled-mail-4749)
records why and how it matches the maintained reader.

### MailEngine

Implement the following as **feature folders within one target**. Each row
names the code to write and the behavior to carry forward. Internal services
can call each other without exporting their storage models to UI code.

| Folder            | Build                                                     | Maintained behavior to preserve                                                                                                                                                       |
| ----------------- | --------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Session/`        | `SessionCoordinator`, `AccountSession`                    | [Registration](../../packages/mail-core/src/registration-flow.ts), [linking](linked-sign-in.md), mailbox consent, restore, sign-out and [pending account removal](account-removal.md) |
| `PrivateSync/`    | `TrustCoordinator`, `SyncCoordinator`, `ProfileDirectory` | [Enrollment, recovery, rotation, revocation](private-product-sync.md), sealed record merging and Profile ownership                                                                    |
| `Providers/`      | `GmailReader`, `GraphReader`, `IMAPReader`                | Provider-specific request planning, validated page decoding, cursor recovery, mutations, capabilities and Sent evidence                                                               |
| `Mailbox/`        | `MailboxWorker`, `ActionQueue`, `ReadScheduler`           | [Local-first Inbox](../../packages/mail-core/src/inbox-store.ts), incremental commits, history, bounded loads, optimistic actions and Undo                                            |
| `Queries/`        | `MailboxProjection`, `SearchCoordinator`                  | Unified views, scoped Threads, saved searches, pins, offline coverage and provider search                                                                                             |
| `Categorization/` | `RuleClassifier`, `CategoryAssignments`                   | [On-device System Categorization](#categories-and-mail-views), New-Mail-Only Categorization and User Overrides                                                                        |
| `Reader/`         | `MessageLoader`, `ResourcePolicy`                         | Body cache, consent, link inspection, remote images, attachment admission, invitations and unsubscribe                                                                                |
| `Composition/`    | `DraftRepository`, `DraftSession`                         | [Draft lifecycle](../drafts.md), autosave, conflict preservation, recipients, replies, signatures, templates and assets                                                               |
| `Delivery/`       | `OutboxProcessor`, `DeliveryReconciler`                   | [Atomic admission](outbox.md), Undo deadlines, claims, submission, reconciliation and Sent filing                                                                                     |
| `Background/`     | `RefreshCoordinator`, `NotificationPolicy`                | Coalesced wakes, [arrival rules](new-mail-notifications.md), actions, badges and reminders                                                                                            |
| `Preferences/`    | `PreferenceStore`, `ReportingPolicy`                      | Account, Profile and device preferences, blocked senders, mail rules, [consent and reporting](telemetry.md)                                                                           |
| `Assistance/`     | `AssistanceSession`                                       | [Bounded local input](../message-summaries.md), availability, cancellation, Draft assistance and [translation](message-translation.md)                                                |

Provider readers are not interchangeable transports. Gmail advances a history
ID and backfill checkpoint; Graph follows validated delta links; IMAP maintains
per-folder UID state. Keep those cursors private to the relevant reader. Share
the scheduling, ownership checks and commit protocol. For example, an IMAP
UIDVALIDITY reset invalidates that folder's old identifiers, not the entire
Product Account. See [Gmail](gmail-inbox.md), [Graph](microsoft-mail.md) and
[IMAP](imap-mailboxes.md) for the different recovery paths.

### AppleAdapters and PrivateInbox

Keep the existing [Swift package](../../native/private-inbox/Package.swift)
independent. Replace the React-facing parts of the [bridge](../../native/private-inbox/bridge)
with narrow Swift entry points. Do not copy all bridge code into the app or
make the internal registration store public.

| Capability the engine calls         | Adapter work                                                                                                               | Privileged implementation to keep                                                               |
| ----------------------------------- | -------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------- |
| Identity and device trust           | Present consent in the initiating scene; return a typed outcome                                                            | Provider proofs, credential refresh, device verification and Keychain writes                    |
| Private Sync and account operations | Validate operation-specific request and response types; preserve revisions                                                 | Credential attachment, Convex HTTP and site routes, sealing, key agreement and durable adoption |
| Mailbox and Draft storage           | Map scoped values to the compatible document format and expected revision                                                  | Encrypted files, locking, atomic replacement, protection and verified assets                    |
| Provider mail                       | Route typed operations and cancellation to the correct connection                                                          | Bounded Gmail and Graph requests, SwiftMail sessions, verified TLS and SMTP submission          |
| System integration                  | Convert permissions, pushes, execution time, notification actions, picker results and assistance responses to typed events | Reuse the relevant native platform code; no vault access for an ordinary UI operation           |

For example, `MailboxStore.commit` takes a scoped document and expected
revision. Its adapter calls the [encrypted store](../../native/private-inbox/Sources/PrivateInbox/PrivateInboxStore.swift)
and returns the new revision or a conflict, lock, ownership or storage failure.
It does not retry the write. Only the worker knows whether a newer checkpoint
requires restarting the page or whether a pending local action can be rebased.
Keep the [existing file and key contracts](private-inbox-storage.md); do not add
an independent database, plaintext index or second credential cache.

### MailPresentation and app targets

Use shared main-actor observable models for Inbox, reader, composer, settings
and account flows. Share rendering components, localized strings, tokens and
command availability. Keep routes, selection, focus and presentation state in
the owning scene. Wrap platform-specific presenters at the application edge.

- **iPhone and iPad:** one app target with compact navigation, regular split
  views, scene restoration, keyboard handling and adaptive composer presentation.
  Resizing changes the presentation, not the identity of the open Draft session.
- **Mac:** AppKit owns windows, responder commands, menu validation, settings,
  drag and drop, print and reopen. Bind commands to the key window's scope,
  not the most recently created Inbox. Preserve [window behavior](macos-client.md).
- **Both:** the reader receives only sanitized output in an isolated WebKit
  view with content JavaScript disabled. Use native body editing until the
  [Tiptap gates](../adr/0080-edit-the-draft-body-in-the-tiptap-page.md) allow the
  separate bundled editor. Its host enforces the [editor contract](draft-editor-evaluation.md#page-and-conversion-boundary):
  no network, persistent website data or external navigation, and an ordered
  final-document acknowledgement before Close, Save or Send. A selection update
  is not an acknowledgement. On refusal restore editing; on teardown cancel the
  pending action. Never share a reader script channel with the editor.

## Public application interface

Expose small, scoped interfaces rather than the entire runtime. The names
below describe proposed operations, not a second API schema. Reads deliver a
current snapshot followed by changes. Commands return a durable receipt or a
typed failure when durability is part of the operation.

| Caller                            | Operation                       | Contract                                                                                                                                           |
| --------------------------------- | ------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| App bootstrap                     | `restore()`                     | Resolve locked, signed-out, setup, pending removal or active state before starting account work. Never interpret missing keys as an empty account. |
| Scene                             | `openProfile(selection)`        | Resolve a valid Profile within this session or refuse it. A handle cannot outlive its account generation.                                          |
| Inbox                             | `observeMailbox(query)`         | Emit cached, scoped rows and sync status. End the subscription when scope is retired. A cached list remains usable during refresh.                 |
| Reader                            | `openThread(reference)`         | Prioritize visible bodies and share matching loads. Closing releases only this reader's interest.                                                  |
| Toolbar, keyboard or notification | `apply(action, selection)`      | Validate capability and ownership per connection. Return committed results and eligible Undo handles, not assumed provider success.                |
| Composer                          | `saveDraft(edit, baseRevision)` | Return saved revision, a preserved conflict or an explicit failure. A stale editor cannot silently overwrite a newer Draft.                        |
| Composer                          | `admitSend(draft, revision)`    | Validate the latest acknowledged content and assets. Return an Outbox receipt only after atomic admission. It is not a delivery confirmation.      |
| System callback                   | `handleWake(reason, deadline)`  | Join eligible work, honor expiration and complete the host callback once. A wake is not proof of new mail.                                         |

## State and concurrency

```text
Application runtime (one per process)
  ├─ Session coordinator and delivery execution permission
  ├─ Active account session
  │    ├─ Trust, Private Sync and Profile directory
  │    ├─ Shared read scheduler and refresh coordinator
  │    ├─ Mailbox worker × active connection
  │    └─ Draft repository and one Outbox processor
  └─ Scene model × window → scoped account handle, not a second engine
```

Use actors where work competes for mutable state, not one actor per folder.
The account owns a shared budget for interactive reads and backfill. Each
connection serializes commits, not all network traffic. The Draft repository
is the sole writer of the account's combined Draft and local Outbox document;
the Outbox processor requests transitions through it. It must not maintain an
independent writable copy. Private Sync never replicates the local Outbox.

After any suspension, check the session generation, current ownership and
operation identity before writing or publishing. Compare the durable revision
under the file lock; actor isolation is not a substitute. Snapshots can skip
obsolete revisions within the same scope. Never drop commands, Undo requests
or delivery results just because a subscriber disappeared. Surface a locked
store as unavailable, a conflict as a reread, and an uncertain submission as
reconciliation work, not a generic retry.

### Three operations across the boundaries

**Archive while offline.** The scene submits scoped IDs. The mailbox worker
checks capability, persists the intent and target identity with the projected
mailbox change, then publishes the new revision to all eligible windows. Each
window keeps its own selection. On reconnect the worker checks the target's
incarnation before issuing the mutation. A recreated label is not the original
target. A competing page commit forces a reread; it cannot erase the action.

**Ordinary Send after a restart.** Reload the original Undo deadline and
durable state. For cache-only access, require verified mailbox access before
claiming, checking Sent or filing a Sent copy. Persist a confirmed claim and
handoff before submission. A lost claim reply retries the same claim only.
Freshly verify device trust, mailbox authorization and current execution
permission at handoff. Expiration or revocation blocks a new submission. If a
provider may already have accepted the message, reconcile instead of resending.
If the answer is known but the write failed, retry recording it, not delivery.
SMTP Sent filing is a separate step. Preserve the [ordinary delivery rules](../outbox.md#delivery-rules)
and [execution lifetime](../outbox.md#application-execution); [Scheduled Send](../adr/outbox.md#adr-0076-deliver-scheduled-sends-from-any-trusted-device-or-the-provider)
has separate ownership and is not an alternate executor for this queue.

**Account or Profile change during a read.** Retire the affected handle first,
clear the scene's old content and cancel its subscriptions, WebKit resource
loads and assistance tasks. A Profile switch does not sign out the account or
stop other windows. Account removal invalidates all its handles and follows the
[durable removal procedure](account-removal.md). Discard late results even if
the new account contains an identical provider message ID.

## Build and verification order

1. **Foundation:** declare the targets and import checks. Build `MailDomain`
   and a narrow `PrivateInbox` facade with `AppleAdapters`. Prove that a signed
   fixture can be opened, a stale commit refused and a locked store left intact.
2. **First complete slice:** connect `MailScenarios`, `MailContent`, the Gmail
   worker, Inbox and reader models and both app targets. Run the same offline
   Archive and restart sequence on all three devices. Start no second writer.
3. **Trust and delivery:** add enrollment, Private Sync, Drafts and Outbox.
   Interrupt each durable transition. Prove no submission after revocation and
   no duplicate after losing a provider reply. Exercise final-editor-input loss.
4. **Breadth:** add Graph, IMAP/SMTP, search, settings, notifications and
   assistance through the same contracts. Reuse scoped queries and scheduling;
   do not force provider-specific recovery into a common cursor type.
5. **Distribution:** check the resolved target graph and both signed archives.
   Exclude test products, scenario data, React Native, Hermes and Metro bundles.
   Verify any approved editor resource separately. Follow the [migration gates](native-apple-client.md#delivery-order-and-acceptance)
   for provider evidence, performance, upgrade and rollback.

`MailScenarios` substitutes external responses and time, not the state machine
under test. Test composition can inject scenario responses behind the real
vault while keeping synthetic credentials inside native custody. Keep the
[signed storage and Mock Mail Session distinction](mock-mail-sessions.md).
Compare observable state, durable revisions, provider effects and error outcomes
against the maintained clients, not pixels alone or randomized ciphertext.
No proposed module is qualified by this document.
