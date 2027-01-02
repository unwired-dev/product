# Private Sync and the Recovery Key

Setup, coding rules, validation and observable requirements remain in this file.
Architecture notes live in the separate [architecture companion](architecture/private-product-sync.md).

[#599](https://github.com/unwired-dev/product/issues/599) initializes
Private Sync for a new Product Account on iPhone, iPad and
Mac. It creates the account keys on the first Trusted Device and presents a
user-held Recovery Key. A small real record round-trips through Convex: the
authorized Gmail mailbox descriptor.
[#600](https://github.com/unwired-dev/product/issues/600) lets an existing
Trusted Device [approve a new device](#approving-a-new-device), which then
receives the same keys.
[#601](https://github.com/unwired-dev/product/issues/601) lets a device without an
available Trusted Device [unlock with the Recovery Key](#recovering-with-the-recovery-key).
[#750](https://github.com/unwired-dev/product/issues/750) makes every device after
an account's first a Pending Device until one of those two admits it.
This follows
[ADR 0001](adr/product-sync.md#adr-0001-end-to-end-encrypted-product-sync) and
[ADR 0061](adr/accounts.md#adr-0061-separate-product-identity-from-registration-mailbox-authorization):
Product Sign-In alone never yields decryption keys, and missing local keys never
create replacement keys.

The [confirmed launch requirements](product/power-user-launch.md#confirmed-scope-additions-from-2026-10-24)
replace Private Sync transport of Draft content and assets with canonical
provider-hosted Drafts and encrypted local offline copies. This replacement and
its [automatic verified migration #1276](https://github.com/unwired-dev/product/issues/1276)
remain unimplemented. The [provider-hosted Draft plan](drafts.md#provider-hosted-draft-launch-plan)
tracks the replacement slices. The current Draft
transport is described in the [Draft guide](drafts.md#continuing-on-another-device);
other Private Sync data retains its existing end-to-end encryption requirements.

## What the person sees

After [Google](google-registration.md) or [Apple](apple-registration.md)
registration creates a new Product Account, the registration screen shows
**Save your Recovery Key**. The key is 52 Crockford base32 characters in 13 groups
of four. The copy explains that it is the only way to unlock encrypted product
data if every trusted device is lost, and that it cannot be reset. Gmail
authorization continues as before; the Recovery Key does not block it. The Swift
client on iPhone and iPad asks for the key after the first mailbox instead, as
described below.

The key stays on screen, across relaunches, until the person enters its final
group under **Last four characters** and chooses **Confirm Recovery Key**, which on
iPhone and iPad stays disabled until something is entered. Case,
spaces and the look-alikes O, I and L are accepted. A mismatch keeps the key
visible and explains the error. After confirmation the screen shows **Sync is on**,
and the key is no longer shown.

In the Swift client on iPhone and iPad, **Save your Recovery Key** is the last
onboarding step: it follows the first mailbox and fills the screen, also after a
relaunch, until the key is confirmed. Then the Inbox opens. Confirming needs no current
sign-in, because the key and its check stay on the device. The key is hidden, and a
started entry cleared, while the app is inactive. **Replace…**, approving a device and
removing one all need this confirmation first.

If another device replaced the Recovery Key before this one confirmed its first key,
for example after that key unlocked the other device, the first key can no longer
recover the account. In the Swift client on iPhone, iPad and Mac, a sync finds this out
from a newer key ring, because a removal replaces the Recovery Key too, or when both
halves of the published recovery material belong to another key: Convex says that the
account's [Recovery Key verifier](#keys-and-envelopes) differs, and the published
envelope does not open with the first key. The device then deletes its copy of the first
key, stops offering it and no longer accepts its confirmation. A replacement publishes
both halves together, so if only one differs it may be damaged. In that case, or after a
failed request, the key stays and a later sync checks again. Only a Trusted Device of the
account that presents its credential can ask about the verifier. It sends the verifier
that Convex received when the key was published, and learns only whether the current one
differs. This trusts Convex to return the account's current material, which the device
cannot check without the newer key. If the Keychain refuses the deletion, that
sync fails, the key stays hidden while the app runs and the next sync deletes it. An app
that quits before that shows the key again until it syncs.

On iPhone and iPad the Inbox then opens. On the Mac the key button and an open backup sheet
close. The device counts as backed up, so **Replace…**, device approval and removal
work, and it never receives the newer key. A device that also lost its encryption key
enrolls again instead. Until a sync finds the replacement, for example offline or
with an expired sign-in, the key can still be confirmed. The Expo and React Native macOS
clients do not check this yet
([#4596](https://github.com/unwired-dev/product/issues/4596)).

In the Swift client on iPhone and iPad, **Replace…** under **Account & Devices**
replaces a confirmed Recovery Key. It asks for a fresh Product Sign-In, then shows a
new key. A newly generated key is neither saved nor sent: the previous key works until
the person enters the last four characters of the new one, and leaving before that
changes nothing. If another window or device replaced the key in the meantime, the new
one is dropped and that key stays.
The device then saves the new key and publishes its wrapper. If the request gets no
definite answer, both keys must be kept: that saved key is shown again, also after a
relaunch, and **Try Again** sends the same wrapper. **Replace…** first checks the stored
key: if another device replaced it while that request was unanswered, the saved one is
dropped and a new key is shown instead.

On iPhone and iPad, **Copy** and **Save to Files** sit under the key; neither
confirms it, and **Confirm Recovery Key** still needs the last four characters.
**Copy** puts the whole key on the pasteboard as a local-only item, so Universal
Clipboard does not carry it to other devices, and the system removes it after two
minutes; the line beneath says so, and VoiceOver hears it. **Save to Files** hands
the system's export picker a plain-text file, **Unwired Mail Recovery Key.txt**,
that holds a heading and the key and nothing else: no address and no date. The
app stages it in a folder and file only this user can read (`0700` and `0600`), under
a name with no slash or colon, and deletes that temporary file when the picker closes, or at the next launch if the
app ended first, so the only copy is the one the person saved. A second press
while the picker opens starts nothing. A saved file or a failed save is reported on the same line; a
cancelled save says nothing. Neither action logs, reports or sends the key.

On the Mac, **Copy** and **Print…** sit under the key; neither confirms it. **Copy**
puts the whole key on this Mac's pasteboard only, so Universal Clipboard does not
carry it, and marks it concealed, which asks clipboard managers to keep no copy.
AppKit has no expiring pasteboard item, so the app clears the key itself after two
minutes, or when it quits first; a copy made since then is left alone. If the app ends
without quitting normally, for example after a crash, the key stays on the pasteboard
until something else is copied. The line beneath says the key was copied, and
VoiceOver hears it. **Print…** opens the system print panel as a sheet with one page
that holds what the saved file holds: a heading and the key, no address and no date.
The panel's own actions, such as saving a PDF, belong to the person; the app keeps no
copy. The panel looks for printers, so macOS may ask the person whether the app may
find devices on the local network. A second press while the panel is open starts
nothing. A panel that cannot open says so beneath; printing and cancelling say
nothing. Neither action logs, reports or sends the key.

The frames' **Save to Passwords…** is left out
([#2807](https://github.com/unwired-dev/product/issues/2807)): macOS offers an app
no public way to save a secret there that is not a website login.
`ASCredentialDataManager.save(password:for:title:anchor:)` and
`SecAddSharedWebCredential` save website logins for an associated domain,
`ASCredentialExportManager` exports for an app's own credential provider extension,
and the Keychain items an app adds for itself do not appear in Passwords.

Once Gmail is connected, the section lists the mailbox addresses decrypted from
Private Sync, for example `Encrypted mailbox list: alex@example.invalid.`. The
entry appears only after the device reads the encrypted record back and opens it.

If setup cannot reach Convex, the section reports that it will continue the next
time this device reconnects its Product Account to Convex. That happens on a Google
restore or any interactive sign-in, and the section offers **Sign in again** to do it
now. A connected mailbox whose descriptor has not been read back yet, for example
one chosen after an Apple relaunch, shows that it is not saved to private sync yet
and offers the same action. Signing in again rechecks a saved Gmail mailbox instead
of restarting Gmail consent. Reopening an account that already
has Private Sync keys on a device without them never creates keys. A device that
signs in to an existing account waits as a [Pending Device](#approving-a-new-device).
A Trusted Device that lost its local keys shows **Unlock private data on this
device** under **Account & Devices** and offers
[Recovery Key entry](#recovering-with-the-recovery-key), or signing out and in again
so another device can approve it. Nothing is reset. When that entry is the only
setup waiting, its saved mail still opens at launch. Recovery Key confirmation, an
unanswered removal's replacement Recovery Key, a device approval or a mailbox not yet
saved to private sync opens the account page first.

If the device loses its encryption key before the initial Recovery Key was
confirmed, that Recovery Key stays visible and must be confirmed before fresh
enrollment, unless the Swift client finds that another device replaced it. Retaining that backup does not permit Private Sync writes or decisions
about another device's enrollment. An unanswered removal also keeps its proposal
and Recovery Key. Checking again or cancelling reconciles a committed removal;
confirming again retries only the same previously submitted proposal. Once settled,
the installation enrolls again. If another removal superseded its Recovery Key,
only the current Recovery Key or another Trusted Device can authorize it.
If retrying that unanswered removal conflicts with changed account state after the device lost
its encryption key, it enters fresh enrollment without reporting the target as removed.

## Approving a new device

Product Sign-In admits only the device that creates the account's keys. Every
later device, on every account, signs in as a
[Pending Device](domain/identity.md). It reaches the Product Account but none of
its data: no account operations, Private Sync reads or push routing, and no Gmail
authorization. Its screen, **Add this device**, explains that an existing device
or the Recovery Key must authorize it. It shows **Approve this device** with a
one-time [Enrollment Code](domain/identity.md) of 56 Crockford base32 characters in
fourteen groups, **Check for Approval**, **Use your Recovery Key**, sign-out and
**Delete Unwired Account**. Copy the code or enter it on the trusted device. The
code stays on the device; Convex never receives it. A Pending Device can delete
the Product Account only after a recent interactive Product Sign-In.

On iPhone, the step shows the code with **Waiting for approval…** in place of
**Check for Approval**: the device checks every 10 seconds while the step is on
screen and the app is not in the background, without showing progress. A check
that cannot finish, such as offline, leaves the step and any message on it as
they were, and the next check tries again. An Apple device that has not signed
in since launch cannot check silently, so it shows **Check for Approval** until
the person signs in with Apple again. **Use Recovery Key Instead** opens the
Recovery Key as its own step, and **Wait for Approval Instead** returns to the
code. VoiceOver announces the waiting state once.

On a Trusted Device that holds the keys, **Check for a New Device** lists the
newest request. **Approve a new device** names the requesting device and asks for
**Code from the new device**. Case, spaces and the look-alikes O, I and L are
accepted. The last character is a check digit. An invalid check digit is reported on
the trusted device and nothing is sent. A different code with a valid check digit
cannot unlock the requesting device. **Decline** cancels the request. When **Approve
Device** or **Decline** fails for another reason, the request stays on screen with a
message that names the action that didn't finish and the button to choose again. The approving
device seals the account's newest key epoch; one that missed a removal adopts that
removal's key epoch first.

Each request also names the long-lived encryption key the new device will keep as
a Trusted Device. The approval is bound to that key as well as to the account, the
device and the key epoch, so it does not open on the device under any other key.
The same holds for a Recovery Key proof, which names that key too, and Convex admits
the device only with the key its approval or proof named.

On the new device, **Check for Approval**, or the iPhone's own check, collects
the approval. The device stores the account keys and then confirms them; only
that confirmation makes it a Trusted Device, already at the approval's key epoch.
It shows **Sync is on** with the mailbox list decrypted from Private
Sync, and the **Gmail** provider row appears.
Gmail on that device still needs its own authorization, and the Recovery Key stays
with the device that created it. If the approving device is removed, or a removal
supersedes the approved key epoch, before the new device confirms, the approval is
void: the new device discards the keys it stored, stays pending and shows a new
code.

A request and its code expire after 15 minutes, and an approval must be collected
within 15 minutes. The Pending Device ends with its code; signing in again or
**Check for Approval**, or the iPhone's own check, starts a new one with a new
code. When a request expires or is declined, the new device shows a new code.
When an approval does not open on this device, the device says nothing was
unlocked and shows a new code. An installation has at most one Pending Device,
and a Product Account at most three at a time. The Trusted Device limit applies
when a device is admitted.

Google devices renew their Product Sign-In silently for both checks. An Apple
device uses its current interactive sign-in. After a relaunch, either check asks
it to sign in with Apple again; the iPhone's own check never asks.

Convex refuses an approval when the request:

- is replayed or already approved;
- has expired, was declined, or was replaced by a newer request with another key;
- belongs to another Product Account or to a device that was admitted or signed out;
- comes from an approving device that does not hold the account's newest key epoch;
- uses a key epoch that is not current, including one superseded before collection.

An approval whose approving device was later removed opens nothing. None of these
change the account's keys or recovery envelope. Deleting the Product Account deletes
every Pending Device.

The backend never receives the Enrollment Code, account keys, or the one-time
private key. Each check evaluates expiry on the server anew. The approval is
removed with the Pending Device at admission; an expired approval is never
returned. The native module
keeps the code and private key in device-only storage until this device holds the
keys. [Protocol details](architecture/private-product-sync.md#trusted-device-enrollment)
are maintained in the architecture companion.

## Recovering with the Recovery Key

A device that shows **Approve this device** or **Unlock private data on this
device** also shows **Use your Recovery Key**. Enter the written Recovery Key under
**Recovery Key** and choose **Unlock with Recovery Key**. Case, spaces, hyphens and
the look-alikes O, I and L are accepted. Google devices renew their Product Sign-In
silently first. Apple devices ask to sign in with Apple again on every recovery
attempt, so a form left open beyond token expiry can still be retried. The renewed
sign-in must reach the same Product Account.

A Pending Device proves the key with a value derived from it for that purpose
only. Convex compares the value's digest with the verifier published with the
recovery envelope, and only on a match returns the envelope. The device opens it
with the key, saves the account keys and confirms them, and only then becomes a
Trusted Device. A Trusted Device that lost its keys reads its account's envelope
directly. The Recovery Key never leaves the device, and only after the envelope
opens does the device save the account keys. The device shows **Sync is on**
with the mailbox list decrypted from Private Sync, and the **Gmail** provider
row appears. Gmail on this device still needs its own authorization. The device does
not keep or show the Recovery Key afterwards.

Only the current Recovery Key unlocks a device. A removal replaces it in the same
step that activates the removal's key epoch, so the previous Recovery Key admits no
device and opens nothing of that epoch or later, although it still opens recovery
envelopes copied earlier. A person who loses every Trusted Device and the current
Recovery Key cannot regain access; deleting the Product Account is the only path
left.

Each Trusted Device holds a long-lived encryption key of its own for the Product
Account, which never leaves the device. The device that creates the account's keys
binds its public key with the first recovery envelope, and an admitted device binds
its key when it confirms admission. A Trusted Device that never bound a key, for
example one that lost a race to create the keys, binds one when the current Recovery
Key unlocks it. A bound key is never replaced, and a Product Sign-In alone binds
none. When a device loses its private key, even if its old account ring remains,
the next authenticated check assigns a fresh installation identifier and enters
Pending Device enrollment. Another Trusted Device or the current Recovery Key must
authorize it again; its earlier registration stays listed until it is removed.

A key that is mistyped, incomplete, or belongs to another Product Account unlocks
nothing. The device reports that the Recovery Key does not unlock this Product
Account and retains its existing account keys and encrypted data. A malformed key
is rejected before any sign-in. Otherwise reconnecting may create or renew this
device's approval request before checking the key, and the rejection shows the
current Enrollment Code, not one that request replaced. If the check
cannot reach Convex or is interrupted before the device is admitted, it stays
waiting, also after relaunch, and the attempt can be repeated; a device that
saved the keys confirms them on its next check. Recovery never creates replacement
keys, changes the recovery envelope or discards product data.

The section also explains that losing every Trusted Device and the Recovery Key
means the encrypted product data cannot be recovered, and that Unwired Mail cannot
unlock it for you. Nothing offers a reset, and mail in Gmail is not affected.

## Keys and envelopes

The native module holds every key and seals and opens every record. The shared
TypeScript flow in `packages/mail-core/src/product-sync.ts` decides what to
initialize, read and write, and derives the status. Enrollment, Recovery Key
recovery, key rotation adoption and Device Revocation are sequenced in
`packages/mail-core/src/product-sync-devices.ts`; the lists of other devices'
requests and Trusted Devices live there for the process. TypeScript receives
ciphertext, public keys, opaque identifiers, decrypted mailbox descriptions and,
only for the screen that shows or collects them, the Recovery Key and Enrollment
Code text, and never a key.

Each native step is named by its purpose and stores what must survive before it
returns: a Pending Device's one-time key pair and Enrollment Code before its
request is sent, an opened approval's or recovery envelope's key ring before
admission is confirmed, a prepared removal and its replacement Recovery Key before
anything reaches Convex, and a submitted removal before it is sent. Calls that
carry a Recovery Key proof (Pending Device recovery and binding a Trusted Device's
encryption key) and the admission that issues a Trusted Device identifier are made
by native code itself, which saves the new receipt before returning. When a native
Draft write is refused because a removal moved the account to a newer key epoch,
the Draft synchronizer asks the registration flow to adopt that epoch before the
next pass retries the write.

Sealed records reject altered ciphertext, account, identifier, epoch and schema.
A key ring that recovery, enrollment or a removal delivers opens only when every
key epoch is at least 1, appears once with a 256-bit key, and the current epoch
is the newest. A removal's ring must also move to a newer epoch than the device
holds, keep every key it holds, and keep the earliest epoch's key, which derives
every record identifier.
Prototype recovery schemas are never opened. Enrollment keys unlock data only
for the authorized Pending Device and its current one-time key. The first device,
a Recovery Key replacement and a removal each publish the Recovery Key verifier
with the recovery envelope they write.

Each [Mailbox Connection](gmail-inbox.md#gmail-mailboxes) has a private synchronized
description containing its provider and address, including whether it was removed.
Gmail credentials, access tokens, the Google subject and message content never
enter it. Mailbox credentials stay on each authorized device.

[Drafts](drafts.md#continuing-on-another-device) synchronize as sealed records,
including deletion tombstones, and their files as verified encrypted chunks.
All writes retain compare-and-set. Uploaded files remain encrypted until Product
Account deletion so offline conflicting copies can recover them.

[Mail Profile](private-inbox-storage.md#mail-profiles) definitions and connection
ownership synchronize as sealed `profile.` and `mailbox-profile.` records. Native code
owns sealing and opening them under their opaque identifiers, so Convex learns neither
Profile names and styles nor which Profile owns a connection. Clients predating
Mail Profiles never list these prefixes, so they can neither rewrite nor corrupt
them. Mailbox descriptions keep
their unchanged format. Each connection's [New Mail Notifications](new-mail-notifications.md)
switch synchronizes the same way, as a sealed `mailbox-notifications.` record bound to
the connection's incarnation and written only through compare-and-set. An IMAP
connection's chosen Spam and Trash folders synchronize as a sealed `mailbox-folders.`
record in the same way, so their names reach Convex only as ciphertext. A connection's
place among its Profile's connections and its display Color synchronize as a sealed
`mailbox-display.` record in the same way. A Mail Profile's Default Sending Identity
synchronizes as a sealed `profile-sending.` record bound to the Profile, naming the
chosen connection's incarnation and its address, written only through compare-and-set,
so the address reaches Convex only as ciphertext. A Sending Identity's signature
synchronizes as a sealed `mailbox-signature.` record bound to the connection, naming its
incarnation and address and holding the signature document, in the same way.
Each [Mail Template](drafts.md) synchronizes as a sealed `profile-template.` record
under an identifier derived from the template's, holding its Profile, name, subject,
body, any To, Cc and Bcc recipients and a random write identifier, with a sealed tombstone once removed. Writes use compare-and-set, and a
record that does not open under its own template's identifier is never adopted.
Each [Saved Search](gmail-inbox.md#saved-searches)
([#3884](https://github.com/unwired-dev/product/issues/3884)) synchronizes the same way, as a
sealed `profile-saved-search.` record under an identifier derived from the search's, holding
its Profile, name, query as typed, view and a random write identifier, so its name and query
reach Convex only as ciphertext.
Each Draft's [Send Reminder](drafts.md)
([#2830](https://github.com/unwired-dev/product/issues/2830)) synchronizes as a sealed
`send-reminder.` record under an identifier derived from its Mail Profile's and Draft's,
holding the Draft and its Profile, the due instant, the time zone and a random write
identifier, but none of the Draft's content, with a sealed tombstone once removed. Writes
use compare-and-set. A removal wins over a concurrent change, so a stale write never
restores a removed reminder, and of two concurrent changes the one written first wins. A
Draft sent or discarded before its reminder reached this device publishes a tombstone for
it, which removes the reminder whichever device writes first. A record that does not open under its own
identifier is never adopted or overwritten.
Each Mail Profile's [Blocked Senders](architecture/product/organization.md#mute-and-blocked-senders)
synchronize as one sealed `profile-blocked-senders.` record under an identifier derived
from the Profile's, holding each address's latest block or unblock and when it was made,
so sender addresses reach Convex only as ciphertext. Devices merge the changes address
by address, the later one winning, and write by compare-and-set; a record that does not
open, or names another Profile, is never adopted or overwritten.
Each Mail Profile's [Mail Rules](architecture/product/organization.md#mail-rules)
([#852](https://github.com/unwired-dev/product/issues/852)) synchronize in the same way as
one sealed `profile-mail-rules.` record, holding each rule's latest version or removal, its
place in the order and when it was changed, so rule names, conditions and folders reach
Convex only as ciphertext. Devices merge a rule's text, its place and whether it
is on separately, so that moving a rule never turns it back on. When two devices edit the same
text unaware of each other, the later edit wins and the other is kept as a rule that is off.
A removal is final, and a rule that only a newer app understands is kept as it is.
Each Mail Profile's Inbox preferences, including its Thread-list density
([#2202](https://github.com/unwired-dev/product/issues/2202)) and whether to group
[messages by Thread](gmail-inbox.md#gmail-mailboxes) (on by default), synchronize as one sealed
`profile-inbox-preferences.` record under an identifier derived from the Profile's,
holding each preference's latest value and when it was chosen
([ADR 0019](adr/product-sync.md#adr-0019-sync-mail-workflow-preferences-not-device-state)). Devices
merge them preference by preference, the later choice winning, in the same way, except
that a Favorites or folder change made from an order another device has since replaced
gives way to that device's order
([#2628](https://github.com/unwired-dev/product/issues/2628)).
Each Mail Profile's reading preferences, today when opening a message marks it read
([#2829](https://github.com/unwired-dev/product/issues/2829)), use the [later timestamp](adr/product-sync.md#amendment--2026-12-20-mark-as-read)
for **Mark as Read**, with the greater JSON-encoded choice winning a tie. They have
their own sealed `profile-reading-preferences.` record, ADR 0019's
`mail-workflow-preferences:reading`, kept on the device in `reading-preferences.enc`.
Each Mail Profile's compose preferences, today the addresses its Recent Recipient
Suggestions leave out ([#1733](https://github.com/unwired-dev/product/issues/1733)),
synchronize the same way as their own sealed `profile-compose-preferences.` record, ADR
0019's `mail-workflow-preferences:compose`, kept on the device in
`compose-preferences.enc`; the addresses travel only inside the sealed payload.
Each Mailbox Connection's [Pins](gmail-inbox.md#pins)
([#3548](https://github.com/unwired-dev/product/issues/3548)) synchronize as one sealed
`mailbox-pins.` record under an identifier derived from the connection's, holding each
Thread's latest Pin or Unpin and when it was made, so Thread identities reach Convex only
as ciphertext. Devices merge them Thread by Thread, the later change winning and an Unpin
winning at the same instant, and write by compare-and-set; a record that does not open, or
names another connection, is never adopted or overwritten.
Each categorized or corrected message's
[Categories](architecture/swift-client-architecture.md#categories-and-mail-views)
synchronize as their own sealed `mailbox-message-categories.` record under an identifier
derived from the connection, its epoch and the message, so neither they nor a Category reach Convex
readable. Convex can see how many such records an account has and when each was written.
Devices read them by identifier, at most 100 at once, rather than listing them all, and
merge them by the Category Conflict Rule in
[ADR 0007](adr/categories.md#adr-0007-classification-engine-interface). Only the Swift
clients read and write them. Important's Categories and the three configurable Mail Views
are the `importantCategories` and `mailViewSlots` fields of the Profile's Inbox
preferences record. The other clients keep and republish both without using them.

When Swift saves a Default Sending Identity it checks the mailbox descriptor,
Profile assignment and sending record in one transaction. A check without an
expected revision requires the record to be absent. Deletions still require a
revision. Deploy the Convex validator update before shipping the client.
An older validator rejects a choice that depends on an absent assignment.

Older clients can't keep Profiles apart either: they would show every Profile's
connections in their only window. Convex fences them out without learning anything about
the Profiles themselves:

- Each client presents its Mail Profile capability with every Private Sync payload call,
  and each Trusted Device declares it on every synchronization.
- `profile.` and `mailbox-profile.` records commit only through atomic writes, and an
  account's first one commits only when every Trusted Device has declared the capability. Until then, creating
  a Profile reports that an upgrade is required. A Profile named offline stays on this
  device, where it can be renamed or removed.
- Removing an unpublished Profile while fenced hides it immediately and retains the
  removal on this device through relaunch. When the fence lifts, synchronization
  finishes that removal even if an earlier unanswered publication arrives later.
  If the late Profile gains live or unknown ownership before removal can finish,
  the removal is cancelled and the Profile returns with its ownership preserved.
- From the first such record on, Convex refuses Private Sync payload reads and writes from
  any client that does not present the capability. A device that joins later, returns with
  an older build, or never upgraded gets an upgrade-required refusal until it upgrades.
- An account that already holds such records from an earlier release refuses incompatible
  payload calls immediately, even before a capable device next synchronizes.

Every description a device cannot open or decode is read-only. This includes
newer formats, missing keys and failed authentication. The device neither shows
nor replaces it, and an unreadable description cannot acknowledge a removal.

Removing a connection waits on this device until its synchronized removal is
confirmed, or fresh authorization on another device has already superseded that
removal. A mailbox removed, added and removed again before that keeps each removal,
because the other devices may still have the earlier one, until none of them is live.
A mailbox added and removed before it ever synchronized also removes the incarnation
that this device had last read, because the other devices can still have that one.
In the Swift clients a confirmed removal names the connection by the incarnation it was
added with, so it still holds after synchronization gives the connection another one.
Other Trusted Devices purge the removed connection's credential and
cache before further Gmail access. Interrupted local cleanup remains visible as
unfinished mailbox changes and retries after relaunch; it never reopens the
removed connection. Adding the same mailbox back requires fresh consent and
invalidates authorization from before its removal, including when the earlier
removal had not reached private sync yet. An addition authorized without private
sync cannot later recreate a removal or adopt a different incarnation just by restoring; the person authorizes it
again after that removal is learned. Two devices adding the same mailbox at the same
time converge on one synchronized description; neither loses its authorization
unless a later removal supersedes that addition. Offline restore does not extend
earlier authorization to that later connection. A mailbox authorized while private
sync is unreachable keeps its authorization when the synchronized description is still
the one this device last read. An unseen description cannot prove that no removal
occurred meanwhile and requires fresh authorization. A description written
before connections had incarnations belongs to the same connection, and every device
upgrades it to the same fixed legacy incarnation. An authorization from before
incarnations keeps only that legacy incarnation; a mailbox removed and added again
elsewhere needs fresh authorization. A queued removal from before incarnations
removes only that legacy incarnation. Explicitly removing and adding it again
while offline still starts a new incarnation after another device upgrades the
legacy description. The decrypted mailbox list omits removals.

## Initialization and relaunch

Account connection reports whether Private Sync material already exists. A device creates keys only when Convex reports it has none and this
device holds no keys for the account. It saves the keys locally before publishing
anything, so an interrupted attempt resumes with the same keys. A receipt saved
before this slice reports no state; it shows setup as pending, never enrollment,
and creates no keys until the next connect reports the account's state. Read all record pages before reporting complete synchronization.

Exactly one device can initialize Private Sync. Repeating the winning publication
after a lost response succeeds without replacing its keys. A competing device
discards only its unpublished keys, needs enrollment and writes no records before
publication succeeds. Replacing recovery material requires recent authentication.

Revoking another Trusted Device also requires recent authentication. A
revocation client must send its identity token as the Authorization bearer header on
`POST /trusted-devices/revoke`, and the handler applies the same five-minute
`iat` check as the [sign-in link routes](linked-sign-in.md#identity-boundaries).
The revocation mutation is internal, so callers cannot bypass that check. The
replacement recovery envelope must use the replacement's recovery schema 3;
prototype schemas are rejected.

## Listing Trusted Devices

A device that holds the account keys and has a backend session lists the
account's Trusted Devices, itself included. After an Apple relaunch it lists none
until its sign-in renews. Each device reports its kind and when it was last active in a sealed
Trusted Device Record that the other Trusted Devices open and the backend cannot
([ADR 0079](adr/devices.md#adr-0079-report-a-trusted-devices-kind-and-last-activity-in-sealed-records)).
It writes the record when it synchronizes and its record is missing, unreadable,
names another kind or is at least 15 minutes old. Each row shows the kind's symbol,
the name and a second line: **This iPhone**, **This iPad** or **This Mac** with
**Current Device** for the device in hand, **Last active** with the exact time for
a device that has reported, and **Added** with its date and a neutral symbol for
one that has not. VoiceOver reads each row as one element.

On iPhone and iPad a chevron ends every row, the device in hand included, and the row
opens the device's detail: pushed on iPhone, and in the destination's place on iPad,
where Back, or Command-[ on a hardware keyboard, leaves it. Returning keeps the row
selected. The detail shows the name with the kind and its symbol, **Added** with the
date and **Last active** with the exact time. A device that has not reported shows
**Added** alone, and that its kind and last activity appear after it next syncs. The
device in hand shows **Current Device** without **Last active**, and says to sign out
on it to remove it. VoiceOver reads each field as one element. A device that leaves
the account closes its detail.

On the Mac a chevron ends every row, the Mac in hand included, and a click, Space or
Return opens the device's detail in the destination's place; Up and Down Arrow move
between rows. Back, or Command-[, returns to the list and focuses the row, which stays
selected. The detail shows the name with the kind and its symbol, **Added** with the
date and **Last active** with the exact time. A device that has not reported shows
**Added** alone, and that its kind and last activity appear after it next syncs. The
Mac in hand shows **Current Device** without **Last active**, and says to sign out on
it to remove it. VoiceOver reads each field as one element. A device that leaves the
account closes its detail.

## Removing a Trusted Device

A device that holds the account keys offers to remove each of the account's other
Trusted Devices, in its detail; the device in hand is never offered. A confirmation dialog first explains the consequences: the
removed device is blocked immediately and the other devices switch to new keys.
Anything a device that stays offline or is compromised already holds cannot be
erased remotely. On iPhone and iPad the dialog is two sentences: the device loses access to
the Unwired account and sync, the person saves a new Recovery Key, and mail the device
already holds cannot be erased remotely. It leaves out the switch to new keys.
Confirming starts an interactive Product Sign-In with the
device's own provider, for Google as well as Apple.

The device then prepares the removal without changing anything in the account. It
adopts the account's newest keys, creates a new key epoch and seals the complete
key ring separately to each remaining Trusted Device's encryption key, its own
included, and to a new Recovery Key. The host shows that replacement Recovery Key
and asks for its last four characters in the detail. On iPhone and iPad Remove waits
for four characters. On the Mac **Cancel** keeps the detail open and a removal closes
it; Back keeps the list, whose row reopens the proposal, and a removal prepared before
a relaunch waits in the list's place. Cancelling discards the prepared removal and
its key; nothing reaches the account. An entry that does not match removes nothing.

A matching entry activates the removal. The fresh sign-in is the bearer proof; when
saving the key took longer than five minutes, the device asks for another sign-in
first. Convex checks that the account's key epoch, recovery record and remaining
devices are still those the removal was prepared against, and that it carries
exactly one envelope for every remaining Trusted Device,
each sealed to that device's bound key. Then, in one step, it removes the device
and its push routes, activates the new key epoch, stores each remaining device's
envelope and makes the replacement Recovery Key current. Either all of it applies
or none of it does; no other device has to connect first. Private Sync writes
sealed at an earlier epoch are refused from then on. A device whose write is
refused adopts the new epoch and seals its pending change again, keeping the usual
record conflict checks.

A surviving Trusted Device without a bound encryption key cannot be skipped;
preparation and activation refuse that incomplete roster until it binds a key or
is explicitly removed.

- **The device was removed**: the replacement Recovery Key is now current, and the
  previous one stops working for new data.
- When another removal, approval or recovery changed the account meanwhile, nothing
  applies. The host shows a fresh replacement Recovery Key, which must be saved and
  confirmed again; a key shown earlier never counts.
- When another device removed the same device first, nothing applies and the shown
  key is discarded.
- When the selected device is no longer listed as the removal is prepared, for
  example because it signed out or enrolled again under a new listing, nothing is
  prepared or reported as removed; the refreshed list shows what is still trusted.
- When the reply is lost, the prepared removal and its key stay on screen.
  Confirming again repeats the same request, which never removes or rotates twice;
  the next synchronization also learns whether it applied. Cancel cannot discard
  a submitted proposal whose outcome is still unknown, even after relaunch. A
  missing receipt may mean the request is still arriving; sign-out and preparing
  another removal retain that proposal too. A later definite refusal settles only
  that retry, not an earlier unanswered attempt.
- When this removal applied but another removal replaced its Recovery Key before
  its reply was reconciled, the host reports that the prepared key is not current.
  The proposal is cleared only after its receipt and the committed ring have been
  durably adopted; a failure before that adoption keeps the locator for retry.
- If a failed status refresh leaves a settled proposal on screen, either Confirm
  or Cancel refreshes the current state without another activation or a claim that
  the earlier Recovery Key is still current.
- When preparing, confirming or cancelling fails for another reason, the device
  list or the prepared removal stays on screen with a message that names the step
  that didn't finish and the button to choose again.

Convex retains each remaining Trusted Device's latest complete ring envelope until
a newer removal replaces it or that device is removed. A device that was offline
during one or more removals reads only its latest envelope when it reconnects.
It adopts the newest key ring directly, keeps every earlier key for older data
and needs no Recovery Key. It then acknowledges the
epoch. Acknowledgements only record adoption: they never hold back a removal or a
replacement Recovery Key.

Sign-out and reconnect can change a device's listed ID. Removing the current
installation through one of its earlier IDs is refused; use
[sign-out](account-removal.md) to remove the current Trusted Device.

Whichever request first learns that this device was removed purges its local
account keys, enrollment material, identity and mailbox credentials. Every
registration operation with a saved Product Account checks revocation before
renewing or checking the Sign-In Provider grant or opening a provider prompt.
This includes restore, Linked Sign-In, signing in again, switching Sign-In
Providers, Recovery Key unlock and removing another Trusted Device. A failed
provider renewal or cancelled prompt cannot suppress a credential-proven
revocation; the removed device purges before that provider work begins.
An unavailable revocation check retains local state and lets the requested
operation continue with its usual offline or cancellation behavior.
Offline, an Apple relaunch keeps its saved state. The host explains the removal
and that Gmail mail and previously copied offline data are unaffected.

A purge can itself fail, for example while the device is locked or a cache cannot
be deleted. The mailbox read that found the removal still reports it, so the
account's windows close. The registration stays until a purge succeeds, and the
next session restore tries again. Until then, preparing a mailbox, opening the
saved mailboxes and using a mailbox handle issued earlier all report the removal
without asking the server again, also while the device is locked. After the purge,
an earlier handle still reports the removal, and the other two report the mailbox
as invalidated. Opening only the cached copy never checks for a removal.

An answer about a removed device never purges a device registered since. The device
proof before a provider write still reports the purge's own error, and the next
mailbox read that checks for a removal reports it.

A removed device's own installation identifier and Trusted Device Credential stay
refused with **This device was removed**. A fresh sign-in mints a new identifier,
which is an ordinary [Pending Device](#approving-a-new-device): it never receives a
key ring envelope, a recovery envelope or a newer key epoch unless a Trusted
Device approves it or the current Recovery Key unlocks it. Nothing the removed device
held, including its encryption key, earlier key rings, enrollment secrets and
earlier Recovery Keys, opens the epoch its removal created or any later one. A removed device
with a live Product Sign-In can still delete the Product Account's synchronized
data, but it can read none of it. See the
[architecture companion](architecture/private-product-sync.md#device-revocation)
for the implementation boundary and tracked limitations.

Convex rejects record writes until the recovery envelope exists. The legacy
recovery-material route publishes a first envelope only for an account that has
never had Private Sync material, and successful publication leaves the account
initialized. It answers `409` for an account whose marker or records predate a
missing envelope, because missing keys never reset silently.

On relaunch the device loads its existing keys and never regenerates them.
With Google, restore refreshes the Product Sign-In, reconnects and reads the
mailbox descriptors back. Native Sign in with Apple cannot renew its identity
token silently. An Apple device therefore uses the token from the current
interactive sign-in for Private Sync, and keeps its local state after relaunch.
Backend reads and writes resume after the next interactive sign-in. The mailbox list last decrypted stays visible, and a mailbox descriptor is marked saved only after this device reads it back. A mailbox connected without a session is
therefore reported as unsaved until then.

The Swift clients read the records that decide a new-mail alert with the Trusted
Device Credential alone, so alerts continue meanwhile
([ADR 0062](adr/outbox.md#notification-rules-amendment--2026-12-30)).

Convex reads and writes require the Trusted Device Credential and remain fenced to
its Product Account, as before. A Private Sync failure is logged with its error
domain and code only, and leaves registration and the mailbox usable. When this
device's keys or enrollment request cannot be read, registration responses report
Private Sync as `unavailable`. This includes malformed stored data and key items
saved for another Product Account. The keys are kept, never replaced, and the failure never changes
the saved mailbox state.

## Deterministic evidence

`packages/mail-core/test/product-sync.test.ts` runs the shared synchronization over
a synthetic native vault and Convex boundary. It covers one-time initialization,
resuming an interrupted or unanswered initialization with the same keys, discarding
unpublished keys when the account already holds key material, unknown state,
unreadable keys, every 100-record page, compare-and-set winners, sealing again after
a newer key epoch, removals and their tombstones, purging on other devices, offline
authorization, incarnations from before epochs, enrolling again after a lost device
key, and removal notices that depend on the epoch held after synchronizing.

`packages/mail-core/test/device-trust.test.ts` runs enrollment and Recovery Key
recovery over the same synthetic boundaries. It covers mistyped, declined, stale,
expired and replayed approvals, interrupted recovery and admission, including a
kill between storing keys and confirming them.
`packages/mail-core/test/device-revocation.test.ts` covers key rotation adoption
and Device Revocation: offline devices adopting the newest of several removals,
lost and failed activation replies, rotations that land during settlement,
refused and renewed proposals and lost device keys.
`packages/mail-core/test/draft-sync-rotation.test.ts` covers Draft writes refused
for an earlier key epoch.

The hosted native storage suite (`native/private-inbox/integration/test.zsh`)
runs the real Keychain, CryptoKit and registration store against a synthetic
Convex boundary that enforces single initialization and compare-and-set records.
It checks:

- nonce freshness;
- rejection of tampered ciphertext, nonce, tag and algorithm, and of another
  account, identifier, schema or relabelled epoch;
- rejection of another account's keys and of prototype recovery schemas;
- recovery and enrollment envelopes that open only for their key, account,
  Pending Device, key epoch and Enrollment Code, and Enrollment Code parsing
  with its check digit.

Since [#758](https://github.com/unwired-dev/product/issues/758) moved coordination
to TypeScript, the hosted suite keeps envelope, key agreement and parsing tests
and one journey that drives every purpose-named enrollment, recovery, rotation
and removal step with real CryptoKit and Keychain storage. It also shows that
nothing a removed device held opens its removal's epoch. The rebased 47-test iOS
suite passed in `artifacts/private-inbox/integration.aKTOJm/`; it uses a synthetic
Convex boundary. The earlier 45-test result in
`artifacts/private-inbox/integration.6mtwhD/` is pre-rebase evidence.

The implementer reports pre-rebase packaged iPhone enrollment and revoked-device
journeys passing. Recovery and revocation passed intermittently, with failure
frames showing dropped characters during text entry; neither has reliable passing
evidence. Their final-tree reruns remain deferred, as do Mac packaged journeys on
this host.

### Earlier native and packaged evidence

The runs below predate #758 and describe the earlier implementation. They do not
qualify the migrated flows or their current test suite.

It covers one-time initialization, the Recovery Key opening the published
envelope, and an encrypted descriptor round trip with no address, subject, token
or Recovery Key visible to the backend. The Recovery Key journey adds a new installation that rejects malformed and
unrelated keys and another account's key and envelope substituted by the backend.
It also stays unchanged after an interrupted attempt and a relaunch. The written
key then gives it the account's key ring and decrypted mailbox list without Gmail
access, withdraws its approval request and leaves the recovery envelope unchanged.
The backend never receives the key. Additional native assertions reject an
authenticated envelope with unusable keys and require fresh Apple authentication
before recovery, rejecting identity changes and cancelled renewal. The Recovery
Key final-tree iOS storage run passed all 19 tests, including those reviewer
assertions. Raw results are retained in `artifacts/private-inbox/integration.zR0adL/`.
That run predates the unreadable local key item case below; with it, the iOS storage
run passed all 20 tests, retained in `artifacts/private-inbox/integration.Z5Nl6g/`.
The read-only mailbox descriptor case below brings the iOS storage run to 21
passing tests, retained in `artifacts/private-inbox/integration.Egerc5/`.
The initial removal implementation added three cases, bringing that suite to
25 passing tests in
`artifacts/private-inbox/integration.xhIHMG/`. The first removes one of two
devices that unlocked with the Recovery Key. The survivor adopts the new epoch and
reads a mailbox saved at it, and the rotation completes with a recovery envelope
that only the new Recovery Key opens. The removed device purges on its next
restore, and its fresh sign-in is refused and keeps nothing. A lost reply makes
the new Recovery Key current only after the next synchronization finds the
removal applied, and a refused removal leaves none. An Apple restore purges only
when the credential-only query reports the revocation and stays usable offline.
The reviewer reran all 25 tests after the restore and backup corrections, with
zero failures in `artifacts/private-inbox/integration.nWUto3/`. That run also
checks that an Apple grant rejection cannot hide an established device removal,
and that another removal cannot replace a Recovery Key awaiting confirmation.
The subsequent reviewer run passed all 25 tests in
`artifacts/private-inbox/integration.CjYdFM/`. It replaces the removed device's
restore attempt in the main removal scenario with a removal attempt while its
Google prompt is configured to cancel: the device purges before opening the
prompt. The Apple credential-only restore and offline assertions remain.
The saved-account prompt regression adds a parameterized test, bringing the
hosted suite to 26 tests. It covers Linked Sign-In, signing in again and switching
Sign-In Providers on Google and Apple, plus Apple Recovery Key unlock. An
unavailable credential check followed by prompt cancellation retains the account;
a proven revocation purges its keys and credentials before any prompt opens.
The reviewer independently reran all 26 tests with zero failures in
`artifacts/private-inbox/integration.uVjPEg/`. The earlier 25-test runs predate
this regression. Packaged journeys were not rerun for this follow-up.
These runs are real native storage and cryptography evidence with a synthetic Convex
boundary.
The two-device approval journey uses two
installations with separate Keychains. A mistyped code, declined, forged, expired,
replayed and revoked approvals all leave the new device without keys. A forged
approval is one sealed without the code. The accepted approval then gives the new
device the account's key ring and decrypted mailbox list, without Gmail access.
The account's recovery envelope and single initialization stay unchanged. It also covers confirmation mismatch and
success, rejection of foreign records, and relaunch with unchanged keys. An
interrupted publication resumes; a device that loses the race discards its keys,
enters enrollment and writes no records. A malformed or mismatched local key item
reports Private Sync as unavailable while Gmail authorization, restore and
sign-in still connect the mailbox, and the item stays unchanged. A mailbox
descriptor with a newer schema, an unknown key epoch or a failed authentication
at the current schema and epoch stays byte-for-byte unchanged and hidden after
sign-in. A readable, different descriptor is replaced and read back.

Convex tests cover single initialization, idempotent retry, refusal for
initialized accounts, epoch and device-proof enforcement, and the reserved
recovery identifier. They also reject record writes before publication and keep
accounts left without an envelope from receiving new key material through either
initialization path. Enrollment tests cover one collection per approval, untouched
key material, and refusal of the approval cases listed above. They also cover
expiry and account isolation. Another test shows that a new device of the account reads the recovery
envelope and that another account's device does not. Shared and rendered host tests cover the Recovery Key
confirmation, the mismatch and remount paths, and two synthetic installations that
approve, decline and unlock a new device. They also cover Recovery Key unlock after a
rejected key and an interrupted attempt, the lost-everything explanation and the
absence of any reset action. Removal adds a Convex test showing that only the revoked
device's credential learns of its revocation. It also adds rendered journeys
that remove a device after its explanation and confirm the replacement
Recovery Key, and that explain a removal learned on activation. A shared test
shows that a malformed device list fails native snapshot decoding.
The final reviewer `registration-revocation` and `registration-revoked` Release
Mock Mail journeys each passed on fresh iPhone 18 Pro and iPad Pro 11-inch (M5)
27 simulators, one test per device and scenario with zero failures. Evidence is
retained in `artifacts/expo-bootstrap/native-Sb1WZZ/` and
`artifacts/expo-bootstrap/native-0SbFiJ/`, respectively. The first reviewer
removal attempt caught a confirmation field retaining the previous key's final
group; both hosts now reset the field when the presented key changes, and the
passing removal run includes that correction. These journeys compile the real
bridge but use a synthetic backend; they do not qualify live provider or Convex
revocation. Mac native removal and revoked-device journeys remain deferred.
The registration Mock Mail Sessions use a synthetic Private Sync backend
persisted in the run's Keychain. The packaged Google journey checks the same key
after relaunch, confirms it, and reads the decrypted mailbox list after another
relaunch. The packaged `registration-enrollment` journey signs in to an account
whose keys belong to a synthetic trusted device. It shows the code and checks for
approval. It then reads that device's mailbox through real HPKE and AES-GCM, while
Gmail still needs authorization. The synthetic relay reads the code from the
run's Keychain in place of a person typing it, and the synthetic trusted device
seals its approval in TypeScript. The hosted suite opens one such approval with
CryptoKit. The packaged `registration-recovery`
journey starts from the same account, whose trusted device is lost. It types the
synthetic account's written Recovery Key and reads the mailbox after relaunch.
The iPad and Mac journeys first type a key with one changed character and see it
rejected. On iPad, focusing the Recovery Key field, before and after that rejection,
keeps the field and **Unlock with Recovery Key** above the software keyboard
([#2743](https://github.com/unwired-dev/product/issues/2743)). These are deterministic application checks, not real Convex or provider
evidence.

On 2026-10-04, before those iPad checks, both packaged journeys passed against the final tree on fresh iPhone 18 Pro and
iPad Pro 11-inch (M5) 27 simulators using a Release build, one test per device
and scenario with zero failures. Recovery evidence is retained in
`artifacts/expo-bootstrap/native-aToLs5/`, and enrollment evidence with the changed
fixture in `artifacts/expo-bootstrap/native-Lt94WW/`. That 2026-10-04 run left Mac recovery automation and
hosted storage, physical devices and real Convex/Google/Apple recovery
unavailable; the #750 evidence below records the later mocked Mac journeys. See the [qualification record](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/qualification/expo-react-native-client.md#recovery-key-evidence-2026-10-04).

Pending Device admission ([#750](https://github.com/unwired-dev/product/issues/750))
updates the hosted storage suite's synthetic Convex boundary to admit only the
device that created an account's keys and to check Recovery Key proofs against
the published verifier. Its journeys cover a second device that waits without
Gmail authorization until it is approved or unlocked. They also cover approvals
that do not open or become void after a removal, the previous Recovery Key
admitting nobody during and after a rotation, a removed device returning as a
Pending Device, and a Pending Device signing out. Reviewer regressions cover an
older saved ring receiving a newer approval, sign-out after a lost admission
reply, and deletion with an expired pending proof or one removed by cleanup.
All 33 tests passed on a fresh iOS 27 simulator in
`artifacts/private-inbox/integration.vTM2gi/`, superseding the implementation's
31-test run in `artifacts/private-inbox/integration.7a8VQx/`.

The packaged `registration-revoked`, `registration-enrollment`,
`registration-recovery` and `registration-removal` journeys each passed one test
with zero failures on fresh iPhone 18 Pro and iPad Pro 11-inch (M5) 27 simulators
using Release builds. The revoked journey shows the removal notice, then the
enrollment gate after a fresh sign-in, and signs out of it.

| Journey                   | iPhone evidence under `artifacts/expo-bootstrap/` | iPad evidence under `artifacts/expo-bootstrap/` |
| ------------------------- | ------------------------------------------------- | ----------------------------------------------- |
| `registration-revoked`    | `native-AG36Jy/`                                  | `native-DuEzHg/`                                |
| `registration-enrollment` | `native-P4MuAT/`                                  | `native-Zk76B0/`                                |
| `registration-recovery`   | `native-p1KnHK/`                                  | `native-WrhuYr/`                                |
| `registration-removal`    | `native-ddBzuM/`                                  | `native-WeJpsZ/`                                |

The removal journey is rechecked after the final pending-proof renewal fix;
its final iPhone evidence is `artifacts/expo-bootstrap/native-SqERao/` and
iPad evidence is `artifacts/expo-bootstrap/native-h3mwYW/`. Mac Testing builds with the mock-only profile passed the
same four scenarios; evidence under
`artifacts/macos-inbox/` is `journey.7fgoBs/`, `journey.PFkPOE/`, `journey.80OM1J/`, `journey.6788hv/`
in that scenario order. The Mac variant of hosted storage,
physical devices and protected real Convex/Google/Apple/APNs qualification remain
deferred. These are synthetic-backend checks, not live Convex or provider evidence.

## Protected real qualification

Use signed hosts, a configured Convex development deployment and the
[dedicated Gmail test accounts](gmail-provider-test-tenant.md). Register a new
account with Google and with Apple on iPhone, iPad and Mac. Confirm the Recovery
Key, connect Gmail and relaunch. Then confirm in the Convex dashboard that the
account has one recovery envelope and opaque `mailbox.` records only. Reopen the
account on a second installation and confirm it shows an Enrollment Code without
creating keys. Approve it from the first device on each Sign-In Provider. Check
that the second device lists the synchronized mailbox before its own Gmail grant.
Check that the Convex dashboard shows the request removed after collection.
On a third installation, unlock with the written Recovery Key instead. Enter a wrong
key first and confirm that it unlocks nothing. Then confirm that the mailbox list
appears and that the account still has one unchanged recovery envelope. Do not record Recovery Keys, tokens or addresses in artifacts. No
real Private Sync pass is claimed until this path has run.
