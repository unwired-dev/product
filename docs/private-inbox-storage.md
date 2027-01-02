# Private preview Inbox storage

Setup, coding rules, validation and observable requirements remain in this file.
Architecture notes live in the separate [architecture companion](architecture/private-inbox-storage.md).

[#594](https://github.com/unwired-dev/product/issues/594) adds persistent read
state to the synthetic Inbox in both Apple hosts. Opening an unread message marks it
read, as **Mark as Read** does. **Mark as Read** and **Mark as Unread** commit a field update
before publishing the resulting snapshot to the application. Selection stays in
each window or route and is never persisted.

## Failure behavior

The complete fixture, including metadata and bodies, remains encrypted on the
device. This small fixture store is not a general mail database, and it is separate
from the Gmail [message body cache](#message-body-cache). Temporary writes contain
ciphertext, not fixture plaintext.
The encrypted store is excluded from backup; iOS writes use complete file protection.
Its encryption key is device-only, never synchronized and accessible only while
unlocked. Locked data stays inaccessible without replacing stored ciphertext.

JavaScript can open the store and set one message's unread field. It cannot
create, read, replace, or remove the encryption key.

Lock-time I/O failures are reported as locked so retry
can recover after unlock without replacing ciphertext. Only unavailable protected
data is locked: a missing or malformed key, or any other Keychain failure, is
reported as unavailable because unlocking cannot recover it.

Opening an existing file requires its existing key. Missing, inaccessible or
malformed keys do not generate replacements. Authentication, decoding, version,
and file-access failures preserve the stored bytes. The interface hides stale
mail, reports locked or unavailable storage, and offers **Try Again**. Returning
to the foreground also reloads storage. Retry neither resets storage nor recovers
a permanently lost key. There is no reset or key-export API in the app.

On iPhone and iPad, an absent Keychain registration opens sign-in immediately.
The app still clears abandoned staging files and checks the database key before
it can authenticate or open mail. A missing Inbox directory needs no new cache
or lock. A storage failure leaves sign-in visible when the registration was
absent. Selecting a provider retries storage before starting authorization.
An unreadable or incompatible registration never counts as absent.

An update from Expo reuses the same registration, database key and encrypted
mail. If opening that store fails, first check that the build uses the same
backend and Google client as the previous build. **Try Again** retries the
original store. Do not delete the app. That removes the local mail, Drafts and
Outbox, but the app's Keychain items can remain, including the registration with
its credentials and the database keys. The next install can then find them. If a
build for another backend or Google client saved them, it opens with R1.

**Use Separate Storage** is available after a failed open and before a writer is
admitted. Confirming starts sign-in in a separate directory with separate
Keychain services; the Mac goes straight to sign-in, without Welcome. The app clears prior notifications and the badge
when switching and when reopening separate storage signed out after an Expo
rollback. Each store keeps its own per-Profile **Badge and sound** choices.
Startup clears temporary exports and previews from both stores, including after
a rollback. On Mac, only one running copy can own either store. While another copy
runs, opening fails with S1 and **Use Separate Storage** is not offered. The original account, Drafts and Outbox stay in place. The new store cannot display or send those messages.
Check Sent before sending again. The decision persists across launches. A
compatible legacy build still opens the original store, including its pending
sends. Never restore an old queue over the new one.

Only iOS reporting that protected data is unavailable prompts an unlock. For
other failures, **Try Again** repeats the failed step. TestFlight feedback can
include the displayed code for a Keychain read (K1), registration (R1), private
storage (S1), unexpected startup failure (S2), account state (A1) or mailbox
setup (M1). No code includes a path, account identifier or raw error. Remote
reporting follows [App Error Reporting Consent](telemetry.md).

A commit reports success only once the replaced file and its folder have reached the
drive. If that flush fails after the file was replaced, the store puts the previous file
back, or removes a first one, before reporting the failure, so a reread shows the
unchanged state the failure reports. The restore is best effort: if it fails too, a
reread shows the new file
([#3885](https://github.com/unwired-dev/product/issues/3885)).

Independent windows or native store instances cannot
overwrite completed changes using an older snapshot. An error never falls back to an in-memory Inbox.

Only the native test target compiles the synthetic credential fixture. It creates,
uses and removes a random secret independently of the database key. It has no JavaScript secret getter, network client,
logging, or Convex integration. Removing it leaves the database key intact. It
is an integration fixture, not Gmail authorization or a production token API.

## Gmail mailbox cache

The [connected Gmail Inbox](gmail-inbox.md) persists its messages and synchronization
checkpoint atomically in an encrypted device-only cache. Its keys stay native,
its files stay out of backups, and locked or unreadable storage exposes no mail.
A missing key for existing encrypted data is an error, never a replacement key.

Each [Mailbox Connection](gmail-inbox.md#gmail-mailboxes) has its own cache, in a
directory named by the connection's opaque ID, for its address and the Google account
behind it. Cache access adds no Google account identity field to the bridge. Opening a
connection's cache for another address or Google account reads as empty, and each
commit replaces only the revision its caller read. JavaScript reaches it only through
the registration module, which checks that the named connection exists, that its
address matches and that no account removal is under way; an ID that is not a
connection ID never names a path. Removing a connection removes its directory.
Every account purge removes every connection's cache before any key, and a failed
removal fails the purge so it is retried. A connection removal clears its credential
before cache cleanup; failed cleanup retains a retry and keeps that connection closed. Removal needs no key, so it also runs while
the device is locked. A cache written before Mailbox Connections moves, with its
bodies, into the directory of the connection whose address and Google account it
belongs to, so its saved changes survive. Removing the legacy connection before
opening its Inbox also removes its earlier cache and bodies, without needing their
key. Removing another connection preserves that legacy connection's pending changes.

The Gmail, Microsoft and IMAP mailbox documents keep recent messages and checkpoints.
Downloaded [Gmail](gmail-inbox.md#historical-metadata-backfill),
[Microsoft](microsoft-mail.md#historical-metadata-backfill) (per folder) and
[IMAP](imap-mailboxes.md#historical-metadata-backfill) Historical Metadata Backfill pages are
separate encrypted segment files in the connection's `history` directory, each sealed
with its own name as associated data so one cannot be read as another. A commit that
writes segments writes them before the mailbox document, then attempts to remove
every segment the new document no longer names. Cleanup is best effort after the
document is stored: failure leaves unreferenced files for a later history commit
to retry without rejecting the stored revision. An interrupted commit preserves
the previously committed history.
A segment name is 1–32 lowercase letters or
digits, and opening one checks the same connection, address, account and
generation as opening the mailbox. Removing the connection removes its segments with
its directory.

[Message Categories](architecture/swift-client-architecture.md#categories-and-mail-views)
have their own `categories.enc` in the connection's directory, sealed under its own
associated data and revision. A mail commit therefore neither rewrites nor conflicts
with them. The file opens only for the address and account that wrote it, as the
mailbox document does, and leaves with the connection. It names messages, their
Categories, the Message-ID of a corrected IMAP message, where a moved IMAP message
went, the history pages already categorized and the changes Private Sync has not
confirmed, and holds no message content. A
correction reaches no provider, so it is also saved while the mailbox is cache-only.

## Saved registration

The native vault keeps the full saved registration in device-only Keychain storage,
including Product Sign-In, Trusted or Pending Device, and mailbox credentials.
The [TypeScript registration flow](google-registration.md#where-the-registration-flow-runs)
reads only a non-secret projection and changes storage through native operations
named by purpose. Device credentials, Product Sign-In and provider tokens,
installation identifiers and provider subjects never cross the bridge. Replies to
the credentialed calls TypeScript names return to it, such as the one-time sign-in
link ticket it presents to complete a link.

The Private Sync key ring, the unconfirmed Recovery Key, this installation's
encryption key and an open enrollment request are separate device-only Keychain
items. Native operations create and store keys before returning what TypeScript
publishes, and seal or open each record; TypeScript reads their status and opaque
record identifiers and sequences [Private Sync](private-product-sync.md#keys-and-envelopes).
A key item that cannot be read reports Private Sync as unavailable without failing
registration.

A Keychain query can block the thread that makes it, so the process keeps a copy
of each item it reads or writes, and every write and removal updates that copy.
The Swift client reads all of its registration items on a background queue at
launch, so the main actor reads the registration, key items and Mail Assistance
Enablement without a query. On iOS the copy starts only once UIKit reports
protected data available, at that launch read or at the next unlock, and a lock
reported before the launch read still wins. It is dropped when protected data becomes unavailable: a locked device still
queries the Keychain and reports locked. After unlock the items are read again in
the background, and restoration waits for those reads.

A saved sign-in survives interruption before backend registration and resumes
without replacing a committed Product Account or its encrypted Inbox. At launch,
an unsupported registration version or a different deployment or Google client
blocks startup and preserves the record. Only a matching, acknowledged account
removal permits cleanup of unreadable mailbox data without a database key.
Purging attempts every account cache and key item and removes registration last.
Incomplete cleanup remains retryable after relaunch.

## Mail Profiles

[#644](https://github.com/unwired-dev/product/issues/644) introduces the
[Default Profile](domain/identity.md) without changing visible mail behavior.
Every Mailbox Connection belongs to exactly one Mail Profile. A connection listed
without one belongs to the Default Profile.
No connection, Draft, Outbox or encrypted-record identity, credential or cache
moves or changes. The Default Profile retains deployed Product Account-scoped
storage identifiers; a new Profile receives a distinct opaque namespace that
cannot collide with that existing data. A Draft and
its Outbox entry belong to the Profile of their Mailbox Connection. Creating
another Profile and switching to it are exposed by
[#1037](https://github.com/unwired-dev/product/issues/1037), part of
[#922](https://github.com/unwired-dev/product/issues/922). Settings ›
Profiles lists and renames them, moves connections between them, and removes a
Profile after confirming its mailboxes
([#1038](https://github.com/unwired-dev/product/issues/1038)).

[#920](https://github.com/unwired-dev/product/issues/920) synchronizes Profile
definitions and ownership through [Private Sync](private-product-sync.md); the shared
registration store already offers these operations:

- **Create and rename.** A Profile is named on this device first and keeps an opaque
  identity in the account's device-only vault. It is published once Private Sync is
  reachable, and publishing again after a lost reply writes nothing new. When two
  devices rename the same Profile, a device whose write loses publishes its own name
  over the newer record on the next pass. A removal from another device always wins.
  A pending Profile keeps its identity through authorized re-enrollment after
  losing the device key. Sign-out and account purge remove its device-local state.
- **Ownership.** Each connection's owner names the connection's incarnation by its
  descriptor epoch. The registration snapshot lists that owner as the connection's
  `profile`. A connection added again after removal starts in the Default Profile, as
  does one whose owning Profile was removed.
- **Moving a connection** needs Private Sync. The target must be the Default
  Profile or a Profile Private Sync already holds. A move into another Profile
  writes the connection's ownership and that Profile's definition in one
  compare-and-set transaction, so the move and a removal of that Profile on another
  device never both succeed. A move back to the Default Profile writes only the
  ownership. If another device changed either record first, or has since removed or
  added the connection again
  ([#1998](https://github.com/unwired-dev/product/issues/1998)), the move changes
  nothing and reports `profile-changed`. A name for the target chosen on this device stays
  pending and is published afterwards. The connection's identity, authorization,
  cache, Drafts and Outbox stay in place.
- **Order and Color**
  ([#1986](https://github.com/unwired-dev/product/issues/1986)) need Private Sync.
  Arranging a Profile's connections takes an order naming every connection it owns
  and no other; an empty order resets them to the order they were added. A device
  that has only some of the Profile's connections places its own in the positions
  they held and renumbers the Profile's arranged connections without ties, so every
  Trusted Device reads the arranged connections in the same order
  ([#2652](https://github.com/unwired-dev/product/issues/2652)). The snapshot
  lists each Profile's arranged connections first, then the rest in the order they
  were added, and gives a connection the Profile Color key it was given. Each
  incarnation keeps one record of both, with its position counted only within the
  ownership it was arranged under, so a connection moved to another Profile, or
  away and back, is unarranged and keeps its Color. A connection added again
  starts unarranged and without a Color. Positions from another Profile and Color
  keys this client does not know are ignored. An edit naming a connection another
  device has since removed or added again is refused as `profile-changed`. An edit
  commits through compare-and-set, and one that does not commit changes nothing:
  the store reports it as `orderFailure` with the Profile, or `colorFailure` with
  the connection. The Mac's Settings › Accounts chooses a connection's Color
  ([#3802](https://github.com/unwired-dev/product/issues/3802)) and arranges the
  connections within each Profile
  ([#3891](https://github.com/unwired-dev/product/issues/3891)), and iPhone and iPad
  arrange the order in Settings › Accounts
  ([#3864](https://github.com/unwired-dev/product/issues/3864)) and choose a
  connection's Color on its Color page
  ([#3997](https://github.com/unwired-dev/product/issues/3997)); the rest is tracked in
  [#1669](https://github.com/unwired-dev/product/issues/1669).
- **Default Sending Identity**
  ([#2018](https://github.com/unwired-dev/product/issues/2018)) needs Private Sync.
  Choosing one names a connection the Profile owns, and its primary address, which
  Unwired treats as a provider-confirmed Sending Identity; clearing it names none. A
  connection that needs authorization, or an IMAP connection without SMTP, is
  refused, as is one another Profile owns. Each Profile keeps one record, and the
  snapshot marks a connection `sendingDefault` while that record names its current
  incarnation, owner and address. A default whose connection was removed, added
  again, moved to another Profile or given another address marks nothing, so no
  other identity stands in for it; a Profile without one keeps today's choice of its
  first connection that can send. An edit commits through compare-and-set, and one
  that does not commit changes nothing: the store reports it as `sendingFailure`
  with the Profile. New Message under All Inboxes starts from it
  ([#2020](https://github.com/unwired-dev/product/issues/2020)), even when it cannot
  send on this device; see [Drafts](drafts.md#composing). Settings and the
  composer's From pop-up do not offer choosing it yet
  ([#850](https://github.com/unwired-dev/product/issues/850)).
- **Signatures**
  ([#2037](https://github.com/unwired-dev/product/issues/2037)) need Private Sync.
  A connection's primary address, its Sending Identity, can have one signature: a
  document without an Inline Image, like a [Draft's](drafts.md#composing).
  Setting or clearing it is refused for an IMAP connection without SMTP, which has
  no Sending Identity. Each incarnation keeps one record naming its address, and the
  snapshot gives a connection its `signature` while that record names its current
  incarnation and address. A connection removed, added again or given another
  address has none, so no other identity's signature stands in. While this device
  cannot read or decode the Profile state, its keys or a stored signature, the
  snapshot marks the connection `signatureUnreadable` instead. A signature record
  that does not open or decode marks only its own connection, which native code
  finds by deriving, without a sealing key, the opaque identifier of each connection
  this device holds. A revision this device read before keeps its incarnation and
  address, so one for a connection since removed and added again marks nothing. A
  readable record clears the mark. An edit naming a
  connection another device has since removed or added again is refused as
  `profile-changed`. An edit commits through compare-and-set, and one that does not
  commit changes nothing: the store reports it as `signatureFailure` with the
  connection. Settings and the composers do not use it yet
  ([#850](https://github.com/unwired-dev/product/issues/850)).
- **Older clients** are fenced out before the first Profile publishes. Creating a Profile
  is refused with an upgrade-required reason while another Trusted Device runs a client
  that can't keep Profiles apart. Once Profiles exist, such clients can't use Private
  Sync until they upgrade; see [Private Sync](private-product-sync.md). The store reports
  each refused Profile change by its reason: `upgrade-required`, `profile-in-use`,
  `profile-changed` or, when Private Sync cannot be reached, `offline`.
- **Removing a Profile** needs Private Sync. It is refused for the Default Profile
  and, with `profile-in-use`, while the Profile owns a live connection that the
  person did not confirm removing with it. The store first removes each confirmed
  connection the Profile still owns, as Email Accounts removes one, then the
  Profile. A confirmed connection this device already knows moved to another Profile
  stays. The question names each connection, so one that another device moved without
  this device learning of it yet is still removed, as Email Accounts would. Unreadable
  ownership or connection descriptions leave removal unavailable, as does a missing
  description for a connection the Profile owns. Removing a Profile
  still pending on this device also prevents a delayed first publication from
  bringing it back. Removal proceeds one mailbox at a time. If a later step fails,
  completed mailbox removals stay removed and the list shows the current state;
  retry finishes the remaining removal without restoring already removed mailboxes.

A record older than one this device already confirmed cannot revive a removed
Profile or move a connection back. Synchronization keeps the last confirmed state
and leaves those records unavailable for writes. Missing or unreadable ownership
also keeps a connection's last confirmed owner.
A connection with no confirmed owner belongs to the Default Profile; losing a
previously confirmed assignment alone does not move it there. Profile state is
saved apart from the Private Sync keys. A device that confirmed another Profile's
ownership but cannot read its keys, or a device that cannot read its Profile state,
shows no connections in any Profile, and no link can select them, until both are
readable again. Stored connections, Drafts and pending delivery remain in place.
Each listing page is saved before the next page or listing is requested.
Confirmed reads and writes survive a later publication failure, including across
relaunch; a failed unrelated edit cannot erase a removal or ownership change.
A move or removal reports success only after its stored write opens on this device.
An unreadable write response leaves the outcome unavailable until synchronization
can authenticate it.

Reading and search name their Profile explicitly
([#645](https://github.com/unwired-dev/product/issues/645)). Each Mac window and
the iPhone/iPad window shows one Mail Profile
([#1037](https://github.com/unwired-dev/product/issues/1037)). Its sidebar's
Profile Switcher shows the Profile's monogram and name, and the Default Profile
appears as **Primary Profile**. The switcher opens the system menu: every Profile
with its connections' providers, a sign-in notice and its unread count, the
window's own checked, then **New Profile…**. Choosing a Profile switches only
that window. The Inbox of a Profile that owns no mailbox is subtitled
**No mailboxes**, which iPhone prefixes with the Profile's name, and shows
**No Mailboxes** with **Manage Profiles…**, which opens Settings ›
Profiles; its sidebar keeps Favorites only
([#1789](https://github.com/unwired-dev/product/issues/1789),
[#1813](https://github.com/unwired-dev/product/issues/1813), Mac journey
[#1538](https://github.com/unwired-dev/product/issues/1538)). New Profile… asks for a name and creates the Profile through the
fenced store without switching to it. When another Trusted Device's client cannot
keep Profiles apart, it explains the `upgrade-required` refusal; offline, it says so;
any other failure asks to check the Profiles, then try again. Creating, renaming, moving, removing and notification changes
need a Product Sign-In verified since the app launched. After a relaunch, Google
renews it silently and Apple asks to sign in again before the change; cancelling
that sign-in changes nothing and shows no failure
([#1188](https://github.com/unwired-dev/product/issues/1188)). A relaunch that
restored Google offline cannot create a Profile until the renewal connects, and
asks to try again; a rename is still saved on this device and publishes after
the renewal.

A window opens a targeted link's Profile first, then the Profile it restores, then
the device-local Startup Profile, then the Default Profile. A restored or Startup
Profile the account no longer lists is skipped. It returns once listed again.
AppKit restores each Mac window with the Profile it last showed, following the
system setting for keeping windows when quitting; a real relaunch that restores
it has not yet been verified natively and remains a release check. A window that is
not restored is new and opens the Startup Profile. The iPhone and iPad app has one window, as
multiple iPad scenes are turned off. It restores the Profile a link or the switcher
last chose. A relaunch without a link also shows that Profile's chosen view and
selected message again ([#3406](https://github.com/unwired-dev/product/issues/3406)).
The app keeps one place for each Profile in the encrypted, never-synchronized
`window-places.enc` the Mac windows use, so a Profile shown meanwhile neither
restores nor replaces another Profile's place. A link, or a notification or
Draft opened while the place is read, shows instead of it; a launch from a Draft's
link that names no Profile keeps the saved view and opens the Draft instead of the saved message. Restoring reads only mail this device holds: a
removed mailbox or folder falls back as it does during a session, a restored
IMAP folder is read again once its mailbox opens, and a message the list no
longer has leaves nothing selected. The list decides once its mailboxes and the
Profile's Inbox preferences are read, and it looks only at the messages it lists
before older mail is revealed, so a restored message found only further down in
downloaded history is not selected either ([#3408](https://github.com/unwired-dev/product/issues/3408)). When the Profile no longer connects
the message's mailbox, or that mailbox awaits authorization, nothing is selected,
on the Mac too. Independent iPad windows, each with its own Profile, are tracked in
[#1200](https://github.com/unwired-dev/product/issues/1200).

Settings › Profiles, which the Profile Menu's **Manage Profiles…** opens
on Mac, iPhone and iPad, lists the Primary Profile and every other Profile with
its connections' providers, and marks the Startup Profile
([#1038](https://github.com/unwired-dev/product/issues/1038)). **Add Profile…**
creates one as New Profile… does. Selecting a Profile shows its name, which
can be edited for every Profile except the Primary Profile; an empty or unchanged
name changes nothing, and a refused rename restores the listed name and asks to
try again. Creation, duplication, renaming, moving and removal wait for active registration
work; a queued change is retired if that Product Account leaves before it can run.
Beneath the selected Profile, **Mailboxes** lists the connections it owns, each
with a system pop-up naming its Mail Profile; choosing another Profile moves the
connection. A Profile that owns none says so and points to moving one from its
current Profile. **Duplicate Profile**, on every Profile, creates
`<name> Copy` without asking, selects it and shows its page for renaming
([#1533](https://github.com/unwired-dev/product/issues/1533)). It copies the
name, Color and Icon, and never a connection, sign-in, cached mail, Drafts,
Outbox attempt, history, notification policy or pin.

The iPhone and iPad `registration-apple` native journey moves its Microsoft
mailbox from the Primary Profile into a second Profile and back
([#1821](https://github.com/unwired-dev/product/issues/1821)). While it is moved,
only that Profile's Inbox lists the mailbox's message, each Profile's Search finds
only its own messages, and a Draft saved in that Profile appears in its Inbox and
not in the Primary Profile's. The Mac `testMailProfileIsolation` journey does the
same with two windows open side by side, one per Profile
([#1901](https://github.com/unwired-dev/product/issues/1901)), and also checks
that a message sent from the moved mailbox's window waits in that window's Outbox,
not the Primary Profile's ([#1909](https://github.com/unwired-dev/product/issues/1909)).
On iPhone and iPad, a message link to the moved mailbox, naming the Primary
Profile or no Profile, reads as unavailable there until the mailbox moves back
([#1905](https://github.com/unwired-dev/product/issues/1905)), and a message sent
from the second Profile waits in its Outbox, not the Primary Profile's, until
delivery takes it ([#1912](https://github.com/unwired-dev/product/issues/1912)).
Mac links are not covered.

Each Profile other than the Primary Profile may carry a curated **Color** and
**Icon** in its synchronized definition
([#1613](https://github.com/unwired-dev/product/issues/1613)). The record stores
stable keys: Color `graphite`, `blue`, `indigo`, `purple`, `pink`, `teal`,
`green` or `brown`, and Icon `person`, `people`, `laptop`, `book`, `airplane`,
`cart`, `paintbrush` or `star`, with no icon meaning First Letter. A record
without them, or with a key this client does not know, reads as Graphite and
First Letter. A rename or a mailbox move rewrites the record with the style it
read, including keys this client does not know; an older client drops them when
it rewrites the record. The registration store's `restyleProfile` replaces the
whole style through compare-and-set, like a move; a Profile named offline keeps
its style and publishes it with its name. A style edited before the first
publication is confirmed survives a delayed earlier publication and relaunch,
until Product Sync confirms the edited style. The snapshot omits Graphite and
First Letter even when Graphite is stored explicitly. On Mac, the selected
Profile's page in Settings › Profiles shows **Color** and **Icon** system
pop-ups after its name, and the Profile list shows each Profile's monogram, a
circle in its Color with its Icon or first letter in white
([#1619](https://github.com/unwired-dev/product/issues/1619)). Choosing one
writes the other as this client reads it, so a key it does not know is replaced.
iPhone and iPad Settings › Profiles show the same **Color** and **Icon**
rows as system pull-down menus, each Color with its swatch, and list each
Profile with its monogram
([#1628](https://github.com/unwired-dev/product/issues/1628)).
The Primary Profile shows Graphite and First Letter without pop-ups. The iPhone
and iPad Profile Switcher and Profile Menu show each Profile's styled monogram
([#1636](https://github.com/unwired-dev/product/issues/1636)).
Every Profile except the Primary Profile offers **Remove Mail
Profile…**, which asks first in a system alert. For a Profile that owns
connections, the question names them, and confirming removes them from Unwired
Mail on every Trusted Device before the Profile; their mail stays with the
provider. As after removing a mailbox in Email Accounts, Drafts written from them
stay. A refused move or removal names
another device's earlier change (`profile-changed`, or `profile-in-use` when a
connection arrived after the question), explains `upgrade-required`, says the
device is offline, or asks to check the Profiles and mailboxes, then try again.
The **Startup Profile** pop-up under This Device saves the choice only
for this Product Account on this device; another account keeps its own choice.
With none saved, or once its Profile is no longer listed, it shows
and opens the Primary Profile. Changing it leaves every open window in its
current Profile; the new choice applies when a new window opens.

On iPhone/iPad, a message link with a `profileId` parameter opens only in that
Profile; an old-form message or Thread link without one, from before Profiles,
opens in the Default Profile. Closing a targeted reader returns to the same
Profile's Inbox. Malformed Profile selectors, including repeated link parameters,
remain unavailable.
Signing into another Product Account retires the preceding account's switcher
route. A targeted link received during setup, including a redelivered identical
link, keeps its target even when unavailable instead of opening a fallback Inbox.
Changing a window's Profile retires its previous reader presentation and clears
its search and mailbox choice.
The unified and single-mailbox Inbox, local and online search, the reader
with its body and remote-content caches, organizing, and provider-authorization notices
read only the window's Profile's connections. A connection owned by another
Profile, or a Profile owning nothing on this device, shows nothing: such a link reads
as an unavailable message. Background synchronization, body prefetch and freshness
keep running for every connection whatever Profile a window shows. A connection
moved to another Profile keeps its Inbox and cached mail. The account page still
lists every connection of the Product Account for review and removal. Convex learns
no Profile ownership: its connection list and connection/removal operations for
Gmail and Microsoft stay scoped to the Product Account and trusted device.

The Drafts, delivery and notifications batch,
[#646](https://github.com/unwired-dev/product/issues/646), scopes shared Draft and
sending services to a connection's Profile. `profileOf` in `@private-email/mail-core/drafts` gives a connection's
Profile, which every Draft and Outbox entry sending from it shares, and
`sendingMailboxes` requires one:

- The composer's **From** list, a new message, a reply and **Attach to New
  Message** offer only senders in the Draft's or reader's Profile. A received
  attachment never falls back to another Profile's sender.
- The Draft store refuses a sender change into another Profile and a received
  attachment from another Profile's connection.
- **Reply All** leaves out only the sending Profile's own addresses.
- A new message from the unified Inbox sends from the window's Profile. A
  connection that is no longer listed falls back to the Default Profile.

Storage, Private Sync records, Delivery Owners, Outbox claims and their payloads
are unchanged. Push wakes carry no content and synchronize every connection. The
replacement has no recipient suggestions yet; [New Mail Notifications](new-mail-notifications.md)
follow each connection's synchronized switch.

[#921](https://github.com/unwired-dev/product/issues/921) routes the remaining
callers by Profile Record Scope. For Drafts, their files, delivery claims,
scheduled sends and push routes, the Record Scope is the ownership of the
connection they belong to, not a separate address: their opaque identifiers stay
as they are when the connection moves.

- Native `DraftSync.swift` and `PushRoutes.swift` keep synchronizing every
  Profile's Drafts and routing every connection's wakes, whatever Profile a window
  shows. Convex `draftDelivery.ts`, `scheduledSend.ts`, `pushRelay.ts` and
  `apns.ts` keep their account-wide opaque identifiers and learn no Profile.
- Moving a connection to another Profile keeps its Drafts, their files, the exact
  queued message and its delivery claim. The device holding the claim still sends
  it once, and no other device gains a claim.
- Each window lists only its own Profile's Drafts and Outbox. A connection in the
  reserved `unavailable` quarantine shows its Drafts and Outbox in no window,
  while synchronization and delivery continue.

The [architecture companion](architecture/private-inbox-storage.md#drafts-delivery-and-notifications-staging)
records the rationale.

The deterministic registration, Inbox and Draft relaunch tests exercise this
compatibility path through substituted provider and storage boundaries. Deterministic
isolation checks substitute a second Profile to show
that windows, links and searches never reach another Profile's mail. Before
release, verify Default Profile read/compose/relaunch on each maintained Apple
host with real provider credentials, encrypted private state and queued work
preserved. Mock tests and earlier native journeys do not qualify this combination.
No setup or data reset is required for this slice.

[Mail Assistance Enablement](message-summaries.md#mail-assistance-enablement) is a
device-only Keychain item per Product Account listing its enabled Profiles. Every
account purge removes it with the account's keys.

Reader Mail Assistance uses the reading Profile’s device-local consent, including
Translation, and cancels retained work when that consent is revoked or the reading
Profile changes. A Draft's assistance uses the consent of the Profile owning its
sending connection; an open composer follows the sender it shows, saved or not,
also after the Draft is removed elsewhere, and a sender with no mailbox gets no
assistance. Settings offers one switch per Profile.

## Message body cache

Opened and prefetched [Gmail message bodies](gmail-inbox.md#reading-messages) are kept in the
**Bounded Encrypted Body Cache**, also excluded from backups. Messages in the
saved cached views keep bodies while they stay in those views. A message revealed
only from [downloaded history](gmail-inbox.md#historical-metadata-backfill) keeps
the body opened from it until the message leaves All Mail or a new history pass
completes without listing it
([#1385](https://github.com/unwired-dev/product/issues/1385)), or, for Microsoft mail, leaves
the folder whose history revealed it
([#3961](https://github.com/unwired-dev/product/issues/3961)); the mailbox document
names those bodies, so pruning keeps them and they reopen offline. The Swift apps also keep
each opened IMAP body until neither its folder's list, its downloaded history, the mail kept
for [Snoozed](architecture/swift-client-architecture.md) nor a move whose folder was not read
since names the message, which includes a new UIDVALIDITY, and save none that only a server search names;
the commit that forgets the message removes its body first. A part of an old history that
can't be read then is kept, and its bodies go with the first commit that can read it. If its
file is damaged for good, they can't be opened any more and stay until the size limit or the
removal of the connection removes them. A complete copy that a Swift app
saved opens without asking the server again, until a synchronization or download saves the
folder's new UIDVALIDITY. They do not record the body of a
message that only the history lists in the mailbox document, so the React Native app can prune it
([#4936](https://github.com/unwired-dev/product/issues/4936)). Bodies are bound to
their mail account, mailbox and message, so a saved body moved to another
message or mailbox fails to open. A damaged or mismatched body reads as absent and is removed only when writes
are authorized. Cache-only reads preserve files and access times. Opening is
permitted in the cache-only offline mode; saving
and pruning need a verified mailbox. Every call carries the connection and its
generation, so work started before that connection was removed or verified again
reaches nothing. Body-cache work keeps the interface
responsive. A lock or mailbox change during a read prevents its result from being shown.
Saving a body reserves space
within the 500 MB budget before it is published. It removes opened bodies before
prefetched ones, least recently read first, and never removes a body in the
current recent working set. A body that cannot fit that way is refused and stays
on demand, as is one larger than the entire budget. Pruning reconciles any
over-budget cache left by an older interrupted writer. As in admission, only the
recent working set's bodies that fit within the budget, in working-set order, stay
protected; the limit always holds. The 500 MB budget is device-wide: bodies of every
connection, and bodies saved before Mailbox Connections until they are adopted or
removed, count toward it and may be evicted for another connection's body outside
that connection's working set, while pruning removes only its own connection's
bodies. Removing a connection, and every account purge, remove the bodies with the
mailbox cache.

## Authorized Remote Content Cache

Remote images a person or their policy authorized
([remote content](gmail-inbox.md#links-and-blocked-remote-content)) are kept in the
separate **Authorized Remote Content Cache**, also excluded from backups, under each
connection's directory. Native code seals each validated image to its Product
Account, Mailbox Connection, provider account, mailbox, message and exact source,
so nothing is shared between messages, connections or accounts. A damaged or
mismatched entry reads as absent and is removed; unavailable keys preserve it.
Opening an entry needs no network and works for a mailbox showing saved mail only.
The 250 MB budget is device-wide and separate from the body cache: admission evicts
least recently shown entries first, where opening an entry that the reader then
cannot show does not count as showing it, and never evicts the resources currently
displayed across all open connections and windows. An entry that cannot fit is not stored, and its image is shown for the
current presentation only. **Clear Remote Content** on the account page removes
every entry without touching mail or bodies. Removing a connection, and every
account purge, remove its entries with its directory. Entries are not yet scoped
by [Mail Profile](#mail-profiles).

Under the required [Profile-scoped cache contract](product/privacy-and-sync.md#local-storage-and-background-freshness),
a lookup after a connection move includes the destination Profile. An entry bound
to the source Profile is therefore a cache miss in the destination Profile, even
though the connection's Inbox, body cache and connection-bound encrypted-record
identities stay in place. Any new remote request still needs authorization under
the effective remote-content policy or one-message consent. This isolation remains
required before multiple Profiles are enabled; the current native cache does not
yet provide it.

## Draft storage

[Drafts](drafts.md) are encrypted for their Product Account with a device-only key
and excluded from backups. Draft access requires the signed-in, admitted Product
Account with no removal under way; a save prepared for another account or a stale
storage revision is refused.
A pending device or an account being removed has no Drafts. In the Swift clients a
pending device reads only which of its saved mailboxes have a confirmed removal, so
that it can finish that removal. Another account's
document reads as empty, and its first save replaces it. A save whose encrypted
file, with every Draft Asset file and composer recovery record still on the device,
would exceed the **Outgoing Content Store**'s 100 MB limit is refused rather than evicting anything. An asset
whose removal failed keeps counting until a later save removes it.
Damaged or unreadable Drafts are preserved and reported as unavailable, and a
missing key never creates a replacement while the document exists. Every account
purge removes the document with the caches and needs no key. Draft access needs no
Gmail authorization or network. The same document holds this device's
[Outbox](outbox.md) and its latest confirmed sends; an Outbox message keeps its Draft
Assets until it is sent or returns to the Drafts.

A Draft's files and inline images are **Draft Assets**, encrypted for the Product
Account and checked against their recorded digest when read. Assets moved to
another identifier or read for another account do not open. A complete reference
always follows stored bytes, and removing a reference does not remove bytes needed
by a preserved conflict copy or the editor's Undo history. An asset is refused over
25 MiB, or when the Drafts, their assets and the composer recovery records would
exceed the Outgoing Content Store's 100 MB. Asset removal needs no key, and account purge removes every asset
with the document. Interrupted imports are cleaned on the next save after relaunch.

A **composer recovery record** holds one open composer's Draft as it last showed
it, and the stored version its edits started from unless its save was pending or
failed, so the next launch can offer edits the app ended without storing and save
them as a conflicting copy when the Draft changed since. Each record
is its own file, named by a digest of the Draft's identifier, encrypted with the
same device-only key and sealed to its file name; it names its Product Account,
and it is excluded from backups. Records are never uploaded and never enter the Drafts
document or Product Sync. Writing and reading need protected data; removing one
needs no key, so storing, sending or discarding while the device is locked still
removes it. A save keeps the Draft Assets a record names until the record is
removed. In the Swift apps, a save can name records that it consumes: it then removes them, with
the Draft Assets that no Draft and no other record names any more, and a record whose file stays is never offered. Records count toward the Outgoing Content Store's 100 MB; the assets a
record names are counted once, as Draft Assets. A record that would exceed the
limit is refused and leaves the record it would replace
([#2054](https://github.com/unwired-dev/product/issues/2054)). Opening the records removes another account's and any that does not open,
and every account purge removes them all.

The account's **Mail Templates**
([#2035](https://github.com/unwired-dev/product/issues/2035)) are kept like its
Drafts: one document, encrypted with the same device-only key and sealed apart from
the Drafts document, naming the Product Account that wrote it and replaced only
from the revision the caller read. Native storage treats the document as opaque:
it checks only the account, the revision and the size limit. TypeScript decodes
it and checks each template and the Profile that owns it. Another account reads
none, and every account purge removes it. The document also keeps each template's
last-read Product Sync record and its write in flight, so offline changes stay pending
and are published by compare-and-set
([#2043](https://github.com/unwired-dev/product/issues/2043)); see the
[Draft guide](drafts.md).

The account's **Blocked Senders**
([#2062](https://github.com/unwired-dev/product/issues/2062)) are kept like its
Mail Templates, in their own sealed document that the Drafts and Mail Templates
documents do not open as. TypeScript decodes each Blocked Sender and the Profile
that owns it; another account reads none, and every account purge removes the
document. The same document holds this device's receipts for the arrivals it moved
to Trash ([#2120](https://github.com/unwired-dev/product/issues/2120)) and the
addresses each Profile unblocked, which Private Sync merges
([#2184](https://github.com/unwired-dev/product/issues/2184)), and each Profile's
Blocked Domains and unblocked domains
([#2477](https://github.com/unwired-dev/product/issues/2477)); see
[Mute and blocked senders](architecture/product/organization.md#mute-and-blocked-senders).

The account's **Mail Rules**
([#852](https://github.com/unwired-dev/product/issues/852)) are kept like its Blocked
Senders, in their own sealed document, `mail-rules.enc`, that no other document opens as.
Another account reads none, and every account purge removes it. What a device's rules
already handled is not in this document: it is saved with each mailbox's encrypted cache,
in the same commit as the arrivals; see
[Mail Rules](architecture/product/organization.md#mail-rules).

The account's **Inbox preferences**
([#2202](https://github.com/unwired-dev/product/issues/2202)), such as each Mail
Profile's Thread-list density, are kept like its Blocked Senders, in their own sealed
document that no other document opens as. TypeScript decodes each Profile's
preferences; another account reads none, and every account purge removes the
document. A choice made offline applies at once and is published by compare-and-set
once Private Sync is reachable.

The account's **Pins**
([#2272](https://github.com/unwired-dev/product/issues/2272)) are kept like its
Inbox preferences, in their own sealed document that no other document opens as.
TypeScript decodes each Pin's Mailbox Connection, Thread and date; another account
reads none, and every account purge removes the document. Each connection's Pins
synchronize through Private Sync as its own sealed record; see
[Pins](architecture/product/organization.md#pins).

The account's **Snoozes** ([#851](https://github.com/unwired-dev/product/issues/851))
are kept like its Pins, in their own sealed document that no other document opens as.
Each snoozed Thread synchronizes through Private Sync as its own sealed record; see
[ADR 0050](adr/threads.md#adr-0050-keep-thread-snooze-out-of-provider-state).

The account's **sent unsubscribe requests**
([#2823](https://github.com/unwired-dev/product/issues/2823)) are kept like its
Pins, in their own sealed document that no other document opens as. TypeScript
decodes each request's Mail Profile, Mailing List Identity, list name and date;
another account reads none, and every account purge removes the document. They
are never synchronized; see [Unsubscribe](unsubscribe.md#remembering-a-sent-request).

The account's **Saved Searches**
([#3865](https://github.com/unwired-dev/product/issues/3865)) are kept like its
window places, in their own sealed `saved-searches.enc` document that no other
document opens as. TypeScript decodes each Saved Search's Mail Profile, name,
query and view; another account reads none, and every account purge removes the
document. The document also keeps each Saved Search's last synchronized record and
the writes this device sent, so they synchronize as `profile-saved-search.` records
([#3884](https://github.com/unwired-dev/product/issues/3884)); see
[Saved Searches](gmail-inbox.md#saved-searches).

The Swift client keeps the account's **Recent Searches**
([#4891](https://github.com/unwired-dev/product/issues/4891)) the same way, in their
own sealed `recent-searches.enc` document: the newest 50 of each Mail Profile. They stay
on the device ([#1738](https://github.com/unwired-dev/product/issues/1738) plans to
share them), and every account purge removes the document.

The Swift client keeps the account's **calendars**
([#1703](https://github.com/unwired-dev/product/issues/1703)) in their own sealed
`calendars.enc` document: the calendar lists and the events read for the chosen
calendars. The [Calendar grants](google-calendar.md#permission) are in the device
Keychain, apart from the Gmail credentials. Neither leaves the device, and every
account purge removes both.

Which invitations the Swift client [added to a calendar](invitation-responses.md#add-to-calendar)
([#1280](https://github.com/unwired-dev/product/issues/1280)) is kept for each connection, in a
sealed `invitation-events.enc` beside its `categories.enc`: the meeting's UID, organizer and
instance, the message, and the event's identifiers and calendar on this device.
Only mailboxes of the same Mail Profile read it. Unlike the categories, it stays when the provider
gives the account another address. It never leaves the device, and removing the mailbox or the
account removes it.

The account's **Send Reminders**
([#2074](https://github.com/unwired-dev/product/issues/2074)) are kept like its
Mail Templates, in their own sealed document that neither the Drafts nor the Mail
Templates document opens as. TypeScript checks each reminder's Draft, Profile,
instant and time zone. The document counts toward the Outgoing Content Store's
100 MB with the Drafts, their assets and composer recovery records, so a reminder
that does not fit is refused and reminders leave less space for saves. Another
account reads none, and every account purge removes it. The document also keeps each
reminder's last Private Sync record, the writes still in flight and the removals still
to publish, so a reminder set
offline is published once Private Sync is reachable
([#2830](https://github.com/unwired-dev/product/issues/2830)).

Picked files on iPhone and iPad are protected temporary copies removed after
successful or failed import, an abandoned picker result, or the next launch.
Cleanup recognizes only the picker-owned UUID folder beneath its exact temporary
root and preserves user files in similarly named folders. Mac files are read in
place through the open panel's or drop's grant. A received attachment's **Save As…**
writes its copy only where the save panel's grant allows. The user-selected read-write
sandbox entitlement allows both. **Save to Downloads** writes its copy into the person's
Downloads folder through the Downloads read-write sandbox entitlement, and only when the
person chooses it; nothing else reads or writes that folder.

## Native wiring and signing

The Expo config plugin copies the native sources into its generated iOS project.
Regenerate and reinstall Pods after native source changes. Simulator builds must
retain ad-hoc signing so Keychain receives an application identity;
`CODE_SIGNING_ALLOWED=NO` builds cannot exercise storage. The Mac project
generator compiles the same native sources directly. Neither mechanism autolinks
another host's renderer.

Mac Data Protection Keychain access requires development or distribution signing
with an application identifier, Keychain access group, and matching provisioning
profile. Ad-hoc builds can compile but cannot qualify persistent storage; they
report unavailable storage when Keychain access is denied. Supply your configured
Unwired signing identity and team, with the matching Mac development profile
already installed:

```sh
UNWIRED_SIGNING_IDENTITY='Apple Development' \
UNWIRED_DEVELOPMENT_TEAM='<your team>' \
mise exec -- bun run --cwd apps/macos native:build Testing
```

For an installed developer-portal profile, also set `UNWIRED_MAC_PROFILE` to its
file path as described in [Mac signing setup](macos-client.md#build-and-run).

The project does not enable provisioning updates or create developer-portal
resources automatically. Distribution signing remains a release qualification
requirement.

## Verification

Ordinary shared and component tests use synthetic native storage.
[Native Mock Mail Sessions](mock-mail-sessions.md) use the real
encrypted store and a disposable app/Keychain namespace. Shared
and component tests exercise application state, retry, malformed responses,
window selection and read changes. They do not prove encryption or process
persistence. Run their lint, format, type and test checks through the root workspace.

The Gmail history journeys additionally run the real shared Inbox against
`PrivateInboxStore`, including encrypted files and Data Protection Keychain,
through a signed test-only Mac process. They cover 20,000 messages, interrupted
backfill, expired history, offline scrolling and subsequent metadata changes.
Each native operation constructs a new store instance over the same files and
Keychain namespace. Gmail responses remain controlled, and the React Native
bridge and iPhone/iPad scrolling are not exercised by this runner. With the Mac
signing identity, team and storage profile below configured, run:

```sh
mise exec -- zsh native/private-inbox/integration/history.zsh
```

The runner removes its app after completion, and each test process removes its
own synthetic files and Keychain item when its input closes. Logs remain in
`artifacts/private-inbox/history.*/journeys.log`.

The app-hosted Swift Testing suite uses the real filesystem, CryptoKit and
Keychain. It checks reopening, ciphertext without fixture plaintext, Draft owner and revision checks, Draft Asset sealing, digests and cleanup, rejection
with a wrong or missing key, preserved corrupt data, credential use/removal,
credential/database isolation and competing native store instances. A controlled
protected-data availability boundary also checks locked first-run access, preservation
of existing ciphertext and keys, and recovery after unlock; physical-device lock
qualification remains separate:

```sh
mise exec -- zsh native/private-inbox/integration/test.zsh ios
mise exec -- zsh native/private-inbox/integration/test.zsh ipad
UNWIRED_SIGNING_IDENTITY='Apple Development' \
UNWIRED_DEVELOPMENT_TEAM='<your team>' \
mise exec -- zsh native/private-inbox/integration/test.zsh macos
```

Its [history test](../native/private-inbox/integration/HistoryTests.swift) runs the
Swift engine and Apple adapters over that store. Controlled Gmail, Microsoft and
IMAP connections of 2,000 messages each stop partway through Historical Metadata
Backfill. After reopening, every connection resumes at its saved page and drops
the 200 messages that left meanwhile.

The Mac probe also requires a profile for `dev.unwired.storage-probe.StorageHost`.
Automatic signing only selects Xcode-managed profiles; for a profile created in
the developer portal, set `UNWIRED_STORAGE_PROFILE` to its installed file's path.
Its host runs in the App Sandbox, so the real filesystem and Keychain contracts
exercise the same sandbox boundary as the Mac application. The probe host also
holds network client and server entitlements for the loopback fixtures, and both
probe hosts run the tests that require an entitled Keychain host.
A plain `swift test` runner has no application Keychain entitlement; use the
hosted suite. The runner retries the build once if SwiftPM times out downloading
a binary target. Other build failures stop the run.

Each mobile attempt uses a fresh iOS 27 Simulator (`ios` selects iPhone,
`ipad` selects iPad). If Xcode loses the booted destination before tests start,
the runner reuses the build and tries once more on a new Simulator. The same
single retry covers a missing testmanagerd socket, a CoreSimulator disconnect
or a successful exit with zero tests. Swift Testing can print its run banner
before reporting zero tests. A banner without a completed run, an interruption
after an individual test starts or a test failure is final, except after a
recorded freeze.

GitHub's hosted Macs sometimes stop running the whole Simulator for minutes
([#4529](https://github.com/unwired-dev/product/issues/4529)), and tests then fail on
timeouts of their own. StorageHost keeps a thread that only sleeps, and prints
`StorageHost did not run for N seconds` when it wakes at least 10 seconds late.
A test that hangs cannot delay that thread. Shorter pauses are not recorded; the IMAP
tests wait them out. A run that recorded a freeze on its
first attempt gets the same single retry. The first attempt's failures stay in
the job output, `test-1.log` and `result-1.xcresult`.

Sometimes the Mac is held up without a recorded Simulator freeze: `progress.log`
says `host did not run`. Then the run gets the same retry only if every failed
test case first failed at its time limit. Any other failure stays final.

The iOS 27 Simulator causes much of that overload itself. Booted and idle, its
own services (push, widgets, search, suggestions) kept a hosted runner with
3 cores and 7 GB at a load of 300 to 600 for over half an hour, and one
`simctl spawn` took 30 minutes ([#4580](https://github.com/unwired-dev/product/issues/4580)).
Right after boot the runner therefore unloads the services listed in
[unused-simulator-jobs.txt](../native/private-inbox/integration/unused-simulator-jobs.txt).
Remove a service from that list when a test needs it. `simctl boot --disabledJob`
does not stop them. The unload can overlap the boot, so the list must not hold a
service that the boot needs. `com.apple.nanoregistryd` is one: when a fast Mac
unloads it too early, the boot can stay at "Waiting on BackBoard" until the setup
limit ([#4700](https://github.com/unwired-dev/product/issues/4700)).

Simulator setup and Xcode test session startup each have a 12-minute limit.
If Xcode stalls before the test run starts, the same single retry applies.
The startup timer stops when tests begin. Xcode still enforces the 120-second
test allowance. The build, setup, tests and retries share a 50-minute budget,
leaving time for cleanup and evidence upload. On timeout the runner stops the
command's process group and cleans up its own Simulator and build directory.
A permission error during cleanup is recorded separately from the original
timeout. The runner waits up to two seconds after TERM, sends KILL while it
still owns the group leader's PID, then allows five seconds to reap the leader
and confirm the group is gone. An unconfirmed stop blocks a startup retry.
Simulator shutdown and deletion split the time left until minute 56, with a
five-minute cap per command. The last four minutes of the verification step
allow for process termination, DerivedData cleanup and command overhead.
Unconfirmed cleanup or failed deletion fails the job even when the suite
passed. If disposal fails before a retry, the runner still cleans the build
directory and exits without starting another Simulator.

The Native storage checks job runs the iPhone suite and uploads logs and result
bundles from `artifacts/private-inbox/` even on failure. Check `progress.log`
for UTC stage times and the last test name, then inspect the matching
`test-N.log` and `result-N.xcresult`. To place a stall, compare three records:
`StorageHost did not run` in `progress.log` means the Simulator froze,
`host did not run` means the Mac itself was held up (`no test output` and
`test session startup timed out` add the load at that moment), and `imap/server.log`
dates when each fixture connection was accepted, secured, logged in and closed. After 60 seconds without test output, or when no test starts in time,
`stall-test-N-*.log` holds, if the Mac could still record them, the busiest processes and a thread sample of this
run's test host. If Xcode never finished writing a
bundle, its `Staging` directory may still contain session diagnostics. Run all three hosts for [Swift Gmail qualification](architecture/swift-client-architecture.md#gmail-beta-qualification).

The existing mobile XCTest journey now marks a message read, terminates the app,
relaunches the packaged binary and verifies the restored read state on iPhone and
iPad. The Mac journey checks cross-window read updates and persistence after
explicit Quit and relaunch, alongside its existing lifecycle assertions. These
journeys exercise the native bridge and process boundary. Follow the existing
[mobile](expo-client.md#validate) and [Mac](macos-client.md#verification) runners.

Simulator and development-signing evidence does not establish physical-device
lock/unlock behavior, backup/restore behavior, or distribution entitlement
correctness. Those remain release checks. See the
[qualification record](qualification/expo-react-native-client.md).
