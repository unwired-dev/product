# New Mail Notifications

Setup, coding rules, validation and observable requirements remain in this file.

[#619](https://github.com/unwired-dev/product/issues/619) adds **New Mail
Notifications** to the maintained iPhone, iPad and Mac clients: a device-evaluated
alert for genuinely new Inbox mail from a Mailbox Connection the person turned on.
[#1094](https://github.com/unwired-dev/product/issues/1094) extends it from Gmail to
IMAP and Microsoft 365 connections.
The vocabulary lives in the [privacy and sync glossary](domain/privacy-and-sync.md).
No categorization runs: #652 adds Category eligibility and #853 adds quiet hours and
sender or rule filtering. [#908](https://github.com/unwired-dev/product/issues/908)
matches content, grouping and actions to the design.

The [Swift registration builds](architecture/swift-client-architecture.md#background-execution-and-notifications)
share the arrival, badge, Archive, Mark as Read and reminder rules.
In the Swift iPhone and iPad Settings, Quiet Schedule follows the active
Mail Profile and synchronizes through encrypted Private Sync. Hours use
the device’s local clock. The start is included and the end is excluded.
Matching start and end times cover the full day. Quiet hours suppress
new mail alerts and reminders due then. Mail and badge updates continue.

Open a Profile under **Profile Interruptions** to choose how long it stays
quiet or to end Quiet. The menu offers 18:00 only while it is still ahead that
day. An edited row shows **Waiting to sync** until Private
Sync confirms that field, even after reopening Mail offline. Edits to different
fields merge automatically. If two devices change the same field, compare the
values and edit times, then choose which to keep everywhere. If a Quiet period
has already ended, the comparison shows its original end date and time.
Until you choose,
either version can silence an alert. For example, 09:00–10:00 and 17:00–18:00
silence both periods and leave the hours between them open.

**Preview Sample Notification**, the last row under Profile Interruptions, shows a
system notification from a sample sender. It follows the device's Lock Screen and
Sound choices, so with **New mail** chosen it says only that. The banner is the
confirmation. Quiet does not hold it back, because the person asked for it. Until
notifications are allowed, **Preview** is unavailable and the row says **Allow
notifications to preview**.

The settings and navigation below describe the maintained release clients.

## Settings

**Settings › Notifications**, in the Automation group, has two parts.

- **On This Device** shows the operating system's permission: Allowed, Off with
  **Open Settings…** (the system's notification settings for the app), or
  **Allow…**, which asks once. **Show Sender and Subject** is off by default; until
  it is turned on, every notification shows only the app's name and "New mail".
  Permission and this choice belong to this device and never synchronize.
- **App Icon Badge** on iPhone and iPad, **Dock badge** on the Mac, chooses **Off** or
  **Unread in Inbox**. It starts **Off**, belongs to this device and never synchronizes.
  While notifications are off in the system's settings, the choice stays, dimmed, and
  applies once they are allowed. See [App Icon Badge](#app-icon-badge).
- **New Mail Sound**, under App Icon Badge in the **On this iPhone** (or iPad) group, chooses **Default** (the
  system's notification sound) or **None**
  ([#2812](https://github.com/unwired-dev/product/issues/2812)). A New Mail Notification the
  system shows plays the chosen sound, or none; Send Reminder notifications keep the system's
  sound. It starts at **Default**, belongs to this device and never synchronizes, and
  like the badge stays, dimmed, while notifications are off. On the Mac, **New mail sound**
  sits under **Dock badge** in the **On this Mac** group and also offers the Mac's alert sounds
  (Basso to Tink, the ones in `/System/Library/Sounds`); the design shows **Glass**
  ([#2811](https://github.com/unwired-dev/product/issues/2811)). UserNotifications does not look
  in `/System/Library/Sounds`, so posting copies the chosen sound into the app container's
  `Library/Sounds` first.
- **Profiles**, on iPhone and iPad, lists each Mail Profile with a **Badge and sound** switch
  ([#2809](https://github.com/unwired-dev/product/issues/2809)). A Profile switched off adds
  nothing to the App Icon Badge, and its New Mail Notifications are still shown but play no
  sound. Every switch starts on, belongs to this device and never synchronizes, and signing
  out or a purge removes the choices. Until notifications are allowed, and while they are off
  in the system's settings, the group is not shown and the choices are kept. The Mac has the
  same switches ([#2811](https://github.com/unwired-dev/product/issues/2811)); as its design
  shows, while notifications are off there they stay, dimmed, instead of hiding. A choice this
  device could not save says so below its own switch, with **Try Again**.
- **Per Mailbox** has a switch for each Mailbox Connection, named by its provider
  and address. Every connection starts off. Turning one on the first time also asks for permission. The switch is
  a Mail Workflow Preference of the Profile that owns the connection: it
  synchronizes end-to-end encrypted to every Trusted Device, bound to the
  connection's current incarnation. A change
  needs Private Sync and fails closed: offline, or when another device changed it
  first or has since removed and added the mailbox again, the stored choice stays and
  the row says so. Removing and adding a mailbox
  again starts it off. A policy this device cannot open turns notifications off
  locally, including older saved policies without their record identifier. Changes
  wait until the synchronized records can be read; unreadable ciphertext is never
  replaced. Without a connection, the group says to add a mailbox.
- A Mailbox Connection its Mail Profile hides in Edit on iPhone or iPad is muted on every
  Trusted Device, the Mac included, whatever its switch says
  ([#2611](https://github.com/unwired-dev/product/issues/2611)). Each delivery pulls the
  preferences from Private Sync once the notification settings are read, then checks the Profile
  the connection is in at that moment in the same step that hands it to the native host, so a hide
  another device published before that pull, or a move into a Profile that hides it, mutes the next
  one, even one already waiting; a hide published after the pull counts from the next delivery. A hide or move this device stores after that check does not recall a
  notification already handed to the native host. When the registration read that follows a move
  fails, the registration is read again, and once that read succeeds the move counts
  ([#2632](https://github.com/unwired-dev/product/issues/2632)); while the pull
  fails, the Profile's record does not open here, or another device's write overtakes every
  pass, none posts. Until this device has read the Profile's Inbox preferences, and while they
  cannot be read, even after an earlier read, no connection posts, so a muted one never does. Showing it again restores its switch's choice. The Mac's All Inboxes and
  search still list a hidden connection until
  [#2624](https://github.com/unwired-dev/product/issues/2624).

## What notifies

Only unread messages genuinely newly arriving in the Inbox notify. For Gmail, these
are messages that Gmail's history reports as added to the Inbox after the mailbox
finished its first listing. They are reported once, after the commit of the last page of
the history, because [Mail Rules](architecture/product/organization.md#mail-rules) run
then and can file them. If a synchronization is cut short, the next one reports them,
except those read or filed elsewhere meanwhile. If Gmail has expired the history by then,
it reports those that this device had saved and the new listing still shows. Resuming an
interrupted label listing preserves which arrivals were already considered.
A failed or repeated synchronization therefore reports nothing twice. Listing,
interrupted backfill, listing again after Gmail expired the history, messages moved
back into the Inbox, mail read or archived elsewhere before this device synchronized,
and cache refills never notify. Push wakes, background refresh, activation and the
foreground poll all reach the same synchronization; the content-free push never
decides on its own to alert.

- **IMAP:** the server reports no history of how mail reached the Inbox, so the device
  also compares each message's receipt time with the moment its previous
  synchronization of the folder began, allowing five minutes for a provider clock running behind this
  device's. A committed Inbox read reports the unread messages whose UIDs are at or
  above the previously committed UIDNEXT under an unchanged UIDVALIDITY, received
  (INTERNALDATE) no earlier than that allowance. The first listing, a UIDVALIDITY
  change or reset and cache refills never notify. A cache saved before read times
  were recorded establishes that boundary silently on its first read. Mail moved in keeps its
  INTERNALDATE, so mail received before the allowance never notifies when moved in;
  IMAP cannot tell later moved-in mail from delivery. A device clock more than five
  minutes ahead of the server's can miss arrivals. IDLE, polling and activation reach
  the same classification.
- **Microsoft 365:** each committed delta page finds the unread Inbox messages it
  names that were not already cached. They are reported after the last page, as for
  Gmail. Mail also enters the cache through the listing that starts a mailbox or follows
  an expired delta link, which never notifies. The listing that ends that first round
  finds what came since. When a full cache refills after a change or an archive, move or deletion removes a
  message from it, it takes only messages no newer than its previous oldest entry and
  leaves newer ones to their delta page, which still classifies them. Once the 200-message cache is full, a message no newer than its
  oldest entry may have been dropped from it, so it is not new either; this covers a
  change to such a message and Graph naming a message again later in a round. Updates
  to listed messages never notify. Graph creates a moved message anew in the Inbox,
  so moved-in mail counts as created there and notifies unless it is no newer than a
  full cache's oldest entry. A round with more than 200 arrivals can under-report
  rather than report an evicted message twice.

When another store of the same mailbox advanced its checkpoint first, the stale
page does not overwrite its progress. Synchronization restarts from the saved
checkpoint, so already committed arrivals are not reported again. Concurrent
action intake with unchanged provider progress stays in the page's commit.

Before posting, after reading this device's settings, the device checks again that the
connection still belongs to the same Product Account and incarnation and that its switch
is on. Native posting must recheck the originating Product Account and connection
incarnation before handing an alert to the system. An acknowledged preview opt-out
also suppresses queued sender/subject content. Revoked devices,
removed connections and other Product Accounts therefore post nothing. Each
notification carries only opaque account, connection, incarnation and message
identifiers. Background synchronization waits for notification posting before
finishing the operating system's opportunity.
In the Swift builds, these checks need no current sign-in, but they need Private Sync at
that moment. If it cannot be read, for example because the connection dropped after the
message was downloaded, that message never alerts, even once Private Sync is readable
again. It still appears unread in the Inbox.
Removing a connection withdraws its delivered notifications; signing out or a purge
withdraws all of them.

## App Icon Badge

With **Unread in Inbox**, the app icon, or the Mac's Dock icon, shows the number of unread messages this device
lists in the Inbox of every Mailbox Connection whose Inbox can open, across the Mail
Profiles whose **Badge and sound** switch is on: the same messages the sidebar's Inbox rows count. Unread mail older than
what the device has listed is not counted, so a mailbox whose provider holds more
unread mail than the device listed shows fewer. Every change to a listed Inbox updates
the badge, whether it came from the reader, a notification action, the foreground
poll, a push wake or a background refresh. Asking for permission requests the badge with
alerts and sounds, and the system shows the count only while the app's badge setting in the
system's notification settings is on; a Mac that allowed notifications before the Dock badge
existed turns it on there.

The badge is removed when the choice is **Off**, when notifications are not allowed,
when no Inbox can open (after the last connection is removed or the person signs out)
and when there is no unread listed mail. The badge is checked again whenever the app
becomes active, since permission can change in the system's settings. While it counts,
until saved registration has been read, while any Inbox it counts is still opening or
locked, and, while a Profile's **Badge and sound** switch is off, while this device cannot read
which Profile a mailbox is in, the device leaves the badge it found unchanged rather than showing a partial count. A
push wake, or an Archive or Mark as Read on a notification, that launches the app works on
its own mailbox and opens every other connection's saved Inbox listing without reading mail from its provider, so the badge counts
every Profile whose **Badge and sound** switch is on. The Swift clients leave snoozed Threads out of the count, as the Inbox does.
Profile Lock does not exist yet; a locked Profile's count comes with
[#2813](https://github.com/unwired-dev/product/issues/2813).

## How a notification looks

With previews on, the sender is the title (the address when the sender has no name)
and the subject is the body ("No subject" when empty). With previews off there is no
title, so the system shows the app's name, and the body reads "New mail". Each
notification groups with the others of its connection's Mail Profile; the system
draws the group and its summary.

Every notification offers **Reply**, **Archive** and **Mark as Read**, with the SF
Symbols the reader uses, in the design's order: Reply first on iPhone and iPad,
Archive first on the Mac. Archive and Mark as Read ask to unlock the device first,
because protected storage is closed while it is locked, then act without opening
the app: once registration verifies, the message the notification names is
organized through the same queued provider change as the reader's toolbar, while its
connection keeps the same Product Account and incarnation. An IMAP Archive needs a
server that declares an archive folder and moves without expunging other mail, as
the toolbar's does; otherwise it changes nothing. The system's handler
finishes when that change is saved, or after 25 seconds; a change still queued is
sent at the next opportunity. A message no longer listed, or a connection that is
gone or recreated, changes nothing.

## Replying from a notification

**Reply** is a text field whose placeholder names the receiving address
("Reply from mara@novak.cz"), with **Send**. Like Archive, it asks to unlock first and
acts without opening the app or a window. Each connection has its own notification category, so
the placeholder names its own address. Once registration verifies, while the connection
keeps the same Product Account and incarnation, the typed text becomes a Draft from that
connection replying to the notified message, with its recipients and threading headers
but only the typed text: no quote and no signature. The Outbox then admits it through
the ordinary send checks, the Convex claim and the 10-second Undo Send Window.

A **Reply to <sender>** notification then reads "Sending in 10 seconds from <address>"
and offers **Undo** until the window ends, when it is withdrawn; both count from
the time the Outbox admitted the reply. Undo returns the reply to Drafts only while it
still waits out the window; one already handed to its provider stays in the Outbox, which
warns before editing a message whose delivery is uncertain, and the notification is
withdrawn. Undo and Open Draft need no open Inbox, and wait for this launch's Drafts to
open, and check the connection after that. An Undo that cannot be saved posts the notification again with the time left. A reply being prepared does not hold up an Undo chosen meanwhile. When the app quits or reloads during the window, nothing counts its notification down any more, so the next launch withdraws it; the Outbox still offers Undo while the window runs. A
connection that changes while the reply is prepared sends nothing, and one that changes
while the Outbox admits it gets the reply back in Drafts. Once admitted, the reply follows
the Outbox's rule for every Send: it names its connection by id, so removing the last
connection mid-admission and adding it back can still send it (#2128). With previews off the notification has no title, as a New Mail Notification. When
the message is no longer listed, or its body cannot be read, or the Outbox refuses
the Send, the text stays in Drafts and **Couldn’t reply** offers **Open Draft**; when
storage refuses the text, or another editor changed the new Draft first and keeps its
content, it says the text couldn't be saved instead; for refused storage the Draft's composer
also reports the failed save. When the Drafts cannot open at all, **Couldn’t reply** has no Draft to offer and says to
open the message, which its tap does, to reply again. On the Mac, Open Draft opens it in its own New Message window; on iPhone and iPad it
opens the app and, once Registration admits the mail shell, the Draft in the composer, after the open Draft's Save/Discard/Cancel exit, in its connection's
current Profile, rechecked after that exit. A connection that is gone, recreated or another
Product Account's sends and saves nothing. The offline outcome and a locked Profile come in later #1672 slices.

On iPhone and iPad, iOS may launch the app in the background to read a typed reply.
A reply the Outbox admits there holds bounded background time, as a Send admitted in the
foreground does (`docs/outbox.md` › Application execution), so its Undo Send Window can end
and it can reach its provider without opening the app. When iOS denies the time or it
expires, the reply stays queued with its deadline until the next opportunity.

## Opening a notification

On iPhone and iPad a tap opens the message in its connection's current Mail Profile
once Registration admits the mail shell. In the Swift client this includes older Inbox
mail and mail that has since left the Inbox, when this device has it saved.
After another client moves IMAP mail, a tap opens the saved copy only when
the device can [match the original Message-ID](architecture/swift-client-architecture.md#iphone-and-ipad-interactions)
to a single destination. A reply in the same Thread does not count.

On the Mac the key Inbox window, or another
open one, comes forward and selects the message in its current Profile. A hidden application
unhides first and a minimized window returns from the Dock, so neither opens another window;
the window that reads the click is the one that comes forward. With no Inbox window open, a new
one opens. Both hosts honor the open Draft's Save/Discard/Cancel exit before
navigating and recheck the destination afterwards. A connection that is gone,
belongs to another account, has been recreated, or whose Profile is unknown, opens nothing.
Native code queues a tap that launches the app until JavaScript reads it.
An authorization screen retains that tap until the mail shell can receive it.
A notification delivered before the app offered the Reply field keeps its earlier
**Reply**, which on iPhone and iPad opens the message the same way, then starts a reply as soon as the reader
offers one, as its own Reply button would. It rechecks the originating Product Account
and connection incarnation before starting, and stops waiting after a minute, when that
ownership changes, or when a later Reply in the same window replaces it. A Mac launch
from a notification starts without a window: Archive, Mark as Read and a typed reply act
without one, and a tap opens one. Every other launch opens an Inbox window as before.

## Send Reminder notifications

A due [Send Reminder](drafts.md) posts a notification on the device that set it
([#2990](https://github.com/unwired-dev/product/issues/2990)), scheduled by native
code for the reminder's due instant (`scheduleReminderNotifications`), so it
appears without the app running. With **Show Sender and Subject** on, the title is
the Draft's subject ("No subject" when empty) and the body reads "Reminder to
finish your Draft to" its recipients, or "Reminder to finish your Draft" without
any. With it off there is no title and the body reads "Reminder to finish a
Draft". It groups with its Mail Profile's notifications and offers no action:
nothing in it sends or queues the Draft. The schedule follows every change to the
reminders, the Drafts and the notification settings, and stays as it was while
storage is locked or still opening; a notification whose Draft is no longer listed
is withdrawn, also after delivery, and every one is withdrawn when this device
signs out or is purged. Turning Show Sender and Subject off withdraws at once
each one that shows its Draft, pending or delivered, and the generic one replaces
it for a reminder still ahead.

A tap opens the Draft's current revision in its Mail Profile, its connection's
current one ([#3036](https://github.com/unwired-dev/product/issues/3036)), as
**Open Draft** on a typed reply's notification does: on the Mac in its own New
Message window, after an Inbox window comes forward or opens; on iPhone and iPad
once Registration admits the mail shell, in the composer after the open Draft's
Save/Discard/Cancel exit, rechecked after that exit. The notification names only
the Draft and the Product Account that owns it. A tap that launches the app waits
for this launch's Drafts to open. A Draft no longer listed, another Product
Account's, or one whose connection is gone or unavailable opens nothing; the app
still comes forward. The tap sends, queues and changes nothing, the reminder
included. A notification delivered before this change names no Draft, so its tap
only brings the app forward.

## Diagnostics

When a notification does not appear, the device's unified log says why without naming the
mail, its sender, an address, a token or an account. JavaScript notes reach the
`com.facebook.react.log` subsystem, category `javascript`, in every build:

- `Gmail history added messages: N after the notification boundary: N unread in the
  Inbox: N` classifies Gmail history pages with added messages; `Gmail history expired` marks a relisting,
  which notifies nothing.
- `New mail notifications not posted:` names the reason: a connection closed or its
  notifications off, the system authorization, a connection closed or turned off while
  posting waited, or an unknown Mail Profile.
- `New mail notifications handed to the host: N` counts what reached native posting.

Native posting logs under the app's bundle identifier, category `notifications`: how many
were added, how many it skipped and why (a connection no longer held, previews turned off),
any error from adding one, the system's authorization, alert, Notification Center and Lock
Screen settings as raw values, and a notification presented while the app is in use.
On a connected device, Console.app filtered to those subsystems shows them; on a Mac,
`log stream --info --predicate 'subsystem == "com.facebook.react.log" OR category ==
"notifications"'` does too.

## Validate

`packages/mail-core/test/gmail-inbox.test.ts`, `imap.test.ts` and
`microsoft-notifications.test.ts` cover each provider's arrival classification and commit
ordering; `gmail-views.test.ts` covers replay after an interrupted listing.
`host.test.ts` covers gating, a connection its Profile hides and preferences that cannot be read, background completion, permission and generic and preview
content, the App Icon Badge count and when it clears, a Profile whose Badge and sound switch is off, and that its diagnostics name no message or connection. `mail-profiles.test.ts` covers the synchronized policy and its fail-closed
writes. `notifications.test.ts` covers account/incarnation routing, Draft exit guards,
retired readers and Reply. `host.test.ts` also covers notification Archive and Mark
as Read, for Gmail and IMAP, and a typed reply: sent with only its text and reported as admitted, Undo,
an Undo that cannot be saved, an Undo after delivery became uncertain, withdrawal after
the window, an Undo while another reply reads its message, sending notifications left by an earlier launch, text storage refused, a Draft that cannot be created, a new Draft another editor changed first, a message no longer listed with Open Draft and its Profile asked again after a move or removal, Open Draft
before the Drafts opened, an Archive whose connection is recreated while the Drafts open,
and a recreated connection or another account; `commands.test.ts` covers Reply waiting for its reader. The mobile `freshness.test.tsx` journey
imports the app entry in the background: the App Icon Badge follows each synchronization, a
typed reply holds delivery time, one kept in Drafts does not, and Open Draft waits until the mail shell follows it. The Mac `freshness.test.tsx`
covers the Dock badge following a push wake and permission changed while the app was away. The app suites cover both
Settings pages, including the Mac's alert sounds and its Profiles' switches while notifications are off. `ProductSyncTests.swift` covers sealing the policy record. Native
delivery on iOS, iPadOS and macOS 27, including a tap that launches the app, the New mail
sound it plays (#3096), its appearance and grouping, and each action from a locked device and with the app not
running, needs a build with APNs and protected Gmail, IMAP and Microsoft 365
mailboxes. It stays a required release check.
