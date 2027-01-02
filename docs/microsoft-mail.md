# Microsoft mail

[#634](https://github.com/unwired-dev/product/issues/634) connects a personal
Outlook.com or work/school Microsoft 365 mailbox as a **Mailbox Connection** and
reads its Inbox through Microsoft Graph on iPhone, iPad and Mac.
[#635](https://github.com/unwired-dev/product/issues/635) organizes and searches
its mail through Graph, and [#636](https://github.com/unwired-dev/product/issues/636)
sends from it through the [Outbox](outbox.md). It is mailbox
authorization only: Microsoft never becomes a Product Sign-In, and a Google or
Apple Product Account adds Microsoft mail without any Gmail grant. Microsoft
Product Sign-In and linking remain [#633](https://github.com/unwired-dev/product/issues/633).
Shared and delegated mailboxes are outside the [launch scope](product/power-user-launch.md).

## Connecting

After Google or Apple Product Sign-In and any [device admission](private-product-sync.md),
nothing asks a provider for mail. The account page shows **Connect your mail** with
the **Gmail** provider row, **Choose Another Google Mailbox** and, when Microsoft mail
is configured for this build, the **Microsoft 365 and Outlook** row.
A Google sign-in only suggests its own account to Gmail; it is never a Microsoft hint.

**Microsoft 365 and Outlook** opens Microsoft's sign-in page in the system web
authentication session and asks for `offline_access User.Read Mail.ReadWrite Mail.Send`,
so it can read, organize and send mail. The connection is shown only after Graph reads the
account and its Inbox:

| Outcome                                                           | What the person sees                                        |
| ----------------------------------------------------------------- | ----------------------------------------------------------- |
| Cancelled sign-in                                                 | **Mailbox access was cancelled**; the Product Account stays |
| Consent refused, or a grant without mail access                   | **Mail access was not granted**                             |
| Tenant restriction, admin consent required, or no Outlook mailbox | **Microsoft mail is unavailable for this account**          |
| Network or Microsoft service failure                              | **Mailbox access was interrupted**; retry resumes           |

Sign-in never asks for `Mail-Advanced.ReadWrite`, the scope Graph's beta `importMime`
needs to take a message moved from another connection. Only a tenant administrator can
grant it, and personal Microsoft accounts cannot hold it. A work or school connection
asks for it at most once per app session by refreshing its tokens without a prompt,
which succeeds only after an administrator has consented for the app; a refusal changes
nothing. Only a connection holding it offers its folders as Move destinations
([provider ADR](adr/providers.md#amendment--2026-12-18-move-to-another-providers-mailbox-connection)).

Each outcome keeps the Product Account and offers retry or another provider,
including after relaunch. Once connected, Settings' **Email Accounts**
lists Gmail and Microsoft connections together and offers **Add a Microsoft Mailbox**
on the Mac and, on iPhone and iPad, **Microsoft 365 and Outlook** under **Add Account…**.
Either also requires Microsoft mail to be configured for this build.
A connection whose grant Microsoft refuses later shows **Microsoft needs your
permission again** and **Allow Microsoft Access for** its address. Authorizing it
again suggests that account and must name the same Microsoft account; another
account is added separately.

A connection authorized before organizing was available keeps its read-only grant
and keeps synchronizing. Its first change that Microsoft refuses for lack of
permission stays saved on this device, and the Inbox shows **Microsoft needs your
permission again**. Allowing access again asks for organizing, and the saved
change is sent. A connection authorized before sending was available likewise keeps
reading and organizing with its grant. Its first message that Microsoft refuses for
lack of permission is **Not sent**, and the Inbox shows **Microsoft needs your
permission again**; allowing access again asks for sending, and **Edit** returns the
message to the Drafts to send again. Removal works as for [Gmail mailboxes](gmail-inbox.md#gmail-mailboxes)
and leaves the mail in Microsoft.

## Reading the Inbox

The Microsoft Inbox joins the unified Inbox with the same encrypted mailbox cache,
body cache, remote-content and attachment rules as Gmail. Synchronization follows initial listing and delta continuation pages. The initial
cache retains the newest 200 Inbox messages; each later synchronization updates
new or changed messages, read state and messages that left the Inbox, and saves
the newest delta link Graph returns even when nothing changed. Graph reads a
message a delta round names by its ID wherever it is now, so the folder it names
decides whether it left the Inbox or the folder being read. An
interrupted delta round resumes after relaunch. Losing a message from a full cache
admits the next older one, and mail moved in from before the cache's oldest
message lists the Inbox again so no newer message is skipped. Expired delta state restarts synchronization while
saved mail stays visible; repeated expiry offers retry. A long or repeated delta
continuation pauses with its saved progress available for the next retry. Older
mail downloads separately through the
[Historical Metadata Backfill](#historical-metadata-backfill).
The Inbox listing and its delta reads also select `internetMessageHeaders`,
keeping only each message's Mailing List Identity for the
[Unsubscribe banner's count](unsubscribe.md#counting-the-lists-messages).
Only the Inbox listing that completes a delta round saves `lists` on the checkpoint, and delta reads keep it; an
Inbox cached before then counts nothing until its next such listing, such as
after its delta link expires.

Listing, delta and search reads ask Graph for `hasAttachments`. A row shows the
[attachment indicator](gmail-inbox.md#received-attachments) when it is true, without
another request; Graph reports false for a message with only inline attachments. A row
saved before the indicator shows none until Graph lists the message again.

Opening a message reads its decoded HTML or text body, reply headers and paginated
attachment metadata. Only visible, sanitized Content-ID references fetch inline
image bytes through the usual per-image, aggregate transfer and shared display
budgets; hidden or unreferenced images do not download. Missing images or a failed
attachment-metadata read leave body text readable. Incomplete metadata is retried
on a later open, including after relaunch; a refused grant also asks for permission
again. Other attachments download only when asked. Graph's listed size is
approximate, so the downloaded file keeps its decoded byte size. Only file
attachments are listed; attached Outlook items and cloud links are not.

A meeting request or cancellation is an event message, so opening one also reads
the message's MIME (`/me/messages/{id}/$value`) for its calendar part, which the
[invitation card](invitation-responses.md#microsoft) answers. Only a meeting
message whose attachments total at most 4 MiB is read this way, and none while that
total is unknown because the attachment metadata did not load.

The constructed message's MIME metadata uses the same [budgets as Gmail](gmail-inbox.md#reading-messages).
An explicit open over a budget reports the body as failed, including when an
attachment's MIME type or Content-ID exceeds its limit. Metadata is never truncated.
If Graph also refuses the grant, the Inbox asks for authorization again instead.

## Browsing folders

Under its Inbox, each Microsoft mailbox's sidebar section lists **Sent Items**,
**Archive**, **Junk Email** and **Deleted Items**, then the mailbox's own folders by
path, such as **Projects / Launch**
([#1005](https://github.com/unwired-dev/product/issues/1005)). Archive, Junk Email
and Deleted Items appear once their folder roles are known and present, like the
actions that move mail there. Choosing a folder lists its newest messages, using the
same per-window choice, list heading, unread counts and bound as
[Gmail's label views](gmail-inbox.md#gmail-mailboxes): the newest 200 messages per
folder, the eight most recently opened folders, and every folder a window shows. These
folders also feed the [unified mailboxes](gmail-inbox.md#gmail-mailboxes) under
Favorites, where All Mail adds Drafts and Outbox; a mailbox without a known Archive,
Junk Email or Deleted Items folder shows as not included there.

Each folder keeps its own Graph delta link beside the Inbox's, so each
synchronization reads only that folder's changes, and the saved folders, their links
and waiting changes survive relaunch. A folder that loses a message from a full list
admits the next older one; an expired link lists the folder again while its saved
mail stays visible. Below its newest messages a folder shows its
[downloaded history](#historical-metadata-backfill), and says that older mail stays
in Microsoft until all of it is downloaded and shown. A folder Microsoft could not read keeps its saved messages
and shows **… could not be read from Microsoft** in the list and on its sidebar row
until a later synchronization reads it, while the Inbox stays current. A folder
removed in Outlook leaves the sidebar with its saved messages, and a window that
showed it returns to the Inbox. Restoring a window's chosen folder after relaunch
remains with [#1010](https://github.com/unwired-dev/product/issues/1010).

A message in Sent Items, in the folder, a search result or downloaded history, also
keeps `recipients`: the addresses in its To, Cc and Bcc, as
[Gmail's Sent mail does](gmail-inbox.md#behavior). Graph is asked for recipients only
when it reads Sent Items or searches every folder, and those of mail elsewhere are
dropped. The Swift apps also ask for the To and Cc of Inbox mail, which they keep apart as
`addressees` for [Mail Rules](architecture/product/organization.md#mail-rules), but not in downloaded history or queued changes. The list is empty when the message names no address; a Sent Items row without
it was saved before [#3227](https://github.com/unwired-dev/product/issues/3227), or read
from a page of a listing begun before it, so its recipients are unknown and it is not
listed again for them.

The [saved mail of pinned Threads](gmail-inbox.md#saved-mail-of-pinned-threads) is read as for
Gmail, from the saved folders and every folder's history. A Draft is mail of the Drafts folder,
or a message Graph reports as a draft (`isDraft`), which every listing, search and read of a
message a delta round names asks for ([#3556](https://github.com/unwired-dev/product/issues/3556)).
A row saved before then, or listed outside Sent Items from a page link issued before then, carries
no such mark; in Sent Items such a draft is still known by its empty recipients. A saved folder's
row does not count once that folder's history recorded it leaving the folder, which marks the row
when a fold or a new pass writes that record, so neither brings it back; nor when that history last
saw it as a draft, nor once the history drops the folder because the mailbox no longer has it. The
folder shows the row until its own next read replaces or drops it; a moved message counts where it
went. A move Graph confirms is recorded in its destination folder's history, as a draft when
its source folder's history last read one or it left Sent Items addressed to nobody, so an older removal there no longer hides it; a confirmed
flag change, such as Mark as Read, to a message the saved rows of the folder it is in do not hold
is recorded in that folder's history, so its downloaded row shows it. The move
is also recorded as a removal in the history of the folder its saved row was in, and an action
that finds the message gone records its removal in every folder's history, so it no longer counts
there before that folder reads again. A folder that still holds the message from before a move made
elsewhere keeps it until its own next read ([#3568](https://github.com/unwired-dev/product/issues/3568)).

These cases are left as they are ([#3568](https://github.com/unwired-dev/product/issues/3568)):

- **A draft saved before `isDraft` was asked.** When its folder's history holds the draft mark only
  in its segments, a confirmed move records the draft unmarked where it went and its removal where
  it was, so the draft counts until it is read again, and a new pass of the folder's
  history does not hide the cached row until it lists the message again. Either ends when a read
  that asks `isDraft` lists the message again. Only rows saved before #3556, or read from a page
  link issued before it, have no mark, so this passes with them.
- **Two stores sharing one saved mailbox.** A move one store settles changes the folder histories,
  so a historical metadata page the other store holds then is not saved and waits for the next
  synchronization, as Gmail's does through its history. Nothing is lost; the page is read again.
- **Removals in a delta round.** Graph reports `@removed` (reason `deleted`) for a message deleted
  or moved out of the folder, and documents this as tracked for the whole folder, not per message.
  The synthetic Graph reports it for every changed message outside the folder, which covers more.
  A folder history's removal never counts as proof that the message was in that folder: it only
  leaves out that folder's own rows of the message, so the extra removals change nothing.
- **Message IDs across moves.** Every Graph request sends `Prefer: IdType="ImmutableId"`
  (`MicrosoftMail.swift`, checked by `MicrosoftMailTests`), so a message keeps its ID when it
  moves within the mailbox, as the folder histories assume.

The [latest Sent message to an address](gmail-inbox.md#latest-sent-message-to-an-address) is
answered as for Gmail, from the saved folders and the Sent Items history, its segments and waiting
changes. Other folders' history is not read. Beside `recipients` a row keeps
`sentAt`, Graph's `sentDateTime` or, where Graph names none, its `receivedDateTime`. Messages are
ordered and dated here by it, since receipt can order them otherwise. A row that names recipients
but was saved before [#3234](https://github.com/unwired-dev/product/issues/3234) has none: it is
dated by its receipt, unless another saved row of the message knows more. A draft moved to Sent
Items keeps no recipients, so it never matches, except one saved only before #3234, which did not
tell drafts apart. Received mail moved there counts as Sent mail, as no sign in Graph that tells
it apart has been confirmed. A message moved out of Sent Items elsewhere counts until every saved
row of it is read again: the saved folder's and the history's, which are read one after the other.
One moved here stops counting once Graph confirms the move.

## Historical Metadata Backfill

Once a synchronization has made the Inbox current, the device downloads the
metadata of every message in the Inbox, Sent Items, Archive and the mailbox's own
folders in the background, a folder at a time, newest first, 50 messages per page
([#1519](https://github.com/unwired-dev/product/issues/1519), part of
[#1009](https://github.com/unwired-dev/product/issues/1009)). Junk Email, Deleted
Items, Drafts and Outbox stay out, as Gmail's Spam and Trash do. It shares
[Gmail's](gmail-inbox.md#historical-metadata-backfill) background lane, so it yields
to body loads and to every synchronization and never blocks using the Inbox. Each
saved page survives relaunch and interrupted requests. Resuming continues from
the last saved page; messages sharing a receipt time remain unique across pages,
including when mail moves or is deleted during the download. Downloaded metadata
uses encrypted device-local storage independently of opened-folder caches, whose
bounds never evict downloaded history.

When Move to lists only part of the mailbox's folders, each backfill run first
walks every folder list page, nested folders included, saving its place after
each page. A folder Graph lists again, a continuation leaving its folder list or
naming a page the walk already read or queued, a folder past the first 10,000,
or lists left after 20,000 pages end the walk cut short. Until a walk completes without being cut
short, including on later runs, the progress names no total and is not
complete, and no folder leaves the history before the current run's walk
completes. Each walk step adds the folders found so far to the download as
pending, so the progress never shows complete before they are downloaded.

Changes made while the download runs are retained. Each synchronization keeps
new, moved, deleted and read mail current in the downloaded history: a message
moved to another folder leaves the first folder's history and joins the second's.
When Graph expires a folder's delta state, that folder downloads again while its
earlier history stays counted, and replaces it once the new pass completes. A
folder removed in Outlook leaves the history.

The Inbox state reports the progress per mailbox, like Gmail's: downloaded messages,
the total from each folder's item count, and whether every folder's download
and final reconciliation are complete.
As soon as a new folder appears in Move to, the download shows as incomplete
and omits the total until every folder's count is known. If a count request
fails, the folder stays pending and previously downloaded mail remains available.
The [Sync Status Capsule](gmail-inbox.md#sync-status-capsule) includes the pass, with
each connection's history status on Mac and in the capsule's details on iPhone and
iPad. A failed read, including Graph throttling, pauses the pass until the next
synchronization, and the state marks it paused. A refused grant asks for
authorization again; the pass keeps its place.

Each folder shows its own downloaded history below its newest 200 messages, as
[Gmail's views show All Mail's](gmail-inbox.md#historical-metadata-backfill):
scrolling past them reveals the next downloaded page, and typing a query reveals
all of it, so [saved search](gmail-inbox.md#searching-saved-mail) covers every
message of the folder this device holds, offline too, without asking Microsoft
([#3949](https://github.com/unwired-dev/product/issues/3949)). Each message the folder's
own round reads is recorded in its history, so search shows the folder as that round found
it while the history has yet to read the change. A listing of the folder records the messages
it found that the history last saw leave, and those below the newest it saves, which only the
history can show. A saved message the history saw leave first is left out of search until the
folder's own round drops it from the list, which shows it until then. Only search results leave
it out: the folder's list and unread count in another window stay as they were while one window
searches ([#3958](https://github.com/unwired-dev/product/issues/3958)).
A folder never opened on this device shows none of its history until it is listed. A folder says
that older mail stays in Microsoft until its download is complete and revealed.
Junk Email and Deleted Items show only their newest 200.
A body opened from a folder's downloaded history is kept as Gmail keeps one opened from All
Mail's, under the same body budget, until the message leaves that folder's history, so it
reopens offline and [saved search](gmail-inbox.md#searching-saved-mail) matches it
([#3961](https://github.com/unwired-dev/product/issues/3961)).

The [organizing actions](#organizing-and-searching) apply in every folder: Delete,
Move to Spam and Move to take a message out of the folder it is listed in, and
Archive stays an Inbox action. In Deleted Items and Junk Email, **Move to Inbox**
replaces Delete and Move to Spam, and restores the message to the Inbox; the reader
names it **Not Spam** in Junk Email. On the Mac, the reader's **More** menu lists Move to Spam and
Not Spam instead of a toolbar button. On every host, **Undo** of Not Spam moves the message back to Junk Email.

## Organizing and searching

Microsoft mail offers the organizing actions Outlook has, in the reader and as
Inbox row actions: **Mark as Read** or **Mark as Unread**, **Archive**, **Delete**
(to Deleted Items), **Move to Spam** (to Junk Email), and **Move to** one of the
mailbox's own folders under **Folders**, nested ones included. Each folder shows its
path, such as **Inbox / Projects**, so folders with equal names stay apart. A mailbox
lists up to 250 folders, stopping at each folder's first provider page and
leaving out a folder listed again, and says when some folders were left out,
counting a folder listed again as one. **Undo** moves a message back to
the Inbox, or to Junk Email after **Not Spam**. Opening an unread message, as its Mail Profile's **Mark as Read** setting says, sets its `isRead`, as
[Organizing mail](gmail-inbox.md#organizing-mail) describes for every provider. A Microsoft message lives in one folder, so Gmail's labels and star are
not offered for it. The row and reader [context menus](gmail-inbox.md#organizing-mail)
offer their supported actions in the documented order; Archive is row-only and Move to Spam remains outside those menus. Archive, Trash and Spam actions are offered only after their
folder roles are known and present in the mailbox.

Each change shows at once, is saved on this device and is sent to Microsoft in
order, exactly as for [Gmail](gmail-inbox.md):

- a change waits until the current Trusted Device can be verified, even when
  saved mail remains readable;
- a change Microsoft could not receive, or that it throttles or answers with a
  server error, waits and is sent again, including after relaunch;
- a change whose reply was lost is checked against where Microsoft has the message
  before it is sent again, so it is applied once;
- a message deleted in Outlook, or a folder removed there, refuses the change, and
  the Inbox shows the message as Microsoft has it;
- each change goes only to the connection that showed the message.

Mail-core also keeps each Microsoft message's Outlook categories, which Outlook
stores on the message apart from its folder
([#3019](https://github.com/unwired-dev/product/issues/3019), part of
[#1684](https://github.com/unwired-dev/product/issues/1684)). Listing, delta rounds,
search and organizing read them back, and a category change uses the same queue
as the changes above. Assigning or removing a category first reads the message's
categories as Microsoft has them now, then writes them back with only that
category added or removed. So a category another Outlook client changed before
that read stays as that client left it; a change made between the read and the
write can be overwritten. A change whose list Outlook could not store, such as
one with a name over 255 characters, is refused and the categories stay as
Microsoft has them. The write uses the existing `Mail.ReadWrite` grant.
The message list shows a message's categories before its preview, joined by
" · " and followed by " — " ("Travel · Planning — The offsite is confirmed"), or
the names alone when the preview is empty. VoiceOver reads them after the
sender and subject ("Categories: Travel, Planning"), also when the Mac's
Preview lines setting is None, which hides the preview line and the categories
with it ([#3608](https://github.com/unwired-dev/product/issues/3608)). The approved
Categories panel and the category list in Settings are later #1684 slices.

Mail-core also reads the mailbox's category list, Outlook's master list of names
and colours ([#3091](https://github.com/unwired-dev/product/issues/3091)). The
open Inbox's `outlookCategories()` asks Graph for `/me/outlook/masterCategories`,
the only Outlook resource native code lets a Graph read reach, and decodes each
category's name and colour preset (`none`, or `preset0` to `preset24`, which each
Outlook client maps to a colour of its own) in any letter case Graph uses. Nothing
is cached. The read needs the same settings grant as [Out of Office](#out-of-office)
and fails as that read does: a 403 answers unavailable with the reason
`permission` and leaves the Inbox as it is. Gmail and IMAP mailboxes have no
category list.

The open Inbox's `changeOutlookCategory()` changes that list
([#3292](https://github.com/unwired-dev/product/issues/3292)): it creates a
category with a name and colour preset, gives one a new colour preset, or deletes
one, each named by the ID the read answers. Graph can't rename a category, so
nothing does. Each change waits for the one before it, nothing is read first, and
the answer is the category as Microsoft stored it, or its deletion. Deleting a
category writes only the list, not any message's categories. A change needs
`MailboxSettings.ReadWrite`: a 403 answers unavailable with the reason
`permission` and leaves the Inbox as it is. A change Microsoft refuses, or one
for a category that's gone, answers unavailable. A change waiting when the
Inbox closes isn't sent.

Online search covers every folder of each Microsoft mailbox beside Gmail's.
Graph receives the query as [KQL](https://learn.microsoft.com/graph/search-query-parameter#using-search-on-message-collections),
with the [saved search's fields](gmail-inbox.md#searching-saved-mail) written as the
property restrictions it searches by: `has:attachment` as `hasAttachments:true`, and
`after:2026-10-01` or `before:2026/10/01` as `received>=2026-10-01` or `received<2026-10-01`,
the day as Microsoft reads it; both together are grouped with `AND`, since KQL joins restrictions on one
property with `OR`. `from:` is KQL's own and is sent as typed, as is any other
word, unknown field or date that does not exist, and a query holding a quoted phrase goes
whole as typed
([#3839](https://github.com/unwired-dev/product/issues/3839)).
Microsoft orders its results by sent time and returns up to 1,000 matches; the
Inbox lists all returned results newest first. A result offers the organizing
actions of its folder, and leaves the open search once a change made here moves it
out of that folder ([#3683](https://github.com/unwired-dev/product/issues/3683)).

## Out of Office

[#3050](https://github.com/unwired-dev/product/issues/3050), the first slice of
[#1698](https://github.com/unwired-dev/product/issues/1698), reads a Microsoft
mailbox's automatic replies, Outlook's name for Out of Office, and
[#3124](https://github.com/unwired-dev/product/issues/3124) saves a change to them. No screen
shows them yet.

- **Grant.** The read needs delegated `MailboxSettings.Read` or `MailboxSettings.ReadWrite`,
  and the save `MailboxSettings.ReadWrite`; the sign-in asks for neither. The owner decided on 26 November 2026 that Microsoft is asked for it only
  when the person opens the feature, and for `MailboxSettings.ReadWrite` only on an
  explicit edit. A refresh keeps a settings scope that the connection was granted.
- **Asking for it.** The registration store's
  `authorizeMailboxSettings(connection, access)`
  ([#3594](https://github.com/unwired-dev/product/issues/3594)) runs a saved Microsoft
  connection's sign-in again, with its address as the hint, asking for the mail scopes
  plus `MailboxSettings.Read` (`read`) or `MailboxSettings.ReadWrite` (`write`). It
  renews the verified grant on that connection in place, as a refresh does, in one
  native operation, and resolves true only when the grant holds the asked access; the
  open Inbox's next category or automatic-replies request uses it. It neither renews
  the Product Sign-In nor runs Product Sync. An IMAP or removed connection, or a removed
  device, asks nothing, and a Gmail connection asks
  [Google](gmail-inbox.md#out-of-office) instead. A cancelled, declined or failed request, a grant
  without that scope or without reading mail, or another account resolves false and
  changes nothing: the connection keeps its grant and address, mail stays available
  and no failure shows. The first sign-in and authorizing a connection again still ask
  for no settings scope. No screen calls it yet.
- **Read.** The open Inbox's `outOfOffice()` asks Graph for
  `/me/mailboxSettings/automaticRepliesSetting`, the only mailbox setting native code
  lets a Graph read reach. The answer is decoded as Graph stores it: the status
  (`disabled`, `alwaysEnabled` or `scheduled`), the external audience, the internal and
  external messages, and the scheduled start and end, each with the time zone Graph
  names, in any letter case Graph uses. A field Graph leaves out stays out. Nothing is cached.
- **Failures.** Before the Inbox opens it reads nothing. A malformed answer or a provider
  failure answers unavailable, as a [search](#organizing-and-searching) does. A 403 answers unavailable
  with the reason `permission` and leaves the Inbox as it is, because mail still works
  without the settings grant; any other refused token asks for Microsoft again, as every
  read does. An answer for an Inbox that closed meanwhile is dropped.
- **Save.** `saveOutOfOffice({ automaticReplies })` sends only the fields the change names,
  as the `automaticRepliesSetting` of one `PATCH /me/mailboxSettings`, and Graph keeps the
  others ([Update mailboxSettings](https://learn.microsoft.com/en-us/graph/api/user-update-mailboxsettings?view=graph-rest-1.0)).
  Native code builds that body, so only the six fields the read decodes cross and no other
  mailbox setting can be written. Graph's answer, decoded as the read is, is the saved state.
  Nothing is cached. Saves run one at a time. A save still waiting when the Inbox closes sends
  nothing; one already handed to native code is sent, as the person asked, and its answer is
  dropped. Native code still refuses it for a connection that was removed or verified again.
- **Save failures.** A 403 answers `permission`. The usual cause is a grant without `MailboxSettings.ReadWrite`, but a conditional-access policy can refuse the save too.
  The Inbox stays as it is and nothing asks for Microsoft again. Graph refusing the values
  (400), as for an end before the start, answers `failed`; other failures answer as the read's
  do. A Gmail mailbox saves no automatic replies, and a Microsoft one no Gmail change.

## Sending

The composer offers Microsoft mailboxes as senders beside Gmail mailboxes and
[IMAP connections with SMTP](imap-mailboxes.md#sending). A Draft from a Microsoft
mailbox goes through the same [Outbox](outbox.md): the **Undo Send Window**, the
content-free claim through Convex and the recorded handoff come first, and only then
is the exact message, with its files and inline images, handed to Microsoft.
Only definite non-delivery is retried. Replies carry their `In-Reply-To` and `References`
headers, which Outlook threads by; Bcc recipients receive the message without
appearing in what others receive. The message is sent from the mailbox's own
address, and its Message-ID names that address's domain.

Microsoft accepting a message is not the same as its copy appearing in **Sent
Items**, which Microsoft files afterwards:

- a message Microsoft accepts leaves the Outbox at once;
- a message whose answer was lost, or that Microsoft answered with a server error,
  is **Delivery unknown** and is never sent again automatically. The app looks in
  Sent Items for exactly one copy with the message's own Message-ID when the outcome
  becomes unknown, when the app starts or becomes active and on **Check Again**. A
  copy that is not there yet leaves it unknown; a later check confirms it;
- a message Microsoft could not receive waits and is sent again, and one it
  throttles waits with **Microsoft asked to wait before sending more**;
- a refused grant, a message Microsoft finds too large, or another refusal is
  **Not sent** with **Edit**. Neither the message's mailbox nor this device as its
  Delivery Owner changes.

Graph accepts a message in one request of at most 4 MB, so `sendMail` takes
messages of up to 3 MB, files included. A larger message, up to 150 MB, is sent as
an Outlook draft instead
([#917](https://github.com/unwired-dev/product/issues/917)):

- after the claim, and before the recorded handoff, this device saves the message
  without its files in the mailbox's **Drafts** folder, then attaches each file.
  A file under 3 MB is attached in one request; a larger one goes through an
  attachment upload session in ranges. Only Microsoft's pre-authorized upload URL
  receives those ranges; the Graph token never does. File bytes stay in native code.
- nothing is delivered while the draft is prepared, so a refusal or interruption
  leaves the message waiting or **Not sent** as before, and it is never
  **Delivery unknown**. A refused step attempts to delete the new draft. A draft left behind
  when the app stopped carries the message's Message-ID, and the next attempt
  deletes it before saving a new one.
- **Edit** remains available offline. Cleanup of a known-unsent Outlook draft
  remains pending on this device after Edit and relaunch, and retries once the
  same mailbox is authorized and reachable. Cleanup never sends the draft.
  Removing authorization prevents cleanup; purging the account's local data also
  removes its pending cleanup intent, so an Outlook draft can remain.
- each file range requires current Trusted Device verification. Unavailable
  verification stops the upload, and revocation clears local authorization.
- the handoff is then recorded and the draft is sent once. Its outcome follows the
  rules below: an unknown one is confirmed only from Sent Items by Message-ID, and
  its draft is left alone because Microsoft may be sending it.
- the mailbox's own size limit is Microsoft's to enforce: a message it refuses as
  too large is **Not sent**. Send refuses a message over 150 MB, or one whose text
  alone is over 3 MB, and keeps the Draft open.

Drafts saved from MIME, upload sessions and a refused large message passed against real Graph
on iPhone in the [2026-11-23 run](#protected-outlookcom-runs) and on iPad in the
2026-11-27 run, where Outlook's **Drafts** folder was not checked. The owner waived the
Mac run and the iPad **Drafts** check on 8 December 2026; see
[Certification status](#certification-status).

## Credentials

Microsoft tokens must stay device-local, outside Private Sync, JavaScript and logs.
Other Trusted Devices learn the connection's provider and removal through encrypted
Private Sync, but each device authorizes the mailbox itself. Requests must be
limited to the signed-in person's own mail over authenticated HTTPS; a Microsoft
credential must never reach Gmail or another host. The
[architecture companion](architecture/microsoft-mail.md) records adapter evaluation,
credential custody and synchronization mechanisms.

## Configure the hosts

Register a public-client application in Microsoft Entra ID that accepts personal
Microsoft accounts and work or school accounts. Add the iOS/macOS redirect URI
`msauth.dev.unwired.mail://auth`, which both hosts share through the
`dev.unwired.mail` bundle ID, and the delegated Microsoft Graph permissions
`User.Read`, `Mail.ReadWrite` and `Mail.Send`. To let work or school accounts' folders take
messages moved from another connection, also add `Mail-Advanced.ReadWrite`, and have each
tenant's administrator grant admin consent for it; without that consent the folders are
simply not offered. Set the application ID when generating each host:

```sh
UNWIRED_MICROSOFT_CLIENT_ID='<application (client) ID>' \
  mise exec -- bun run native:generate
```

The variable is optional: without it the hosts offer no **Microsoft 365 and Outlook**
row (the Mac host no **Add a Microsoft Mailbox**). Mock builds always offer Microsoft mail. TestFlight uploads
read it from the root `.env.local` or the `MICROSOFT_GRAPH_CLIENT_ID` repository secret.

## Deterministic evidence

The [Graph history tests](../packages/mail-core/test/microsoft-history.test.ts)
exercise resumable downloads, expired deltas, concurrent pages, folder changes
and recovery of pending actions. The [unified mailbox](../packages/mail-core/test/unified-mailboxes.test.ts)
and [Thread](../packages/mail-core/test/thread-mail.test.ts) suites check scoped
identity and membership across views. See the [earlier scenario records](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/microsoft-mail.md#deterministic-evidence)
for individual cases and limitations.

The macOS runner `native/private-inbox/integration/history.zsh` repeats the history suite
with the signed native store holding the mailbox document and its history segments.

Sending tests in `packages/mail-core/test/microsoft-send.test.ts` send a threaded
reply with an inline image, an attachment and Bcc once after the Undo Send Window and
parse it with an independent MIME parser. They keep a lost answer unknown through
relaunch until Sent Items holds its copy, never sending it twice. Incomplete pages
and multiple matching copies retain the unknown outcome. They also map refused
grants, refusals, size, throttling, unreachable Microsoft and server errors to the
Outbox's outcomes without changing the connection; a refused grant asks for
Microsoft again. Send refuses a message over Graph's limit that Gmail would accept.
A failed cleanup of a known-unsent Outlook draft is retried by the Outbox's own
wake after its retry delay, without another Send or activation.

The hosted native suite stores a Microsoft connection beside Gmail, publishes its
own Private Sync descriptor, exercises the real token exchange, refresh and Graph
verification adapter with controlled HTTP responses, refuses Graph URLs outside the person's own mail and
Gmail requests with a Microsoft credential, and marks only its descriptor removed.
It also checks the read-state and move requests native code writes, refuses
malformed changes, and keeps a read-only or organize-only grant on refresh. Its send
writes the whole message, base64 encoded, to `sendMail` only with a current device
proof, refuses non-ASCII text, malformed files and a message over Graph's limit before
any request, and reports an interrupted request as unknown.
The `registration-apple` native journey connects the synthetic Microsoft mailbox
first, then adds Gmail. On iPhone it also searches for a folder with no match in
the **Move to…** sheet, checks that the search field and explanation stay above
the software keyboard, dismisses the sheet and reads the message after relaunch.

These are deterministic and mocked checks. See [Certification status](#certification-status)
for the live coverage on packaged hosts and the live checks the owner waived.

## Certification status

On 30 November 2026 the owner accepted the recorded personal Outlook.com evidence for
[#637](https://github.com/unwired-dev/product/issues/637). The protected Release builds
on iPhone and iPad simulators exercised Outlook.com connection, receipt and reading,
organizing and search, sending and replying, and small and large attachments. The
[protected runs](#protected-outlookcom-runs) record each build, result and limitation.

On 8 December 2026 the owner accepted that evidence for public release under
[#855](https://github.com/unwired-dev/product/issues/855) and waived the remaining
checks that need a real Outlook.com account. These live scenarios stay unrun and are
qualification limitations; the deterministic, mocked-provider and native checks
above still cover them where they can:

- The live Mac mail loop, including connect, read, send and reply in
  [#3072](https://github.com/unwired-dev/product/issues/3072), then organizing, search,
  and attachments. Microsoft did not send the verification code during the Mac attempts.
- Token renewal after confirmed expiry on iPhone, iPad and Mac, plus revocation and
  reauthorization on iPad and Mac. The iPhone run observed revocation and reauthorization.
- Live **Delivery unknown** recovery, including whether Graph preserves the submitted
  Message-ID in Sent Items and whether recovery avoids duplicate delivery, and the
  remaining live send, Bcc and reply threading coverage.
- The full **Undo Send** window for an iPad send with a small file and an inline image.
  The [attachment run in #3049](https://github.com/unwired-dev/product/issues/3049)
  did not establish when the message left the Outbox.
- Credential handling for the iPad organize, search and small-attachment runs with
  incomplete screenshot evidence.
- Large-send interruptions and Outlook Drafts cleanup, including the unobserved iPad
  Drafts check
  ([#917](https://github.com/unwired-dev/product/issues/917),
  [#1282](https://github.com/unwired-dev/product/issues/1282)).
  `microsoft-send.test.ts` covers a send interrupted after part of its files were
  attached, interrupted preparation cleanup through offline Edit and relaunch, orphan
  draft cleanup and a lost answer to the final send, and the hosted native suite's
  `largeMicrosoftMessagesBecomeDraftsWithVerifiedFiles` the Outlook draft and upload
  sessions.

Live qualification covers personal accounts. Work/school accounts and tenant policy
have mocked coverage under the [launch scope](product/power-user-launch.md).

## Protected Outlook.com runs

Each record holds only non-secret facts: no addresses, tokens, authorization URLs or
mail content.

See the [protected Outlook.com run records](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/microsoft-mail.md#protected-outlookcom-runs)
for the builds, scopes, results and gaps behind the acceptance above. For any
future approved run, follow the [Simulator credential procedure](imap-mailboxes.md#certification-runs-through-the-app).
