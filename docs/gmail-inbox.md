# Gmail Inbox synchronization

Setup, coding rules, validation and observable requirements remain in this file.
Architecture notes live in the separate [architecture companion](architecture/gmail-inbox.md).

[#604](https://github.com/unwired-dev/product/issues/604) shows a connected
Gmail mailbox's Inbox on iPhone, iPad and Mac, and
[#606](https://github.com/unwired-dev/product/issues/606) adds more
[Gmail mailboxes](#gmail-mailboxes) with a unified Inbox. After
[registration](google-registration.md) connects a mailbox and account setup needs
nothing more from the person, launch opens the Inbox. The **Account** button opens Settings
beside the Inbox, which keeps its Draft, mailbox and selected message. The account page
opens instead while a Recovery Key needs confirming, a device approval is waiting on
either side, the mailbox is not yet saved to private sync, or a sign-out or deletion is
unfinished. **Open Inbox** (**Back to Mail** on iPad) can leave that setup for later, but not an unfinished
sign-out or deletion, which keeps the Inbox closed until it settles. Optional Recovery Key
entry on a Trusted Device that lost its local keys does not hold back available mail:
launch opens the Inbox, and Settings offers the entry under **Account & Devices**.

## Settings

This section owns Settings navigation for all mailbox providers and both editors.
Settings, and a connected Inbox's account page, are grouped as in the design:
**Account & Devices** (the account, Private Sync, the Recovery Key, device approval,
Trusted Devices, sign-in methods, sign-out and deletion), **Email Accounts**
(Mailbox Connections), **Notifications** ([New Mail Notifications](new-mail-notifications.md)),
**Language** and **Privacy & Data** (Remote Content and Mail Assistance). The Mac and iPad show a sidebar of these destinations beside the
selected one, opening on Account & Devices; iPhone lists them and pushes one at a
time, opening directly on Account & Devices while setup waits there. Destinations the design shows for features these clients do not implement
yet, such as Inbox, Rules or Appearance, follow their owning issues.

The Inbox's **Account** button, the Command Palette's Account command and an IMAP
password repair, which opens Email Accounts, all open the same Settings without
leaving an open composer. On the Mac, Settings is one independent window, which
the app menu's **Settings…** (Command-,) also opens; opening it again brings that
window forward on the destination asked for, or where the person left it. Closing
it leaves every Inbox window as it was, and its Command Palette's Inbox brings an
Inbox window forward. On iPhone, Settings pushes onto the native navigation stack;
edge-back and the list of destinations' **Back** return to where it opened, such as
Mailboxes or the kept Inbox or reader. The iPhone composer is a sheet that offers
no way to Settings. Mailboxes offers **Account** in
its header. When Settings opened from Mailboxes (**Account**, **Manage
Mail Profiles** or an IMAP password repair), **Open Inbox** shows the kept Inbox.
Reopening **Account** starts Settings on its list of destinations. iPad
opens its two-column workspace over that same kept content, with the glass **Back to Mail** button
at the top of its sidebar in place of **Open Inbox** to return. Sign-out or locked storage closes Settings. On mobile, pending setup
or a different Product Account closes it too; an open Mac Settings window starts
the replacement account afresh on Account & Devices.

Choosing **Open Inbox** on the account page can leave already-pending setup for
later, but different pending setup that appears afterward, including a renewed
device approval code, opens the account page again. Sign-out, pending removal,
loss of mailbox access or a different Product Account forgets the earlier choice.

## Gmail mailboxes

Each Gmail account the person authorizes is one **Mailbox Connection** of the
Product Account, with its own Gmail credential, verification, encrypted cache,
waiting changes and synchronization. Adding a mailbox never adds a Product Sign-In.

- **Adding.** Settings' **Email Accounts** lists every Mailbox Connection, Gmail,
  [Microsoft](microsoft-mail.md) and [IMAP](imap-mailboxes.md), with its state. The Mac
  offers **Add Another Gmail Mailbox**, **Add an IMAP Mailbox** and, when Microsoft mail
  is configured for this build, **Add a Microsoft Mailbox**. On iPhone and iPad its
  **Add Account…** row opens **Add a Mailbox**: **Gmail**, **iCloud Mail**,
  **Microsoft 365 and Outlook** when Microsoft mail is configured for this build, and
  **Other IMAP Account**, which also covers Fastmail. A new mailbox joins the Default
  Profile. iPhone pushes it as a page whose rows act at once; iPad presents it as a
  centred sheet whose chosen row **Continue** connects, opening an IMAP provider's form
  in Email Accounts. Adding Gmail asks Google for an
  account and explicit Gmail consent. Choosing a Google account that is already
  connected authorizes that connection again instead of adding a second one; the
  Google account, not the address, identifies it. A cancelled or refused addition
  leaves every connection as it was.
- **Unified Inbox.** With more than one mailbox, the Inbox shows **All Inboxes**,
  newest first. Messages received at the same moment keep the order the mailboxes
  were added, then Gmail's message ID, so rows never reorder between updates. Every
  row, and the reader, names its mailbox (`In alex@example.com`), and VoiceOver
  reads it with the row. Choosing a mailbox's Inbox in the Mailboxes sidebar shows
  only that mailbox; **All Inboxes** returns. Each window chooses on its own. A
  removed mailbox's view falls back to **All Inboxes**. A chosen mailbox whose
  provider authorization lapsed stays chosen: its Inbox shows the authorization notice,
  its heading's subtitle shows the same status as the warning beside the mailbox's sidebar
  header, its Inbox row keeps its unread count and action, and
  **New Message** stays unavailable until access is allowed again.
- **Labels and other views.** Under its Inbox, each Gmail mailbox's sidebar section
  lists the mailbox's own labels by name, then **All Mail**, **Spam** and **Trash**
  ([#1004](https://github.com/unwired-dev/product/issues/1004)). Choosing one lists
  that view's newest messages, as Gmail shows them: a label leaves out Spam and Trash,
  an archived message stays in its labels, and All Mail lists every message outside
  Spam and Trash. Each window chooses its view on its own; the list heading names it,
  and a label's row counts the unread mail of its saved view. The device keeps the
  newest 200 messages per view beside the Inbox, keeping the eight most recently
  opened views and protecting views currently shown in windows. With more than eight
  distinct active views, the bound grows to that active count; inactive extras leave
  on the next synchronization after windows close or change views. These views stay
  current by the same Gmail history as the Inbox and are saved across relaunch; a view
  that loses one of 200 messages is listed again. Scrolling past a view's 200 saved
  messages reveals its older mail from the downloaded history described under
  [Historical Metadata Backfill](#historical-metadata-backfill), without asking Gmail.
  Until that history is complete and fully shown, a view says that older mail stays
  in Gmail; Spam and Trash always do, since the history leaves them out. A view Gmail could not read
  keeps its saved messages and shows **… could not be read from Gmail** in the list
  and on its sidebar row until a later synchronization reads it. A label removed in
  Gmail leaves the sidebar with its saved view, and a window that showed it returns
  to the Inbox. Complete history remains with
  [#1007](https://github.com/unwired-dev/product/issues/1007).
- **Unified mailboxes.** Under **Favorites**, after **All Inboxes**, the sidebar offers
  **Sent**, **Archive**, **All Mail**, **Spam** and **Trash** across the window's
  Profile ([#1006](https://github.com/unwired-dev/product/issues/1006)). Each lists the
  matching mailbox of every connection newest first, ties by mailbox order then
  message ID, and each row names its mailbox and offers that connection's own actions.
  Gmail contributes its system labels; its Archive is mail outside Inbox, Sent and
  Drafts. Microsoft contributes its well-known folders and IMAP the folders its
  server marks with a special-use role; All Mail is every message outside Spam and
  Trash, leaving out an IMAP server whose `\All` folder may hold both. A connection
  without the role is never guessed from folder names: the list shows **… isn't
  included** for it, and its folders stay under it in the sidebar.
- **Thread rows.** mail-core's `threadRows` turns any of these newest-first lists
  into one row per Thread ([#3316](https://github.com/unwired-dev/product/issues/3316),
  part of [#846](https://github.com/unwired-dev/product/issues/846)): the listed
  messages of one connection that share a Gmail thread, Microsoft conversation or
  [IMAP Thread](imap-mailboxes.md#synchronization) from Message-ID, In-Reply-To and
  References ([#3326](https://github.com/unwired-dev/product/issues/3326)).
  A row shows its newest listed message, sits where that message sits, counts its
  listed messages and is unread when any of them is. A Thread never spans
  connections, the same subject never groups messages, and a message without a
  Thread identity stays a row of its own. Passing the Profile's `groupByThread`
  preference as the second argument turns grouping off when the person chose
  single messages. Each distinct message in a connection then keeps its own
  place and unread state ([#4147](https://github.com/unwired-dev/product/issues/4147)).
  The host lists and Settings do not use this yet.
- **Separate states.** Each mailbox reports its own **Checking Gmail…**, **Gmail
  could not be reached** and storage notices, waiting changes, **Undo**, and
  **Try Again** or **Discard Change**, prefixed with its address when there are
  several. The [Sync Status Capsule](#sync-status-capsule) reports unreachable
  mailboxes together instead of a notice for each. **Allow Gmail Access** authorizes only that mailbox, with the same Google
  account. When a verification finds one mailbox's grant refused, that mailbox shows
  **Gmail needs your permission again** and **Allow Gmail Access for** its address,
  and its saved mail stays closed, while every other mailbox stays open and usable.
  Each verification checks a refused mailbox again. Only when every mailbox needs
  authorization again does the account page open with **Connect your mail**.
- **Removing.** **Remove** asks first and explains that the mailbox's Gmail access
  and the mail saved for it, including changes still waiting for Gmail, leave this
  device and the person's other devices, while mail stays in Gmail. Removal is
  **Remove Mailbox Connection Everywhere**: it invalidates the mailbox's running work,
  clears its credential, deletes its cache and bodies, and marks its
  [synchronized descriptor](private-product-sync.md#keys-and-envelopes) removed.
  Other devices purge that mailbox on their next synchronization. Nothing is sent to
  Gmail. Failed local cleanup and unfinished private-sync removal stay visible as
  mailbox changes waiting to finish, and retry without reopening the removed mailbox.

Gmail message IDs are unique only within a mailbox, so the Inbox addresses a
message by its mailbox and ID. Only one recent-body prefetch lane runs per mailbox;
all mailboxes share the [four concurrent body loads](#recent-body-prefetch), and
prefetch in any mailbox yields to an explicit open in any other.

## Searching saved mail

[#608](https://github.com/unwired-dev/product/issues/608) searches the Inbox mail
saved on this device. The field in the floating bar, **Search senders and subjects** (on iPhone, the system
toolbar's integrated search field, [#1534](https://github.com/unwired-dev/product/issues/1534)),
matches the **Durable Message Metadata** already in each mailbox's encrypted cache:
the sender's name and address and the subject. Every word of the query must appear
in one of them, ignoring case and accents, so `cafe oliver` finds Oliver's
`Café on Saturday`. Six fields, typed as Gmail reads them, narrow the results by that metadata
instead ([#3819](https://github.com/unwired-dev/product/issues/3819)): `from:anna` keeps mail whose
sender's name or address holds `anna`, `has:attachment` mail the row's attachment sign marks (Microsoft's `hasAttachments`, or
a top-level `multipart/mixed` for Gmail and IMAP),
and `after:2026-10-01` or `before:2026/10/01` mail received on or after that day, or before it, in
the device's time zone. `subject:invoice` keeps mail whose subject holds `invoice`, and `is:unread`
unread mail ([#3836](https://github.com/unwired-dev/product/issues/3836)). The other words then match as above, and a query of fields alone lists all
the mail they select. Any other field or `is:` state, or a date that does not exist, stays a word, so it never
widens the results; the remaining fields of
[#1700](https://github.com/unwired-dev/product/issues/1700) are not read yet. A listed message also matches when its body saved in the
[Bounded Encrypted Body Cache](private-inbox-storage.md#message-body-cache) holds every other word and the fields select it, as
the reader shows that body ([#3649](https://github.com/unwired-dev/product/issues/3649)); a
message without a saved body, or with only a prefetch exclusion marker, matches by its metadata
alone. The bodies' text is read from the cache when a query is typed and kept in memory only while
that Inbox is open, so no plaintext body index is written ([ADR 0006](adr/0006-local-metadata-search-provider-full-text-search.md)).
A body that cannot be read leaves the metadata matches shown, and No Results waits for the saved
bodies' answer and for the downloaded history. Matching saved mail asks Gmail nothing and needs no network, so it also works
in a [Saved Gmail Inbox](#mailbox-sync-status) during an outage; no search index
leaves the device or reaches Convex. It covers every message of the searched views
that this device holds: the newest 200 each view saves and all of its
[downloaded history](#historical-metadata-backfill), which typing a query reveals
in the list as scrolling to its end would, without asking Gmail
([#3787](https://github.com/unwired-dev/product/issues/3787)); a Microsoft folder reveals
[its own](microsoft-mail.md#historical-metadata-backfill) in the same way
([#3949](https://github.com/unwired-dev/product/issues/3949)), and an IMAP folder's search lists
[its own](imap-mailboxes.md#historical-metadata-backfill), though scrolling does not reveal it
([#3977](https://github.com/unwired-dev/product/issues/3977)). While the backfill is paused or
being replaced, search also covers the mail this device saved that the list cannot show yet:
mail synchronization returned to the view that is older than the history read so far, which
stays saved until the backfill reaches its date, and the pages a pass after an expired history
ID has saved. Only the search results show them: other
windows' lists and the unread counts leave them out, and once the query is cleared the list again ends where its downloaded mail stops, so its
**Downloading older mail…** month stays true
([#3791](https://github.com/unwired-dev/product/issues/3791)). Other mail is reached by
[searching Gmail online](#searching-gmail-online), which follows once typing pauses.

- **Search mode.** On iPhone and iPad, focusing the field opens search: the Inbox's
  heading and rows give way to an empty list until a query is typed, and **Close Search**
  beside the field replaces Filter and New Message, which return with the Inbox when
  Close clears the query. On iPhone the system's close button takes that place and
  the navigation bar hides while search is open. Editing or clearing the query keeps search open, so the list
  never flashes back to the Inbox. When the Inbox is [filtered](#filtering-the-inbox),
  iPhone's toolbar shows a Search button that opens the field.
- **The bar.** On iPhone, Filter, the field and New Message sit in the system
  toolbar instead. On iPad in a compact-width window, the floating bar spans the
  bottom of the list. In a regular-width iPad window it floats across the bottom of
  the whole window instead: the field is 400pt wide and centered, Filter or what the
  Inbox is filtered by leads it, and New Message or Close Search sits at the
  trailing edge. While the sidebar shows beside the list, what the Inbox is filtered
  by and the field center together instead, and the summary truncates rather than
  reach left of the list's content
  ([#2086](https://github.com/unwired-dev/product/issues/2086)). The reader's content
  leaves room beneath it.
- **Scope.** Search follows the [chosen view](#gmail-mailboxes): **All Inboxes**
  searches every mailbox, newest first in the unified order, and a mailbox's address
  searches only its own mail. A removed mailbox's mail leaves the results at once,
  as it leaves the Inbox. On iPhone and iPad, in a view narrower than every Inbox of the Profile (one
  mailbox, or one of its folders), search shows **All Mailboxes** and **Current
  Mailbox** at the top. Current Mailbox is chosen when search opens; All Mailboxes
  searches, and asks the mail servers about, every Inbox of the Profile.
- **Results.** On iPhone and iPad, results are listed in that order under **Top Results**, whose spoken
  label also gives the number of saved and online results and where they were found.
  On iPad the first saved result sits directly under that heading and the others keep their day dividers
  beneath it ([#2372](https://github.com/unwired-dev/product/issues/2372)); iPhone lists them without dividers.
  The words of the query are bold in each result's sender and subject, against
  regular text even in unread results, which retain their unread dot.
  On Mac, the Search heading's
  subtitle reports the result count, with Syncing and Offline taking precedence,
  and rows keep their ordinary sender and subject styling. Each result is an ordinary Inbox row that opens in the reader. While
  searching, each row also says whether its body is **Saved on this device**, so it
  opens without the server, or **Downloads from the mail server when opened**. Messages that recent-body
  prefetch leaves for on-demand download count as not saved. The answer is checked when the results
  change, when a result is opened or the reader closes, and whenever this device saves or
  prunes a body while the results are shown, such as recent-body prefetch finishing. When neither saved mail nor
  an answer from the mail servers matches, the list shows **No Results** with a magnifying glass, and VoiceOver hears
  **No Results** once as it appears. On iPhone it stands centred, its magnifying glass on an icon tile, above the
  line **No mail saved on this device matches “…”** ([#2435](https://github.com/unwired-dev/product/issues/2435)).
  On iPad and Mac, at the top of the list, the line reads
  **No saved mail in [scope] matches “…”. Check the spelling or search for fewer words.**, naming the folder, the
  mailbox, or **All Inboxes** for several. On Mac the subtitle also reads **No results · [scope]**: the folder
  searched in one mailbox, or else the mailbox, or **All Mailboxes** for several, which the mail
  servers search
  ([#2346](https://github.com/unwired-dev/product/issues/2346)). A mail server search that fails, leaves
  IMAP folders out or has another page replaces No Results with its failure and **Try Again**, its
  note or **More from Mail Servers**, and on Mac the subtitle then names only the scope, or adds **Offline**
  when a mail server could not be reached. The Inbox, a folder or a Unified Mailbox shows No
  Results only once each of its mailboxes has opened and its first listing has arrived (for an Inbox, once its first synchronization has completed or its cache lists mail), and not while it has listed nothing
  because that first listing failed.
- **Responsiveness.** Typing never waits for the list. Each saved-body answer belongs
  to the query, view and mailboxes it was asked for; a slower answer for an earlier
  search is discarded rather than shown.

### Saved Searches

A **Saved Search** keeps a name, the query as typed and the view it searches, for one
Mail Profile; the All Inboxes view searches every mailbox of the Profile. The shared
host's `savedSearches` store (mail-core's `createHost`) lists a Profile's Saved Searches, adds
one or replaces the one with its id, renames one it still holds and removes one. It
refuses a blank name or query, a view field it does not know and another Profile's id,
and a stored one naming such a field lists nothing rather than All Inboxes. Saving works offline and
without a verified Product Sign-In session. They are kept encrypted on this device
([#3865](https://github.com/unwired-dev/product/issues/3865); see
[Private Inbox storage](private-inbox-storage.md)) and synchronize with the account's other
Trusted Devices through [Private Sync](private-product-sync.md)
([#3884](https://github.com/unwired-dev/product/issues/3884)): `synchronize` runs when the
Inbox opens, returns to the foreground or leaves it, and each change, a rename included,
publishes at once when it can. On Mac, each window's Saved Searches section reads them again once
the pass it starts on opening or on returning to the app ends. Each listed Saved Search says whether it has a change Private Sync does not hold yet. A
Saved Search changed on two devices keeps the first one written under its id and this
device's edit as a conflict copy; a removal yields to an edit made elsewhere, and removing a
Saved Search as a window showed it removes nothing once another device's version has replaced it.

On Mac ([#3875](https://github.com/unwired-dev/product/issues/3875)), a search's results
start with **Top Hits** and **Save Search…**, which asks for a name in a sheet and saves the
query with the view searched. The sidebar lists the Profile's Saved Searches in a
**Saved Searches** section after the Mailbox Connections, in every window of the Profile.
Choosing one shows its view searched for its query, titled with its name and counting its
results, with the search field hidden and no other sidebar row selected; Search reveals the
field again with the query, and choosing another view ends the search. Its context menu
offers **Rename…**, which asks with the name filled in, and **Delete Search**. A save, rename
or deletion that storage refuses says so in a sheet.

On iPhone and iPad ([#3907](https://github.com/unwired-dev/product/issues/3907)), Mailboxes
lists the Profile's Saved Searches the same way, under a **Saved Searches** header after the
Mailbox Connections, each with a magnifying glass; the section is absent while the Profile has
none and during Edit. Choosing one shows its view searched for its query and selects its row
alone. On iPhone the results are headed with its name and "Saved search · N results", and the
search field shows its name with the keyboard down; editing the field starts from the query, and
focusing it alone keeps the Saved Search. Beside iPad's shown sidebar the results show without a
heading or the floating bar, as the approved frames draw them; Search Mail or Command-F shows the
field with the query and the heading, which also show while the sidebar is hidden. An open
search, a Saved Search's included, keeps Search Mail while its mail is still being checked. Other
text in the field, closing search or choosing a view makes it an ordinary search again. Its context menu offers **Rename…**, which asks in the system text
prompt with the name filled in, and **Delete Search**; a blank name or a refused write changes
nothing and says so in an alert. Save Search… on iPhone and iPad, Edit Search… and copying a
Saved Search's link are later
[#847](https://github.com/unwired-dev/product/issues/847) slices.

## Filtering the Inbox

[#974](https://github.com/unwired-dev/product/issues/974) adds **Filter** at the
leading edge of the floating bar on iPhone and iPad. Filtering starts off at each
launch. Turning it on keeps unread mail; the bar then shows **Filtered by** with the
filter's one criterion, or how many apply. On iPhone the field gives way to a
**Search** button beside New Message; a regular-width iPad window keeps its field.
Pressing the summary opens **Filters**: the system sheet (`BottomSheet` from
`@expo/ui`) on iPhone and in a compact-width iPad window, and in a regular-width iPad
window a 420pt system popover (`Popover` from `@expo/ui`) on the Filter control, its
leading edge on the control's while the sidebar shows, as tall as its rows
([#3132](https://github.com/unwired-dev/product/issues/3132)). iOS presents, places and
dismisses both. Swipe down to dismiss the sheet, and tap outside or press Escape on a
hardware keyboard to dismiss the popover. The popover stays on the control while the
window changes size; narrowing the window to compact width closes it without applying.
Both keep the edited choices until they close:

- **Include Mail From**, in **All Inboxes** with more than one mailbox: each
  mailbox, checked while its mail is listed. Other views list their own mailbox only.
- **Include:** **Unread**.
- **Only Mail from Today:** mail that arrived on the list's current day in the
  device's time zone, the day its **Today** divider names.

Filters edits a copy; the checkmark (**Apply Filters**) applies it, and leaving it
discards it. Every chosen criterion narrows the list. Applying a filter that
leaves nothing out turns filtering off, and turning it on again then starts from Unread.
Filters apply to the Inbox list only: search, Drafts and the Outbox are not filtered,
and the subtitle's unread count still counts the whole view. When the filter hides
every message, the list says so. The listed metadata cannot yet answer the
recording's other filters — flagged mail outside Gmail, To or Cc addressed to you,
attachments and VIP senders — so they are not offered.

## Searching Gmail online

[#609](https://github.com/unwired-dev/product/issues/609) adds Gmail's own full-text
search below the saved results, without a second step
([#3432](https://github.com/unwired-dev/product/issues/3432), ADR 0077 decision 9). Each
keystroke asks Gmail nothing; once half a second passes after the last keystroke, even a space,
the query is sent to Gmail unchanged, with Gmail's search semantics
and operators, for each Gmail mailbox in the [chosen view](#gmail-mailboxes): one
mailbox, or every mailbox under **All Inboxes**. From the first keystroke until the
mail servers answer, the search reads as Searching, so No Results never shows before
their answer. Closing search before the pause asks nothing. On iPhone and iPad **More from Mail
Servers** and **Try Again** are system buttons
([#3169](https://github.com/unwired-dev/product/issues/3169)). The API search excludes spam and trash, including the bodies and mail that left the Inbox.

- **Results.** They appear under **From mail servers**, after the saved results, which stay
  as they were. Each mailbox returns 20 results per page, newest first across
  mailboxes, and **More from Mail Servers** asks every mailbox with another page for it.
  When a complete search finds no matches below saved results, the list shows **Mail servers
  found no mail matching “…”**; when no saved mail matches either, **No Results** alone says so,
  as the frames draw it. On iPhone and iPad the heading appears only above mail server rows, a mailbox it could
  not search or a note about IMAP folders it left out.
  While the mail servers are searched, iPhone and iPad show an activity indicator above
  **Searching [scope]…**: iPhone names the shown scope, such as **Searching All Inboxes…**, and iPad
  the mailbox searched, or **All Mailboxes** for several
  ([#2435](https://github.com/unwired-dev/product/issues/2435)). On Mac five skeleton rows hold their
  answer's place and the subtitle reads **Searching [mailbox]…**, or **Searching All Mailboxes…** for
  several mailboxes, unless Syncing or Offline takes precedence.
  The same request also searches [Microsoft](microsoft-mail.md#organizing-and-searching), which
  receives the saved search's fields in its own syntax, and [IMAP](imap-mailboxes.md#online-search)
  mailboxes in the view, so its copy names no provider.
- **Reading.** A result opens in the reader, read from Gmail with the mailbox's own
  access. A result outside every cached view keeps its metadata and body in memory
  while that mailbox's Inbox is open, without writing them to the encrypted cache.
  A result also listed in a cached view opens and caches as that listed message.
  Each result's row and reader offer **Pin** and the organizing actions of the place
  the result is in, whatever view the search started from: the Inbox's for mail in the
  Inbox, Restore for mail in Spam or Trash, All Mail's for other Gmail mail (no Archive), and its
  folder's for Microsoft and IMAP mail. Opening a result follows the Mail Profile's **Mark as Read**
  setting, as opening listed mail does. A change shows at once and is saved and sent like any organizing change; the
  row then shows what the mail server confirmed, and a result the change takes out of the
  place it was found in, such as one deleted or reported as spam, leaves the open search
  ([#3683](https://github.com/unwired-dev/product/issues/3683)).
- **Failures.** Each mailbox that Gmail could not search says why, naming the mailbox
  when the view holds several, while the other mailboxes' results and the saved
  results stay: no connection, a refused grant, which also offers **Allow Gmail
  access** as a reader would, or another failure. **Try Again** asks every
  mailbox afresh; a failed next page keeps its place, so **More from Mail Servers** retries it.
  A mailbox whose first page failed has no next page, so its failure stays through
  **More from Mail Servers** until **Try Again** or a new search asks it again.
- **Stale requests.** An answer belongs to the query and the mailboxes' Inboxes it
  was asked of. Changing the query or view, a removed or changed mailbox, or another
  Product Account leaves it unshown and asks Gmail again after the pause, and a reply for an
  Inbox that closed or locked meanwhile is dropped. Locking a mailbox also discards
  the view's earlier online rows. A slower reply for an earlier request never
  replaces a later one. The request itself runs to completion; only its answer is
  discarded.
- **Deleted mail.** Once Gmail confirms a result deleted, through the mailbox's
  history or the check after its history expired, the open search stops listing it
  without another search, as it does for an
  [IMAP](imap-mailboxes.md#online-search) result a change made here finds gone; the other
  results keep their order and **More from Mail Servers** its page
  ([#2451](https://github.com/unwired-dev/product/issues/2451)).

Native code passes the query as one percent-encoded `q` value, encoding `+` as well,
so `from:a+b@example.com` keeps its plus sign.

## Out of Office

[#3039](https://github.com/unwired-dev/product/issues/3039), the first slice of
[#1697](https://github.com/unwired-dev/product/issues/1697), reads a Gmail mailbox's vacation
responder, Gmail's name for Out of Office, and
[#3092](https://github.com/unwired-dev/product/issues/3092) saves a change to it. No screen
shows it yet.

- **Grant.** The read uses the mailbox's existing `gmail.modify` grant, as the owner decided on
  26 November 2026. The save needs `gmail.settings.basic` as well, which Google is asked for
  only when the person chooses to edit Out of Office. No other sign-in asks for it, and a
  refresh keeps it once granted.
- **Asking for it.** The registration store's `authorizeMailboxSettings(connection, 'write')`
  ([#3917](https://github.com/unwired-dev/product/issues/3917)), the entry point Microsoft's
  [settings grant](microsoft-mail.md#out-of-office) uses, runs a saved Gmail connection's Google
  authorization again with its account as the hint, asking for `gmail.modify` and
  `gmail.settings.basic`. When Google grants both for the same account, native code renews the
  connection's grant in place, as a refresh does, and the request resolves true; the open
  Inbox's next save uses it. `'read'` asks Google nothing and resolves true only while the
  connection's own mailbox is reachable. A cancelled, declined or failed request, a grant missing either scope, or another
  account resolves false and changes nothing: the connection keeps its grant and mail, and no
  Authorization Needed shows.
- **Read.** The open Inbox's `outOfOffice()` asks Gmail for `settings/vacation`, the only
  settings resource native code lets a Gmail read reach. The answer is decoded as Gmail stores
  it: whether it is on, the subject, the plain-text and HTML message, the contacts-only and
  domain-only restrictions, and the start and end times in milliseconds since the epoch. A field
  Gmail leaves out stays out. Nothing is cached.
- **Failures.** A malformed answer, no connection or a provider failure answers unavailable, as
  a [search](#searching-gmail-online) does. A refused grant also asks for Gmail again, as a reader
  does. An answer for an Inbox that closed meanwhile is dropped, and a Microsoft mailbox reads
  nothing.
- **Save.** `saveOutOfOffice({ vacation })` reads the responder again and applies the change to what
  Gmail stores now: a named field takes its value, `null` leaves it out, and every other field,
  including one Unwired does not read, goes back as Gmail sent it. Gmail replaces the whole
  responder, so native code sends the result as the one `PUT settings/vacation`, the only Gmail
  write it accepts there. Gmail's answer is the saved responder. Nothing is cached. Saves run one
  at a time, each over what the one before saved, and a save the Inbox closed before it read or
  wrote Gmail sends nothing more.
- **Save failures.** A 403 on the save whose reason is `insufficientPermissions` answers
  `permission`: the grant lacks `gmail.settings.basic`. The Inbox stays open and nothing asks for
  Gmail again. Any other 403 answers as a read's does. Gmail refusing the values (400) answers `failed`. Other
  failures, and a read that fails first and sends no save, answer as the read does. A Microsoft
  mailbox saves no Gmail change; it saves its own
  [automatic replies](microsoft-mail.md#out-of-office).

## Behavior

The Inbox lists **Durable Message Metadata** for Gmail's `INBOX` label: sender,
address, subject, Gmail's snippet, received time, unread state and Gmail's label
IDs. A message Gmail labels `SENT`, in any view, search result or downloaded history, also
keeps `recipients`: the addresses in its To, Cc and Bcc, each once without regard to case and
without display names, read as Reply All reads them. The list is empty when the message names
no address; a row without it is other mail, or Sent mail saved before
[#3223](https://github.com/unwired-dev/product/issues/3223) whose recipients are unknown, and is
not listed again for them. They are kept as the rest of the row is: in the encrypted device-local
cache, or only in memory for an online search result outside it. Rows are grouped under Today, Yesterday, Last Week and month dividers by
the day they arrived in the device's time zone; a row shows the time today,
Yesterday for the prior day, the weekday within the last week and the date before
that. The reader's header on Mac and iPad names the same day: `Today, 8:12`,
`Yesterday, 8:12`, the weekday and date with the time earlier this year
(`Sun 11 Oct, 21:14`), and the year added before that. iPhone's compact header
names it as the row does, with a short weekday (`Wed`). VoiceOver reads the full
date and time. The list
header's subtitle names the shown mailboxes and the unread count, or Syncing or
Offline while the server is being checked or cannot be reached; under iPad's All Inboxes
heading, which already names them, it leaves the mailboxes out. When neither applies, on iPad and
Mac while the Inbox is listed, including under All Inboxes, it also says how long ago the shown mailboxes were last brought up to date, such as **Updated just
now** or **Updated 5 minutes ago**, counted from the start of each mailbox's latest
completed synchronization and taking the oldest of them. Each mailbox saves that time
with its cache after every successful synchronization, even when no mail changed,
so it survives relaunch and failed attempts. iPhone's one-line subtitle leaves the time
out. With nothing unread, iPhone's subtitle says **All read**, and iPad and Mac say
**No unread messages**. On iPad and Mac, while a shown mailbox needs sign-in again, the subtitle names it after the
count in place of the mailboxes and the time, such as **12 unread · Gmail needs sign-in**
([#2243](https://github.com/unwired-dev/product/issues/2243), [#2647](https://github.com/unwired-dev/product/issues/2647)); the mailbox's sidebar header
shows a warning triangle that VoiceOver reads with the header, and its Inbox row keeps its
unread count. iPhone's Mailboxes shows the same triangle beside the connection's header,
and while the connection needs sign-in again, a banner above its folders says so and offers
**Sign In…** ([#2099](https://github.com/unwired-dev/product/issues/2099)). On iPhone and iPad, while
[search](#searching-saved-mail) is open the heading gives way to its scope choice,
and **Top Results** reports the result count; each mailbox an online search could
not reach says so under **From mail servers**. On Mac, search changes the title to
Search and the subtitle to the displayed saved and online result count, with Syncing
and Offline still taking precedence; when nothing matches, and while the mail servers are
searched, the subtitle follows [Searching saved mail](#searching-saved-mail) and
[Searching Gmail online](#searching-gmail-online). Opening a message shows its body, as described in
[Reading messages](#reading-messages). The detail view also shows the message's
own labels and the [organizing actions](#organizing-mail).

A first synchronization reads the mailbox's current history ID, then lists the
Inbox newest first, 50 messages per page. Each page is shown as soon as it is
committed, so the newest 50 are usable before the rest arrive (**Initial Mailbox
Availability**). The mailbox document keeps the newest 200 Inbox messages; older
ones come from the downloaded history below.

### Latest Sent message to an address

`latestSentTo` answers which saved Sent message to one address is the latest, for a later automatic
choice of From ([#3234](https://github.com/unwired-dev/product/issues/3234), part of
[#2162](https://github.com/unwired-dev/product/issues/2162)). It reads only the encrypted
device-local cache, so it works offline and asks neither Gmail nor the product backend, opening the
cache without the Trusted Device revocation query a synchronization makes: the cached views, every
[history segment](#historical-metadata-backfill), also of a new pass that is still listing, and the
changes waiting over them, whether or not a window has revealed them. Changes Gmail has not
confirmed are not applied. A message counts while Gmail labels it `SENT` outside Spam and Trash, so
drafts, received mail and mail in the Outbox never do. It matches when its `recipients` hold
the exact address without regard to case, and the answer is its From address and when it was sent,
which for Gmail is the time its Sent row is dated and ordered by.

- Without a match the answer is read but empty, which says nothing of mail not downloaded yet.
- When a Sent message with unknown recipients is newer than the match, or there is no match, the
  answer also says when that message was sent.
- A cache or segment that cannot be read is a failure, told apart from no match, also when the
  Inbox could never open the cache. A segment that a
  concurrent commit replaced is looked for again in the newer document.
- An Inbox with no saved mail, or one that closed or changed its mailbox meanwhile, answers
  nothing.

### Saved mail of pinned Threads

`savedThreadMail` answers which saved messages belong to a list of Threads, for the unified Pins
mailbox of [#2084](https://github.com/unwired-dev/product/issues/2084) ([#3554](https://github.com/unwired-dev/product/issues/3554)).
A Thread is named as a [Pin](product/organization.md#pins) names it (`pinnedThread`): Gmail's
`threadId`, Microsoft's conversation, or for IMAP one message. Like the
[latest Sent message](#latest-sent-message-to-an-address) it reads only the encrypted
device-local cache, offline too and asking neither the provider nor the product backend: the cached
views and the Inbox, every history segment and the changes waiting over them, whether or not a
window has revealed them. Each message counts once, in its latest saved state, newest first.

- A message whose latest saved state is a Draft never counts, nor does one a recorded change removed.
  Microsoft knows a Draft only as [its documentation](microsoft-mail.md) says.
- Without a match the answer is read but empty, which says nothing of mail not downloaded yet.
- A cache or segment that cannot be read is a failure, told apart from no match; a segment a
  concurrent commit replaced is looked for again in the newer document. An Inbox with no saved
  mail, or one that closed or changed its mailbox meanwhile, answers nothing.

`readPinnedThread` reads a pinned Gmail or Microsoft Thread none of whose messages is saved from its
provider, as [`findThread`](catch-up.md#thread-view) reads the rest of a Thread, and holds its
messages for the reader until the Inbox closes ([#3713](https://github.com/unwired-dev/product/issues/3713)).
A Microsoft message Graph named no conversation for is pinned by its own ID, so Graph is asked for
that message once no conversation has the ID.
`savedThreadMail` then lists the messages the provider returned, excluding Drafts, Spam
and Trash, without asking the provider again. An incomplete Microsoft read adds new
messages and keeps previously loaded replies it omits. A complete read replaces the
list. Once the device saves a message of the Thread, Pins shows only saved copies.
`readPinnedThread` resolves `read` when the provider answers, even with no such Thread,
and `failed` when it could not be read.

If Microsoft repeats a message across pages, Pins lists it once by message ID
([#4053](https://github.com/unwired-dev/product/issues/4053)). In the synthetic Graph
test in `packages/mail-core/test/pins-mailbox.test.ts`, a Sent reply ends one page
and starts the next. Pins lists the newer message, the reply and the original in
that order. On refresh the reply moves to Deleted Items between pages
([#4087](https://github.com/unwired-dev/product/issues/4087)). Pins and the
Inbox Thread keep the newer message and the original in order. The reply
appears only in Deleted Items. This test does not exercise live Graph or the
native clients.

`createPinsMailbox` (`@private-email/mail-core/mailboxes`, [#3593](https://github.com/unwired-dev/product/issues/3593))
puts these answers together for one window: it reads the [Pins](#pins) of the window's mailboxes,
asks each store for its pinned Threads' saved mail and lists the messages newest first across
connections, so a Thread pinned in a connection the window does not show never lists. Each Pin or
Unpin and each store change reads again, one read at a time per mailbox; a read that a newer change
overtook is read again rather than shown, and a released list reads nothing. The list is `unlisted`
until every mailbox has opened and answered, while the Pins are read, and until a newly pinned
Thread's mail has been read; a read again for the same Pins keeps the list meanwhile. No store is read
before its Pins, so a store that replaces another account's lists nothing by the old Pins. It is
`failed`, rather than empty, when the Pins or a mailbox's saved mail could not be read, and Pins that
could not be read are read again as a store changes. For a Gmail or Microsoft mailbox it then asks
`readPinnedThread` for each pinned Thread with no saved mail, one at a time and once while the window
follows that mailbox, and reads the saved mail again after each answer; the list is `unlisted` until
then. A read that failed, as offline, leaves the list as it was and is asked again once the mailbox
has synchronized since. IMAP mailboxes are not asked.

When the window's mailboxes change, `listed(current)` keeps only entries whose
connection ID and Inbox store still match, even before `update(current)` runs.
The list stays `unlisted` until the update and any new reads finish.
The synthetic Gmail test in `packages/mail-core/test/pins-mailbox.test.ts`
covers removing a mailbox, replacing its store under the same ID and a late
Thread response from the old store ([#4119](https://github.com/unwired-dev/product/issues/4119)).
It exercises mail-core without a native window or live Gmail account.

### Historical Metadata Backfill

Once a synchronization has made the Inbox current, the device downloads the
metadata of every All Mail message in the background, newest first, 100 messages
per page ([#1368](https://github.com/unwired-dev/product/issues/1368), part of
[#1007](https://github.com/unwired-dev/product/issues/1007)). It yields to body
loads and to every synchronization, and it never blocks using the Inbox. Each page
is saved as its own encrypted history segment beside the mailbox document, together
with the page token that resumes the pass, so relaunching or an interrupted page
continues where the last saved page ended without listing earlier pages again. The
opened-view bounds never evict downloaded history.

Changes Gmail reports after a page is saved, such as new mail, deletions,
archiving, labels and read state, also update downloaded history. When Gmail no
longer has the saved history ID, the device starts a new pass while the earlier
complete or partial history stays visible, and replaces it once the new pass
completes. An expired page token also starts a new pass.

The Gmail Inbox state reports the progress per mailbox as downloaded messages,
Gmail's total from the mailbox profile while the pass runs, and whether the pass
is complete. A failed history read pauses the pass until the next synchronization,
and the state marks it paused. While the pass runs, All Mail's subtitle shows the progress, such as
"41,210 of 86,400 downloaded", and All Mail ends with a "Downloading older mail…"
row naming the month the list has reached, in place of the note that older mail
stays in Gmail ([#1369](https://github.com/unwired-dev/product/issues/1369)).
The [Sync Status Capsule](#sync-status-capsule) includes the pass in its progress.
On Mac, its popover shows each connection's history status; on iPhone and iPad,
its [details](#sync-status-capsule) do. Scrolling to the end
of the Inbox, a Gmail view or a unified mailbox reveals older downloaded messages in batches from
the segments, without asking Gmail, so they stay available offline. Opening one of
those messages downloads its body once and saves it in the
[body cache](private-inbox-storage.md#message-body-cache), so it reopens offline
after a relaunch ([#1385](https://github.com/unwired-dev/product/issues/1385)). The
body stays until Gmail reports the message deleted or outside All Mail, or until a
new pass after an expired history ID completes without listing it. Until then the
budget may still evict it like any other opened body. Prefetch saves
bodies only for the saved cached views.
If a confirmed removal leaves the recent cache short and its refill cannot finish,
older downloaded mail remains available, including after an offline relaunch.

Later synchronizations read Gmail history from the committed history ID and apply
arrivals, deletions, archiving and read changes. If Gmail no longer has that
history, the Inbox is listed again; the cached messages stay visible meanwhile,
and messages that left the Inbox are removed when the new listing completes.
Synchronization runs when the Inbox opens and whenever the app becomes active;
see [Freshness across app lifecycles](#freshness-across-app-lifecycles) for
background work. On iPhone and iPad, pulling down the list refreshes every shown
mailbox and its listed view once registration verifies, as **Try Again** does. The
system refresh indicator stays until that synchronization settles, and further pulls
start nothing meanwhile. A failure keeps the saved list and shows the status below.

### Sync Status Capsule

On iPhone and iPad a Liquid Glass capsule floats 12pt above the Inbox bar, centred
over the list, while the shown mailboxes synchronize or need attention
([#1441](https://github.com/unwired-dev/product/issues/1441)); on Mac it floats
12pt above the search bar, centred over the message list
([#1443](https://github.com/unwired-dev/product/issues/1443)). The list scrolls
under it and never moves; on iPhone and iPad its end scrolls clear of the capsule
shown on its own at every text size
([#3173](https://github.com/unwired-dev/product/issues/3173)). On iPad, when a
docked keyboard raises the window's bar during search, the capsule rises with it and stays 12pt above it.

- **Progress.** An activity indicator and **Updating 2 accounts** count the shown
  mailboxes still checking their server or downloading their history: All Mail's
  for Gmail, or the
  [folders Microsoft's backfill covers](microsoft-mail.md#historical-metadata-backfill).
  While a history pass knows its provider's total, the message adds the combined
  percentage and a progress bar shows it. Automatic synchronization appears only after a second;
  a pull-down refresh, or **View › Refresh** (⌘R) on Mac, shows it at once.
- **Attention.** A failure replaces the progress with a warning,
  **1 account needs attention** and **Try Again**, which synchronizes only the
  mailboxes needing authorization, that could not be reached, or whose history pass paused, once
  registration verifies; that synchronization resumes the pass. VoiceOver hears
  the attention summary when it appears.
- **Paused.** When Gmail's usage limit stops every mailbox needing attention, a
  clock and **Gmail paused** replace the warning, with **until 14:20** beside or
  below it when Gmail named the time it asked to wait until
  ([#2488](https://github.com/unwired-dev/product/issues/2488),
  [#2738](https://github.com/unwired-dev/product/issues/2738)). Several such
  mailboxes read **2 accounts paused by Gmail**. VoiceOver hears it when it appears.
  Gmail's time is in the device's time zone. The sidebar shows no warning beside a
  paused connection, which it shows beside one that cannot be reached.
  On iPhone the paused capsule takes Filter's place in the system toolbar, beside
  search, and opens the same Sync Status sheet. On Mac, while the sidebar is shown,
  the pause appears at the foot of the sidebar, above Drafts and Settings, in
  place of the capsule; clicking it opens Sync Status in a popover beside it. With
  the sidebar hidden, the capsule says it. Locked or failed storage beside a pause keeps
  the attention summary, whose **Try Again** waits while every failed connection waits for
  Gmail's time. While Gmail's time for any connection, in any Mail Profile, has not come,
  **Try Again** for another verifies only that connection with its provider, not the whole
  registration, so Gmail hears nothing from the paused one before its time.
  A paused mailbox is not Offline: the list header keeps its unread count.
- **Idle.** The capsule fades out. A refused grant or password also keeps its own
  authorization notice above the list, and the sidebar keeps each connection's problem.

On Mac, clicking the capsule opens **Sync Status** in an AppKit popover above it.
The connections sit in an inset group, which scrolls when the popover would be taller than the
window, keeping the title and the footer in view. Each shown connection has a row with its provider and address and what it is doing:
checking its server, downloading history with its message count and a progress bar,
up to date with its last update and a green checkmark, or its problem with a warning and its own
**Try Again**, which synchronizes only that connection. Below the rows the popover
gives the time the shown mailboxes were last all up to date and points to
**View › Refresh** (⌘R), which synchronizes the key window's shown mailboxes and
their listed view. Clicking elsewhere or pressing Escape closes the popover, and it
closes with the capsule.

On iPhone and iPad, tapping the capsule opens the same **Sync Status** details
([#1442](https://github.com/unwired-dev/product/issues/1442)): in a medium-detent
sheet with **Done** on iPhone, and in a popover on the capsule on iPad. A connection
whose grant or password was refused offers its authorization in place of
**Try Again**: **Allow Gmail Access**, named for its provider, asks for access again
and then synchronizes that connection, and **Enter the Password…** opens Email
Accounts in Settings. Authorizing closes the details first. The footer points to
pulling the list down instead of ⌘R. On iPhone, whose Inbox heading has no room for
the last update, this footer is where it appears.

A connection paused by Gmail's usage limit shows a clock and, when Gmail named a
time, **Gmail is limiting requests from this account and asked Unwired to wait
until 14:20.** (**Limited by Gmail until 14:20** in the iPad and Mac popovers); its
**Try Again** stays unavailable, beside **Available at 14:20**, until then. On Mac a
paused connection shows no history progress bar, since the pass waits too, and while any
shown connection is paused the popover is 320 points wide, as the frames draw it, and an
up-to-date row gives the clock time of its last update, such as **Up to date · 9:40**.
Without a time it reads **Limited by Gmail, 2nd time today. Gmail didn’t say for
how long; trying again automatically, waiting longer each time.** and its
**Try Again** stays available. While any shown connection is paused, the footer
says **Mail already on this iPhone stays readable. Sending has its own status in
Outbox.** instead of pointing to pulling down. On Mac the footer names this Mac
instead of pointing to ⌘R.

A rejected saved listing token starts a fresh listing. When a full cache loses an
entry, a fresh listing admits the next older Inbox message. Unreadable cache
documents are preserved and reported as unavailable rather than replaced.

Every step commits its messages together with the checkpoint that resumes after
them. An interruption repeats at most the uncommitted step, and changes are
applied by Gmail message ID, so nothing is lost or duplicated. Two windows or
store instances cannot overwrite each other's newer commit; the later one starts
again from the committed cache.

If a foreground account check interrupts synchronization and verifies the same
mailbox again, synchronization starts again from its committed cache, at most
twice. Its saved Inbox stays visible. While that check verifies a connection
whose grant was not refused, its access is pending, so the Inbox never asks for
Gmail access again; the synchronization after the check updates it. Repeated
interruptions keep the Inbox as shown, including one still synchronizing its first
mail, until **Try Again** or the next activation.

## Organizing mail

[#607](https://github.com/unwired-dev/product/issues/607) organizes Gmail mail with
Gmail's label semantics. These are **Provider Mail Actions** for Gmail only; future
IMAP or Microsoft connections need their own actions rather than pretending to match
Gmail's labels.

| Action                        | Gmail change                                                                                                                             |
| ----------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| **Mark as Read** / **unread** | Removes or adds `UNREAD`                                                                                                                 |
| **Star** / **Remove Star**    | Adds or removes `STARRED`; offered only by the [Command Palette](command-palette.md)                                                     |
| **Archive**                   | Removes `INBOX`; offered only for mail in the Inbox                                                                                      |
| **Delete**                    | Adds `TRASH`, removes `INBOX`                                                                                                            |
| **Move to Spam**              | Adds `SPAM`, removes `INBOX`                                                                                                             |
| A label under **Labels**      | Adds or removes that label                                                                                                               |
| **Move to** a label           | Adds the label and removes the shown view's label: `INBOX` from the Inbox or All Mail, otherwise that label, Spam or Trash; keeps others |
| **Undo**                      | Reverses the latest removal from the Inbox                                                                                               |

The store can also make one change to several Gmail or Microsoft messages at once
([#3433](https://github.com/unwired-dev/product/issues/3433)), the rule the bulk
selection of [#849](https://github.com/unwired-dev/product/issues/849) uses.
Each message's change is its own waiting change, queued in the order given
behind the mailbox's earlier ones, so a refusal settles only that message. Unless every
message can take the change, none does. One notice names the change and every message, and
its one **Undo** returns each to where it was, keeping the labels each had before, as one
change with no **Undo** of its own; after Not Spam it moves them back to Spam (Junk Email
at Microsoft). A batch that could not be saved reports its size like other unsaved changes.

A selection may span Mailbox Connections, as All Inboxes lists them
([#3514](https://github.com/unwired-dev/product/issues/3514), mail-core
`@private-email/mail-core/bulk-selection`). It offers **Archive** and
**Delete** only when every selected message offers that change at its own connection (Gmail,
Microsoft or [IMAP](imap-mailboxes.md#organizing)), **Mark as Read** when some selected
message is unread and every selected unread message offers it, changing only those, and when none
is unread, **Mark as Unread** if every selected message offers it. Making the
change groups the selected messages by connection, in list order, and asks each connection's
store once for its own, as above; the connections do not wait for each other: one that cannot
make its part leaves the others' made. While every connection's latest notice is still the one its
part produced, the selection reports one outcome, the change and how many messages it changed,
with one **Undo** when every part offers one; that Undo undoes each part, and does nothing while
an IMAP move still has to learn where the server put it or while a Gmail or Microsoft connection
has only its saved Inbox open; a connection whose latest notice changed meanwhile keeps that
change. Once a connection reports something else, such as a refusal, a later change or its Undo,
each connection reports its own outcome again, even when it later repeats the same change.

On iPhone ([#3528](https://github.com/unwired-dev/product/issues/3528)) the Inbox's navigation
bar has **…** beside Back, whose menu offers **Select Messages** while the list has messages and
search is closed. While selecting, **Select All** (**Deselect All** once every listed message is
selected) takes Back's place, the title counts the selection ("2 Selected") and **Done** ends it.
Each listed message shows a selection circle; Drafts and the Outbox take no part. A tap selects or
deselects a message instead of opening it, and a selected row takes the quiet fill. The system
toolbar then shows **Mark as Read** (**Mark as Unread** when the selection offers that instead),
**Archive** and **Delete** in place of Filter, search and New Message, each enabled only when the
selection offers it. Choosing one makes the change as above and ends selecting; its one outcome
is the toast above the toolbar, such as "Archived 2 Messages" with **Undo**, in place of each
connection's own toast and status until a connection reports something else. Another view,
mailbox or search ends selecting.

On iPad, where the list sits beside the reader in a regular-width window
([#3547](https://github.com/unwired-dev/product/issues/3547)), **Select** stands beside the
Command Input while the list has messages and search is closed. It closes the reader and starts
selecting: **Done** takes its place, **Select All** (**Deselect All**) takes the title row's
trailing end, and the status line reads "2 of 12 selected". Each listed message shows its
selection circle in a gutter before the row, and a tap selects or deselects it as on iPhone. The
reader's place shows the selection: the count ("2 Messages Selected"), the selected senders,
**Mark as Read** (or **Mark as Unread**) and **Pin**, and the hint "Tap a row to add or remove
it", with **Archive** and **Delete** in the reader's toolbar, each enabled only when the selection
offers it. A change makes it as above, ends selecting and shows its one toast above the window's bar.
**Pin** ([#3565](https://github.com/unwired-dev/product/issues/3565)), enabled while a message is
selected, pins each selected message's Thread once, after any Pin or Unpin still being written;
it reads **Unpin** when every selected Thread is pinned, and then unpins them all. Pins are product state, so no
provider is asked and no toast or Undo follows: once this device's storage keeps the change,
selecting ends and the rows show their Pin. Messages whose Threads storage refused stay selected,
and one alert explains the refusal, counting the refused Threads when the change covered more than
one Thread storage did not already hold as asked.
While selecting on iPhone and iPad, a hardware keyboard's E and Delete press **Archive** and
**Delete**, and on iPad Shift-L presses **Pin** (or **Unpin**), exactly as tapping them does and
only while the selection offers them; iPhone's selection offers no Pin, so there Shift-L does
nothing ([#3869](https://github.com/unwired-dev/product/issues/3869)). Like the reader's keys,
they still type, or delete, in a focused field, and do nothing while the Command Palette or
Settings covers the Inbox or a sheet or popover is open.
Opening a message, as from a notification, ends selecting, and so does anything that hides the
selection's controls or its toast: a window narrowed to compact width, a Draft docked beside the
list, or Mailboxes taking the list's place at the accessibility text sizes; each also withholds
**Select**. On iPhone and iPad, a selected message that a filter hides leaves the selection and
does not return selected.
With a hardware keyboard on iPhone and iPad
([#3861](https://github.com/unwired-dev/product/issues/3861)), while selecting, Command-A selects
every listed message, as **Select All** does, but never deselects them, and Escape or
Command-period ends selecting, as **Done** does, following the Mac's Select All and Clear
Selection. The window takes both keys only then, and not while the Command Palette, Settings or a
sheet covers the Inbox, so a focused field keeps its own Command-A and a popover, sheet or the
palette its own Escape. Under the same conditions Shift-Down and Shift-Up
([#3877](https://github.com/unwired-dev/product/issues/3877)) select the message row below or above
the one last tapped or extended to, or the first or last message row before any is, and scroll it
to the list's middle, following the Mac's Extend Selection: Drafts and Outbox rows are skipped, a
row already selected stays selected, and nothing changes at either end. They carry no Command, so
a focused field keeps them for its own text selection.

Opening an unread message reads it ([#2080](https://github.com/unwired-dev/product/issues/2080))
as its Mail Profile's **Mark as Read** setting says
([#2829](https://github.com/unwired-dev/product/issues/2829)): once the reader can change the
message, it makes the change **Mark as Read** makes, for every provider: Gmail's `UNREAD`,
Microsoft's `isRead` and IMAP's `\Seen`. Neither the change nor
a refusal of it is announced, and both leave the latest notice and its **Undo** in place.
Each opening marks the message once, even when two windows show it, so **Mark as Unread**
stands while it stays open. A Thread reader marks only the message it opened. A read that
rolls back because only the saved Inbox opens is asked again once Gmail access verifies.
An online search result outside every cached view offers the actions of the place it is in, so
opening it follows the same setting. Prefetch, body downloads and notifications leave read state alone.

Settings › Reading › **Mark as Read** offers one pop-up per Mail Profile, the Primary Profile
first, because Settings has no Profile of its own. **Immediately**, the default, marks a message as
it opens. **After 2 seconds** marks it only once it has stayed open 2 seconds with the app in front:
closing it, opening another or leaving the app sooner leaves it unread, and returning starts the
2 seconds again. **Manually** never marks on opening, so mail stays unread until **Mark as Read**.
The choice is a Mail Workflow Preference
([ADR 0019](adr/0019-sync-mail-workflow-preferences-not-device-state.md)): it survives a relaunch
and reaches the Profile's other Trusted Devices, and the footer adds “Waiting to sync with your
other devices.” until Private Sync publishes a choice made here. Until the stored choice is read,
opening marks nothing; signed out, or when storage cannot read it, opening marks immediately. A
choice storage refuses shows that it was not saved, with **Try Again**.

The reader shows these actions as SF Symbol buttons in Liquid Glass toolbar groups
with the action's name as their accessibility label. On the Mac, a fixed toolbar
above the reading pane groups **Archive**, **Delete**
and **Folders**, then Reply, Reply All and Forward,
then the remaining actions and **More**. The Mac's **Folders** opens
the system menu below the button, one folder or label per item with its symbol. A choice moves
the message, while Escape or a click outside closes the menu without moving it.
A note that the mailbox has no folders or labels of its own, or that some were left out, shows
as an unavailable item. **Mark as Read** (or **Unread**) and **Move to** are the toolbar's own
buttons, so **More** opens the system menu with what they leave out: **Move to Spam** first
([#2814](https://github.com/unwired-dev/product/issues/2814)), for every provider whose connection
can move mail to Spam, and nothing in its place where it cannot. For mail in Spam that item is
**Not Spam**. The toolbar shows no Spam button, and no **Move to Inbox** in Spam; Trash keeps it. Gmail's **Labels** follows: a submenu listing each
label, checked when the message has it. Choosing a label adds or removes it. Below a
separator, **New Label…** ([#1253](https://github.com/unwired-dev/product/issues/1253),
[#2442](https://github.com/unwired-dev/product/issues/2442)) opens **Labels** in an AppKit
popover below the toolbar's last group, with the naming rules of iPhone and iPad below: the
Gmail account, a label name field, **Create “Acme” inside “Clients”** or **Create “Acme”** for a
name no label has, the account's labels (under **Matching labels** once a name is typed), then **Cancel** and **Apply**.
That row, **Apply** or Return creates the label in Gmail and applies it to the message the menu
opened for, as choosing a label does; choosing a listed label applies it. Before then, **Cancel**,
Escape or a click outside closes it without a change, and a blank name applies nothing. A name another label has in a different case
closes **Labels** for a sheet on the window offering **Use “clients/acme”** or **Edit Name**,
which opens **Labels** again with the name. Creation needs Gmail to answer, and **Cancel** is
unavailable meanwhile; closing **Labels** another way still creates and applies the label, and
**New Label…** reopens it on that name until Gmail answers. When Gmail refuses the name or cannot be reached, a sheet says the label
could not be created, nothing is applied, and **OK** opens **Labels** again with the name to edit.
**Labels** and its sheets close with their reader or when it shows another message, a refusal arriving after that asks nothing, and changing
appearance while entering a name preserves that input.
The new label joins **Labels** and the Move menus as soon as Gmail creates it, and is saved
with the message's pending label change without waiting for synchronization. iPad's fixed toolbar holds **Archive**, **Labels**
(or **Folders**), Reply, Reply All, Forward and **More**. iPhone's capsule floating
over the bottom of the reader holds **Archive**, **Folders** and **Reply**, beside a
separate circular New Message button; it has no **More**, because the Reply sheet offers
the same actions. Mail without Reply, such as IMAP mail or mail in a mailbox that cannot send,
keeps **More** after **Folders**. It opens the system menu iPad's **More** opens, titled
as the row menu titles its actions: **Mark as Read** or **Mark as Unread**,
**Move to Spam** (**Not Spam** in Spam) and **Move to…**, as iPad's approved More
Menu frame orders them ([#2662](https://github.com/unwired-dev/product/issues/2662));
then **Move to Inbox** in Trash and **Labels** for Gmail; and last, since the iPhone toolbar has no Delete, **Delete**. Dismissing the
menu runs nothing. Reply
opens a native sheet on the opaque content surface: the sender's initials, name and
message preview beside a Close button, then Reply, Reply All, Forward and Archive
tiles and the Thread's other actions in grouped rows — read state, then
Move, **Labels** for Gmail, Move to Spam (**Not Spam** in Spam, **Move to Inbox** in
Trash) and Delete, offering only what the provider supports. **Labels** opens the label checkboxes in a native sheet; a swipe down or VoiceOver's
escape gesture closes it.
The system owns Reply's presentation, dismissal and swipe-down gesture. Choosing an
action closes the sheet before running it. For every
provider, iPhone's **Folders** opens the Move picker in a full-height native sheet on the
opaque content surface: a caption, the mailbox's address between Back and Close buttons, the message's
sender and subject, one row per folder or label with its role's symbol in the accent,
and a search field at the bottom. Nested folders sit indented beneath their parent,
named on their own; VoiceOver reads their full path. The message's current folder or
labels, the Inbox for Gmail and Microsoft mail, and IMAP folders that hold only other
folders are unavailable, their symbol, name and count in the secondary ink. The Inbox shows its unread count when this device
knows it. A search lists the folders that can hold mail by their full path, such as
"Travel / Lisbon". **Back** lists the account, since mail moves only within its own
account; choosing the account returns to its folders. **Cancel**, Close or a swipe down
closes the picker without moving anything. The system keeps the
sheet above the keyboard, so search results and the no-match explanation stay reachable while
typing. Choosing a folder closes the picker and moves the message once it has dismissed. On iPad,
**Folders**, or **Move to…** in **More**, opens the picker in a system popover on **Folders**: a
search field, the account, then its folders as above, except that the message's own folder
keeps the primary ink, as the frames draw it. A tap outside or Escape closes it without
moving anything, the system keeps it clear of the keyboard, and choosing a folder closes it and
moves the message. On
iPhone, **Labels** in More's menu or the Reply sheet opens the label checkboxes in a system
sheet of their own. On iPad,
**Labels** in the toolbar opens the label checkboxes, each with a folder button that moves the
message to that label, in a system popover on it; a tap outside or Escape closes it. In the
style of the #1683 Labels frames, the checkboxes sit under a **Labels** title and the Gmail
account, as grouped rows with a checkmark on each label the message has, then **New Label…** in
a group of its own. In Light, the sheet and popover keep the system's glass; in Dark they take the
glass panel surface, as the Reply sheet does. On iPhone and iPad, **New Label…** after the label checkboxes
([#2441](https://github.com/unwired-dev/product/issues/2441)) opens **Labels**: a native sheet
on iPhone, once the label checkboxes' sheet has closed, and on iPad the popover the checkboxes
were in. On iPad the popover fits above the software keyboard: in landscape its list of matching labels
gives up its height while the keyboard is up, so the name field, **Cancel** and **Apply** stay in reach ([#3578](https://github.com/unwired-dev/product/issues/3578)).
It names the Gmail account, starts in a
label name field and lists the account's labels, under **Matching labels** once a name is typed.
A name no label has offers **Create “Acme” inside “Clients”** (a slash
nests the label, as in Gmail) or **Create “Acme”**; that row, **Apply** or Return creates the
label in Gmail and applies it, and closes **Labels** once Gmail answers. A name a label already
has applies that label without creating one, as choosing a listed label does. A name another
label has in a different case creates nothing: an alert offers **Use “clients/acme”**, which
applies the existing label, or **Edit Name**. When Gmail refuses the name or cannot be reached,
an alert says the label could not be created, nothing is applied and the name stays to edit.
**Cancel** changes nothing and is unavailable while Gmail creates the label; closing **Labels**
another way meanwhile still creates and applies it, and still explains a refusal. Labels already on
the Thread stay. The Reply sheet, the Move picker and the
label checkboxes are system presentations and move as iOS presents them. The action buttons and label checkboxes are keyboard-focusable
and show the system keyboard focus indicator. After a removal, **Undo** appears in the Inbox; on the Mac every move's outcome, with its **Undo**, is the
glass toast above the search bar, which stays while a composer hides the bar, and never in the list. For every provider, a
row that leaves the list collapses and fades in 200 ms while the rows below follow it up, and
Undo, a refused or rolled-back change, or a discarded one grows it back from its current height
without selecting it. Rows follow provider message IDs, so an IMAP message that Undo moves back
under a new UID keeps its row, and mail that only looks the same never moves. If that IMAP
destination refresh fails, the next refresh still gives the restored row its Undo motion.
A removal the
provider has confirmed moves nothing later: a message another client restores appears without
motion. A scroll, a selection or another action finishes a row still leaving, and
on iPhone a row leaves once the reader's Back transition has shown the list. With Reduce Motion
the row leaves at once and a returning row only fades in over 150 ms. Synchronization and
changing the view, search or Filter never move rows, and new mail keeps the topmost visible row
of a scrolled list in place. VoiceOver also offers read, archive, trash and spam as actions on each
Inbox row, and announces each outcome once, however many Mac windows show it. **Labels** lists the mailbox's own labels, read from Gmail once per
synchronization and kept with the cache. In Trash or Spam, **Move to Inbox**
takes the place of Archive, Delete and Move to Spam (the reader
names it **Not Spam** in Spam), and **Undo** of the
latest removal also restores. **Undo** of Not Spam moves the message back to Spam on every
host ([#3853](https://github.com/unwired-dev/product/issues/3853)),
which Gmail may count as a spam report; Move to Inbox from Trash offers none. **Move to** from a label removes that label instead
of the Inbox, keeping the message's other labels; from Trash or Spam it takes the
message out of them. A message that leaves the view it was opened in closes the
reader, as leaving the Inbox does.

Inbox rows and the reader also offer native context menus: long-press on iPhone and
iPad, secondary click with an iPad pointer, and right-click or Control-click on the
Mac. A row's menu lists the row's own actions in the design's order: **Archive**
(or **Move to Inbox** in Trash and Spam),
**Mark as Read** or **Mark as Unread**, **Pin** or **Unpin**,
and, outside Trash and Spam, **Delete** (to Trash), placed last on every platform.
The row of the message open in the reader starts with the reader's **Reply**, **Reply All**
and **Forward** and adds its **Move to…** after **Archive**, each while the reader offers it, on every platform
([#3984](https://github.com/unwired-dev/product/issues/3984)).
Move to Spam stays a row accessibility action and a reader action outside those views. The
open message's header lists Reply, Reply All and Forward, its read state,
**Pin** or **Unpin**, **Move to Inbox** in Trash and Spam, **Move to…** with the same destinations as
the reader's Move to, and **Delete** outside Trash and Spam; its sender offers **Copy Address** and, for one plain address, **Block Sender…** ([#2166](https://github.com/unwired-dev/product/issues/2166)) and **Block Domain…**, which offers that address's exact domain ([#2816](https://github.com/unwired-dev/product/issues/2816)). VoiceOver reads the header's
sender details as one element that offers the same actions
([#2484](https://github.com/unwired-dev/product/issues/2484)). A link in the reader's link list
offers **Open Link**, which asks for the same confirmation, and **Copy Link**. A
downloaded attachment's menu is titled with its file name and offers **Quick Look**, then
**Save to Files…** (iPhone and iPad) or **Save As…** (Mac) and **Share…**. Links inside a rich
message body and plain-text link spans have no app context menu yet.
On the Mac, the row's and the header's menus show the keys the app answers in
their shortcut column, as the approved Context — Row frames draw them: R, Shift-R
and F for Reply, Reply All and Forward, E for Archive, Delete for Delete and
Shift-L for Pin or Unpin. They are hints only: the keys keep the window's own
targets, described in the [Mac guide](macos-client.md), never the menu's row, and
do nothing while a menu is open
([#3986](https://github.com/unwired-dev/product/issues/3986)).

A change shows at once with **Saving the change on this device…** until local
storage confirms it; on the Mac a move shows only its toast. It then becomes a durable **Pending Provider Action** before
Gmail is asked. A current Gmail request may finish before the local save completes;
**Saving** remains visible until the change is durable. Gmail's answer replaces
the pending change. Changes are
sent one at a time, in the order they were made, each by Gmail message ID and only
to the mailbox they were made in. A message that leaves the Inbox, from the reader
or its row, closes the reader and shows **Undo** in the Inbox until the next
organizing action. The Inbox states the outcome of every action, such as
**Starred** or **Marked as read**, so it is announced even when the row does not
show it. A change saved while Gmail is still being checked does not
interrupt that check: the synchronization keeps the newly saved changes and goes on.
A change another window or store instance already settled is not sent again.
One that another store instance is sending stays pending until that attempt ends;
an interrupted attempt can be retried on the next synchronization, including after relaunch.

- **Offline or interrupted:** the change stays saved and is sent on the next
  synchronization, including after relaunch. The Inbox says how many changes wait
  for Gmail while it cannot be reached or needs permission again.
- **Lost response:** synchronization checks Gmail's current labels before another
  attempt. An already-applied change needs no second write. Otherwise the same
  requested labels are retried; repeating an action leaves the same labels.
- **Repeated failure:** automatic synchronization makes at most five dispatch
  attempts per change, with exponential delay and jitter between attempts.
  Unconfirmed changes and later intents stay saved. The status names the action
  and message awaiting confirmation. **Try Again** starts a new
  retry budget; **Discard Change** restores Gmail's current state and lets later
  intents continue.
- **Refused:** when the message or label no longer exists in Gmail, the change is
  dropped, the Inbox shows the message as Gmail has it, and an alert names the
  refused change. Later changes still apply. The refusal is saved before Gmail's
  current labels are read, so an interrupted read settles it later without sending
  the refused change again.
- **Changed in Gmail:** label changes made elsewhere arrive through Gmail history.
  A waiting change shows on top of them until Gmail confirms it; Gmail keeps labels
  the change does not name.

While only the saved Inbox opens after a known network outage, nothing can be
saved, so the reader explains that organizing waits until Gmail can be checked.
A change made just before the Inbox learns this is rolled back rather than kept
unsaved. The Inbox names the latest change that could not be saved, reports how
many requests were rolled back when several were still saving, and VoiceOver
announces the outcome, including when the action closed the reader. Reconnect,
then repeat the unsaved changes.
A change still displaying **Saving…** has not been acknowledged durable; locked
or unavailable storage reports a failure. Unsaved changes are forgotten if the
Inbox changes owner. Same-mailbox verification can renew access without dropping
those changes. **Undo** preserves labels the message already had before a move. Reconnecting Gmail keeps the same mailbox; another Google account is
[added](#gmail-mailboxes) as its own mailbox. Removing a mailbox removes its cache,
including its waiting changes, after the account page explains that. A cache written before message labels were kept is listed again once, with its messages visible meanwhile; a message offers organizing actions once its labels are read. Previously saved changes still resume in order, including a change saved before those labels were known.

### Pins

**Pin** pins the message's **Thread** in its Mailbox Connection
([#2280](https://github.com/unwired-dev/product/issues/2280) on the Mac,
[#2343](https://github.com/unwired-dev/product/issues/2343) on iPad and iPhone): Gmail's
thread, Microsoft's conversation, or an IMAP message on its own. On the Mac and iPad the
reader toolbar's last group starts with **Pin**, or **Unpin** for a pinned Thread; iPhone
lists it first in the reader's More menu and with the read state in its Reply sheet. The row
and reader menus, VoiceOver's row actions and the [Command Palette](command-palette.md) offer
the same. Every row of a pinned Thread
shows `pin.fill` in `status/warning` before its date, and VoiceOver says Pinned. A Pin is
stored on this device through `@private-email/mail-core/pins`, works offline, never waits
for or changes the provider, and is offered while provider actions are not; a change
storage refuses changes nothing and says This Thread couldn't be pinned (or unpinned). Each
Pin and Unpin then reaches the account's other Trusted Devices through
[Private Sync](private-product-sync.md) as the connection's sealed record
([#3548](https://github.com/unwired-dev/product/issues/3548)); a change made offline waits on
this device until Product Sync is back.

**Pins** is a Favorites row with the `pin` symbol, after **All Inboxes** and before **Sent** on
the Mac, iPad and iPhone ([#3611](https://github.com/unwired-dev/product/issues/3611), part of
[#2084](https://github.com/unwired-dev/product/issues/2084)). Edit Favorites shows, hides and moves
it like the other rows, and an order stored before it gains it after All Inboxes. Choosing it
lists the [saved mail of the window's pinned Threads](#saved-mail-of-pinned-threads) from every
mailbox of the Profile, newest first; each row names its mailbox and offers the actions of the
folder or view it is in, and a Pin or Unpin changes the list at once. Until the Pins and every
mailbox have answered the list is not yet listed, and when either could not be read it says
Pins couldn't be read on this device, rather than showing an empty list. A pinned Gmail or
Microsoft Thread this device has not saved, such as one pinned on another device that is older than
the downloaded history, is [read from its provider](#saved-mail-of-pinned-threads) and lists with the
rest. Empty, it says the Threads you pin will appear there. The saved messages it
lists are held for the reader, as search results are, so each opens. A window or
scene that showed Pins shows it again after a relaunch.

## Reading messages

[#605](https://github.com/unwired-dev/product/issues/605) requires isolated rich
HTML presentation and recent-body prefetch on iPhone, iPad and Mac. The requirements
below cover the current single-mailbox Inbox with its cached metadata
entries. They do not add Sent Mailbox, pins or multiple Profiles.

Opening a listed message first reads the **Bounded Encrypted Body Cache** on this
device. A valid hit, including after an offline relaunch, contacts nothing and
restores its rich presentation. A miss downloads through the authorized mailbox,
saves the complete body when capacity permits, and shows it. An explicit open and
prefetch of the same message share one load. Loading a body never changes Gmail's
read state; the reader marks an opened message read, as
[Organizing mail](#organizing-mail) describes.

The reader selects a renderable HTML alternative before plain text, decoded from
the part's charset. Only a complete `charset` parameter outside comments and
other quoted values selects the encoding. Explicit reads stop parsing at a
malformed parameter and use UTF-8 when no complete charset was parsed.
Image-only HTML with an admissible CID reference or a
blocked-image placeholder remains renderable. Every Content-Disposition occurrence
must have a recognized inline token; empty, malformed, attachment and extension
dispositions are excluded from body selection and prefetch. Absent dispositions
remain eligible. Attached files and `message/rfc822` containers are excluded from
body selection. Conflicting repeated Content-Type tokens exclude a part from body
selection and prefetch. Signed and report containers contribute only their first
child to the readable body and inline-image resolution; signature and report-data
children never supply either. The first child may itself contain readable
alternatives and related images, including when the container is nested in mixed
mail. A message nested more than 32 multipart levels deep, or with more than
10,000 parts, is reported as not downloaded instead of being read. Sender-controlled
MIME metadata is bounded before any header is parsed: at most 100,000 headers and
4,194,304 UTF-16 code units of header text per message, room for several headers
on each of 10,000 parts. Header names and Content-IDs
are limited to 998 units, header values to 262,144 units and a Gmail MIME type to
255 units. An explicit open of a message over any budget reports the body as
failed; metadata is never truncated, because hiding a declaration could change body
selection or attachment admission. A separately served body part is shown and saved only after all bytes
arrive and the decoded byte count matches Gmail's declared size. Interrupted or
incomplete downloads publish no partial cache entry. Retained bodies include
readable text and the original decoded HTML alternative; sanitization changes
only the presentation, never the encrypted source body. Every single-byte legacy
charset, including Czech `windows-1250` and `iso-8859-2`, displays correctly on
iPhone, iPad and Mac. Multi-byte CJK charsets (`gbk`, `gb18030`, `big5`, `euc-jp`,
`iso-2022-jp`, `shift_jis`) and
unknown labels fall back to UTF-8; that fallback remains a compatibility limit, not
evidence of correct decoding.

### Isolated rich presentation

Both hosts render only a sanitized, app-generated document in a `WKWebView`
boundary. The Expo host uses UIKit-backed WebKit on iOS and iPadOS 27; the native
React Native macOS host uses AppKit-backed WebKit on macOS 27. Mac Catalyst and
the prototype's older deployment floors do not qualify the replacement Mac host.
The approved WebView dependency must support the following boundary on both hosts.

- Page JavaScript is disabled with
  `WKWebViewConfiguration.defaultWebpagePreferences.allowsContentJavaScript = false`.
  Message content cannot install scripts or call an application bridge. Layout
  measurement may use only an application-owned script in WebKit's isolated
  client content world; it never enables page JavaScript.
- `WKWebViewConfiguration.websiteDataStore` is non-persistent. No persistent
  cookies, website storage, browser cache or shared authenticated browser session
  is available to the message. Remote requests cannot carry cookies or credentials.
- WebKit makes no network or remote-resource loads. Images reach it only as local
  `data:` values assembled from admitted bytes after sanitization. Fonts, media,
  frames, objects, stylesheets and connection requests cannot load externally.
- The generated document enforces this CSP, or an equivalently restrictive boundary:
  `default-src 'none'; img-src data:; media-src 'none'; style-src 'unsafe-inline'; font-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'`.
  Inline styles are safe only after filtering.
- The initial app-owned document loads with no base URL. A message cannot supply a
  `base` element, inherit a sender's origin or resolve relative references against
  a network or filesystem location. Relative references remain non-loading.
- Only the initial app-owned document navigation is allowed. The navigation delegate
  cancels every message-originated navigation, redirect and new-window request.
  A user-activated allowed link goes through the separate confirmation below,
  including links that request another window. Automatic navigation is blocked.
  Link previews cannot make an unconfirmed remote request; disable them on iOS
  and iPadOS and enforce the same behavior on Mac.

These are native configuration requirements, not assumptions about a wrapper's
`incognito` or JavaScript flags. A host that cannot enforce them uses the safe
plain-text fallback. On-device MIME decoding and presentation sanitization belong
in shared TypeScript; native code supplies the platform WebKit boundary.

Both hosts render with `react-native-webview` 14.0.1 under one repository patch
(`patches/react-native-webview@14.0.1.patch`). The patch disables page JavaScript
through `allowsContentJavaScript` and reports the laid-out document size. It
measures with an app-owned script in WebKit's isolated client content world after
load; page JavaScript stays disabled. This is the owner-approved measurement
boundary on both hosts. The [architecture companion](architecture/gmail-inbox.md#message-reading)
records the accepted decision. On the Mac, the patch also lets keys the page
leaves unhandled continue to the WebView's host without aborting the app
([#1217](https://github.com/unwired-dev/product/issues/1217)). Remove that override once React Native macOS
skips keyboard events for untagged views or the wrapper's Mac view stops
subclassing `RCTView`. WebKit scrolls inside the Mac view
without a scroll view, so a listener in the same isolated client world reports the
document's scroll offset to a handler registered only in that world, as `onScroll`
([#2678](https://github.com/unwired-dev/product/issues/2678)); page JavaScript
cannot reach it. The reader passes `javaScriptEnabled={false}`, `incognito`,
`allowsLinkPreview={false}`, no base URL, and `originWhitelist={['*']}`. With that
origin list, every navigation reaches the reader, which cancels it; otherwise the
wrapper would open unlisted origins itself. It also turns data detectors off. The
Mac passes them as an array, `dataDetectorTypes={['none']}`: the wrapper's Mac
view passes the prop through unchanged, and React Native macOS 0.83 crashes the app
on a string where the native view expects an array. The sanitizer parses HTML as a
document with `parse5`.

### Sanitization contract

Sanitization runs on this device before any untrusted HTML reaches WebKit,
including cached HTML and before discovery of resolvable CID image references.
It uses explicit element, attribute, CSS-property and URL allowlists. Parse HTML
as a document; malformed markup cannot escape cleaning. Cancelled preparation
stops without revealing a stale presentation.

The existing reviewed rich-rendering contract admits these passive elements:
`a`, `b`, `blockquote`, `br`, `caption`, `center`, `cite`, `code`, `col`, `colgroup`,
`dd`, `div`, `dl`, `dt`, `em`, `h1` through `h6`, `hr`, `i`, `img`, `li`, `ol`, `p`,
`pre`, `q`, `s`, `small`, `span`, `strike`, `strong`, `sub`, `sup`, `table`, `tbody`,
`td`, `tfoot`, `th`, `thead`, `tr`, `u` and `ul`. Preserve paragraphs, lists,
formatting and table reading order. Active or unsupported elements cannot become
executable output. Remove scripts, event handlers, forms and their controls,
frames, embedded objects, author metadata including refresh, `base`, SVG and
MathML, external stylesheets and author `style` blocks; only the responsive subset
below survives, restated as app CSS.

The passive attribute boundary is:

| Elements              | Allowed attributes                                                                                          |
| --------------------- | ----------------------------------------------------------------------------------------------------------- |
| All admitted elements | `dir`, `lang`, `title`, filtered `style`; consume `hidden` to exclude hidden content                        |
| `a`                   | Vetted `href`; app-enforced `rel="noreferrer noopener"`                                                     |
| `blockquote`, `q`     | `cite` restricted to `http` and `https`, never fetched                                                      |
| `col`, `colgroup`     | `align`, `span`, `valign`, `width`                                                                          |
| `img`                 | `alt`, `height`, `width`, sanitized `cid:` source or an app-generated opaque marker                         |
| `li`; `ol`; `ul`      | `value`; `start` and `type`; `type`, respectively                                                           |
| `table`               | `align`, `border`, `cellpadding`, `cellspacing`, `role`, `summary`, `width`                                 |
| `td`, `th`            | `abbr`, `align`, `colspan`, `headers`, `height`, `rowspan`, `valign`, `width`; `th` may also retain `scope` |

Drop other attributes, including `on*`, `srcset`, background URLs and sender-supplied
application markers. Attribute values still require validation; an allowed name
does not authorize an unsafe value or URL.

CSS comments are removed outside strings and unquoted URL tokens, preserving
escapes and token boundaries so hidden images never become eligible for download. Values containing an unresolved CSS function outside quoted strings, such as
`calc()`, are removed. Plain `rgb`/`rgba` and `hsl`/`hsla` border colors and quoted
font names containing parentheses remain allowed; nested functions are removed.
Other color functions, including `hwb`, `lab`, `lch`, `oklab`, `oklch`, `color` and
`color-mix`, are removed. Colored borders remain subject to the same spacing
bounds, including when the color and width have no separating whitespace.
Repeated declarations of the same property resolve importance before source
order: the last accepted value wins at equal priority. Validate supported hiding,
size and offset values before choosing that winner; invalid important values
cannot block valid normal ones. Source acceptance and output retention are
separate: valid unretained values such as `display:flex` or viewport font sizes
still replace earlier declarations. Hiding accepts WebKit display keywords and
outside/inside pairs, visibility keywords, numeric/percentage opacity (including
exponents), CSS-wide resets and bounded constant `calc`, `min`, `max` and `clamp`
opacity arithmetic, with at most 64 scalar values and nested groups. Calculations
with layout units, variables or other functions remain outside that supported
grammar.
Retained styles drop importance annotations; shorthand/longhand ordering,
normalization and label inspection use the resulting emitted CSS.

A backslash escape never ends a quoted string or declaration. Declaration names and the importance marker are
read with escapes decoded after recognizing the source tokens. An escaped value
counts only when it is one source identifier whose decoded spelling can be
emitted as an identifier; escaped whitespace and punctuation never become CSS
syntax, and an escaped digit never forms a number. An escape in the importance
identifier does not invalidate a literal numeric value. Values with decoded
delimiters or quotes are not emitted. Hex escapes consume
up to six digits and one following CSS whitespace character; escaped newlines
inside strings are continuations. Inline styles are tokenized and parsed as CSS
Syntax Level 3 component values with `@csstools/css-tokenizer` and
`@csstools/css-parser-algorithms`, then split into declarations at semicolons
outside strings, URL tokens, functions and parenthesis, square-bracket or curly
blocks, as WebKit reads them; mismatched closing brackets do not end an open
block. A declaration starts with an identifier and a colon. A declaration with a
bad string or URL token, or a string the end of the attribute interrupts, is
removed. A declaration that nests blocks or functions more than 512 levels deep is
removed before parsing; other declarations in the style still apply.
`packages/mail-core/test/webkit-css.json` records how macOS WebKit reads
every sanitizer fixture style and adversarial CSS, and a test compares the parsed
declarations with it. Properties WebKit sets that the parser omits must match a
reviewed list in `webkit-css.test.ts`, so a newly unaccounted property fails even after
rerecording. When adding fixture styles, also add their `style` entries
to that JSON file; the recorder reads that list rather than collecting fixtures.
After adding entries or changing the parser, rerecord it on a Mac with
`pnpm --filter @private-email/mail-core record:webkit-css`. Filtered inline CSS may preserve borders and border spacing/collapse, display,
font family/size/style/weight, dimensions and min/max dimensions, letter spacing,
line height, margins, padding, alignment, decoration, indent, text transform,
vertical alignment, white space and word wrapping/breaking. Both property names
and values are checked. Remove `url()` values, `@import`, executable expressions,
external fonts, clipping and other unapproved declarations. Remove sender-defined
foreground and background colors, including legacy color/background attributes.
The app controls both colors together so stripped backgrounds cannot hide text.
One exception keeps buttons recognizable: a visible `td` or `th` whose only content is one
link without images keeps its opaque hex `background-color`, `background` or
`bgcolor`, and the app paints the label black or white, whichever contrasts more,
so it reaches at least 4.5:1. That holds only inside the cell, so app CSS placed
after every restated media rule resets indent, letter spacing, line height and
size limits on the cell, and margins, vertical alignment and sizes on everything in it; the cell
then grows to hold its label at every width. Gradients, images and other
backgrounds stay removed.
Author `style` blocks for screen contribute only `@media` rules whose queries are
`max-width` in pixels and whose selectors are element names, classes or both. Their
declarations pass the same property, value and bound checks as inline styles, minus
`display`, `visibility` and `text-decoration`, so they never hide content, change
colors, backgrounds, link decoration or position. The sanitizer resolves the
cascade itself, for at most 256 rules, 512 selectors and the three widest
breakpoints, and restates each element's narrower style on an app-generated class, named by the
element's place in the parsed document so a remote image loaded later never takes another element's, inside the app's own `@media (max-width)` rule; a value its bounds remove returns
to the browser's default. If a narrower
pass would show or inspect different content, such as a link or hidden text, every
width keeps the base layout.
Image width and height preserve literal lengths, percentages and supported sizing
keywords, including `auto`, subject to the reader's sizing bounds below.
Unvalidated sizing functions and invalid values are discarded; discarded
declarations do not override HTML tracking-pixel attributes.
The rich document follows the app's Light or Dark appearance on every host with
the shared [DESIGN.md](../DESIGN.md#colors) tokens: the `surface/content`
background, `text/primary` text, `accent/ink` links and `text/secondary`
blocked-image placeholders. Links stay visibly underlined, as in plain text, even
where the sender removed or hid the underline, while retaining sender strike-through
and overline, so color alone never marks them. Every decoration the reader paints,
on any element including those inside links, uses the element's app-set text color
at the automatic thickness, so a sender's colored or thick line cannot mask part of
a label or an inspected address. It switches through `prefers-color-scheme`, so an
appearance change while a message is open restyles it in place, and the
isolated view's own background uses the same content surface, so neither
appearance shows a white canvas while it opens or scrolls. Matching the
appearance never restores sender colors or recolors image pixels.
Configurable reading appearance has no assigned slice.

Author-supplied `data:` URLs are not trusted image bytes. They are removed, as are
unsafe schemes and remote image sources. Only sanitized `cid:` references may
enter MIME resolution. Only the app may replace an admitted image with a local
`data:` source after validating its bytes. HTTPS remote-image references become
opaque non-loading placeholders, with destinations held outside the document.
HTTP and other non-HTTPS image sources are removed and never become consent or
retry references. Hidden preheaders, text below the reader's 4-CSS-pixel
legibility cutoff, and text made only of non-rendering format/combining characters
do not establish readability or mask an inspected address. The cutoff is
conservative: smaller text can still paint a smear. Body text continues to follow
Dynamic Type. The reader normalizes sender text sizes around this cutoff,
retains ordinary relative scaling, and pins the root font size to 16 pixels for
`rem`. Sender viewport and font-metric size units (`vw`, `vh`, `vmin`, `vmax`,
`ex`, `ch`) are removed; percentages and `em` remain supported. Placeholders use
their emitted size rather than the source image's discarded font styling.
Sender styles cannot pull content over other content, where an opaque image or
button fill could hide the reader's text
([#2029](https://github.com/unwired-dev/product/issues/2029)). Every negative
margin and text indent, inline or in a media rule, becomes zero, so hanging
indents no longer hang. Text wraps inside its box: `white-space: nowrap` becomes
`normal`, `pre` becomes `pre-wrap`, and only `overflow-wrap` values that still
break a long word remain, so short no-wrap runs such as dates and prices can
wrap in a narrow reader. Text also stays inside the box that holds it
([#2204](https://github.com/unwired-dev/product/issues/2204)). Outside tables, a
fixed height becomes a minimum height the content can grow past, and a maximum
height is removed; table boxes already grow to their content, and images keep
their heights. An element holding text whose line height is shorter than its font
gets a line height of 1.2, the system font's normal spacing, while image-only
lines keep a zero line height, so
sliced-image tables stay seamless. Inside a box with a sender width, widths and
minimum widths are bounded by that box, content-sized widths are removed and an
inherited width fills the box. Offsets inside such a box stay within it too
([#2209](https://github.com/unwired-dev/product/issues/2209)). The sanitizer
estimates, at the reader's narrowest width, how much of the box each descendant
leaves. When an element's horizontal margins, borders and paddings, including
the browser's default list, quote and definition indents, would leave less than
one glyph (its font size), they become zero. An element's widths are bounded by
what its kept offsets leave of the box, and an inline block without a width gets
that as its maximum width. A text indent or letter spacing, its own or inherited,
that would leave less than one glyph also becomes zero. Offsets in viewport units
have no bound at the narrowest width, so inside such a box they always become
zero. Tables and glyphs stay inside such a box too
([#2213](https://github.com/unwired-dev/product/issues/2213)). A table's width
is bounded by what its margins leave of the box, and each column gets an equal
share of the box after the cell spacing, which becomes zero where it would leave
less than one glyph per column. Cell offsets, including `cellpadding` and the
`border` attribute, are fitted to the cell's share. Other elements with a table
display become blocks. A word with more glyphs than fit on a line of its box, at
one font size per glyph, is wrapped in a span with `overflow-wrap: anywhere`.
Text with a font larger than its box shrinks to the box, but not below 4 px, and
a box narrower than 4 px that holds text gets `min-width: 4px`. A descendant
that was at least 4 px before the fitting stays at least 4 px.
A table squeezed below its minimum content width can still overflow one cell into
the next. Large positive margins and indents (at least 320 CSS
pixels after unit resolution) are normalized to zero, and padding or border-width declarations with a token of at least 320
CSS pixels are removed, because they can push a label past the reader's right
edge or below the viewport. This includes vertical sides and table border spacing.
Large letter spacing and vertical alignment offsets are reset, and line heights
of at least 320 CSS pixels become normal line spacing. Widths and minimum widths
of at least 320 CSS pixels are bounded by their containing block, preserving
ordinary desktop widths when room permits. At most four consecutive line breaks or rules are kept between readable text or
visible images, including newlines preserved by `pre` or `white-space` styles,
and share a conservative 160-CSS-pixel spacing allowance, so tall lines or large text
keep fewer breaks. Smaller inline children cannot reduce an ancestor's line-height
charge. Line-height expressions and font-metric or viewport units are removed
before rendering. Rules use ordinary vertical geometry: zero height and padding, half-em top
and bottom margins, and one-pixel top and bottom borders; their charge includes
that box and the preceding line. This may reduce intended blank lines in large
headings, or thick and padded dividers. Ordinary two-break body spacing remains.
When a retained sender font family uses `normal` line height, its metrics are
unknown to the spacing allowance, so spacer breaks are omitted while its font
and text remain. Explicit line-height factors and lengths retain their allowance.
Hidden text and non-rendering Unicode characters do not restart this allowance.
Inside links, empty containers and hidden images have no layout box and hidden text is omitted,
while descendants that restore visibility remain readable. Repeated empty
padding, margins and heights therefore cannot separate the rest of a link's text
from its label. Heights and minimum heights of at
least 320 CSS pixels are removed, including oversized table-cell height
attributes, and large bottom margins reset, so a tall spacer cannot push the
rest of a link's text below its visible label. Removed image heights fall back
to automatic sizing. This threshold is a readability policy; it can reduce
intentional large gaps, fixed-height banners and hero cells, and changes images
whose oversized CSS height deliberately altered their proportions. It does not
establish complete geometric visibility. Padding, wrapped lines and bidi layout can leave text
visible despite such offsets; they never justify discarding a painted label.
Trailing left-to-right margins remain intact. Margin normalization follows emitted declaration order and physical shorthand sides;
inner table roles retain their margin behavior. Automatic direction is removed,
leaving inherited explicit direction.
Descendants can restore readable text by resetting an inherited illegible font
size to a legible absolute or relative size, or declaring `visibility: visible`
or `initial` under a hidden ancestor; their text, links and inline images then
count as visible. Collapsed table rows, row groups and columns
still remove everything in them, including when collapse is inherited. Outside
links, hidden images retain normalized dimensions without fetching their bytes or adding a
readable placeholder. Restored visible images keep a visible placeholder when
their bytes cannot be shown. Links whose retained descendants contain no visible
content add no reader link control and do not consume the link limit. Visible
text, image placeholders and horizontal rules can still activate a link, including
descendants that restore inherited visibility.
Relative font sizes still scale a zero parent size to zero. Unsupported font-size
expressions and invalid values are removed before rendering and inspection. Zero
line height or maximum box dimensions alone do not clip overflowing text.

### Links and blocked remote content

HTML and detected plain-text links allow only `http`, `https`, `mailto` and `tel`.
A web link also needs a host that WebKit and Foundation read alike: a backslash in
its authority, an empty host or an unclosed IPv6 bracket leaves the text without a
link ([#3330](https://github.com/unwired-dev/product/issues/3330)). A message offers at most 200 links, in rich and plain
presentation alike, including the readable fallback. The fallback applies the
same limit even when one HTML anchor spans many paragraphs. Later anchors,
addresses and fallback link spans stay readable plain text without a link action
or link accessibility role.
Detected plain-text links preserve brackets required by IPv6 hosts and balanced
parentheses or brackets in URL paths. Sentence punctuation and unmatched trailing
closing brackets remain readable text outside the link.
Other sender schemes and automatic opening remain blocked. Sanitized anchors use
app-owned opaque navigation markers; their exact vetted destinations and visible
text remain outside the document for confirmation. Choosing a link shows its
exact full destination with **Open Link** and **Cancel**; system handoff occurs
only after **Open Link**. A queued link choice rechecks its body and reader owner
before showing any destination. A pending confirmation hides immediately when its message or mailbox changes,
even before the previous reader finishes closing. Confirmation is discarded when the body presentation
or Inbox owner changes, and the current ownership boundary is checked again
immediately before handoff. No link inspection needs a network lookup, backend,
persistence or URL logging.

On Mac, confirmation is a system alert sheet on the reader's window. The window's
selected mailbox and message gate the presentation, and the sheet closes without
acting when either changes. The full destination scrolls within the sheet when it
is long and can be selected. Escape answers Cancel. A flagged link makes Cancel the
default button too, and its Proceed reads as destructive.
Other windows retain their independent selections and confirmations.

On iPhone and iPad, confirmation is the system alert (`Alert` from `@expo/ui`),
whose message ends with the full destination. Cancel has the cancel role, so the
alert's dismissal answers it, and a flagged link's Proceed reads as destructive.
The alert closes without acting when its body or reader changes. When the system
closes it without a choice, the link is discarded as Cancel discards it, so
choosing a link again asks again.

The accepted link inspection additionally compares URL-like visible anchor text
with the destination and checks scheme mismatch, internationalized or numeric
hosts, embedded credentials, bidirectional controls and cross-site redirect-query
signals. A flagged link shows concise reasons and offers Cancel, Copy Link and
Proceed. Copy and Proceed recheck current access before revealing the destination.
Displayed web addresses with an explicit HTTP or HTTPS scheme, bare domains,
dotted-quad IPv4 addresses and bracketed IPv6 addresses participate in the host
comparison, including an optional port, path, query or fragment.
Bare domains with a punycode (`xn--`) final label also participate, including
uppercase labels and the same port, path, query or fragment suffixes.
Equivalent percent-encoded host spellings and IPv4/IPv6 spellings compare as the same host,
both for displayed-address comparison and redirect-query warnings;
the exact destination remains unchanged. Displayed addresses and redirect-query
targets end their authority at a backslash, as WebKit does, and a target whose
authority holds a backslash counts as another site, as does a displayed address
written with backslashes for its scheme's slashes. Ordinary version, time and date labels
and displayed addresses without a host do not produce an address-mismatch caution,
unless a backslash could give them one.
An admitted image's description labels its link only when the link paints no text,
so it cannot mask a painted address; placeholder descriptions are painted and
count as link text. The readable fallback keeps every description.
An unflagged link is never labelled safe. The exact destination goes to the
system; its subsequent redirects are outside this inspection.

**Remote Message Content** stays blocked without authorized retrieval. Preserve
image descriptions and non-loading placeholders and visibly explain that images
are not loaded. Known **Tracking Pixels** remain blocked even if other images are
authorized. Zero-dimension and declared 1×1 remote images are rejected using HTML
and inline CSS dimensions, including max dimensions and CSS overrides.

[#763](https://github.com/unwired-dev/product/issues/763) loads remote images on
request. Only a visible, non-tracking image whose source is printable-ASCII HTTPS
without credentials, a backslash in its authority or an unclosed IPv6 bracket becomes a loadable reference; its exact source stays outside
the document. Other
sources, including plain HTTP and internationalized host names, stay placeholders.

- **Policies.** The **Remote Content** group in Settings' **Privacy & Data**
  chooses **Ask** (the default), **Never** or **Always Load** for this device, and
  each Gmail mailbox's row there can use the device setting or its own choice, each
  from its row's native pop-up menu. Choices stay on this device in its
  local defaults and are never synchronized; unreadable settings ask. Until the
  saved choices are read at launch, readers show no remote content and offer no
  **Load Images**, so a saved **Never** is never preceded by Ask's cache restoration.
- **Cache-only restoration** considers every nearby source, even when earlier
  sources only missed the cache. A viewport change withdraws the old sources.
- **Ask.** While a message has unloaded remote images, the reader explains that
  loading them shows the sender the device's IP address and when the message was
  opened, and offers **Load Images**. Choosing it authorizes this presentation of
  this message only. Without it, the reader restores only what an earlier
  authorization cached and makes no request. Cache misses do not spend the network
  request budget. Another message, a later opening, or
  a cache miss needs consent again.
- **Never** shows no remote content, including content cached earlier, which stays
  until eviction or **Clear Remote Content**. Switching an open message's mailbox to
  **Never**, even briefly from another window, withdraws that presentation's Ask
  consent, as does showing the same Gmail ID from another Inbox; returning to **Ask**
  requires **Load Images** again.
- **Always Load** loads without asking.
- **Rich-view failure.** A reader whose rich view fails falls back to plain text and
  ends its remote requests; nothing they return is shown, cached or counted as used.
  Images no remaining rich reader displays release their shared image budget and
  cache eviction protection.
- **Viewport.** Under every policy, loading starts only for images within the
  visible range or one viewport above or below it. Queued work rechecks current
  eligibility before starting. A document taller than the 20,000-point view scrolls inside it, and only
  images inside the view count, and scrolling inside it brings later images near.
  A width change or a Fit Wide Messages change replaces the view and withdraws
  its images; the replacement brings its own near, and the old view's late
  scrolls are ignored.
- **Requests** run six at a time per message and twelve across the account. Native
  code owns the isolated HTTPS fetch outside WebKit, with no cookies, credentials,
  referrer, user agent or shared session. Any literal or resolved answer that is
  definitely not public, including well-known NAT64 (`64:ff9b::/96`) carrying
  non-public IPv4, refuses the host. An IPv6 answer that would read as private IPv4
  under any RFC 6052 NAT64 layout is never connected to, because a network may
  translate it to a private destination; the fetch pins a remaining public answer
  instead, such as a dual-stack host's public IPv4 address. A host with no such
  answer, typically IPv6-only, is refused and its images remain placeholders.
  Retrieval uses no
  proxy, requires TLS 1.2 or later and authenticates the original host. Each
  redirect repeats those requirements. A message makes at most 20 network-authorized source attempts, follows at
  most three redirects per attempt and has a 30-second loading deadline and a
  20 MiB total transfer limit, including rejected responses and framing. A single
  response body is limited to 5 MiB. Closing the last reader, changing its owner or
  withdrawing network authorization cancels queued and active work; later opening
  starts a fresh presentation. Mock scenario builds refuse every fetch.
- **Validation and display.** Fetched bytes are shown only as one complete
  supported image within the [inline image](#mime-inline-images) per-image bounds,
  as an app-generated `data:` source. Remote images share the displayed bodies'
  presentation budget after the message's inline images. The reader's CSP and
  isolation are unchanged. Images update in the existing document, preserving
  scroll position and link inspection. Hiding them restores their placeholders.
  A source refused by the destination checks, or whose bytes are not a valid
  image, stays a placeholder for the presentation. One that could not be shown
  yet because the shared presentation budget was full, or that failed because the
  server was unreachable or storage was locked, is tried again by a later request
  for it, such as scrolling or **Load Images**, within the attempt limit.
- **Cache.** Validated images are kept in the separate
  [Authorized Remote Content Cache](private-inbox-storage.md#authorized-remote-content-cache);
  a full cache still shows the image for this presentation.

The Inline Images decision below does not change the viewport rule.

### MIME Inline Images

Explicitly opening a message resolves every visible, sanitized `cid:` reference
within the per-message bounds and shared presentation budget below, without
viewport admission. Sanitizer visibility excludes hidden and non-rendering
content; it does not mean geometric visibility within the reader viewport.
This is the owner-approved rule recorded in the
[ADR 0029 amendment](adr/0029-sanitize-html-before-webkit-rendering.md#amendment--2026-10-06);
this is part of #605 rich presentation, separate from received attachment
controls in [#610](https://github.com/unwired-dev/product/issues/610).
Normalize Content-ID comments and surrounding folding whitespace (whitespace inside
an ID makes it unresolvable), URI-decode references,
and preserve MIME header literals. Search the selected MIME alternative first,
then its nearest enclosing related scope, then eligible outer scopes. Do not
traverse attachment-disposition or `message/rfc822` containers, or filename-bearing
attachment subtrees. An inline image leaf may have a filename; a filename-less CID
image sibling without a disposition in a mixed scope is eligible. Unreferenced,
hidden, zero-sized and non-rendering image parts, including those in cells of
collapsed table columns, are never fetched. Native table elements keep their
table display roles after sanitization. Table spans are normalized before
rendering and visibility inspection. Excessive table-layout work falls back to
retained readable text without resolving inline images. The sanitized document
nests no deeper than WebKit's 512-element parser depth, so WebKit keeps every
element inside its hidden or quoted ancestors. An element nested past it is
replaced by a space, and the rest of the message renders without exhausting the
call stack. Near the limit, wrapping and break-hint markup gives way to the text,
and a link or inline block that has no room for an underline wrapper is
underlined itself, in place of its own strike-through or overline. Conflicting normalized Content-ID values remain unresolved. Image parts with children and
descendants of unrecognized or conflicting MIME containers are never fetched.

Admit only complete, signature-valid, single-frame PNG, JPEG, GIF or WebP images.
The reviewed image bounds are 5 MiB per image, at most 20 attempts and 20 admitted
images, 20 MiB aggregate image bytes, at most 8,192 pixels on either axis, 16 Mi
pixels per image and 32 Mi pixels in aggregate. Every requested image reserves its
declared bytes against the 20 MiB aggregate before download, whether or not it is
admitted. Only the first 20 unique visible Content-ID references are collected for
resolution; later ones render as placeholders, and every occurrence still counts
toward the presentation budget. Check provider-declared sizes
before requests and bound received and decoded data. Missing, malformed,
unsupported or oversized parts remain placeholders without failing the readable
body. The presentation also shares a 20 MiB encoded-image-byte and 32 Mi-pixel
budget across simultaneously displayed messages; charge every resolved occurrence,
including duplicates, and release reservations when presentation ends, is
cancelled or fails. Inline Images are not viewport-scoped; references outside the
viewport remain eligible on that explicit open within these same bounds.
Count every independent reader, including multiple Mac windows displaying the
same message. Each reader admits its own prepared presentation; if adding a
reader would exceed the budget, images that do not fit remain placeholders only
in that new reader. Existing readers keep their document and position. Closing
one reader returns only its own cost, which the readers held back by the budget
then use without reopening, whichever message and Gmail or IMAP connection they
show; readers that were not held back keep their presentation. Removing a message
from the cached views, refreshing it to a smaller presentation or hiding Remote
Message Content also frees its display budget for waiting inline images. A stale
load or close from an earlier Inbox owner cannot change the current budget.

Save admitted inline bytes and their validated resolution state with the encrypted
body so later opens remain provider-free. A legacy entry without resolution state
must be checked against sanitized CID references before an explicit online
refresh. A cancelled explicit refresh remains cancelled. Speculative recent-body
prefetch never fetches Inline Images.

### Presentation, accessibility and fallback

Keep a stable loading placeholder until sanitization, styling and initial WebKit
layout finish, then reveal one representation. A cache hit must not flash plain
text before switching to rich HTML. Preserve the reader's text position when
content resolves and reserve validated image dimensions when available.

Measure content size after navigation finishes using only the application-owned
`callAsyncJavaScript` script in `WKContentWorld.defaultClientWorld` on both hosts,
with page JavaScript disabled. Fit the view to the detail column and bound its
height. Invalid or failed measurement uses the retained readable-text fallback.
Normal-height documents stay pinned to the top of WebKit and use the
reader's outer vertical scroll; horizontal overflow cannot introduce a second
vertical scroll. Desktop-width tables and blocked image placeholders narrow to
the column. Text wraps with `overflow-wrap: break-word`, so a narrow table cell
never splits a word such as a button label. URL-like runs of printable ASCII
longer than 24 characters, containing `/`, `?`, `&` or `=`, may break after each
punctuation character and at least every 24 characters, so they do not widen a
table past the column; other words, scripts and emoji never split. Content that still needs more width, such as unwrappable text,
scrolls horizontally inside WebKit instead of being clipped. **Fit Wide Messages
to the Screen** in Settings › Reading, on by default on iPhone, iPad and the Mac, shrinks
such a document to the column instead: each measurement scales the body in place
with an app-owned CSS `transform` at the unscaled width ratio, so text shrinks
evenly, below WebKit's minimum font size, and an authorized image refits the
document without reloading it. With it off on the Mac, horizontal
mouse-wheel or trackpad scrolling moves the message sideways while vertical
scrolling still moves the reader. Only a document
above the presentation height cap scrolls vertically inside WebKit. The reader's cap is 20,000 points on both hosts, and a
document above it stays fully reachable by scrolling inside the view.

Rich and plain text remain selectable. VoiceOver can read content in order,
identify links and image descriptions, and reach confirmation and retry actions.
A blocked image without a description shows and reads **Image not loaded** in the app's
language, kept to one line within the sender's image size. Text respects supported accessibility sizing. Links have an accessible
name and a keyboard activation path; a separate underlined control after the message,
named by the link's text or else its destination, provides it. **Try Again**, **Open Link**, **Cancel**, and any flagged-link actions
are focusable. iPad Full Keyboard Access and Mac keyboard navigation can enter,
read, scroll, activate links and leave the rich view without a focus trap.

Plain-text bodies render as selectable readable text with preserved line breaks
and vetted URL detection. Missing HTML, an empty sanitized result, sanitizer
failure, unavailable isolated rendering, WebKit load failure or content-process
termination use retained readable text as the terminal fallback for that
presentation; a later presentation of the message, such as one with newly
downloaded images, renders again. Release HTML and image reservations on failure. Never fall back to unsanitized HTML or relax
isolation to make a message render. If no readable text remains, show the empty
body state rather than an indefinite loader.

### Recent-body prefetch

Prefetch begins after **Initial Mailbox Availability**, without delaying the
first usable newest-50 list. It follows committed synchronized metadata, can
continue as later Inbox pages commit and recomputes selection at later
synchronizations. It does not require completion of all metadata work. Use one
reference instant per synchronization selection, not a moving per-message clock.

The general rule selects at most 500 distinct messages per connection across
Inbox and Sent Mailbox in the inclusive interval from that reference instant
minus 30 days through the instant. Order by newest applicable timestamp first,
then ascending **Stable Provider Message Identity**. A message in both roles
counts once using its later applicable timestamp. For #605, select only the
currently cached newest 200 Inbox entries using their received timestamp;
there is no extra listing to discover 500 bodies, Sent query or historical scan.
Exclude Spam and Trash even when they also carry `INBOX`. Future-dated and older
messages are outside the window. Each [mailbox](#gmail-mailboxes) selects its own
working set from its own cached Inbox. Sent and pinned-Thread expansion have no
assigned scope in this slice, and advanced Profiles are deferred.

Each connection has at most one speculative prefetch/historical-work lane. All
body pipelines together permit at most two concurrent loads per connection and
four account-wide, shared across windows, explicit opens and prefetch. A provider
may lower only its own limit if its transport cannot safely multiplex. Explicit
opens and visible reader content take priority; speculative work yields immediately,
and interactive requests can overtake or cancel queued speculative requests.
The remaining general priority order is authorized remote images, then speculative
prefetch/historical work. No mail-loading task creates an account-wide busy state
or disables navigation or interaction with already available mail.

Prefetch requires MIME metadata within its budgets and wholly well-formed
Content-Type and Content-Disposition values; anything else keeps the body on demand. Mail with malformed MIME parameters
can still be opened explicitly when its body type is readable. Prefetch saves
readable body text and any decoded HTML alternative, not attachments
or Inline Images. Gmail first checks body-free Content-Type metadata and fetches
only single-part `text/plain` or `text/html` messages. If the optional header is
absent, use the provider payload MIME type. Multipart or attachment bodies remain
on demand; speculative fetching must neither request nor receive their embedded
resources. An encrypted exclusion marker avoids repeating the preflight for an
unchanged excluded message. Refuse that marker if admitting it would evict a
protected readable body. A later changed revision is eligible for reevaluation.
Exclusion markers saved before #608 may report their messages as saved until
their bodies are downloaded and cached. Newly saved markers report that the body needs downloading.

Offline or network loss stops provider prefetch; cached reading remains usable.
Cache-only registration permits reads but no prefetch, cache write or pruning
until registration verifies again. Authentication failure stops authorized provider
work and uses **Gmail needs your permission again**, whether prefetch, inline-image
resolution for a cached or opened body (whose readable text stays shown) or an
explicitly opened body met the rejection, so the Inbox offers **Allow Gmail Access**.
An overlapping metadata synchronization keeps that notice; the next load after
authorization can recover the Inbox, retry unavailable bodies and resolve pending
Inline Images in already shown bodies.
Gmail quota/rate-limit and
server failures pause speculative work and follow the existing retry/activation
path without a tight retry loop. A usage-limit 403 must not trigger reauthorization;
see [Gmail's usage limit](#gmails-usage-limit).
Ownership changes, Inbox closure and removal invalidate speculative work and
fence late completions just as they do explicit downloads.

Prefetch is entirely device-local. It uses only the authorized Gmail connection
and never asks Convex per message, uploads bodies or exposes mail activity to a
backend. Logs contain only allow-listed codes, HTTP statuses and decode paths,
never content, addresses, message identifiers, destinations or raw failures.

### Cache admission and eviction

The hard body-cache limit remains 500 MB device-wide, shared across windows and
connections. Count all stored body bytes, encrypted inline bytes and cache
bookkeeping toward it. Lists remain separate and are never evicted to admit a
body. Reserve capacity before publication and reconcile interrupted over-budget
state only when cache writes/pruning are authorized.

Each selection admits recent candidates in the working-set order above into a
cache-fitting protected set. Only candidates that fit receive protection. A
candidate may evict eligible bodies outside that set, but admitted candidates
from one selection never evict each other. If no eligible space suffices, refuse
admission and leave that body on demand until a later synchronization finds space.
Do not cycle through selected bodies by repeatedly evicting protected peers.

Evict eligible opened older non-pinned bodies first, then eligible non-pinned
prefetched bodies. Within a tier, use least-recently-read order with the current
opaque cache-entry identifier's lexicographic tie-break. The general final tier
is least-recently-read pinned-Thread bodies outside the cache-fitting protected
set; #605 has no pins and therefore no such tier. Opening a selected cached body
does not demote its protection or prefetch status. An oversized on-demand body
may be shown for the current open but is not saved.

A prefetched body leaving the 30-day/selected set loses protection and becomes
eligible for the prefetched eviction tier; leaving the set alone does not require
immediate deletion. A message leaving the cached Inbox and every other cached Gmail view
removes its saved body, including a late download that finishes after the metadata was removed. A failed
prune is retried at the end of the next successful synchronization, even after a
relaunch or when no metadata changes remain. A stale synchronization retries
rather than deleting bodies from a newer list. Pruning,
mailbox removal, sign-out and account removal retain the existing ownership and
cache-only fences. A valid cached body is not re-fetched just because it was
opened or selected for prefetch. Invalidate it only for a changed provider revision
or identity, security/rendering-version change, explicit reload or cache removal;
read-state and other metadata changes alone do not invalidate it. Damaged or
mismatched bodies read as absent and may be downloaded again.

### Unavailable bodies

The subject and sender show at once. On the Mac, while the body opens, the reader
shows **Downloading message…** with an activity indicator above four still
placeholder lines; VoiceOver reads it as one progress element
([#2348](https://github.com/unwired-dev/product/issues/2348)). On iPad it shows
**Downloading from Gmail…** (**Downloading from the mail server…** for IMAP)
above six still lines, and on iPhone a centred indicator above **Loading
message…**, each one progress element too
([#2395](https://github.com/unwired-dev/product/issues/2395)).

A body that cannot be shown says why, beside **Try Again**. On the Mac the
sentence and **Try Again** sit in a quiet banner, VoiceOver hears the sentence
once, and the two download sentences say "this Mac" instead of "this device".
On iPhone and iPad the banner is titled **Couldn’t load this message** after a
warning symbol, VoiceOver hears the sentence once (a message scrolled out of a
Thread and back stays quiet until its sentence changes or Try Again is chosen),
and the download sentence is
the frame's: **It’s still in Gmail. Check your connection, then try again.** on
iPhone, and **Gmail didn’t respond, so the message text isn’t on this iPad yet.
Nothing was changed.** on iPad, with "the mail server" for IMAP:

- **This message is not saved on this device, and Gmail could not be reached to
  download it.** This appears offline, or after a network, quota or server
  failure. Retry or the next eligible synchronization can download it again.
- **Gmail needs your permission again to download this message.**
- **This message is no longer in Gmail.** This one has no **Try Again**.
- Locked or unreadable storage shows the storage message, as the Inbox does.
- **This message didn’t open. Your saved mail has been kept. Choose Try Again to
  open it again.** This one also replaces a body that fails while it is drawn,
  on every host and for IMAP too, leaving the header and a Thread's other
  messages in place. The failure goes to opt-in
  [error reporting](telemetry.md), and **Try Again** draws the body again
  ([#3475](https://github.com/unwired-dev/product/issues/3475)).

Packaged keyboard, VoiceOver, native WebKit isolation and real Gmail qualification
remain required under the protected checks below. The earlier structured-text
reader's results do not qualify rich rendering, CID resolution or recent prefetch.

## Freshness across app lifecycles

The application, not a window or screen, owns Gmail synchronization
([#617](https://github.com/unwired-dev/product/issues/617)).

- **Mac.** Synchronization continues after the last window closes, and a
  reopened window shows the committed mail at once. Push wakes synchronize each
  routed mailbox. Every five minutes the running app verifies registration and
  synchronizes every open mailbox while it is the active application, because a
  wake can be dropped or delayed, and otherwise only while a usable mailbox has no
  current route. Activation still catches up. Explicit Quit ends it with the process. No helper
  process runs.
- **iPhone and iPad.** A background task asks iOS for refresh opportunities at
  most every 15 minutes. iOS decides whether and when each runs, and none runs
  after the person force-quits the app or turns Background App Refresh off.
  Each opportunity verifies registration before it reads Gmail. Becoming active
  always catches up, so the app never depends on background time. While the app
  stays active, a five-minute fallback poll keeps an open Inbox fresh; it stops
  when the app leaves the foreground.
- **Interrupted work.** Every opportunity resumes from each mailbox's committed
  checkpoint. One that the system suspends or ends repeats at most its
  uncommitted step, and the next activation catches up on mail it never reached.

**Push wake hints** carry only an opaque route. The handler reads that route and
synchronizes only its mailbox after registration verifies. That verification
keeps the Product Account and Trusted Device checks but verifies only the routed
connection with its provider: no other connection's grant is refreshed and no
IMAP server is logged into. A connection this process already verified keeps that
access; one it has not, as after a wake that launched the app, opens its saved
Inbox from the cache until the next activation or background refresh verifies
every connection. Gmail watch renewal, which refreshes every verified
connection's grant, also waits for that verification, and a Product Sign-In that
no longer confirms ends every connection's access as a full verification does.
Every other open
connection then shows its saved Inbox listing without reading mail from its provider, so counts
across every Inbox, such as the App Icon Badge's, stay whole. Those saved listings open
together behind one Trusted Device revocation check, so more connections don't add backend
queries to the wake. A wake does not wait for a connection that is busy, and leaves it out of that check: a
synchronization shows the saved listing itself, and after any other operation, such as an IMAP
folder read or Retry of a blocked Gmail change, the connection opens its saved listing behind its
own check once that operation ends. It never decodes,
keeps or logs Gmail's history ID or address, because the mailbox's checkpoint
says where to resume. A malformed hint, a route this device does not know, or a
route removed while verification runs, or whose mailbox was removed or needs Gmail again, reads nothing.

### Push wake routes

[#781](https://github.com/unwired-dev/product/issues/781) registers the routes.
Both hosts register for remote notifications at launch; iPhone and iPad declare the
`remote-notification` background mode. Native code keeps the APNs token. After
each registration verification with a verified mailbox, it registers that token
with the relay (`pushRelay:registerDevice`) under the verified Product Sign-In
session and Trusted Device credential. Every relay request carries both; the
device proof alone does not authenticate the Product Account.
For each verified connection without a current route, it then:

1. registers the connection with the relay using its Google identity token
   (`pushRelay:registerGmailConnection`);
2. asks Gmail to watch the Inbox (`users/me/watch`) on the configured Cloud
   Pub/Sub topic, with the connection's own access token;
3. verifies that watch (`pushRelay:verifyGmailWatch` with the history ID), keeping
   only the opaque route, expiry and nonsecret verification result.

A pending Pub/Sub proof keeps the route available for late wakes, retries at the
next verification, and leaves polling enabled. Only verified routes covering every
usable mailbox with a current registered device token suppress the Mac interval,
and only while the Mac app is not active.

The relay accepts Gmail notification history IDs as nonempty strings or
nonnegative safe JSON integers. It normalizes numeric IDs to strings before
matching watch proofs. Fractional, negative and unsafe numeric IDs are rejected;
large IDs supplied as strings keep their exact value.

The watch renews within a day of expiring, and each renewal also renews the
relay's record of this device. The identity token, access token, address and
history ID exist only in those requests; none enters JavaScript or is stored. A
build without a topic or an APNs registration registers nothing. A failed step
waits for the next verification, so routing never fails opening the Inbox; only a
revoked or deleted device ends it, with the usual purge.

The relay accepts an APNs token of 1 to 256 hexadecimal digits, the form the
hosts send, and stores it lowercase. It clears a device's route when APNs
answers `410`, or `400` with `BadDeviceToken` or `DeviceTokenNotForTopic`. A
Scheduled Send wake that reached no device is retried every minute until its
deadline, unless APNs rejected the token of every device it tried.

A newly received or rotated APNs token registers as soon as it arrives after
account restoration, including when restoration finished before the first token
arrived. Token changes leave stopped watches stopped during sign-out or deletion;
a later successful verification can resume them if removal was refused. A
revoked-device or deleted-account response to token registration clears local
access through the usual purge. Its next shared registration operation shows the
revoked-device or deleted-account notice and closes the retained account view.

APNs hands each background notification to a native queue, which keeps only a
Gmail hint's route. JavaScript reads one wake at a time, looks its route up
natively and passes it to the handler above. The system's fetch handler then
completes with new data, no data or failure. A wake JavaScript has not settled
within 25 seconds completes as failed. Route lookup repeats after registration
verification, so a route removed during that verification reads no mail.

Removing a mailbox first drops its waiting wakes. It then asks
`pushRelay:shouldStopGmailWatch` and stops the watch (`users/me/stop`) unless
another device's route still needs it. The credential and cache leave locally,
including offline; the opaque relay removal is saved with the Private Sync removal
intent. After that removal is acknowledged (or overtaken by a later addition), it
removes the route (`pushRelay:removeGmailConnection`). Removing the last route unregisters the device
(`pushRelay:unregisterDevice`). A route the relay cannot remove yet is retried at
the next routing or Private Sync restoration without the credential, and its watch
lapses. A mailbox another device removed through Private Sync stops its watch
before dropping the credential and tears down its route immediately. Sign-out and account
deletion stop each watch no other device needs before the backend removes this
device's routes; a removed device purges its routes with everything else.

## Received attachments

[#610](https://github.com/unwired-dev/product/issues/610) lists each opened message's
received **Attachments** below its body on iPhone, iPad and Mac. Each shows its name,
size and availability. Listing makes no separate attachment request; prefetch never
requests attachments. Gmail can include small attachment bytes in the full MIME
response required to open a body. Every Gmail Inbox response, including an attachment
download, is refused once it exceeds 40 MiB while it is received, separately from the
25 MiB attachment download limit below. The encrypted body cache retains only
attachment descriptors.

A Message Row draws `paperclip` in secondary text colour before its time when the
message has an attachment that isn't inline, and VoiceOver reads **Attachment** in the
row's label. [Microsoft rows](microsoft-mail.md#reading-the-inbox) take this from
Graph, and [IMAP rows](imap-mailboxes.md) from the same `Content-Type` rule as Gmail's.

Gmail's metadata reads name no parts, so a Gmail row takes the sign from the message's
top-level `Content-Type` header instead, which listing, history, search and Thread
reads ask for beside the envelope headers, with no further request
([#3479](https://github.com/unwired-dev/product/issues/3479)). A `multipart/mixed`
message shows the paperclip. The rule is approximate. A message that sends inline
images as `multipart/mixed` (as Apple Mail does) shows one, as does a mailing-list
footer that wraps the message, and an invitation's `.ics` part. An attachment inside
another container, such as `multipart/related` or `multipart/signed`, or a message
that is a single file, shows none. The reader lists the exact attachments once the
message is open. A row saved before the indicator shows none until Gmail lists the
message again.

- **Listing.** The list comes from the message structure Gmail returns with the
  body and is kept with the encrypted body, so it also shows offline. A body cached
  before attachment metadata was kept reads it from Gmail once, on its next online
  open; offline, that body shows no list. The same read keeps the message's From,
  Reply-To, To, Cc, Date, Message-ID, In-Reply-To and References headers with the body,
  each at most 64 KiB, for [Reply, Reply All and Forward](drafts.md#replies-and-forwards).
  Larger values are omitted rather than truncated into a different address or identifier.
  Attachments are named or
  attachment-disposition parts outside the readable body. Inline Images the body
  resolves are not listed. Attached messages and their contents are not offered for
  download, even when their type declarations conflict. Containers are searched only
  when their declared media types are non-empty and agree, including Gmail's type
  and every Content-Type header when present. An ordinary file whose Content-Type
  header tokens conflict remains available as a generic file. Rows appear 20 at a time,
  with **Show N more** for the rest, so a message with thousands of parts stays usable.
- **Names.** Names drop path separators, control and direction-override characters,
  lone surrogates and leading dots. Names longer than 1,024 UTF-16 units retain only
  their first 960 and last 64 units before Unicode cleanup; dots in the retained start
  become underscores, so only the retained ending can supply a file extension.
  The cleaned name is shortened to 120 characters and 255 UTF-8 bytes when needed.
  That shortening keeps the final suffix when it has 1–16 characters without dots or
  spaces; otherwise dots in the shortened name become underscores, so an earlier
  suffix cannot become the file extension. An empty name becomes `attachment`.
  The shortened name is shown in the list and used as the saved filename, with
  surrounding whitespace removed on save.
- **Download.** **Download** reads the message again from that attachment's
  mailbox, at that mailbox's current generation. It downloads the attachment only if
  its position, name, type and size are unchanged. The download counts against the
  mailbox's body loads as an explicit open. The bytes are kept only when Gmail's
  base64url data decodes to exactly the declared size. Native code decodes and checks
  them again before writing the file. Attachments over 25 MiB are listed as **Too
  large to download on this device.** without a download action.
- **Cancel.** **Cancel** aborts the authorized Gmail transfer in progress. A file that native code was
  already writing is deleted when the write finishes.
- **Failure.** The row says why and offers **Try Again**:
  **Gmail could not be reached to download this attachment.** (offline, network,
  quota or server failure),
  **Gmail needs your permission again to download this attachment.** (the Inbox also
  offers **Allow Gmail Access**),
  **Gmail sent an incomplete or damaged copy of this attachment.**,
  **This attachment didn’t download. Choose Try Again to download it.**, or the locked-storage
  message. **This attachment is no longer in Gmail.** has no **Try Again**.
- **Attach.** A Downloaded Attachment also offers **Attach to New Message**, which
  copies its bytes into a new Draft through the mailbox's current generation, downloading
  it again first when it was saved in an earlier generation; see
  [Drafts](drafts.md#files-and-images).
- **Open and share.** A **Downloaded Attachment** offers **Open** and **Share**.
  **Open** shows the system **Attachment Preview** with Quick Look
  (`QLPreviewController` on iPhone and iPad, the Quick Look panel on Mac). Quick
  Look never launches another app or runs the file. On Mac, changing focus while the file is being prepared does not move its preview or share sheet to another window. If that window closes, presentation is refused. **Share** opens the system share
  sheet (`UIActivityViewController`, or `NSSharingServicePicker` on Mac) with only
  that file. Another **Open** or **Share** of the same attachment before the system shows
  its preview or share sheet waits for that one instead of presenting a second
  ([#2815](https://github.com/unwired-dev/product/issues/2815)). If the file is gone,
  the row offers **Download** again. Returning to the app renews the mailbox's
  generation, which leaves its Downloaded Attachments in place: **Open**, **Share**
  and **Save to Files…** still use them, so a second save after **Show** opened Files
  saves as the first did. One asked before the Inbox opens the renewed generation waits
  for it while the message stays open, then presents from the window it was asked in; if
  the Inbox fails to open it, the request fails and the attachment stays downloaded. An
  Inbox paused by Gmail's usage limit opens the renewed generation from its cache,
  asking Gmail nothing ([#3187](https://github.com/unwired-dev/product/issues/3187)).
- **Save to Files.** On iPhone and iPad the attachment's menu also offers **Save to
  Files…** ([#2469](https://github.com/unwired-dev/product/issues/2469), a slice of
  [#1681](https://github.com/unwired-dev/product/issues/1681)). It opens the system
  document picker (`UIDocumentPickerViewController` exporting a copy), so the person
  chooses the folder and the system settles a name already there. The saved copy is
  the person's file: it is not a Downloaded Attachment, and clearing Downloaded
  Attachments leaves it alone. The reader then shows a toast naming the folder and the
  copy's actual file name, with **Show**, which opens Files at the copy. Cancelling the
  picker says nothing. When nothing was saved, such as when no window could show the
  picker, the iPhone reader shows **Couldn’t save “name”** at its top and the iPad
  reader a toast, each with **Save to Files…** to try again; a file that is gone offers
  **Download** again. The system picker writes the copy; the reader shows and announces
  its result only during the same uninterrupted visit to the readable message that
  started the save. Leaving the message, the message disappearing, closing the reader
  or a storage lock ends that visit and drops the result, but never undoes a copy
  already saved.
- **Save As.** On the Mac the attachment's menu offers **Save As…**
  ([#2625](https://github.com/unwired-dev/product/issues/2625), a slice of
  [#1681](https://github.com/unwired-dev/product/issues/1681)). It opens the system save
  panel (`NSSavePanel`) as a sheet on the reader's window, named after the attachment;
  the panel confirms replacing a file already there. The app writes the copy, which the
  person owns like a copy saved to Files, and the toast above the search bar names the
  copy and its folder, with **Show in Finder**, which selects it in Finder. Cancelling
  says nothing. When writing to the chosen folder fails, the reader shows **Couldn’t save
  to** that folder beneath its header, or **Couldn’t save “name”** when no panel could
  open, with **The file was not saved.**; **Save As…** stays in the menu to try again,
  and a file that is gone offers **Download** again. The result follows the same visit
  rule as on iPhone and iPad.
- **Save to Downloads.** Once a Save As… copy lands in the Downloads folder, the Mac
  remembers Downloads for that Product Account's Profile, in this Mac's preferences only
  ([#2664](https://github.com/unwired-dev/product/issues/2664), the last slice of
  [#1681](https://github.com/unwired-dev/product/issues/1681)). The attachment's menu then
  offers **Save to Downloads** above **Save As…**, which writes a copy there without a
  panel and shows the same toast. A save to another folder neither remembers nor forgets
  Downloads, and nothing offers another remembered folder: the sandbox lets the app write
  only into Downloads without the person choosing the file. When the name is already
  there, an alert sheet on the reader's window asks: **Keep Both**, the default, saves the
  copy under the next free name as Finder numbers it (“name 2.pdf”), **Replace** overwrites
  the file, and **Cancel** saves nothing and says nothing. Leaving the reader withdraws the
  question. A failed write shows **Couldn’t save to Downloads** beneath the reader's
  header, and **Save As…** stays in the menu. The result follows the same visit rule.

Downloaded Attachments are plaintext so the system can preview them. They are
written under the app's private Application Support directory, in a folder per Mailbox Connection,
with a random name per file and complete file protection on iPhone and iPad. They
are excluded from backups and never uploaded. The store holds at most 250 MiB,
evicting the least recently used files before another save. A missing or evicted
file offers **Download** again. Their owner deletes them:

- closing the message's last reader, or a listed message leaving the Inbox and every
  other cached Gmail view;
- the Inbox closing or changing owner;
- removing the mailbox, sign-out, account deletion and device removal, which also
  delete the connection's folder in native code;
- relaunch, which deletes files left by an earlier process.

Attachments in an online Gmail search result outside every cached view have the same
explicit Download, Open and Share actions. Their downloaded files last only while
a reader stays open. If a listed message also appears in search, leaving the Inbox and
every other cached view deletes its downloads even while the search reader stays open; another explicit
Download acquires a new copy. Opening a result outside every cached view does not save its body
in the encrypted body cache.

A file still shown in Quick Look, handed to a share that has not finished, or being
saved with **Save to Files…**, **Save As…** or **Save to Downloads**, is
deleted after its reader closes, its message leaves the Inbox and every other cached view, or the Inbox closes or
changes owner only once that preview closes, the share ends or the save finishes.
It also stays through eviction and counts toward the 250 MiB limit. A download
that cannot fit without deleting a presented file fails and can be retried after
the preview closes, the share ends or the save finishes.

A file that **Forward** or **Attach to New Message** is copying into a Draft is
deleted after its reader closes, or the Inbox closes or changes owner, only once
that copy has finished or failed. On iPhone the composer replaces the reader, so
the reader can close before the copy finishes.
Removal, sign-out, deletion and relaunch delete it immediately.

Attachment controls ignore input queued for a reader that has changed or closed,
including a queued **Cancel** after another reader starts a new download.
A file saved before the mailbox was verified again is not presented; the row offers
**Download** again. If verification interrupts a download, the row also offers
**Download** again without reporting a storage failure or automatically retrying.

## Mailbox Sync Status

The cached list stays visible while Gmail work proceeds. A known network outage
during relaunch opens only the last verified mailbox's saved Inbox. No provider
read or cache update runs until registration verifies again. The account page
calls this **Saved Gmail Inbox**, rather than claiming verified Gmail access.
**Try Again** verifies registration before resuming synchronization. Rejected
grants, identity mismatches, unknown failures and pending removals cannot use
this cache-only path.

The Inbox reports:

- **Checking Gmail…** while synchronizing. An empty cache shows a progress
  indicator instead of an empty Inbox.
- **Gmail needs your permission again** after Gmail refuses the mailbox's grant.
  **Allow Gmail Access** runs Gmail authorization for the same mailbox and
  synchronizes again.
- **Gmail could not be reached** after a network failure, quota or rate limit, server
  error or malformed Gmail response. **Try Again** resumes from the last commit;
  so does the next activation.

### Gmail's usage limit

A 429, or a 403 whose reason is `dailyLimitExceeded`, `rateLimitExceeded` or
`userRateLimitExceeded`, pauses the mailbox's synchronization at Gmail's usage
limit ([#2488](https://github.com/unwired-dev/product/issues/2488)); it never asks
for authorization again. Saved mail stays readable, and changes made meanwhile are
saved and wait. When Gmail's message names a time (`Retry after <instant>`),
nothing synchronizes the mailbox before it, neither activation, refresh nor
**Try Again**, and synchronization runs again at that time. Registration
verification, which renews the grant and reads Gmail's profile, skips the
mailbox until then too, on activation, refresh, any **Try Again** and push wakes,
including while locked or unreadable storage hides the pause
([#2745](https://github.com/unwired-dev/product/issues/2745)). The mailbox keeps the
access this process verified, so changes made meanwhile are still saved, and a
mailbox this process has not verified opens its saved Inbox from its cache; the
automatic attempt at that time verifies it again. Gmail's time also outlasts the
Inbox closing, as when the Product Sign-In cannot be confirmed: a **Try Again**
that succeeds before it verifies the other connections only, and the connection's
Inbox reopens from its cache, still paused until that time, or verifies at once if
the time passed meanwhile
([#2748](https://github.com/unwired-dev/product/issues/2748)). The time stays only
with that connection as added: removing it, or authorization it needs again, ends
the pause. While any Gmail mailbox
is paused, full registration verification also skips push watch renewal, which
asks Gmail, for every connection. Otherwise activation verifies
the saved grant, as it does for every connection, and the same usage limit on
Gmail's profile, like a 429, keeps the saved Inbox open from its cache and asks for
no authorization
([#2502](https://github.com/unwired-dev/product/issues/2502)). Without a time, or with
one already past, synchronization tries again after one minute, doubling with
each limit in a row up to half an hour, and earlier when the person asks for
it; organizing changes still wait for that synchronization. Each of these
automatic attempts first verifies only that mailbox's grant again, as a
[push wake](#freshness-across-app-lifecycles) does, so a mailbox whose verification met the limit
synchronizes too. If that verification meets the limit again, the pause ends and the
saved Inbox stays open until a later verification: an activation, a pull, **Try
Again** or the app's periodic check. The
Inbox counts the day's limits for the status text. A completed synchronization ends
the wait sequence; a refused grant or removing the mailbox ends the pause, and
closing the Inbox ends a wait without a time Gmail named.

Locked or unreadable storage hides the cached mail, as the
[preview Inbox](private-inbox-storage.md#failure-behavior) does, and offers
**Try Again**. Without a connected mailbox, nothing is cached or shown.

## Boundaries

Every Gmail request, cache and body call names its mailbox and that mailbox's
current generation. Removing a mailbox, or verifying it again, invalidates its work
already in progress; stale work cannot read Gmail or repopulate a cache. An
Inbox whose synchronization a foreground restore invalidated keeps its mail shown
and synchronizes again at registration's next change, such as the restore's end,
unless another synchronization has started by then, so a restore that no Inbox
load follows, as when a new connection's Inbox opens while the app becomes active
again, cannot leave it checking forever. This adds no provider verification. One
mailbox's work never reaches another's credential or cache, including another
Google account that reuses the same address, which is a separate mailbox.

Gmail tokens and refresh credentials never enter JavaScript or Convex. Each Gmail
write changes only the selected message's labels or creates a user label from its
name alone. Message metadata and bodies stay
on the device and are never uploaded. Logs carry only allow-listed
codes, HTTP statuses and failing decode paths, never mail content or addresses.

Each saved body is sealed to its Google account, address and Gmail message ID. A
saved body that does not match the message being opened is discarded and downloaded
again, never shown. Bodies held in memory are forgotten with the rest of the open
Inbox's mail, and a download that finishes after its Inbox closed is dropped.

Removing a mailbox removes its cache and bodies and forgets its mail held in memory.
A synchronization that loses mailbox ownership stops and clears its displayed mail.
Sign-out, deletion and a removal of this device by another device remove every
mailbox's cache with the rest of the account's data. A mailbox's mail held in memory
is forgotten as soon as its Product Account, connection or address changes, its
grant is refused, or the Inbox closes, so another account or mailbox never renders
it, even from a synchronization that was still running.

Gmail reads do not ask Convex about this device. The removal check runs when a
synchronization opens or commits the cache, so the backend learns nothing about
per-message read activity. Every provider mutation first revalidates the Trusted
Device. Unavailable validation sends nothing; a revoked device purges local mail
and credentials. Whether a provider mutation or opening or saving the cache finds
the removal, the Inbox hands over to the account page, which explains
**This device was removed**; it never claims the purged data was kept.
The explanation survives foreground verification while the device stays signed
out. Explicit sign-out clears it, and a concurrent account deletion keeps its own
explanation.

## Deterministic evidence

The history journeys also run with the real native encrypted store using
`native/private-inbox/integration/history.zsh` on Mac. They cover 20,000 messages,
interruption and resume, offline scrolling, later changes and an expired history
ID while earlier mail stays visible. The runner needs the Mac signing identity,
team and `UNWIRED_STORAGE_PROFILE` described in
[storage validation](private-inbox-storage.md#verification). It supplies controlled
Gmail responses and reopens native storage for every operation. This proves the
shared Inbox and native persistence together; React Native bridge, iPhone/iPad
scrolling and live Gmail qualification remain separate checks.

In the [competing stores check](https://github.com/unwired-dev/product/issues/4244),
one Inbox store waits to save the last 100 of 300 messages. Gmail deletes the
oldest message, and a second store finishes the download before the first can
save its page. Reopening the shared cache offline and scrolling shows all 299
remaining messages once, newest first, without contacting Gmail. The test uses
simulated storage and controlled Gmail responses.

In the [expired page token check](https://github.com/unwired-dev/product/issues/4171),
the download pauses after 300 of 400 messages. On relaunch, the simulated Gmail
service rejects the saved token. The download starts over, and the Inbox still
shows all 300 saved messages when the new pass pauses after 100. After retry,
the Inbox lists all 400 messages once, in order.

In the [expired history ID check](https://github.com/unwired-dev/product/issues/4236),
Gmail deletes the oldest of 500 messages. The replacement download pauses after
300 messages. While the app is closed, Gmail marks a message on the third page
as read. On relaunch, all 500 saved messages remain available until the download
resumes at page four and finishes. All Mail then lists the 499 remaining messages
once, in order, with the read change intact. This check uses simulated Gmail and
storage.

In the [interrupted download check](https://github.com/unwired-dev/product/issues/4152),
the Inbox has downloaded 300 of 400 messages when Gmail becomes unreachable.
After an offline relaunch, scrolling back to the 300th message shows it as read
with one change pending, while Gmail still has it unread. Reconnecting applies
the change and resumes at the fourth page. The Inbox lists all 400 messages once,
in order.

The [interrupted save check](https://github.com/unwired-dev/product/issues/4240)
uses simulated Gmail and storage. If saving the third page fails, the Inbox
requests it again on relaunch. If storage saves the page but loses the reply,
the Inbox resumes at the fourth page. In both cases the newest 200 messages
remain available while the download is paused, and scrolling after recovery
shows all 400 messages once, newest first.

The label recovery test (#4168, #4262) pauses after downloading 300 of 400
messages. Gmail moves an older message from Travel to Receipts, but the reply
is lost and the move stays pending. While the app is closed, the user adds
Work to that message in Gmail and moves a second older message from Travel
to Receipts. On relaunch the store clears the pending move without a second
write and resumes at the fourth page. Scrolling both labels makes no Gmail
requests. Both messages appear once, in order, in Receipts and neither appears
in Travel. The first keeps Inbox and Work. The test uses controlled Gmail
responses and simulated storage.

In the shared mailbox test (#4162, #4252), two synthetic Gmail connections have the same
message IDs. One download pauses after 200 messages while the other finishes and
shows its oldest message. Retrying the first resumes at the failed page without
contacting the second. The unified Inbox then lists each older message once under
its own connection. After both messages have been opened, each reopens from
simulated storage with its own text and no Gmail request. When Gmail reports
one message deleted, only its row and saved body disappear.

In the [reauthorization test](../packages/mail-core/test/mailboxes.test.ts)
for #4248, Gmail refuses access after 300 of 400 messages. Verification closes
that Inbox while the second mailbox receives new mail. Authorizing the same
mailbox again resumes the download at page four. Scrolling shows all 400 messages
once, newest first. The test simulates Gmail, authorization and local storage.

The unified Trash test (#4175) uses two synthetic Gmail connections with the same
message ID. Gmail moves one message to the Inbox but loses the reply. Reopening
the simulated cache shows a pending change only on that connection. Synchronizing
clears it without a second write and leaves the other message in Trash.

In the queued move test (#4256), the download pauses after 300 of 400 messages.
Moving the 300th message to Travel hides it from the Inbox while the move waits.
Gmail deletes Travel, creates another label with the same name and marks the
message as read. On relaunch the Inbox reports the rejected move and resumes
at the fourth page. The new label receives no move. Scrolling lists all 400
messages once, including the read message, without another Gmail request.
The test uses simulated storage and controlled Gmail responses.

The shared integration tests drive the real synchronization through a controlled
Gmail API and mailbox cache (`@private-email/mail-core/testing/gmail-mailbox`).
They cover pagination, relaunch with history only, interrupted pages and commits,
expired history, authorization and retry classification, competing stores,
mailbox reselection and log privacy. Views other than the Inbox (#1004) cover label,
All Mail, Spam and Trash membership, history across relaunch without listing again,
Move to Inbox and moves out of a label, moving to the current label, a failed view
read and its recovery, history replay after an interrupted listing resumes across
relaunch, removed labels, the bound of eight views and the listing that refills a full view. The #605 body reading cases cover:

- untrusted HTML sanitized into the CSP-bound document, with vetted links, sender
  colors and remote loads removed, tracking pixels dropped and hidden preheaders
  excluded;
- plain text, Latin-1, Czech `windows-1250` and `iso-8859-2`, separately served parts, partial-body rejection, plain
  fallback and forwarded-part exclusion;
- a Sent reply loaded through Thread history whose separate body download is
  shorter than the message declares (#4103). With synthetic Gmail, the store
  reports a download failure for that reply and caches no partial body. The
  Inbox message stays readable. Retrying the reply returns both the full text
  and the version with quoted history collapsed, all from one Thread lookup;
- inline images within their bounds (animated, oversized, truncated, hidden and
  unreferenced parts refused or never fetched), kept for provider-free opens and
  resolved later for bodies cached without them; explicit opens resolve all
  visible, sanitized CID references without viewport admission;
- an Inbox message and a Sent reply fetched through Thread history reuse the
  same Content-ID and attachment ID in synthetic Gmail (#4115). With both
  messages open, each rich document contains only its own image bytes.
- the image budget shared by displayed bodies and independent readers of the
  same message, stable existing documents when another reader joins, and
  owner-generation fencing of reservation mutations and reader closure;
- recent-body prefetch: selection, the Content-Type preflight and exclusion
  markers, the eviction tier and protected set, two concurrent loads, and
  authentication failure;
- link inspection signals;
- a Sent reply loaded through synthetic Gmail Thread history (#4111). Loading
  images from the collapsed reply fetches only the new image. Loading the full
  reply then fetches the image in the quote. The collapsed reply still omits
  both the quoted text and its image. This checks mail-core without a native
  reader or live requests.
- remote content (#763): HTTPS references and markers without tracking pixels or
  plain HTTP sources, cache-only restoration before consent, one fetch per source
  after it, invalid and refused images left as placeholders, per-message cache
  scoping, the displayed resources each commit protects, six requests per message
  and twelve account-wide, and the device and per-mailbox policies;
- offline reopening, failures and recovery, mismatched cached bodies, removal with
  a message or mailbox, and late results after the Inbox closes;
- an offline restart after reading a Sent reply through Thread history without
  opening Sent (#4105). Only the Inbox message's body enters the cache. It reopens
  without a download while the Thread read fails. On retry the readable reply
  rejoins the Thread once. This test uses synthetic Gmail and storage;
- Thread history across two synthetic Gmail connections with the same Thread and
  message IDs (#4014). When one connection loses an archived reply, its body
  reports missing and the next complete Thread read drops it. The other
  connection keeps its own reply and readable body;
- two readers opening the same unread copy of an archived message loaded through
  Thread history (#4085). The store sends synthetic Gmail one read change. After
  a fresh Thread read, the archived message is read and its Inbox reply is still
  unread. If Gmail later marks a message unread, opening it from the refreshed
  All Mail history marks it read again even when the Thread still holds the old
  copy. These store tests use synthetic Gmail without native windows;
- archiving a reply that synthetic Gmail lists in both Inbox and Sent (#4135).
  Only the original message stays in Inbox. Sent keeps the reply and its
  recipient. Opening the Thread from the reply lists both messages once,
  newest first, before and after refreshing the mailbox and rereading the Thread;
- attachment cleanup when a complete Thread refresh drops two deleted Gmail
  replies (#4045). With both readers still open, the store discards one file
  on refresh and the other when the synthetic save returns. This test exercises
  mail-core with synthetic Gmail and storage, without a live account or native files;
- two open messages in one Thread fetching the same remote image (#4107).
  When a complete Thread refresh drops the deleted Sent reply, only its request
  stops. The Inbox message displays the image and only that message caches it.
  This test uses synthetic Gmail and a simulated image server. It does not
  exercise live Gmail or native transfers;
- received attachments (#610): listing names, sizes and availability without
  attachment requests, oversized attachments, safe names, exact-byte downloads,
  incomplete and undecodable data, transfer-abort propagation, cancellation including during the native save,
  interrupted download and retry, refused grants, removed messages, a file the device
  no longer has, legacy bodies without metadata, deletion on reader close and Inbox
  forget (including closure during a pending body refresh), and isolation and removal
  across two connections that reuse message IDs. Host adapter tests use the real
  stores with a synthetic native boundary to verify transfer cancellation and retry
  when AbortSignal lacks modern convenience methods.

Organizing tests cover every action's Gmail labels, changes kept through an outage
and relaunch, lost responses, refused and repeated changes, Undo after Gmail
confirmed a trash, labels changed in Gmail, changes bound to their mailbox, intake
during a blocked history read, lost local save replies, changes saved under each
step of a long listing and during action preparation and settlement, mailbox
changes during conflict reopening, preserving labels on Undo, changes made to several
messages at once with their one notice and Undo, five-attempt
stopping and resolution, revoked access, and the cache upgrade. Label creation tests
cover creating and applying a label, refusing duplicate names, a refused or unreachable
Gmail applying nothing, immediate and durable label publication during held synchronization,
catalog refresh races, stale-message rejection and access-loss recovery; the Mac component tests cover **Labels**: nested,
listed, same-case and refused names, Cancel and the failure sheet. Shared
registration tests cover queued foreground verification, concurrent sign-out and
deletion after a mailbox removal hand-off.

The synthetic Gmail test for #4093 moves a Sent reply found through search to
Trash. After a Thread refresh, the Inbox message and the trashed reply each
open alone. One Undo returns the reply to the Thread without adding it to
Inbox. Both messages appear exactly once after another refresh. Native and
live Gmail checks remain with #846.

The #606 shared tests drive two or three controlled Gmail mailboxes, which reuse the
same Gmail message IDs, through the app's composition of registration and mailboxes.
They cover the unified newest-first order with stable ties and one-mailbox views;
organizing that reaches only its own mailbox; one mailbox's refused grant leaving
the other usable until it is authorized again; removal during a running
synchronization forgetting only that mailbox's mail and changing nothing in Gmail; a
new Inbox for another Product Account; and at most two body loads per mailbox and
four across mailboxes, using explicit download-start signals; a single image budget
across readers from different mailboxes, with independent release on removal. Rendered journeys on both hosts add a second mailbox, add the
first again without duplicating it, switch between **All Inboxes** and one mailbox,
recover a refused mailbox while the other stays readable, and confirm a removal.

The [unified Archive test](../packages/mail-core/test/unified-mailboxes.test.ts)
for #4184 starts with the newest 200 messages each from Gmail and Microsoft
and one cached IMAP message. Scrolling reveals the 201st message from each
of Gmail and Microsoft without another provider request. All three messages
with the same timestamp appear once in connection order. An IMAP folder named
Archive without the special-use role stays out. The test uses controlled
provider responses. Scrolling beyond the IMAP cache remains open in #4183.

The same suite checks unified All Mail with controlled Gmail and Microsoft
responses (#4260). Scrolling past 200 messages from each connection reveals
one Gmail message with two labels and one message from a custom Outlook
folder named **Inbox / Deleted Items**. Each appears once in date order,
without another provider request. Gmail Spam and Trash and Outlook Junk
Email and Deleted Items stay out. This checks the shared stores without
live accounts or native scrolling.

The #617 shared tests drive two controlled Gmail mailboxes through application
lifecycles:

- the Mac interval synchronizing with no window open, and a reopened window
  showing the result without a Gmail request, including recovery from cache-only
  access after connectivity returns;
- no Gmail request after Quit, and relaunch reading only history after the
  committed checkpoint;
- a background synchronization suspended after its first page, then foreground
  catch-up after a missed wake, resuming from the committed page with no
  duplicates;
- a wake hint synchronizing only its routed mailbox, with its history ID neither
  committed nor logged;
- a wake that launched the app verifying only its routed connection with its
  provider, keeping a running app's other verified connections without renewing
  their watches, ending every connection's access when the Product Sign-In no
  longer confirms, and signing a revoked device out without contacting any
  provider;
- malformed, unknown-route and removed-mailbox hints reading nothing, including
  a route removed while verification is pending.
- a newly revealed unrelated connection remaining unloaded during valid or
  invalidated routed verification, then synchronizing on foreground catch-up.

The mobile host's headless-entry test loads its entry without mounting a Router
layout, restores a saved synthetic mailbox and observes the resulting committed
mail through the shared store. It also covers restricted scheduling and failure
to register a background task without an unhandled rejection or private error log,
a failed background refresh reporting failure with only a fixed diagnostic, and the
five-minute active-app poll synchronizing the real stores from a controlled Gmail
boundary while active, stopping in the background, resuming and disposing.

During #617 review, a signed simulator Release build with the background-task
modules passed the packaged synthetic open/read/relaunch journey on iPhone 18 Pro
and iPad Pro 11-inch M5 with iOS 27.0. This verifies launch and persisted sample
read state; simulator background tasks remain restricted.

The #781 shared tests settle host wakes through the real stores: a routed wake
synchronizes only its mailbox and completes once; unknown and inherited route names
complete as ignored; a failed or unreadable route lookup completes as failed without
logging the address or history ID; and a replaced reader stops. The shared interval
skips while wakes cover every usable mailbox and resumes when a route lapses or the
lookup is unreadable. Stopping during an asynchronous coverage lookup starts no
new refresh. Registration tests route after each verification with a
verified mailbox, never offline, never fail verification on a routing failure, purge
on a revoked one, and stop watches before sign-out unregisters the device and
before deletion. The mobile headless-entry test settles a wake that launched the
app. The Mac host test leaves new mail to its wake in the background, polls while
the app is active even with full coverage, and polls again when a mailbox loses its
route.

Real iOS background scheduling, APNs delivery and packaged Mac journeys with no
window open are pre-release evidence, as is a real Gmail watch, Pub/Sub and APNs
round trip through the dedicated Gmail test accounts.
Native wake delivery in #781 also requires mounted-screen journeys while
restored connections change. Shared-store tests do not qualify whether those
host updates independently trigger synchronization of unrelated mailboxes.

The #608 shared test searches two controlled mailboxes after an offline relaunch
that opens only their saved Inboxes, with no Gmail request: word, case and accent
matching, scoped and unified results, saved bodies against exclusion markers, opening
a saved result, and removal. Rendered journeys on both hosts search across mailboxes,
show each result's saved state, see a result become saved when held prefetch finishes,
open a result and see it saved after the reader closes, keep only the current answer when an earlier lookup replies late, and drop a
removed mailbox's results.

The #609 shared test searches two controlled mailboxes online through the native
Gmail request boundary: the request's query and page size, results across mailboxes
newest first, a second page from only the mailbox that has one, mail outside the Inbox
and trashed mail, opening an archived result without saving its body (also through a
synchronization), one mailbox's outage or refused grant beside the other's results, a
failed next page kept for retry, and storage locking or a removal while its search runs. The controlled
Gmail matches every word of `q` in sender, subject and content; Gmail's own operators
need the dedicated Gmail test accounts. Rendered journeys on both hosts search Gmail only on
request below the saved results, open an archived result in the reader without saving
it, drop the answer when the query changes, show one mailbox's outage beside the
other's and the saved results, search again, and discard a reply for a query that
changed while it ran, even after returning to that query or scope. The hosted native
suite sends search GET requests through the real URLSession transport with controlled
first and next pages, independent authorization/server refusals, and literal `+` and `&`
query encoding.
Real Gmail search semantics are pre-release evidence.

The synthetic Gmail tests for #4028 and #4059 delay a search until a complete
Thread read confirms a reply is gone. The older search cannot put the reply
in the Thread or the Inbox's held results, even if it found the reply first.
Results from other Threads and a newer search for a new reply still appear.
In #4079 the reply still exists, but the complete Thread read finds it in
Spam or Trash. The delayed search cannot put it back in the ordinary Thread.
A fresh search finds it again after Gmail restores it.
Native and live Gmail verification remain with #846.

The synthetic Gmail test for #4034 keeps the reader open while a complete
Thread refresh removes a deleted archived reply. Its body arrives after the
refresh and stays out of both the reader and the body cache. Native and live
Gmail verification remain with #846.

The synthetic Gmail test for #4121 deletes two replies while history is
expired. The Inbox drops the archived reply and its body when Gmail confirms
the deletion. A temporary lookup failure leaves the Sent reply readable until
a complete Thread refresh confirms its deletion. The Inbox message remains.

When synthetic Gmail returns HTTP 401 on a Thread refresh (#4145), the Inbox
reports that it needs permission again and keeps the Sent reply readable.
After access returns, synchronization alone leaves the Thread unchanged.
Retrying the Thread read adds the new archived reply once, above the Sent
reply and the original message.
Native and live Gmail verification remain with #846.

The attachment/search integration journey downloads and presents an archived
result without caching its body, preserves the file through ordinary synchronization,
and deletes it on remote or optimistic Inbox removal, last-reader closure and Inbox
forget. The cancellation journey also runs on an archived search result. Both rendered
host search journeys download, open and share that result and verify cleanup when
another message is selected. These use controlled provider and native presentation
boundaries; they do not qualify the system preview or share sheet.

Rendered host tests drive the isolated reader's configuration, measurement, link
cancellation and confirmation, flagged-link copying, keyboard link access and
WebKit failure fallback. They also cover the Inbox states, organizing from the
reader and a row with Undo, closing the reader after a row removes its message, a
device found removed reaching the account page's explanation, one announcement
across two Mac windows, the account page round trip, and two Mac windows over one
store. The #610 rendered journeys list a message's attachments, download, open and
share one, cancel a slow download, retry after Gmail fails, ignore queued Open and
Cancel input after the reader changes, and delete the file when the reader closes. The native Quick Look and share-sheet presentation, and a packaged
attachment journey, remain deferred: no packaged journey downloads an attachment yet.
Before release, check delayed **Open** and **Share** requests while another Mac
window gains focus, the original window closes, or the iPhone/iPad app moves into
the background during file preparation.
The owner-approved isolated client-world measurement and bounded all-reference
CID loading satisfy the amended requirements. Component tests exercise height
events and fallback; they do not alone prove native content-world isolation.
The patched native source, iOS Release and Mac Testing builds, and packaged
iPhone/iPad WebKit journeys supply the native evidence described below. Mac
runtime and protected accessibility qualification remain deferred.

The hosted native storage suite checks the Gmail path allow-list, the label
change's identifiers and body, a new label's name validation and body, query encoding,
cache revision and address rules, ciphertext, and removal on reselection and
purge. For bodies, it checks:

- sealing to the mailbox and message, and discarding of moved or damaged files;
- eviction of opened bodies before prefetched ones under a small limit;
- refusal when only protected bodies could make room, and oversized-body refusal;
- over-budget reconciliation when pruning;
- cache-only reading and listing without writing;
- removal with the message, mailbox or account.

All 34 tests passed on a fresh iOS 27 simulator before #606. #606 adds seven native
tests, bringing the suite to 41: connections deduplicated by Google account, mixed
authorization and reauthorization with the same account, removal of one connection's
credential and cache, the upgrade of a single-mailbox record and cache into one
connection, and descriptor removal and epochs through the synthetic Private Sync
boundary, including unreadable descriptions, remove/re-add before publication,
offline consent encountering a removal, interrupted cache cleanup with relaunch retry,
concurrent additions of one mailbox converging on one epoch, and bodies written before
Mailbox Connections counting toward the device-wide limit. The concurrency case
also checks competing recreations, read-back failure with relaunch, offline-grant
and address-update conflicts, a winning removal, and removal/recreation after a
successful write. Legacy-body checks cover later adoption and connection-scoped
listing and membership pruning. An offline authorization of a mailbox another device
published keeps it when the descriptor is unchanged since this device last read it,
and loses it when that descriptor was removed and added again meanwhile. An absent
observation cannot authorize adoption of a later descriptor. The suite also checks
that an address-update conflict or a later connection's failed publication cannot
discard a learned removal. Existing native tests now name each connection. For #608, the native cache test
also distinguishes an exclusion marker from a saved body and replaces it after
the body is downloaded.
Connections and descriptors written before epochs converge on one legacy epoch and
keep their connection, unless the mailbox was removed and added again elsewhere, and
legacy adoption keeps bodies already saved for the connection across opened and
prefetched tiers. It also checks concurrent legacy upgrades, first authorization
on another device, legacy removal intent against later incarnations, and retained
offline recreation after a legacy upgrade. #610 adds two tests, bringing the suite to
43: Downloaded Attachments are saved only with their exact declared bytes, under a
name confined to their folder, for the current generation and address, and are
deleted by discard, connection removal, removal of every cache and launch cleanup.
The tests also cover bounded storage with oldest-file eviction, cleanup after a
post-write ownership rejection, and attachment cleanup even when another cache
removal fails. A URLProtocol fixture drives the real URLSession transport through
response-length overflow, streamed overflow and cancellation; it does not contact
Gmail.
#781 adds six native tests through a synthetic relay and Gmail boundary: routing
with the device proof and only the opaque route, expiry and verification result stored, renewal within a
day of expiry, retry after an unreachable relay and purge on revocation; removal
stopping the watch only when allowed, removing the route, unregistering after the
last one, dropping waiting wakes and retrying an unremovable route; and the wake
queue handing JavaScript only the route, completing each wake once, failing at the
deadline and replacing a reloaded reader. They also cover pending proofs retaining
polling, partial registration teardown, renewal after a refused destructive operation,
offline removal deferring relay deletion until Private Sync acknowledgement, and a
synchronized removal stopping the watch before discarding its credential.
The routing and removal scenarios also cover first-token arrival after an earlier
unrouted attempt, rotation with saved routes before process-local mailbox
verification, unchanged-token routing, token callbacks during watch stopping or
pending account removal, and local purge after revoked/deleted token registration.
These exercise the native store with real Keychain persistence and synthetic
relay/Gmail responses. The hosted target does not compile the React Native bridge;
APNs callback dispatch through that bridge remains a native pre-release check.
All 50 tests passed in the hosted storage suite on a fresh iOS 27 simulator with
Xcode 27.0 for #781 before integration with #763.
#763 adds six native tests for destination and NAT64 admission, redirect and
response bounds, a fixture TLS exchange authenticating the original host, and
encrypted remote-cache isolation, eviction, clearing and mailbox removal.
After merging #763 and #781, all 56 tests passed together on a fresh iOS 27
simulator with Xcode 27.0, real Keychain storage, CryptoKit and the filesystem.
The hosted runner requires all 56; the provider and relay boundaries remain
synthetic, and the controlled TLS exchange does not qualify real remote hosts.
All 43 tests passed in the hosted storage suite on a fresh iOS 27 simulator with
Xcode 27.0 for #610. Before it, all 41 tests passed in
the hosted storage suite on a fresh iOS 27 simulator with Xcode 27.0, real Keychain
storage, CryptoKit and the filesystem. The Convex and provider boundaries remain
synthetic. An earlier run replacing only Keychain with an in-memory stand-in passed
the then 40 tests; that run is logic evidence, not Keychain qualification.

Registration Mock Mail Sessions answer Gmail requests, including the prefetch
preflight, from a synthetic mailbox of three Inbox messages over two pages, one
label with an archived message, and a trashed message; its other views list them as
Gmail does. Each message has an HTML or plain-text body; label changes apply for the
rest of that launch. Its synthetic layer enters only the selected test build.
The packaged iPhone and iPad journeys confirm setup, open the synchronized Inbox,
render the opened HTML body in WebKit, cancel an ordinary and a flagged link in
the system alert, which shows each one's title, full destination and buttons,
star and archive a message and undo the archive, relaunch from the encrypted
cache and return to the account page. The reading steps and the organizing steps
each passed on iOS 27 simulators before they were combined; the combined journey
runs in the Expo native CI jobs.

`packages/mail-core/test/synthetic-registration.test.ts` calls the synthetic Gmail
layer with attachment, inline and absent-disposition fixtures. It verifies repeated
MIME header selectors, body-free preflight responses, full body responses and the
unchanged packaged mailbox pagination. This checks synthetic Gmail response fidelity
and does not establish live-provider attachment exclusion or a packaged native
journey.

The Mac `Testing` build compiles the patched WebView. The packaged Mac journey
remains deferred while the desktop is locked, and hosted Mac storage tests remain
deferred pending a provisioning profile.

Those native builds, storage checks and packaged journeys are round-2 evidence
for their then-current artifacts. Round 3's per-reader admission and
owner-generation fixes are covered by updated public-store regressions, host
component suites and production bundle checks. They do not claim a new packaged
native journey or completed release qualification.

```sh
mise exec -- pnpm exec turbo run lint format check-types test --filter=// \
  --filter=@private-email/mobile... --filter=@private-email/macos...
mise exec -- zsh native/private-inbox/integration/test.zsh ios
```

For packaged journeys, select `registration-declined` with the
[native Mock Mail Session commands](mock-mail-sessions.md).

## Protected Gmail qualification

These checks are deterministic application evidence, not real Gmail evidence. With
the [dedicated Gmail test accounts](gmail-provider-test-tenant.md) and signed hosts,
verify on iPhone, iPad and Mac before release:

- the first listing of a large Inbox, with the newest 50 usable first;
- arrival, archive, delete and read changes made in Gmail after relaunch;
- recovery after Gmail expires the stored history ID;
- a revoked grant reaching **Gmail needs your permission again**, then recovering;
- offline launch from the encrypted cache, and rate-limit handling;
- non-ASCII senders and subjects, as Gmail returns them in metadata headers;
- opening real HTML, plain-text and non-UTF-8 bodies, including a large body Gmail
  serves separately, then reopening them offline;
- isolated rich HTML with scripts, external CSS, remote images, unsafe URLs,
  navigation and storage attempts blocked on both native hosts;
- bounded CID images on explicit open, independent invalid-image placeholders,
  and a provider-free cached reopen;
- recent prefetch after initial availability, interactive priority, inclusive
  date/identity ordering and protected-set admission under the hard cache limit;
- received attachments listed without download, then downloaded, previewed and
  shared from both hosts, with a large real attachment, cancellation and the files'
  removal with the mailbox;
- that opening and prefetching mail make no request other than Gmail's while
  remote content is blocked, and that links open only after confirmation, with
  VoiceOver, Full Keyboard Access and Mac keyboard focus.
- remote images from real senders under Ask, Never and Always Load: consent, the
  viewport margin while scrolling, redirects, IPv6 and NAT64 networks, a proxy
  configured on the device, refused private destinations, a certificate for another
  host, cached reopening offline and **Clear Remote Content**;
- every organizing action and **Undo**, as seen in Gmail on the web;
- changes made offline, then sent after reconnecting or relaunching;
- a refused change after the label or message is deleted in Gmail;
- two protected mailboxes added to one Product Account, the same Google account
  added again without a duplicate, the unified Inbox and each mailbox alone, one
  mailbox's revoked grant while the other stays usable, and removal of one mailbox
  on one device reaching another Trusted Device, with Gmail unchanged.

Do not record mailbox content, addresses or tokens in screenshots, logs or test
artifacts. No real Gmail synchronization pass is claimed until this protected
path has actually run.
