# IMAP mailboxes

Setup, coding rules, validation and observable requirements remain in this file.

[#629](https://github.com/unwired-dev/product/issues/629) connects a
**Standards-Based Mailbox Connection** over IMAP and reads its folders and messages on
iPhone, iPad and Mac. [#631](https://github.com/unwired-dev/product/issues/631) sends
through its SMTP server and files a copy in its Sent folder; a connection is complete
only once both its IMAP and SMTP logins verified. [#630](https://github.com/unwired-dev/product/issues/630)
organizes and searches IMAP mail at the server and keeps it fresh with IDLE where the
server offers it. [#632](https://github.com/unwired-dev/product/issues/632) certified iCloud
Mail and Seznam Email within the limits of the [certification status](#certification-status).

## First mailbox and provider choice

After Google or Apple Product Sign-In and device admission, the account page starts
no mailbox authorization on its own. **Connect your mail** lists the providers as rows,
each opening its own setup:

- **Gmail**, which suggests the Google sign-in account, and below the list **Choose
  Another Google Mailbox**;
- **iCloud Mail**, **Fastmail** and **Other IMAP Account**, whose IMAP form opens in
  place, with **Cancel** returning to the list;
- **Microsoft 365 and Outlook** when this build is configured for
  [Microsoft mail](microsoft-mail.md).

Choosing an IMAP provider asks for no Google or Microsoft grant. Saved Gmail and
Microsoft mailboxes that all need authorization again are still authorized again right
after sign-in; an IMAP password is only ever entered again in Settings' **Email Accounts**. Once
any mailbox is connected, Settings' **Email Accounts** also adds one: on iPhone and iPad
**Add Account…** opens **Add a Mailbox**, where **iCloud Mail** and **Other IMAP Account**
open the form (a Fastmail address fills in Fastmail's servers there): at once on iPhone, and
after **Continue** on iPad, whose rows only choose the provider. On Mac
**Add an IMAP Mailbox** lists the IMAP providers.

## Endpoints and passwords

| Provider           | IMAP server           | Port    | User name                          |
| ------------------ | --------------------- | ------- | ---------------------------------- |
| iCloud Mail        | `imap.mail.me.com`    | 993     | The name part of the address       |
| Fastmail           | `imap.fastmail.com`   | 993     | The full address                   |
| Other IMAP Account | Entered by the person | Entered | Entered, or the address when blank |

| Provider           | SMTP server           | Port and security                        | User name                               |
| ------------------ | --------------------- | ---------------------------------------- | --------------------------------------- |
| iCloud Mail        | `smtp.mail.me.com`    | 587, STARTTLS                            | The full address                        |
| Fastmail           | `smtp.fastmail.com`   | 465, SSL/TLS                             | The full address                        |
| Other IMAP Account | Entered by the person | Entered; SSL/TLS on 465, else STARTTLS\* | Entered, or the IMAP user name if blank |

\* The form's **SSL/TLS** or **STARTTLS** choice follows the port until the person
chooses one.

iCloud Mail retries once with the full address when the server refuses the name
part, following [Apple's mail settings](https://support.apple.com/en-us/102525).
A successful retry saves that user name for later password repair. A refused full
address, an unreachable server or a TLS failure is not retried this way.

The form shows both endpoints it will contact before **Connect**. iCloud Mail and
Fastmail require an app-specific password, which signs in to both IMAP and SMTP; the
form says so. The Other IMAP Account form adds an **Incoming (IMAP)** group for the
user name, server and port, and an **Outgoing (SMTP)** group: server,
port, a **Security** pop-up for **SSL/TLS** or **STARTTLS**, and optionally an SMTP user name and password when
they differ from the incoming ones. Wrapping guidance beside each SMTP credential
field explains the incoming default even after a value is entered. Every connection uses **Secure Mail Transport**:
TLS 1.2 or newer and certificate verification against the system's trusted roots with
no override. IMAP uses TLS from the first byte (implicit TLS); STARTTLS and plaintext
IMAP ports are not offered. SMTP uses implicit TLS, or STARTTLS that the server must
offer before any authentication; a server that offers neither is left before any
credential is sent.

### Catalogued providers

[#2176](https://github.com/unwired-dev/product/issues/2176) on the Mac and
[#2189](https://github.com/unwired-dev/product/issues/2189) on iPhone and iPad fill in the
Other IMAP Account form from a bundled reviewed catalog, matched by the address's domain. Until
the person changes a server setting, the servers, ports, security and user name follow
the address: a catalogued domain fills them in and shows **Found server settings for
_domain_. Port and security are filled in for you.**, and any other domain leaves them
empty for manual entry. Once the person changes one, the address no longer changes
them. The person still reviews both endpoints before **Connect**, and the lookup
happens on the device.

For a domain the catalog does not list, [#2200](https://github.com/unwired-dev/product/issues/2200)
looks up the domain's [RFC 6186](https://www.rfc-editor.org/rfc/rfc6186.html) SRV records
through the system resolver once the address has stopped changing for half a second:
`_imaps._tcp` for IMAP, and `_submissions._tcp` ([RFC 8314](https://www.rfc-editor.org/rfc/rfc8314.html))
or else `_submission._tcp` for SMTP, each choosing among the records of the lowest priority at
random in proportion to their weights, as [RFC 2782](https://www.rfc-editor.org/rfc/rfc2782.html)
describes. A target of `.` means the service is not offered. When both are found,
the form fills in the servers and ports, signs in with the full address and shows the same
note; otherwise it stays empty for manual entry. SMTP found through `_submissions` uses SSL/TLS
on whatever port it names; SMTP found through `_submission` takes security from its port, since
some domains list implicit TLS on 465 there. A server setting the person changed, or a later address, discards an answer still on its way. Only the
system resolver sees the domain, and Secure Mail Transport checks the discovered host's
certificate as it does any other. On 15 November 2026 the lookup filled in `posteo.de`,
`migadu.com` and `purelymail.com`, and left `mailbox.org` and `example.org`, which publish
no records, to manual entry.

Every entry comes from the provider's own settings page and signs in with the full
address, except iCloud Mail's IMAP user name as in the table above. Where a provider
offers both, SMTP uses implicit TLS on 465.

| Domains                                                                           | IMAP server           | SMTP server, port and security      | Source                                                                                                     |
| --------------------------------------------------------------------------------- | --------------------- | ----------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| `icloud.com`, `me.com`, `mac.com`                                                 | `imap.mail.me.com`    | `smtp.mail.me.com`, 587, STARTTLS   | [Apple](https://support.apple.com/en-us/102525)                                                            |
| `fastmail.com`, `fastmail.fm`                                                     | `imap.fastmail.com`   | `smtp.fastmail.com`, 465, SSL/TLS   | [Fastmail](https://www.fastmail.help/hc/en-us/articles/1500000278342)                                      |
| `yahoo.com`, `ymail.com`, `rocketmail.com`, `yahoo.co.uk`, `yahoo.de`, `yahoo.fr` | `imap.mail.yahoo.com` | `smtp.mail.yahoo.com`, 465, SSL/TLS | [Yahoo](https://help.yahoo.com/kb/SLN4075.html)                                                            |
| `aol.com`                                                                         | `imap.aol.com`        | `smtp.aol.com`, 465, SSL/TLS        | [AOL](https://help.aol.com/articles/how-do-i-use-other-email-applications-to-send-and-receive-my-aol-mail) |
| `gmx.com`                                                                         | `imap.gmx.com`        | `mail.gmx.com`, 465, SSL/TLS        | [GMX](https://support.gmx.com/pop-imap/imap/server.html)                                                   |
| `gmx.net`, `gmx.de`, `gmx.at`, `gmx.ch`                                           | `imap.gmx.net`        | `mail.gmx.net`, 465, SSL/TLS        | [GMX](https://hilfe.gmx.net/pop-imap/imap/imap-serverdaten.html)                                           |
| `web.de`                                                                          | `imap.web.de`         | `smtp.web.de`, 465, SSL/TLS         | [WEB.DE](https://hilfe.web.de/pop-imap/imap/imap-serverdaten.html)                                         |
| `mail.com`                                                                        | `imap.mail.com`       | `smtp.mail.com`, 465, SSL/TLS       | [mail.com](https://support.mail.com/pop-imap/imap/server.html)                                             |
| `seznam.cz`, `email.cz`, `post.cz`                                                | `imap.seznam.cz`      | `smtp.seznam.cz`, 465, SSL/TLS      | [Seznam](https://napoveda.seznam.cz/cz/email/imap-pop3-smtp/)                                              |

Every IMAP server uses port 993. On 14 November 2026 each endpoint completed a TLS 1.2
handshake whose certificate verified for its host name.

**Connect** logs in to IMAP, then to SMTP on its own, and adds or repairs the connection
only when both accept. The address must be one SMTP can carry as its envelope sender,
as the [Outbox](outbox.md) requires of every address it sends to or from; the form stays
incomplete otherwise, and native code refuses it again before connecting and before each
submission. Native code owns password custody. Passwords are supplied only
when connecting or repairing a connection; they are never returned to JavaScript or
sent to Convex, Private Sync or Google. Hosts may receive the address and reviewed
endpoints, without passwords.

A connection saved before SMTP receives only: the account page says **Receive only.
Enter the password again to set up sending.**, and it cannot be chosen as a sender.
Entering its password again shows its provider's SMTP endpoint, or an empty
**Outgoing (SMTP)** group for another server, and verifies SMTP before sending is set up.

The connection is identified by its endpoint and user name, so connecting the same
account again repairs it with the new password instead of adding a second one. Its
synchronized Private Sync descriptor names provider `imap` and the address; other
Trusted Devices list its address as a synchronized mailbox. Connecting it on another
device still requires choosing its provider and reviewing its endpoint as well as
entering its password; the synchronized address alone grants no server access.

After a successful password repair, a retained Inbox that reported authentication
failure reloads immediately on both hosts. Only the repaired connection retries;
Private Sync checks, Profile changes and failed repairs do not retry other refused
IMAP Inboxes.

## Failures and recovery

Setup failures keep the Product Account. A first mailbox that fails records why, so the
reason survives relaunch:

| Reason          | Shown when                                               |
| --------------- | -------------------------------------------------------- |
| `imap-refused`  | The server refused the user name and password            |
| `imap-insecure` | TLS could not be established with a verified certificate |
| `smtp-refused`  | The SMTP server refused the user name and password       |
| `smtp-insecure` | SMTP offered no verified TLS, implicit or by STARTTLS    |
| `imap-offline`  | A server could not be reached, or any other failure      |

Adding another IMAP mailbox beside existing ones reports the failure in the form and
changes nothing. Every launch logs in to each IMAP connection again. A refused password
marks it **The mail server needs your password again**. **Enter password again**
opens Settings on **Email Accounts**, where the connection can be repaired
immediately without relaunching, including when **Open Inbox** has deferred
Recovery Key setup. Password entry is also available for an IMAP connection awaiting a
password on this device. Other failures keep its saved Inbox open from this device;
Email Accounts labels it as saved mail awaiting another server check. Mail work that
the check renews meanwhile, as when the server times out during the five-minute
check, also leaves the saved mail shown as offline, and the Inbox opens again at
registration's next change, such as the check's end; the notice that saved mail can't
be shown is only for this device's storage
([#2731](https://github.com/unwired-dev/product/issues/2731)). On iPhone, an IMAP
connection's **Enter the Password…** and **Remove…** are rows of their own below its
address, so the address and summary keep the row's width; iPad keeps them as buttons in
the connection's row.

## Synchronization

Synchronization policy and the encrypted cache belong to the shared client; native
code owns authenticated transport. Reading is read-only and never sets `\Seen`.

- A message is identified by its folder, UIDVALIDITY and UID together. A new
  UIDVALIDITY lists the folder again; nothing read under the earlier one is reused.
  A server that omits UIDVALIDITY or reports zero is refused before message reads;
  native code refuses a read that names an empty folder, a folder name with a control
  character, or a zero UIDVALIDITY or UID before it reaches the server;
  the encrypted cache also refuses that unestablished identity.
  An unreadable cache document stays intact and shows an unavailable Inbox;
  synchronization does not replace it with an empty listing.
- Each listed message's envelope read also fetches its top-level Content-Type, in the
  same `HEADER.FIELDS` section as References, so no request is added
  ([#3504](https://github.com/unwired-dev/product/issues/3504), part of
  [#2646](https://github.com/unwired-dev/product/issues/2646)). A message whose
  media type is `multipart/mixed`, compared case-insensitively without its
  parameters, shows the Message Row's `paperclip`. The sign is approximate: inline
  images sent as `multipart/mixed`, list footers and invitations show one, while an
  attachment under `multipart/related` or `multipart/signed`, or a message that is a
  single file, shows none; the reader lists the exact attachments. A read that drops its
  header fields, below, shows no paperclip, nor do rows saved before it was kept
  until they are listed again.
- The same section also fetches `List-Id`, whose Mailing List Identity the Unsubscribe
  banner counts the list's Inbox messages by
  ([#3567](https://github.com/unwired-dev/product/issues/3567); see
  [Unsubscribe](unsubscribe.md#counting-the-lists-messages)). A read that drops its
  header fields leaves the list unknown.
- Each listed message's envelope read also fetches its References field.
  The first valid ID in References names its Thread, even when a malformed ID
  comes first ([#4143](https://github.com/unwired-dev/product/issues/4143)).
  If none is valid, the reader tries In-Reply-To, then the message's own Message-ID.
  This keeps a reply filed in Sent with the Inbox message it answers
  ([#3326](https://github.com/unwired-dev/product/issues/3326), part of
  [#846](https://github.com/unwired-dev/product/issues/846)). References fields past the read's
  header budget, 256 KiB for each message it names, or one past the 40 MiB literal
  limit end that read and its connection; the folder is examined again and the
  envelopes read without References, Content-Type or List-Id, so one message cannot stall
  its folder.
  An id that is not one RFC 5322 msg-id is passed over, and a message naming none,
  or listed before Threads were kept,
  stays a Thread of its own until it is listed again. A Thread never spans
  connections, and a subject never groups messages. Only the
  [Thread rows](gmail-inbox.md#gmail-mailboxes), the Mac reader
  ([#3768](https://github.com/unwired-dev/product/issues/3768)) and the iPhone and iPad
  [Thread view](catch-up.md#thread-view) ([#3785](https://github.com/unwired-dev/product/issues/3785))
  use it; Pins stay on their message, and the iPhone and iPad reader the Inbox list opens
  still shows one message. `savedThread` lists an
  opened message's Thread from the mail saved in every folder but Drafts, without asking the
  server: outside Spam and Trash it leaves out their messages; opened from Spam or Trash it
  lists only that folder's. If the set of Spam and Trash folders changes while
  saved history loads, the store discards the result before making any replies
  available to the reader. The next lookup uses the new folders.
- On iPhone and iPad, pulling down the list synchronizes the shown folder, or the
  Inbox of each shown connection, as described for the
  [Gmail Inbox](gmail-inbox.md#gmail-inbox-synchronization). With another folder
  shown, pulling down and **Try Again** also synchronize the connection, so a
  recovered connection leaves the Attention state.
- The first synchronization lists the newest 200 messages of the folder. Later ones
  send the committed checkpoint (UIDVALIDITY, UIDNEXT and the cached UIDs), read only
  the flags of those UIDs and the messages that arrived since UIDNEXT, and drop cached
  messages the server no longer reports. When more than 200 arrived, only the newest
  200 are listed, cached and notified. For the Inbox, the older arrivals' envelopes
  are also read in UID pages of up to 200, newest first, down to the checkpoint, so
  mail another client expunges meanwhile shifts nothing, and only screened for
  [Blocked Senders](architecture/product/organization.md#mute-and-blocked-senders)
  ([#2122](https://github.com/unwired-dev/product/issues/2122)).
- Each folder's messages and checkpoint are committed together to the connection's
  encrypted cache, so an interrupted synchronization repeats only the step that did
  not commit. The Inbox and up to eight other opened folders stay cached.
  The Inbox's commit also records when its synchronization started, which the
  list subtitle reports as the connection's
  [last update](gmail-inbox.md#behavior).
- After a successful folder synchronization, a saved body is removed when its
  message appears in neither a cached folder's list nor a still-shown view of an
  evicted folder, and no folder's downloaded history keeps it. This includes messages
  expunged from a folder or replaced by a new UIDVALIDITY.
  Bodies for rows still shown from an evicted folder remain eligible for retention.
  Those rows survive an Inbox reload while the folder remains selectable, including
  password repair for the same connection. Closing access or replacing the
  connection owner clears them.
  Open readers keep their in-memory body, and their still-retained saved bodies
  are protected against budget eviction as far as they fit. Cleanup skipped for
  temporary unavailability or a competing cache update retries on a later
  successful synchronization.
- A message in the one selectable folder the server marks `\Sent`, listed, found by a
  search or in downloaded history, also keeps `recipients`: the addresses in its To, Cc
  and Bcc, as [Gmail's Sent mail does](gmail-inbox.md#behavior). Each envelope read
  already carries them, so nothing more is requested, and those of mail elsewhere are
  dropped, also when that folder is the server's `\All` folder. A move out of it drops
  them too, also from the message's row in Sent's downloaded history, which is saved
  with an empty list with the move and goes with that folder's next expunge check. Which
  folder is Sent is what the last folder listing said when the rows are saved to the
  cache or history, or when search results are published; a change of the mark applies
  from the next listing. The list is empty when the message names no address; a Sent row without it
  was saved before [#3231](https://github.com/unwired-dev/product/issues/3231), or read
  while its folder was not marked, so its recipients are unknown and it is not listed
  again for them. They stay in the encrypted device-local cache, or only in memory for a
  search result. Beside them the row keeps `sentAt`: the envelope's date or, where it
  names none from the years 1970 to 9999, INTERNALDATE. Any folder's row also keeps the
  `\Draft` flag, which each read of the cached folder brings up to date.
- The [saved mail of pinned Threads](gmail-inbox.md#saved-mail-of-pinned-threads) is read
  from every cached folder and every folder's history segments, by message ID. A folder whose
  cache and history disagree about UIDVALIDITY counts only the newer. Mail of the Drafts folder
  never counts, nor does a message whose latest saved row is flagged `\Draft`, nor one whose
  downloaded row a read or move marked as gone (`left`). As for the latest Sent message, a
  message no row of which was cached counts as downloaded until its folder's next expunge check.
- The [latest Sent message to an address](gmail-inbox.md#latest-sent-message-to-an-address)
  is answered as for Gmail, from the cached Sent folder and that folder's history segments,
  asking neither the mail server nor the product backend. Messages are ordered and dated
  here by `sentAt`, since INTERNALDATE is when the server filed the copy. A row saved
  before [#3245](https://github.com/unwired-dev/product/issues/3245) has none: it is dated
  by INTERNALDATE, unless another saved row of the message knows more. A message any
  saved row of which is flagged `\Draft` never counts, nor does mail in the Outbox or
  any other folder; mail moved into Sent does, as nothing in a listing tells it apart. A
  connection without exactly one Sent folder, or whose Sent folder is also its `\All`
  folder, answers nothing. When the cached folder and the history name different
  UIDVALIDITYs, only the rows of the higher one count. A read of the folder that finds a
  cached row gone, or its `\Draft` flag changed, also updates the row in the folder's
  downloaded history, as in every folder, as does a move or a flag change the server answers for a message
  that moved or is gone. A `\Draft` flag that only the history row holds stays until
  a read finds the cached row's changed, which can only leave the message out. A missing or damaged history segment holds up none
  of these, and the lookup fails while the history names it; a locked store leaves the
  update to the next read. A message no row of which was cached counts as it was
  downloaded until the folder's next expunge check.
- The folder list is read on each synchronization, with the special-use roles the
  server declares. The unified Sent, Archive, Spam and Trash mailboxes under
  Favorites list the one selectable folder declaring `\Sent`, `\Archive`, `\Junk` or
  `\Trash`; without exactly one such folder, or when that folder is also the
  server's `\All` folder, the mailbox shows as not included. All Mail lists every
  selectable folder outside Junk, Trash and a virtual `\Flagged` folder. A server
  with a selectable `\All` folder is not included there, since that folder may hold
  Junk, Trash and mail found nowhere else. A server that doesn't mark exactly one
  selectable `\Junk` and one `\Trash` folder is not included either, with a notice
  that it doesn't say which folders hold Spam and Trash; a folder named like one is
  never taken for it. The connection can instead store chosen Spam and Trash
  folders. Choose Folders… under that All Mail notice opens a sheet (on the Mac, an
  AppKit sheet on that window) listing the connection's folders by name in a system menu for each role the
  server leaves unmarked, with nothing chosen for the person; the Inbox, folders
  holding another role and the other role's choice are dimmed, and a role the server
  marks shows its folder without a menu. Save waits for an existing folder for each
  such role; a failed save keeps the sheet open with the previous choice in use, and a
  saved folder the server no longer lists is marked unavailable so another can be chosen. On the
  Mac, Return saves and Escape cancels. Settings › Email Accounts also lists each such
  connection under Spam and Trash Folders: before a choice its row warns which role is
  not chosen and that the connection is not in All Mail, and after one it names both
  folders; Choose Folders… or Change… (the whole row on iPhone) opens the same sheet
  with the saved folders, on the Mac as a sheet on the Settings window. The choice
  synchronizes through Product Sync for that connection only
  until it is removed; a device that has not yet learned another device removed and
  added the connection again cannot save over the new connection's choice. A chosen folder supplies a role only where the server marks no
  folder with it, and a server marking still wins. A server marking several folders
  with a role offers no choice and stays out of All Mail, since choosing one would
  leave the others' mail in it; Move to Inbox still works from each of those folders.
  Once each role resolves to one folder, the choice serves Spam, Trash
  and All Mail as well as Delete, Move to Spam, moving mail back to the Inbox
  and search, for mail already read as well as later synchronizations, without
  reading the mail again. A chosen folder that the saved listing no longer offers as
  selectable leaves the role unknown, so the connection is not included again until
  it returns or another is chosen; no other folder is substituted. A queued move not yet attempted
  is refused, like other role changes, once the choice points the role elsewhere. A
  choice that cannot be saved, including a folder chosen for both roles, keeps the
  previous one. Sent still needs a folder the server marks `\Sent`. After the refreshed list is saved successfully, a folder it no
  longer offers as selectable leaves the cache, with its views and, at the next
  cleanup, its saved bodies; the Inbox always stays. A failed listing, including
  unavailable namespace discovery or more than 1,000 LIST responses, preserves the
  prior list and cached mail for a later retry. A server may refuse a LIST of another
  user's or a shared namespace, for its root or for the folders under it, and SwiftMail
  then skips it and merges the rest without saying which it skipped. The cached mail and
  views of a folder the listing leaves out that such a LIST would match, in any letter case and reading `*` and
  `%` as wildcards, therefore stay, so folders of other users' and shared namespaces stay
  cached after they are removed ([#2690](https://github.com/unwired-dev/product/issues/2690)).
  A folder whose match would take too long stays as well. Should a new namespace discovery
  change the LIST patterns, in content or order, while the listing runs, the refresh fails and keeps the prior list. Only the listing names folders and their roles, so such a folder leaves the folder list
  and never serves as Sent, Drafts or another role. Listing stops reading at the 1,001st
  LIST response the server sends, across all namespaces and before duplicate names
  merge, and closes that session. Case
  variants of the reserved `INBOX` name share that spelling; other folder names
  stay as listed, including folders with an inbox role.

Freshness follows the hosts' application lifecycles. Every Inbox load, including
foreground catch-up, the five-minute poll and each background opportunity iOS grants,
reads the folder list and the Inbox from their checkpoints. When the server advertises
IDLE, one connection per mailbox waits on its Inbox, for at most five minutes at a time,
and reads it again as soon as the server reports a change. The Mac waits for the life of
the application, including after its last window closes; iPhone and iPad wait only while
the app is active. An interrupted wait tries again after a pause that grows to five
minutes, so a refused password or a repaired connection resumes waiting; a server
without IDLE leaves the mailbox to polling. Waiting for IDLE does not block reading
or organizing mail. New, removed or changed messages read the Inbox again; the
server closing the connection pauses before the next wait; other events, such as an
alert or a changed flag list, keep the wait going until its bound. Stopping a wait
closes its session at once.

The unified Inbox lists each IMAP connection's Inbox folder. The Mailboxes sidebar
lists the connection's selectable folders under it; choosing one shows that folder, and
each Mac window chooses its folder independently. A folder
that cannot be read shows **Folders could not be listed**; its cached messages stay.
The failed read also marks that folder's sidebar row, including after another mailbox
is selected and when the folder has no cached messages. A problem of the whole connection,
such as a password the server no longer accepts, shows as a warning beside the
connection's sidebar header, as in the [Gmail guide](gmail-inbox.md#behavior). On iPhone,
while the connection needs its password again, a banner above its folders also offers
**Enter the Password…**, which opens Settings' Email
Accounts.
A chosen folder removed from the refreshed selectable listing falls back to Inbox.
It stays there if that folder name reappears, until the person chooses it again.
Local search marks a body as available on this device only when the body cache
confirms it is saved; listing a message alone does not make its body available offline.

### Historical Metadata Backfill

Once the Inbox is current, each connection downloads the metadata of every selectable
folder in the background, Inbox first and then the folders in listed order, as the
[Gmail backfill](gmail-inbox.md#historical-metadata-backfill) does for All Mail. It
reads no message bodies and yields to synchronization, message opens and the
changes a person makes.
Recent-body prefetch and history share one speculative lane per connection. A
failure pauses both kinds of work until the next Inbox synchronization.

- Each read examines one folder and searches bounded UID windows below its cursor,
  newest first, keeping at most 500 messages. A window starts at the page size and
  grows to at most 65,536 UIDs over at most eight searches, so sparse folders advance
  without unbounded requests. Reported ranges are clamped to the searched window
  before they are expanded.
- Each read's messages are saved as one encrypted history segment beside the mailbox
  document, committed with the folder's checkpoint: its UIDVALIDITY, the UID cursor,
  the UIDNEXT the pass started from and the server's message count. An interrupted
  read or a relaunch resumes from the last committed cursor. A changed UIDVALIDITY
  discards that folder's history and restarts only that folder; a read of the cached
  folder that finds one discards the history in the same commit.
- When a pass reaches the oldest UID, messages that arrived since the pass started
  are read in a further pass. When the downloaded count then exceeds the server's
  message count, every segment is checked against the server, at most 500 known UIDs
  per read, and messages expunged meanwhile are removed. If the count falls again
  and there are still more saved messages than the server reports, the check
  restarts to catch deletions from segments it already checked. A completed folder is
  checked once per launch and read again after new arrivals.
- History does not count against the Inbox's 200 recent messages or the eight cached
  folders: evicting an opened folder's cache keeps its history. A refreshed listing
  retires a removed folder's history and segments. If a skipped namespace LIST could
  explain the omission, the device keeps the folder's segments and checkpoint but
  excludes it from progress until it returns.
- The IMAP Inbox state reports downloaded messages, the folders' total once every
  folder has begun, whether the history is complete, and whether it is paused. The
  [sync status](gmail-inbox.md#sync-status-capsule) shows this progress as it does for
  Gmail. A failed read pauses the download until the next Inbox synchronization and
  keeps its checkpoints. A refused password marks the connection as needing its
  password again, as synchronization does. A folder that is gone or refuses its
  UIDVALIDITY is skipped until the next launch.

The IMAP store can reveal older messages from a cached folder, including Inbox,
in explicit pages ([#4234](https://github.com/unwired-dev/product/issues/4234)).
`showOlder(folder, count)` with a positive integer count lists the newest
remaining messages, skipping pending moves. Each new segment records its
latest receipt time in the encrypted checkpoint. The store reads older
segments without that timestamp first, then stops once the remaining segments
cannot change the page. A failed read leaves the existing list in place for a
retry. The clients still omit the count when scrolling, so scrolling alone
stops at the recent cache ([#4183](https://github.com/unwired-dev/product/issues/4183)).

If a folder's cache was evicted or still has an older UIDVALIDITY, saved search waits
to read its downloaded history. An open search picks up that history as soon as the
folder is cached at the matching UIDVALIDITY.

While a saved search of a cached folder is under way, the folder lists its downloaded history
too, so search covers every message of it this device holds, also offline
([#3977](https://github.com/unwired-dev/product/issues/3977)). The history is read from this
device's encrypted segments only, the segments a commit adds or renames as they change;
nothing is asked of the server and nothing new is stored. Each folder lists only its own history
at its cached UIDVALIDITY, without the rows a read or move marked gone. Search skips a row
if its folder or UIDVALIDITY differs from the cache or its ID disagrees with its folder,
UIDVALIDITY and UID. Other rows in the same segment remain searchable
([#4188](https://github.com/unwired-dev/product/issues/4188)).
Other windows' lists and the unread counts leave out rows shown only for search,
as for [Gmail](gmail-inbox.md#searching-saved-mail). Pages requested before or
during a search remain listed when it ends. A
history row shows read state and the star as downloaded, or as changed here since: a change
the server confirms is saved in the message's downloaded row too, so it still shows once the
cache no longer lists the message. A change another client makes is not seen in a downloaded
row, which no later pass reads again. A reader opened on a history row keeps showing it after
the search ends. The body it opens is kept as Gmail keeps one opened from All Mail's history,
under the same body budget, so it reopens offline and saved search matches it
([#3992](https://github.com/unwired-dev/product/issues/3992)). The folder's history records it
until the message leaves that history: a move or a folder read marks it gone, an expunge check
drops it, a new UIDVALIDITY discards the history, or the folder is retired. A body the budget
evicted leaves the record the next time that history keeps a body.

If a move succeeds while its segment is unreadable,
the open mailbox remembers the removal. When the segment becomes readable again, saved
search still excludes the source message for the rest of that session
([#4190](https://github.com/unwired-dev/product/issues/4190)).

If a downloaded segment is missing or the device reports it as unavailable,
saved search still covers recent mail and the other readable segments. The next
request in the same search retries that segment without contacting the mail server
([#4216](https://github.com/unwired-dev/product/issues/4216),
[#4196](https://github.com/unwired-dev/product/issues/4196)).

If downloaded segments repeat a message, saved search lists it once. The recent
cache takes precedence over a downloaded copy
([#4208](https://github.com/unwired-dev/product/issues/4208)). If any copy records
that the message left the folder, saved search ignores all downloaded copies
with that folder, UIDVALIDITY and UID
([#4224](https://github.com/unwired-dev/product/issues/4224)).
When a refresh finds several messages gone, the store tracks each UID separately.
Repeated copies of one message cannot make it skip a removal in a later segment
([#4226](https://github.com/unwired-dev/product/issues/4226)).

When the last window stops searching a folder, the device finishes any segment
read already in progress and discards its result. It skips queued reads for
that search. A new search of the same folder reads the history afresh apart
from segments still held for the ordinary list.

If a history read reports locked storage or revoked access, the Inbox hides
cached mail. Only revocation reports device removal. If a restore invalidates
the mailbox generation, the Inbox keeps saved mail available for retry. A late
error from the previous generation leaves the reopened Inbox unchanged.

## Reading

Opening a message downloads its source (up to 40 MB), subject to bounded MIME parsing,
and retains the parsed readable body and admitted inline images in the Bounded
Encrypted Body Cache for later opens without the server.
When a reader requests several Thread bodies together, downloads start in the order
it requests them, even if the cache answers out of order. On Mac the opened message
comes first, then the others by distance from it. Two downloads can run at once
per connection, four across the device.
The reader shows sanitized HTML or plain text and inline `cid:` images within the
per-message and shared display budgets, including repeated images and multiple windows.
A reader held back by the shared budget shows its images once a Gmail or IMAP reader closes
or hides Remote Message Content, or Gmail removes a message from its cached views
or refreshes it to a smaller presentation.
A message whose rich view fails falls back to its plain text and, as Gmail and Microsoft
mail do, keeps the version without its trailing quoted history; the IMAP reader does not
collapse quoted history yet ([#846](https://github.com/unwired-dev/product/issues/846)).

Remote Message Content in IMAP mail follows the device's remote content policy and the
connection's own setting in Settings, with the same **Load Images** consent, Authorized
Remote Content Cache, tracking-pixel blocking and shared display budget as
[Gmail mail](gmail-inbox.md#links-and-blocked-remote-content). Cached images belong to the
connection and the message's UIDVALIDITY and UID, so a folder with a new UIDVALIDITY
restores none of them. Closing a message's last reader, or its Inbox, ends its remote loads.

[#1020](https://github.com/unwired-dev/product/issues/1020) lists the opened message's
received attachments below its body, with the same rows, limits, protected local
storage and **Download**, **Cancel**, **Open**, **Share** and **Attach to New Message**
actions as [Gmail's received attachments](gmail-inbox.md#received-attachments):

- **Listing.** The list comes from the message source read to open the body, is kept
  with the saved body and makes no further server request.
- **Download.** **Download** reads the message's source again at its folder's
  UIDVALIDITY and saves the attachment only if its position, name, type and size are
  unchanged and its bytes decode to that size. Attachments over 25 MiB are listed as
  **Too large to download on this device.**
- **Cancel.** **Cancel** returns the attachment row to **Download** at once and
  discards the cancelled result. It also cancels the native read of the source, which
  closes that read's IMAP session and so ends the transfer on the wire. The read
  counts against the connection's and device's concurrent reads until native code
  reports that it ended. Closing the message's last reader cancels its downloads in
  flight the same way.
- **Failure.** The row says why and offers **Try Again**: **The mail server could not
  be reached to download this attachment.**, **The mail server needs your password
  again to download this attachment.** (the Inbox also asks for the password),
  **This attachment didn’t download. Choose Try Again to download it.** or the locked-storage
  message. **This attachment is no longer in this folder on the mail server.** has no
  **Try Again**.
- **Removal.** A saved file is deleted when the message's last reader closes, the
  Inbox closes, and with the connection, sign-out, account deletion, device removal
  and relaunch. A file that **Forward** or **Attach to New Message** is copying into
  a Draft is deleted only once that copy has finished or failed. Like saved bodies, attachments follow the folder identity the
  connection's encrypted cache commits: once a successful folder synchronization
  records a new UIDVALIDITY, the saved files of the folder's earlier messages are
  deleted and their downloads in flight are dropped, even while a reader still
  shows one or the folder had left the cache. Their rows then say the attachment
  is no longer in the folder. A search result or a refused read changes no other
  attachment until that synchronization.

[#1023](https://github.com/unwired-dev/product/issues/1023) offers **Reply**,
**Reply All** and **Forward** for IMAP mail as for Gmail's
[replies and forwards](drafts.md#replies-and-forwards), once the opened message's body
and headers are read and only while the receiving connection can [send](#sending). A
receive-only connection offers none. The Draft sends from the connection that received
the message, with its In-Reply-To and References headers but no thread, because IMAP
has no conversation identifier. Forward copies the received attachments through the
attachment downloads above. Saved bodies keep the headers a response needs; a body
saved before they were kept is read from the server again when opened, and while the
server cannot be reached it opens as saved without the response actions. Responses
follow the folder identity like attachments: once a new UIDVALIDITY supersedes the
opened message, it offers none. The [certification status](#certification-status) states
which responses were not exercised against real providers.

[#1021](https://github.com/unwired-dev/product/issues/1021) saves recent Inbox bodies
before they are opened, under Gmail's
[recent-body prefetch](gmail-inbox.md#recent-body-prefetch) and
[cache admission](gmail-inbox.md#cache-admission-and-eviction) rules:

- **Selection.** After each successful Inbox synchronization, the cached newest 200
  Inbox messages received in the 30 days up to that synchronization are read newest
  first. Other folders and messages already saved or marked are not read.
- **Preflight.** Reads of the selected messages' Content-Type and Content-Disposition
  fields, 20 messages at a time and without any body, decide which sources to read.
  Each header literal is bounded to 256 KiB, the MIME header budget; refusal of a
  larger literal keeps the read's messages on demand with exclusion markers. Only a
  message that is a single plain-text or HTML part, with well-formed MIME fields within
  their budgets, is read and saved; the source is checked again before saving. Any
  other message, one over 40 MB or one that cannot be read, gets an encrypted
  exclusion marker and stays on demand, so prefetch never downloads an attachment.
- **Loads and pauses.** Prefetch is one lane per connection. It holds at most one of
  the connection's two body loads and yields the device's four to every explicit
  read; an open of a message being prefetched waits for that read. An unreachable
  server stops it until the next synchronization; a refused password stops it and
  asks for the password again. Cache-only registration and a closed Inbox start none.
- **Identity.** A prefetched body follows the folder's committed UIDVALIDITY like an
  opened one: a read still in flight when a synchronization records a new UIDVALIDITY
  or drops the message saves nothing, including when another store commits that change,
  and pruning removes earlier bodies.
- **Protection.** Open readers' and then the selected messages' saved bodies are
  protected from budget eviction as far as they fit. Prefetched bodies use the
  prefetched eviction tier, and opening one keeps that tier.

Local search reports a prefetched body as saved on this device.

A preflight also refuses, as too large, a reply beyond one per requested message and
header literals beyond 256 KiB per requested message in all, as the
[engine's receive bounds](#engine-and-dependencies) describe.

A message whose UID no longer exists under the folder's UIDVALIDITY reads as **This
message is no longer in this folder on the mail server**.

## Organizing

IMAP mail offers, in the reader and as Inbox row actions, **Mark as Read** or **Mark as
unread**, **Archive**, **Delete**, **Move to Spam**, and
under **Folders**, **Move to** any other selectable folder, including the Inbox. In the
folders the server declares as Trash or Spam (`\Trash`, `\Junk`), or chosen for them as
[Synchronization](#synchronization) describes, **Move to Inbox** takes
the place of Archive, Delete and Move to Spam, as in Gmail's Trash and Spam (the
reader names it **Not Spam** in Spam); from Trash it offers no Undo, and Not Spam offers it on every
host, back to the folder the message came from. On the Mac, the reader's **More** menu
lists Move to Spam and Not Spam instead of a toolbar button. IMAP has no labels. Opening an unread message, as its Mail Profile's **Mark as Read** setting says, sets its `\Seen` flag, as
[Organizing mail](gmail-inbox.md#organizing-mail) describes for every provider.
The star is the server's `\Flagged` flag, which other mail apps show as a flag. Only
the [Command Palette](command-palette.md) offers **Star** and **Remove Star**: no
toolbar, menu, row action or row marker shows it, and the folder chooser names a
virtual `\Flagged` folder's role Starred. A flag set or cleared elsewhere arrives with
the next synchronization. Starring keeps the reader open and offers no Undo, like a
read-state change. **Pin** is the product's own marker, never `\Flagged`: an
IMAP message is pinned as its own Thread ([Pins](gmail-inbox.md#pins)) by its folder and
UID. Once the server applies a move, Undo's included, the Pin follows the message to the
UID MOVE or COPYUID reported and keeps its date. A server that reports none leaves the
message without an identity to follow, so its Pin is removed rather than left under the
old UID ([#2283](https://github.com/unwired-dev/product/issues/2283)). When Pin storage
refuses the change, as while the device is locked, the Inbox keeps the move and saves it
with the connection's encrypted cache at its next write. A move answered while the cache
itself was locked is held in memory and saved when the cache reopens, so quitting before
then loses it. Each later opening of the Inbox repeats those moves in order until Pin
storage keeps them, also after relaunch; until then the Pin stays under the old UID and
the moved message shows unpinned, and once storage keeps the move no Pin stays under the
old UID ([#2340](https://github.com/unwired-dev/product/issues/2340)).
Inboxes of one connection in the same process share those held moves
(`createImapReceipts`), and so does the Inbox that reopens after the connection needed
authorization, until the connection, its address or its Product Account leaves: each
hands a move only after the earlier move that brought its message, also one another
Inbox answered while its cache was locked, and none hands a move while a move of the
connection still waits for the server's answer, which may come before it. An answer that
arrives after its Inbox closed still counts. A later move another Inbox made first
therefore no longer finds no Pin and drops it
([#2385](https://github.com/unwired-dev/product/issues/2385)).
The folder listing keeps the server's hierarchy delimiter, so the Move picker nests
`Parent/Child` folders and shows a container that holds only folders (`\Noselect`) as
unavailable.
Archive, Trash and Spam move the message to the folder the server declares with the
`\Archive`, `\Trash` or `\Junk` special-use role, or to a selectable Spam or Trash folder
chosen where the server declares none; without one, its action is
not offered, and no folder is guessed by name. The row and reader
[context menus](gmail-inbox.md#organizing-mail) offer their supported actions in the documented order; Archive is row-only and Move to Spam remains outside those menus.

Moves need a server that moves one message without expunging others: MOVE, or else
COPY with UIDPLUS's `UID EXPUNGE` of that message alone. A server with neither offers
only read state and the star among the server's actions (Pin never asks the server); a plain `EXPUNGE`, which would also remove messages other clients marked
deleted, is never sent. A folder opened read-only refuses changes.

Each change shows at once, is saved in the connection's encrypted cache and is sent to
the server in order:

- A change waits while the server cannot be reached, including across relaunch, and the
  Inbox says how many changes wait.
- A change names its folder, UIDVALIDITY and UID. A folder recreated with a new
  UIDVALIDITY, a message another client moved or expunged first, a removed destination
  folder, a changed or ambiguous role mapping and a server refusal each refuse the change, and the Inbox shows the message as
  the server has it. A change never reaches another generation of the folder.
- COPY fallback must save the server's destination identity before deleting its source.
  A later attempt finishes that recorded copy without copying again. A destination whose
  UIDVALIDITY changed, or whose copied message disappeared, refuses source deletion.
- When a move's result is uncertain and no destination identity was saved, it is never
  sent again automatically, even if the source disappeared. The Inbox asks the person to
  check the folders and **Discard Change** to let later changes continue. This state
  survives relaunch; discarding makes no additional move.
- **Undo** withdraws a move the server has not received, or moves the message back from
  the UID the server reported for it (COPYUID). A move whose new UID is unknown offers no
  Undo after it is applied. A refresh that already chose a withdrawn move to send leaves it
  unsent ([#3225](https://github.com/unwired-dev/product/issues/3225)).

The store can also make one change to several IMAP messages at once
([#3498](https://github.com/unwired-dev/product/issues/3498)), as Gmail's and Microsoft's
can ([Organizing mail](gmail-inbox.md#organizing-mail)), for the bulk selection of
[#849](https://github.com/unwired-dev/product/issues/849); no host offers it yet. Each
message's change is its own saved change, sent in the order given behind the connection's
earlier ones, so a refusal settles only that message. One notice names the change and every
message. Its one **Undo** withdraws the moves the server has not received and moves every
other message back from the UID the server reported, as one change with no **Undo** of its
own; after Not Spam it moves them back to Spam. Undo is offered only while each move can
still be withdrawn or reversed, as for one message.
A selection that also lists other connections' mail asks this store for its own part
([#3514](https://github.com/unwired-dev/product/issues/3514); see
[Organizing mail](gmail-inbox.md#organizing-mail)).

Read state and the star are kept in the cache once applied; a moved message leaves its
folder's cache, and a cached destination folder is read again so a message moved back shows
there. A cache saved before the star was kept shows no star until the next synchronization
reads the message's flags.

### Reader actions compared with Gmail

[#1022](https://github.com/unwired-dev/product/issues/1022) audited the
[Gmail reader's](gmail-inbox.md#organizing-mail) actions that need no sending. The IMAP
reader offers each one that applies:

- **Offered as for Gmail:** read state, the star, Archive, Delete, Move to Spam,
  Move to (Folders), Move to Inbox in Trash and Spam, Undo of a move, the row and
  reader context menus and Command Palette commands, VoiceOver row actions, Copy
  Address, Open Link and Copy Link, the received-attachment actions, Remote Message
  Content, on-device summaries and translation.
- **Not offered, deliberately:** **Labels** and label checkboxes, because IMAP organizes
  mail in folders, which Move to covers; and Gmail's view-based Move to, which removes only
  the shown label, because an IMAP message is in exactly one folder. The
  [Threads](#synchronization) its Message-IDs name open from the saved mail in the Mac
  reader, as [the Mac client](macos-client.md) describes, and in the iPhone and iPad
  [Thread view](catch-up.md#thread-view); the iPhone and iPad reader the Inbox list opens
  shows one message.
- **Offered with sending:** Reply, Reply All and Forward, from a connection with
  verified SMTP, as [Reading](#reading) describes.

## Online search

Once typing pauses, below the results saved on this device, the server searches the text of the
Inbox and the connection's other selectable folders: folders with a declared role first,
then the rest in listing order, leaving out Trash and Spam, including chosen ones, as Gmail's search does. One
search covers up to 50 folders and the newest 50 matches of each, and says when folders
or older matches were left out; a folder the server no longer selects is skipped. The
[saved search's fields](gmail-inbox.md#searching-saved-mail) narrow it too
([#3845](https://github.com/unwired-dev/product/issues/3845)): `from:anna` reaches the server as
`FROM anna`, and `after:2026-10-01` or `before:2026/10/01` as `SINCE` or `BEFORE` that day, read
by the server's clock; the other words stay one `TEXT` key, as do an unknown field, a date that
does not exist and a year IMAP cannot write, before 1900 or after 2500. IMAP has no search
key for attachments, and a `Content-Type` search drops some servers' connections, so
`has:attachment` keeps those of each folder's newest matches whose structure marks an
attachment, as the row's sign does; with nothing else typed, every message matches. IMAP
results join Gmail's and Microsoft's in the unified Inbox, newest first, and open in the
reader without being saved. A result's row and reader offer its folder's organizing actions
([#3683](https://github.com/unwired-dev/product/issues/3683)). A result leaves the open search once a change made here
moves it out of its folder or finds it no longer on the server; one another client
deleted or moved stays listed until then or until the next search
([#2451](https://github.com/unwired-dev/product/issues/2451)).

## Sending

A connection with verified SMTP is offered in **From** like a Gmail mailbox, and its
messages use the [Outbox](outbox.md): the Undo Send Window, the Convex claim, and
durable handoff before submission. Sending also needs exactly one selectable folder
the server declares with the `\Sent` role; without one, Send refuses with **This
mailbox's mail server has no Sent folder to keep a copy, so it cannot send.** A message
waits to send until the connection's folder list has been read.

- The shared Inbox leaves the Bcc field, with its folded lines, out of the copy it
  submits; the message names its own Message-ID. Native code inserts the verified file
  bytes, logs in to SMTP with the connection's SMTP password (or its IMAP one), and
  submits from the connection's address to the To, Cc and Bcc recipients.
- A refusal before the server could accept the message keeps it apart from an uncertain
  one. A refused password says **Not sent. The mail server did not accept this
  mailbox's password.**, a server's permanent refusal (including a refused recipient)
  says **Not sent. The mail server refused this message.**, a message over the server's
  advertised size limit is too large, and a temporary refusal, an unreachable server
  or a failed TLS setup waits to send and tries again.
- Once the message's end may have reached the server without a final answer, its
  outcome is **Delivery unknown** and it is never submitted again automatically.
  **Check Again** looks for exactly one copy with its Message-ID in the Sent folder,
  which confirms it; otherwise it stays unknown until the person chooses **Edit Anyway**.
- A message SMTP accepted is recorded as sent before its copy is filed, and the row says
  **Sent. Saving a copy to Sent…**. Filing appends the message, with its Bcc field,
  read, to the Sent folder unless a copy with its Message-ID is already there, so a
  lost answer or a relaunch files it again without a second copy and never submits the
  message again. While filing waits, the row says why: the server cannot be reached,
  storage is locked, the password was refused, or the Sent folder is gone. Edit is not
  offered for an accepted message. Removing the connection drops a copy still waiting.
  Once the copy is there, a Sent folder saved on this device is read again before the
  message leaves the Outbox, so an open Sent list shows it without a pull-down.

## Engine and dependencies

The engine is [SwiftMail](https://github.com/Cocoanetics/SwiftMail) 1.18.0, pinned
by its tag's commit. Its exact revisions and linked products are owned by
[`native/private-inbox/Package.swift`](../native/private-inbox/Package.swift), with the
resolved dependency graph in [`Package.resolved`](../native/private-inbox/Package.resolved).
Both hosts must build that graph and pass their `verify:bundle` gate. Incremental
Expo generation must update the pin and restore missing product links.

To update the engine, change the revision in `Package.swift`, run `swift package
resolve` in `native/private-inbox`, commit both files, and update the reviewed list in
both hosts' `scripts/verify-native.ts`. The synthetic metadata check compiles the
sources without Swift packages and gets an engine stub instead.

SwiftMail parses the IMAP wire protocol inside native sessions; TypeScript decides
what to do with the results. The folder listing, folder synchronization, online
search and Sent filing run in TypeScript over short-lived native sessions: native code logs in for a verified
connection at its current generation and returns an opaque handle. It answers one
command at a time: the capabilities, the folders with their LIST attributes, a
read-only EXAMINE of a folder (its UIDVALIDITY, UIDNEXT and message count, refusing a
folder without UIDVALIDITY), and envelopes or flags of that folder's messages by UID,
from a UID onward or by the newest sequence numbers. A search examines one folder and
returns its newest matching UIDs and how many matched in all, refusing a folder the
server no longer selects, one without UIDVALIDITY and a query in a charset the server
cannot search, and failing when the server completes it without reporting the matches
or an ESEARCH item it was asked for; it matches either text or a Sent copy's Message-ID header. Seznam
Email's server drops the connection on a Content-Type header search in a folder
that holds messages ([#2402](https://github.com/unwired-dev/product/issues/2402)),
so a Sent copy is not looked up by its MIME boundary. An append stores an outgoing message, read, in a folder: native
code reads the message from the Outbox and appends it only for a trusted device. UID-set and newest-message requests name at most 200 messages; a UID-range request reads from its starting UID onward, at most 200 messages.
TypeScript keeps the checkpoint arithmetic, decides which messages to read, and
closes the session when the work ends, whether it succeeded or failed. IDLE runs the
same way: TypeScript checks the capability, then asks the session to wait on a folder
for a bounded time. Native code sends IDLE, ends it with one DONE after the first
event or the bound, whichever comes first, and reports the kinds of events the server
sent until it answers DONE; TypeScript
decides which of them are a change. Native code also
closes a session after 60 seconds unused or 15 minutes open, and when the
connection's generation changes, as on removal, sign-out or a new password.
Closing a session answers a command still in flight at once, and native code
delivers no later result. A connection may hold four open sessions.

Organizing runs the same way. TypeScript plans each saved change over a session:
it selects the folder, checks the UIDVALIDITY and whether the message is still
there, and then sets or clears `\Seen` or `\Flagged`, moves it, or copies it and
deletes the source with `UID EXPUNGE`. Native code offers only select, flags,
store, move, copy and expunge. Each answers with a fixed failure code and refuses
a folder the server opens read-only. A command that fails after it was sent is
reported as interrupted, so TypeScript never resends an uncertain move.
Filing a Sent copy runs the same way: TypeScript searches the Sent folder for the copy's
Message-ID and appends the message in the same session only when no copy is there.

Every metadata read (envelopes, flags, sizes, the history page and the prefetch
preflight) receives at most one FETCH reply per message it names, or 200 for a
UID-range read, counting unsolicited replies, and no streamed section except the
envelope read's References, Content-Type and List-Id fields and the preflight's header
fields, at most 256 KiB per reply across its sections and per
named message in all. SwiftMail
checks each reply and each section's declared size before keeping it; a server that
sends more fails the read as too large and loses that connection, without waiting for
a command timeout. A synchronization that fails this way reports the failure and
retries at the next one; an organizing change whose presence check fails this way
stays pending and its next step is tried again later. Literals nested in ENVELOPE are not counted: each FETCH
attribute is bounded by SwiftMail's 1 MiB response buffer, and each reply by its
64-attribute limit.

Closing a session also closes its connection at once: in SwiftMail 1.18,
cancelling an active command closes its transport, and disconnecting no longer
waits for that command. The hosted TLS test proves it on the wire: the fixture
never answers a SELECT, and closing that session ends its connection within
seconds ([#1184](https://github.com/unwired-dev/product/issues/1184)). The hosted
close-answers-at-once cases, including a session closed during IDLE, use a
controlled `ImapSession`.

## Validate

The [Mac](../apps/macos/test/inbox.test.tsx) and [Expo](../apps/mobile/test/inbox.test.tsx)
Inbox tests for [#4210](https://github.com/unwired-dev/product/issues/4210) search
unified Archive in a synthetic IMAP folder named Filed. Both find a message outside
the 200 cached messages. On Mac the other window keeps its 200 unread messages and
omits the match. On mobile clearing the query releases the search results, and
**Close Search** restores the recent list. These component tests use the real IMAP
store with simulated responses. They do not exercise native devices or live mail.

From the workspace root:

```sh
mise exec -- pnpm --filter @private-email/mail-core exec vitest run test/imap.test.ts test/imap-organize.test.ts test/imap-send.test.ts test/imap-registration.test.ts test/imap-remote-content.test.ts test/imap-attachments.test.ts test/imap-prefetch.test.ts test/imap-history.test.ts test/imap-search-history.test.ts
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer mise exec -- zsh native/private-inbox/integration/test.zsh ios
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer mise exec -- zsh native/private-inbox/integration/history.zsh
```

From `native/private-inbox`:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter swiftMailRefusesAPlaintextServer
```

The shared organizing tests (`test/imap-organize.test.ts`) cover role mapping and
capability limits, read state, archive with Undo, changes made to several messages at
once with their one notice and Undo, an outage across relaunch, unknown
move outcomes, durable COPY continuation, concurrent removals, a new UIDVALIDITY,
changed roles, a removed destination, settled folder views, search scope and limits,
and IDLE interruption and recovery. In `test/thread-mail.test.ts`, moving a Sent reply
to Trash leaves the original message in the Inbox Thread. The Thread opened in Trash
shows only the reply. After Undo, the Inbox Thread lists the reply once under its new
Sent UID, and its body opens. Moving a Sent reply to Archive keeps it in the
Thread under its new Archive UID. After an offline restart, opening either
message lists the reply once above the original without a server read. An
unrelated Archive message with the same subject and the reply's former UID
stays separate. The shared tests use a controlled provider fixture
([`testing/imap-mailbox.ts`](../packages/mail-core/src/testing/imap-mailbox.ts)), rather
than a wire server, through the real Inbox store and encrypted-cache contract. They
also cover registration through the synthetic vault and MIME parsing against
`postal-mime`. In `test/imap.test.ts`, two IMAP hosts serve the same address with
matching Thread roots and UIDs but different Sent replies. When one host recreates
Sent and reuses the UID for unrelated mail, only its Thread loses the reply.
The other connection still lists and opens its own reply.

In `test/imap.test.ts`, two IMAP hosts serve the same address with overlapping
message IDs and different mail. Each rejects its second history request with
`imap-refused`. Each Inbox still shows its 200 most recent messages and local
search finds its 500 saved messages. Repairing one password through the synthetic
vault and simulating a new cache generation resumes only that Inbox at its own
cursor. The other waits for its own repair. Without a manual refresh or relaunch,
local search then finds all 501 messages on one host and 502 on the other, once
each. Live password repair on devices remains part of
[#855](https://github.com/unwired-dev/product/issues/855).

In `test/imap-history.test.ts`, the synthetic server goes offline after the
Inbox saves 500 of 501 messages. A saved search finds the oldest downloaded
message. Archiving it hides it from Inbox searches across an offline restart.
On reconnect the server moves it once, and the download resumes from that
message's UID. Reopening the saved mail shows all 500 remaining messages once
each in the Inbox and the moved message once in Archive. This check covers
the store with controlled responses, leaving live IMAP and the app UI untested.

The [unified Archive test](../packages/mail-core/test/unified-mailboxes.test.ts)
uses two controlled IMAP connections with the same folder name, UIDVALIDITY and
UID. During saved search, the list includes the first connection’s older message and the
second connection’s cached message. The ordinary list keeps the cached message
and excludes the search result throughout, without another server read. This
checks the shared stores and list filter. Scrolling past the cache on the
maintained clients remains open in [#4183](https://github.com/unwired-dev/product/issues/4183).

In `test/thread-mail.test.ts`, two replies in one Thread share a UID and UIDVALIDITY
across Archive and Sent. Opening the Sent reply offline marks only that reply as read.
After an offline restart, the Inbox message and archived reply still show as unread.
When the store reconnects, the synthetic server receives one read change for Sent.
This test exercises neither a live server nor a native reader.

In `test/imap-search-history.test.ts`, a saved search finds an Archive message
older than the 200 cached messages. Mark as Read stays queued across an offline
restart. When the synthetic server recreates Archive with a new UIDVALIDITY and
reuses the UID, the store rejects the change without a server write. The next
search shows only the unread replacement at that UID.

The same suite holds a local read of the old Archive until the open search
shows the replacement beyond its 200 recent messages. When the old reply
arrives, the search still lists the replacement once, with no further server
read. Closing the search leaves the 200 recent messages. This check uses
controlled IMAP and storage responses.

The same suite checks a change of Trash folder during a saved search
([#4230](https://github.com/unwired-dev/product/issues/4230)). With a controlled
IMAP provider, the new Trash folder leaves All Mail and the former one returns
without another server read. The store makes all 201 messages in the new Trash
folder available to search. The ordinary list keeps the newest 200 during and
after the search.
This covers the shared store and unified lists. It does not exercise a native
window or a live server.

The sending journeys (`test/imap-send.test.ts`) run the real Draft store,
Outbox and IMAP Inbox against controlled native bridge fixtures for IMAP and SMTP: one submission from
the sending connection only, a delivered copy without Bcc and a Sent copy with it and
the same Message-ID, an open Sent folder showing the filed copy, a lost filing answer and
a relaunch while filing without a second copy or submission, each refusal before acceptance, an ambiguous acceptance confirmed
only by one Sent copy, a stop after acceptance read as unknown, and refusal without a
Sent folder or verified SMTP. In `test/imap-responses.test.ts`, the Outbox files a
reply in Sent. After synchronization, opening the saved Thread from either message
lists the filed reply once above the received message. The first References ID
links them even though In-Reply-To names a different message.
`test/imap-registration.test.ts` checks that SMTP is
verified on its own with its own password and that each form builds its reviewed SMTP
endpoint. `test/imap-remote-content.test.ts` checks that remote images load only once a
presentation authorizes them, cache restoration and Never, loads ending with the last
reader and the Inbox, a new UIDVALIDITY restoring nothing, and the display budget shared
with Gmail readers. `test/imap-sent-recipients.test.ts` checks which mail keeps whom it was
addressed to, and `test/imap-sent-history.test.ts` which saved Sent message to an address
is the latest. `test/thread-mail.test.ts` lists the saved mail of pinned Threads.
When the synthetic server expunges one of two Sent replies, refreshing Sent
removes just that reply from the Thread even if the server refuses history reads.
After an offline restart, opening either remaining message lists the surviving Sent
reply and the original Inbox message once each, newest first, without a server read.
With the original message missing, the synthetic IMAP test links an Inbox reply
to two Sent replies by the first References ID. After an offline restart, opening
the cached Sent reply finds the older reply on the second page of saved history.
Opening any of the three replies lists each once, newest first, without a server
read. Unrelated mail with the same subject stays separate. The newest Sent
reply opens as HTML offline. If its rich view fails, the store still provides
the full plain text with the quote and a version with just the new text
([#4101](https://github.com/unwired-dev/product/issues/4101)). Native controls
and live IMAP remain outside this test's scope.

Another test reopens a Thread offline, reads the saved Inbox body and downloads the missing Sent
reply body on retry once the server is reachable. When the synthetic server recreates
Sent with a new UIDVALIDITY and reuses the reply's UID for unrelated mail with the
same subject, the old reply reports a missing body. After a refresh, the Thread
lists the new linked reply and the original message, and the new reply opens.
If the refresh finishes while the reader or Pins is loading saved history,
neither lookup returns the retired reply or holds it for the reader.
Opening a retired message yields no Thread, so the reader keeps that message alone.
With a saved Sent history segment missing, the offline Thread lookup fails
and exposes neither the archived reply nor the Sent reply. Restoring the segment
and retrying in the same Inbox lists all three messages newest first without
a server read. If storage locks during a saved Thread lookup, the old lookup
returns nothing even after the same mailbox generation reopens. Only a fresh
lookup makes the Sent reply available to the reader again.
`test/imap-attachments.test.ts` lists an attachment without a server
read, downloads its exact bytes from the message source, opens and shares it, and covers
an unreachable server, a refused password, locked storage, an expunged message,
cancellation that aborts the source read and frees its load once the read ends, a new
UIDVALIDITY with a download in flight, including for a folder that
had left the cache, a body arriving after that change, isolation between folders
whose names contain delimiters, and deletion with the last reader and the Inbox.

In `test/imap-history.test.ts`, a complete Inbox receives 501 more messages from
the controlled server. After one page downloads and the next fails, saved search
finds the original message and the 500 downloaded arrivals. One more message
arrives while the store is closed. On relaunch the resumed history download fetches
the missing UID before the new arrival. Saved search lists all 503 messages once each without
contacting the server. Clearing the search restores the 200 recent messages.

`test/imap-history.test.ts` downloads a 1,100-message Inbox and a 600-message Archive
in bounded reads while the Inbox keeps 200 recent messages. After an outage and
relaunch, a saved search finds all 500 downloaded Inbox messages without contacting
the server. As the download resumes from its saved cursor, the same search lists
1,000 then 1,100 messages, newest first. Closing it leaves the newest 200.
The suite also removes a message expunged during the download and adds one that
arrived, restarts only the folder whose UIDVALIDITY changed, keeps history for a
folder evicted from the cache, and reports a refused password.
A controlled run removes two messages from different pages of a 1,100-message
Inbox. The connection drops after the store records the first removal. The newest
200 messages remain available. On relaunch the store checks only the remaining
pages. Saved search then lists all 1,098 surviving messages once each without
contacting the server ([#4198](https://github.com/unwired-dev/product/issues/4198)).
With controlled IMAP responses, it also pauses after saving 500 of 501 Archive
messages. The server recreates Archive with a new UIDVALIDITY and reuses all 501
UIDs for different messages. On relaunch the store saves each replacement once,
discards the old page and keeps the Inbox history without downloading it again.
`test/imap-search-history.test.ts` searches downloaded mail beyond the newest
200 messages, keeps a selected message open after search ends and reopens its
saved body offline after relaunch. `native/private-inbox/integration/history.zsh`
runs both IMAP suites alongside Gmail and Microsoft history against the encrypted
store in a signed Mac process with controlled provider responses.
`test/imap-prefetch.test.ts` saves recent single-part bodies after synchronization
without reading the source of a message with an attachment, opens them offline, reads
nothing again at the next synchronization, pauses while the server cannot be reached or
refuses the password and resumes afterwards, preserves that refusal through an overlapping
synchronization and its metadata-conflict retry, protects recent bodies before prefetch
starts, preserves bodies opened
during the header preflight, shares an in-flight prefetch with an
explicit open, and keeps no body read before a new UIDVALIDITY, including one committed
by another store. The fixture dates mail
older than any recent window unless a test dates it. Both hosts' rendered `attachments.test.tsx` journeys download,
retry, open and share an IMAP attachment and delete it when the reader closes. The native suite checks password custody, Gmail isolation and stale
operations, IMAP sessions (one command at a time, their connection generation, the
per-connection limit, expiry, and closing on a new generation, sign-out and an explicit
close that answers a controlled session's command in flight at once), SMTP verification before a connection is added, the SMTP password, the
envelope and Bcc removal, refused envelopes, and filing a Sent copy that keeps Bcc. The plaintext-server test exercises the real SwiftMail transport refusing
a connection before credentials are sent.

In `test/imap-history.test.ts`, a controlled listing omits a shared folder on
relaunch after the store has saved 500 of 501 messages. The store finishes a
personal folder without showing the shared folder or requesting its history.
When the shared folder returns, the store resumes at the saved cursor and
keeps each UID once. The test simulates the native listing response and
does not exercise a live server.

The hosted iOS runner owns a TLS IMAP protocol fixture, its synthetic certificate,
port and disposable simulator. It installs trust only on that simulator and checks
real engine authentication, folders, the session's EXAMINE and its envelope and flag
reads (including `UID n:*` naming the newest message below n), raw body reads, the
prefetch preflight's header-only read of unfolded MIME fields,
UIDVALIDITY refusal, oversized-literal refusal, a stalled source read whose cancellation
closes its session at once, and closed sessions. It also checks
`\Seen` changes, MOVE with COPYUID, COPY with `UID EXPUNGE` on a server without MOVE,
refusal without MOVE or UIDPLUS, a refused destination, a connection dropped after MOVE,
a removed folder, cross-folder search, a history read that clamps an oversized UID range
reply to its bounded window, refusal of unsolicited FETCH replies beyond a read's
messages and of header literals beyond a message's budget, and IDLE over a session waking on a change, timing out, and ending when its
session closes. A
TLS SMTP fixture beside it, with the same certificate, checks real SwiftMail submission
over implicit TLS and STARTTLS, leaving a server without STARTTLS before any password,
a refused password, a temporary refusal, a refused recipient without partial delivery,
a permanent refusal after the message, and interruptions at MAIL FROM, RCPT TO, DATA,
during content, and after the message's end. Content-phase interruptions remain unknown;
earlier interruptions remain safe to retry. The IMAP fixture checks
a session's Message-ID search of the Sent folder and a single APPEND that the search
then finds. Its certificate
never changes production validation or trust on the host Mac.

### Controlled standards server

`mise exec -- zsh native/private-inbox/integration/standards-server.zsh` runs the iOS
suite above against the controlled standards server of
[#2388](https://github.com/unwired-dev/product/issues/2388): Dovecot 2.3 and Postfix 3.7
in a local Docker container ([`standards-server/`](../native/private-inbox/integration/standards-server/))
with synthetic `example.test` mailboxes only. The script makes a certificate authority
for the run, which only the run's disposable simulator trusts, starts a second
container presenting an untrusted self-signed certificate, and removes the containers
and keys afterwards. It needs a running Docker engine. The unchanged engine exercises:

| Endpoint                                              | Result                                                                    |
| ----------------------------------------------------- | ------------------------------------------------------------------------- |
| IMAP 993, implicit TLS, password                      | Login, SPECIAL-USE roles, delivered mail read, searched, marked and moved |
| SMTP 465, implicit TLS, password                      | Submission delivered                                                      |
| SMTP 587, STARTTLS before AUTH, password              | Submission delivered                                                      |
| IMAP 993, Sent folder                                 | Sent copy appended and found by its Message-ID                            |
| IMAP 143, STARTTLS offered, LOGIN allowed without TLS | Refused as insecure; the engine has no IMAP STARTTLS                      |
| SMTP without STARTTLS, AUTH offered in plaintext      | Refused as insecure                                                       |
| IMAP 993 and SMTP 465, untrusted self-signed cert     | Refused as insecure                                                       |

The run then checks the server logs: IMAP authenticated on 993, SMTP
authenticated on 465 and 587, and no credentials reached 143, the plaintext SMTP listener or the
untrusted server.
On 18 November 2026 the run passed all 105 tests of the suite on an iOS 27.0 iPhone 18 Pro
Simulator, built with Xcode 27.2 (27B52) against Docker Engine 29.9.3, from `main` at
`9f706166f` with this change applied. On 19 November 2026 it passed all 105 tests again
with the Message-ID lookup of [#2402](https://github.com/unwired-dev/product/issues/2402),
from `main` at `eb28e204d` with that change applied.

This is not provider certification and does not run on the Mac host, whose trust the
synthetic certificate authority never changes. Pinned certificates are
[#2005](https://github.com/unwired-dev/product/issues/2005).

### Certification mailboxes

`native/private-inbox/integration/providers.zsh [ios|macos]` runs the iOS suite, the
Mac suite or both against the dedicated iCloud Mail and Seznam Email certification
mailboxes of [#2399](https://github.com/unwired-dev/product/issues/2399). Run it under
`op run --env-file <file outside the repository> -- mise exec -- zsh …`, with that file
naming the password-manager fields for `UNWIRED_ICLOUD_ADDRESS`, `UNWIRED_SEZNAM_ADDRESS`
and their mail-client passwords `UNWIRED_ICLOUD_PASSWORD` and `UNWIRED_SEZNAM_PASSWORD`,
as the [operator setup](https://github.com/unwired-dev/product/issues/632) describes. The
script hands them to `test.zsh`, which passes them only to xcodebuild as `TEST_RUNNER_`
variables, so they reach the test process without being written to the generated scheme.
Each host's run writes to an `artifacts/private-inbox/integration.*` directory the script
creates, and each result bundle is kept only as the test results it records. The runs'
output is shown once a scan finds no address, iCloud Mail user name or password in it or in
those directories, which are then kept, also when a test failed or the certification test
did not pass on a host, either of which fails the script. When the scan finds a credential,
cannot read a file or is interrupted, the script removes this run's evidence and fails. The
Mac run needs `UNWIRED_STORAGE_PROFILE`, like `test.zsh macos`. Each mailbox sends one
message to the other through the unchanged engine; the test then reads, marks, moves and
files it, and afterwards tries to remove this run's messages from every INBOX, Sent and
Trash folder of both mailboxes, also when a step failed. The search for messages the server accepted, or may
have, polls for 70 seconds shared by both deliveries; cleanup polls for one the test did not
find for 16 seconds more, shared by both mailboxes, within the test's 120-second allowance.

| Step               | iCloud Mail                                                                               | Seznam Email                                                                                                                                                          |
| ------------------ | ----------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| IMAP 993 login     | Name part of the address, app-specific password                                           | Full address, mail-client password                                                                                                                                    |
| Wrong password     | Refused as an authentication failure on IMAP and SMTP                                     | Refused as an authentication failure on IMAP and SMTP                                                                                                                 |
| SMTP submission    | 587, STARTTLS; delivered to Seznam Email                                                  | 465, SSL/TLS; delivered to iCloud Mail                                                                                                                                |
| Delivered message  | Found by text search, read, marked and moved to Trash using COPY and targeted UID EXPUNGE | Found by text search; envelope, source, `\Seen` cleared and set and MOVE to Trash                                                                                     |
| Folders and roles  | Sent and Trash roles on LIST                                                              | Sent, Drafts, Archive, Junk and Trash roles on LIST                                                                                                                   |
| Sent filing        | The test finds no provider-filed copy, appends one and verifies it by Message-ID and text | No copy filed by the server. The Message-ID lookup finds none, so the copy is appended, and the lookup that follows and a text search each find exactly that one copy |
| Extensions of note | IDLE, ESEARCH, CONDSTORE, QRESYNC, UIDPLUS; no MOVE or SPECIAL-USE                        | MOVE, UIDPLUS; no IDLE, ESEARCH, CONDSTORE or SPECIAL-USE                                                                                                             |

After the owner opened iCloud Mail for the certification account, IMAP LIST returned
INBOX, Sent Messages, Deleted Messages, Drafts, Junk and Archive. LIST marked Sent
Messages and Deleted Messages with Sent and Trash roles. Drafts, Junk and Archive
had no special-use flags. [#2401](https://github.com/unwired-dev/product/issues/2401)

On 19 November 2026 the certification test passed on an iOS 27.0 iPhone 18 Pro
Simulator and macOS 27.2 (26B123) using Xcode 27.2 (27B52) and this change on top of
`4faf00f00`. The iOS suite passed 105 tests and skipped the controlled standards
server test. The Mac suite reported 60 Keychain `.locked` issues across 57 other
tests, as in the first run. The Mac run skipped the controlled standards server
test and three loopback TLS tests. The credential scan passed.

The first run that day, built with Xcode 27.2 (27B52) from `main` at `eb28e204d`
with the certification test applied, passed the certification test on both hosts
with two known issues. iCloud Mail listed only INBOX, and Seznam Email dropped
the connection on a MIME-boundary Sent lookup (#2402). On `592c536af` with the
Message-ID lookup of [#2431](https://github.com/unwired-dev/product/issues/2431)
applied, the iOS suite passed with only the iCloud Mail exception still active.

### Certification status

On 30 November 2026 the owner accepted the evidence in this guide as the IMAP and SMTP
certification of [#632](https://github.com/unwired-dev/product/issues/632), under the
[ADR 0069 acceptance](adr/0069-expand-the-apple-launch-to-power-user-mail.md#imap-and-smtp-certification-acceptance-2026-11-30).
It covers these combinations:

| Server                      | IMAP                        | SMTP                             | Sign-in               | Evidence                                                                          |
| --------------------------- | --------------------------- | -------------------------------- | --------------------- | --------------------------------------------------------------------------------- |
| iCloud Mail                 | `imap.mail.me.com` 993, TLS | `smtp.mail.me.com` 587, STARTTLS | App-specific password | Native engine on iPhone and Mac; app on iPhone, iPad and Mac                      |
| Seznam Email                | `imap.seznam.cz` 993, TLS   | `smtp.seznam.cz` 465, SSL/TLS    | Mail-client password  | Native engine on iPhone and Mac; app on iPhone, iPad and Mac                      |
| Controlled standards server | 993, TLS                    | 465, SSL/TLS, and 587, STARTTLS  | Password              | Native engine on iPhone; app on iPhone for connecting and one invitation response |

iPhone and iPad are Simulators on iOS 27.0, the Mac ran macOS 27.2 and 27.2.1, and the
app runs used the development Convex deployment and Google Product Sign-In. The
[records below](#certification-runs-through-the-app) state each run's result and limits.
Fastmail, the other [catalogued providers](#catalogued-providers) and other servers
entered by hand can be set up with settings the person reviews; certification covers only
the combinations above. No record claims universal IMAP or SMTP compatibility.

These scenarios were not exercised through the app on a live provider or the controlled
server. Accepting them does not mean they passed. Earlier records that say a scenario
stays on #632 refer to this section:

| Not exercised                                                                                            | Outcome                                                                                               |
| -------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| **Delivery unknown**, then **Check Again**; an interrupted move                                          | Release check in [#855](https://github.com/unwired-dev/product/issues/855): controlled server, iPhone |
| A password the provider refuses, then repaired; a chosen Spam folder, then **Move to Spam** and **Undo** | Release check in #855: iCloud Mail, iPhone and Mac                                                    |
| Inline images, **Star** and **Remove Star**, **Undo** of a sent message                                  | Release check in #855: both providers, iPhone and Mac                                                 |
| Background refresh                                                                                       | Release check in #855: a physical iPhone and iPad                                                     |
| iPad repeats of the checks in the first three rows                                                       | Accepted; iPad shares the Expo client with iPhone                                                     |
| A session the server closes without a network loss; a changed UIDVALIDITY of the Inbox                   | Accepted on automated tests                                                                           |
| Native Mac reads from a controlled TLS server                                                            | Accepted; the Mac connected to both providers over TLS                                                |
| **Share** and every Save action, including Save to Downloads; attachments over the 25 MiB limit          | Accepted; behavior of the app rather than of a provider                                               |
| Push wakes                                                                                               | Not applicable; wakes support Gmail only                                                              |

Every other gap in the records is neither accepted nor waived, and #855's existing criteria
still apply to those they cover:

- Mac runs of **Delivery unknown** and an interrupted move.
- Reply All, Cc and Bcc, and loading remote images.
- An outage that cuts an open Seznam Email connection, and a Seznam Email password refused,
  then repaired.
- A folder recreated while a download is open.
- The meeting invitation cases the records list as not run, and any gap not named here.

### Certification runs through the app

Each record holds only non-secret facts: no addresses, passwords or mail content.

On the Mac, read labels through the accessibility API or XCUITest, not through System
Events' `entireContents()`: it names each button by its title, so a later
`description()` of a second button with the same title answers for the first
([#2621](https://github.com/unwired-dev/product/issues/2621)).

On an iPhone or iPad Simulator the operator never types a credential, because the XCTest
runner that drives the Simulator writes the text it types, also when it is read from
standard input, to its own diagnostic log on the Mac
([#2685](https://github.com/unwired-dev/product/issues/2685)). Each address, password and
Recovery Key goes through the Simulator's pasteboard instead, read at run time from the
password manager by running
`native/private-inbox/integration/simulator-credentials.zsh` under
`op run --env-file <file outside the repository>`:

1. `simulator-credentials.zsh copy <udid> <variable>` puts the value on that Simulator's
   pasteboard. Keep **Automatically Sync Pasteboard** in Simulator's Edit menu off, or
   Simulator closed, so the value does not reach the Mac's pasteboard. From this copy
   until the software keyboard closes, take no screenshot, also when the paste fails or
   the pasteboard has been cleared: the keyboard's suggestion bar offers **Paste from
   CoreSimulatorBridge** with the value in plain text
   ([#2685](https://github.com/unwired-dev/product/issues/2685)). For the same time, run
   no agent-device `snapshot` or `open --foreground`: when the accessibility tree comes
   back sparse, they save a screenshot of their own, `snapshot-fallback.png`
   ([#3053](https://github.com/unwired-dev/product/issues/3053)). Take a snapshot before
   the copy, while no earlier pasted value can be on screen, then read the screen with
   `diff snapshot`, which compares against it, and act at that snapshot's coordinates or
   by selector, such as `press 'label="Paste"'`; these save no screenshot. While a field shows the value, step 4 applies instead.
2. Open the edit menu and press **Paste**: in Google's sign-in sheet, long-press the
   field; in the app, tap the focused field again. The keyboard's own Paste key pastes
   nothing into the app's fields. On iPad, focus **Recovery Key**, which scrolls it clear of
   the software keyboard, and take step 4's snapshot before the copy
   ([#2743](https://github.com/unwired-dev/product/issues/2743)).
3. `simulator-credentials.zsh clear <udid>` empties the pasteboard at once.
4. When the field shows its text, as **Recovery Key** does, nothing may read the screen
   while it holds the credential: screenshots, accessibility snapshots and agent-device
   commands that wait, settle or target a ref or selector keep what they read in files on
   the Mac. Take the snapshot before pasting, then press the field's action, such as
   **Unlock with Recovery Key**, at the coordinates that snapshot gave, and wait a few
   seconds. Before the next read, empty the field with `fill <x> <y> ""` at its
   coordinates, unless the operator watching the Simulator saw the field go.
5. After the run, with the Simulator deleted,
   `simulator-credentials.zsh scan <variable>... -- <path>...` lists each file under the
   paths that holds any of the passwords or the Recovery Key, also inside compressed
   result bundles. Scan at least `~/.agent-device`, `~/Library/Logs`, Xcode's DerivedData,
   the shell history, the temporary directory, the repository's `artifacts` and the
   operator's scratch files and session transcripts. A match fails the run's credential
   criterion.

- **2026-11-19, iPhone connect and read
  ([#2444](https://github.com/unwired-dev/product/issues/2444)).** Target: Expo client,
  Release build without a Mock Mail Session, iPhone 18 Pro Simulator on iOS 27.0, with the
  development Convex deployment. Build: the app source of
  `3f2363b2abe4acdd2c48dd12e5b5a9c42d0c48fb`. Toolchain: Xcode 27.2 (27B52). Operator:
  agent, with credentials read at run time from the approved password manager. Result:
  pass. Google Product Sign-In created a new Product Account. **iCloud Mail** connected
  with the app-specific password over `imap.mail.me.com` 993 (TLS) and
  `smtp.mail.me.com` 587 (STARTTLS), then **Add an IMAP Mailbox** › **Other IMAP
  Account** filled in `imap.seznam.cz` 993 (TLS) and `smtp.seznam.cz` 465 (SSL/TLS) from
  the catalog for the Seznam Email address, and connected with its mail-client password.
  Each Inbox listed real messages and one opened in the reader with remote images
  held back. The Mailboxes list showed both accounts' folders, including Seznam Email's
  `drafts`, `archive`, `spam` and `trash`. Limitations: Product Sync logged an
  unavailable failure right after sign-in, the `pullDrafts` pull failed as unavailable
  once the first IMAP mailbox connected, and Account & Devices showed the Gmail
  pending-changes notice on this account without a Gmail mailbox
  ([#2390](https://github.com/unwired-dev/product/issues/2390)). Mac, iPad,
  organizing, search, attachments, sending, IDLE, Sent filing, relaunch and recovery were
  not run and stay on #632.
- **2026-11-19, iPhone send and reply
  ([#2450](https://github.com/unwired-dev/product/issues/2450)).** Target, build,
  toolchain and operator as in the record above, with both certification mailboxes
  connected through the app the same way. Result: pass. A new message from iCloud Mail
  went through the Outbox, SMTP `smtp.mail.me.com` 587 (STARTTLS) accepted it, the row
  left the Outbox and the message appeared in the Seznam Email Inbox in the app. A reply
  from Seznam Email went out over `smtp.seznam.cz` 465 (SSL/TLS) and appeared in the
  iCloud Mail Inbox in the app. Over IMAP, its `In-Reply-To` named the original's
  Message-ID and its `References` included it, and each sending mailbox's Sent folder held
  exactly one copy, with the same Message-ID as the delivered message. In the app,
  Seznam Email's `sent` folder listed exactly one copy of the reply. A later message from
  iCloud Mail showed **Sending soon** with **Undo**, then **Sent. Saving a copy to
  Sent…**, and iCloud Mail's Sent Messages folder in the app then listed exactly one
  copy, but only after the list was pulled down
  ([#2454](https://github.com/unwired-dev/product/issues/2454)). A message from Seznam
  Email carried a `Date` header 12 seconds before its SMTP submission, consistent with
  the 10-second Undo Send Window. Afterwards no run message remained in any folder of
  either mailbox. Limitations: the first message stayed **Waiting to send**
  because `claimDraftDelivery` failed as unavailable. The development Convex deployment
  ran functions older than the app, and their validators rejected the
  `productAccountId` and `mailProfileCapability` arguments. After those functions were
  pushed, the row was delivered and the Private Sync pull failures of the record above
  stopped ([#2390](https://github.com/unwired-dev/product/issues/2390)). **Undo** itself
  and Delivery unknown were not exercised. Mac, iPad, attachments, organizing, search,
  IDLE, relaunch and recovery stay on #632.
- **2026-11-19, iPhone organize and search
  ([#2458](https://github.com/unwired-dev/product/issues/2458)).** Target, toolchain and
  operator as in the first record, on a new iPhone 18 Pro Simulator on iOS 27.0. Build:
  the app source of `2b6b0a2081d0b149db16bbede517c29cff5898db`. Both certification
  mailboxes were connected through the app as in the first record, and each Inbox
  received one test message from the other mailbox. Result: pass. Each step below was
  checked on the server over IMAP as well as in the app. In each mailbox, the row menu's
  **Mark as unread** cleared the message's `\Seen` flag and **Mark as Read** set it.
  **Move to** a folder without a role (iCloud Mail's unmarked `Archive`, Seznam Email's
  `newsletters`) moved the message there and **Undo** moved it back to the Inbox. iCloud
  Mail offers UIDPLUS without MOVE, so the app moved its messages with `UID COPY` and
  `UID EXPUNGE`. Seznam Email offers MOVE, so the app used `UID MOVE`. **Delete** moved the message to the Trash-role folder
  (`Deleted Messages`, `trash`), and **Move to Inbox** in the Trash view brought it back.
  Seznam Email declares `\Archive` and `\Junk`: the row menu's **Archive** moved the
  message to `archive`, the Command Palette's **Move to Spam** moved it to `spam`, and
  each **Undo** brought it back. iCloud Mail declares neither role, and no Spam folder
  was chosen. Its row menu and reader offered no Archive or Move to Spam, and the Command
  Palette showed Archive as not available and listed no Move to Spam. **Search Mail
  Servers** listed the Inbox copies saved on the device. Under **From mail servers** it
  also listed a message from each mailbox that had been appended over IMAP to a folder
  without a role and was never saved on the device. Afterwards no run message remained
  in any folder of either mailbox. Limitations: Mac, iPad, attachments, the star, IDLE,
  offline queueing, uncertain-move recovery, relaunch and large-folder backfill stay on
  #632.
- **2026-11-20, iPhone attachments
  ([#2471](https://github.com/unwired-dev/product/issues/2471)).** Target, toolchain and
  operator as in the first record, on a new iPhone 18 Pro Simulator on iOS 27.0. Build:
  the app source of `594c5a152f12ffd59a8ff56ff3a95b5e0313a91c`. Both certification
  mailboxes were connected through the app as in the first record. Attachment: one PNG
  image (`image/png`, 146,436 bytes, listed as 143 KB), added with the composer's
  **Attach Photo**. Result: pass. From each mailbox, a new message with the attachment
  went through the Outbox, iCloud Mail over `smtp.mail.me.com` 587 (STARTTLS) and Seznam
  Email over `smtp.seznam.cz` 465 (SSL/TLS), and arrived in the other mailbox. Over IMAP,
  `imap.mail.me.com` 993 and `imap.seznam.cz` 993 (TLS), the delivered message and the
  sender's Sent copy each carried one attachment part with the same file name, content
  type, decoded size and SHA-256 prefix (first 16 hex digits). In each receiving
  mailbox, the reader listed the attachment with its name and size, **Download** saved a
  file with the same size and prefix and **Open** showed it in Quick Look. **Reply** ›
  **Forward** then carried the attachment back to the other mailbox, and the delivered
  forward and its Sent copy had the same decoded size and prefix. Afterwards no run
  message remained in any folder of either mailbox.
  Limitations: once, Forward after **Download**, **Open** and closing the preview showed
  the attachment as **Not added: the file could not be read or saved**, and repeating the
  steps carried it. In the same reader the first **Open** showed no preview and the row
  returned to **Download** ([#2480](https://github.com/unwired-dev/product/issues/2480)).
  The first forward from iCloud Mail was sent, but its server copies were removed before
  they were checked, so the verified forward in that direction came from a second test
  message from Seznam Email. The machine was under heavy load: typed text dropped
  characters and Quick Look took many seconds to appear. Mac, iPad, Share and Save to
  Files ([#2469](https://github.com/unwired-dev/product/issues/2469)), inline images,
  attachments over the 25 MiB download limit, IDLE, relaunch and recovery stay on #632.
- **2026-11-20, iPhone IDLE freshness and relaunch
  ([#2491](https://github.com/unwired-dev/product/issues/2491)).** Target, toolchain and
  operator as in the first record, on a new iPhone 18 Pro Simulator on iOS 27.0. Build:
  the app source of `e7dd19fc4aac8c2405510201b841454d9080f0b1`. The certification
  Product Account was unlocked on this device with its Recovery Key, and both
  certification mailboxes were connected through the app as in the first record. Test
  messages were submitted between the two mailboxes over SMTP from outside the app, and
  each arrival time was read on the server as the message's IMAP `INTERNALDATE`. Result:
  pass. With the app active on All Inboxes, three messages submitted to iCloud Mail,
  which offers IDLE, appeared in the list without pulling it down, 5 to 10 seconds after
  they arrived on `imap.mail.me.com` 993 (TLS). A message submitted to Seznam Email,
  which does not offer IDLE, appeared about three minutes after it arrived on
  `imap.seznam.cz` 993 (TLS), with no interaction, as the five-minute poll allows.
  Another message appeared 12 seconds after the pull-down began, about two and a half
  minutes after its arrival. The app was then terminated, and a message was submitted to
  each mailbox while it was not running. After launch, both connections opened without
  asking for a password, Email Accounts showed each as **Updated just now**, the Inbox
  listed the earlier messages, and both new messages appeared 21 seconds after launch. A
  message submitted to iCloud Mail after the relaunch appeared 5 seconds after it
  arrived, consistent with a resumed IDLE wait. Afterwards no run message remained in
  any folder of either mailbox. Limitations: the delays include up to about 4 seconds
  between the operator's checks of the screen. Mac, iPad, background refresh and push
  wakes, IDLE interruption, password and connection recovery, offline queueing and
  large-folder backfill stay on #632.
- **2026-11-20, iPad connect, read, send and reply
  ([#2510](https://github.com/unwired-dev/product/issues/2510)).** Target: Expo client,
  Release build without a Mock Mail Session, a new iPad Pro 11-inch (M5) Simulator on iOS
  27.0, with the development Convex deployment. Build: the app source of
  `f065fdff4d670ced0e31a389a9f714d7357e3de5`. Toolchain: Xcode 27.2 (27B52). Operator:
  agent, with credentials read at run time from the approved password manager. Result:
  pass. Google Product Sign-In found the certification Product Account, and this device
  was unlocked with its Recovery Key. **iCloud Mail** connected with the app-specific
  password over `imap.mail.me.com` 993 (TLS) and `smtp.mail.me.com` 587 (STARTTLS).
  **Add an IMAP Mailbox** › **Other IMAP Account** then filled in `imap.seznam.cz` 993
  (TLS) and `smtp.seznam.cz` 465 (SSL/TLS) from the catalog for the Seznam Email address,
  and that mailbox connected with its mail-client password. After **Connect**, Email
  Accounts listed each mailbox as **Updated just now**. Before the mailboxes were
  connected, one test message was submitted over SMTP from each mailbox to the other.
  Each Inbox listed real messages, and the test message opened
  in the reader beside the list in each mailbox, which set its `\Seen` flag on the server.
  A new message from iCloud Mail showed **Sending soon** with **Undo**, then **Sending…**
  and **Sent. Saving a copy to Sent…**. The row then left the Outbox, and the message
  appeared in the Seznam Email Inbox in the app. A reply from Seznam Email showed **Sending
  soon** with **Undo**, then **Sent. Saving a copy to Sent…**, left the Outbox and
  appeared in the iCloud Mail Inbox in the app. Over IMAP, its `In-Reply-To`
  named the original's Message-ID and its `References` included it. Each sending
  mailbox's Sent folder held exactly one copy, with the same Message-ID as the delivered
  message, and the app listed that one copy in each Sent folder. Afterwards no run
  message remained in any folder of either mailbox. Limitations: the first recipient
  typed in the composer opened the system Contacts access prompt, which interrupted the
  address. Contacts access was then denied from the operator's tools, which ended the
  app. After launch the composer offered to restore the unsaved message, and the
  restored message was completed and sent. After the first tap on the reply's **Send**, no
  Outbox row appeared for 20 seconds; a second tap sent it. It was not tried again
  ([#2512](https://github.com/unwired-dev/product/issues/2512)). Mac, iPad organizing, search,
  attachments, IDLE and relaunch, recovery and large-folder backfill stay on #632.
- **2026-11-20, iPad organize and search
  ([#2548](https://github.com/unwired-dev/product/issues/2548)).** Target, toolchain and
  operator as in the record above, on a new iPad Pro 11-inch (M5) Simulator on iOS 27.0.
  Build: the app source of `fe1eee44ac0554b3dd8df37025e844adbb331585`. Google Product
  Sign-In found the certification Product Account, this device was unlocked with its
  Recovery Key, and both certification mailboxes were connected through the app as in
  the record above. Before they were connected, one test message was submitted over SMTP
  from each mailbox to the other. Result: pass. Each step below was checked on the
  server over IMAP as well as in the app. In each mailbox, the row menu's **Mark as
  Read** set the message's `\Seen` flag and **Mark as Unread** cleared it. The reader's
  **Folders** moved the message to a folder without a role (iCloud Mail's unmarked
  `Archive`, Seznam Email's `newsletters`), and **Undo** moved it back to the Inbox. iCloud
  Mail offers UIDPLUS without MOVE, so the app's move path there is `UID COPY` with
  `UID EXPUNGE`, and the message came back to the Inbox under a new UID. Seznam Email offers
  MOVE, so its path is `UID MOVE`. The paths follow from each server's capabilities; the
  IMAP commands themselves were not captured. The row menu's **Delete**
  moved the message to the Trash-role folder (`Deleted Messages`, `trash`), and **Move to
  Inbox** in the row menu of the Trash view brought it back. Seznam Email declares
  `\Archive` and `\Junk`: the row menu's **Archive** moved the message to `archive`, the
  Command Palette's **Move to Spam** moved it to `spam`, and each **Undo** brought it back.
  iCloud Mail declares neither role, and no Spam folder was chosen. Its row menu offered
  only Mark as Read or Mark as Unread, Pin and Delete, the reader's toolbar and **More**
  menu offered no Archive or Move to Spam, and the Command Palette showed Archive as not
  available and listed no Move to Spam. In All Inboxes, **Top Results** listed the two
  Inbox test messages known on the device, one with its body saved and one marked to
  download from the mail server when opened. **Search Mail Servers** then listed, under **From mail
  servers**, a message from each mailbox that had been appended over IMAP to a folder
  without a role and was never saved on the device, and each opened in the reader.
  Afterwards no run message remained in any folder of either mailbox. Limitations: while
  the Search field had focus, the first tap on **Search Mail Servers** only ended editing
  and started no search. The next tap started it. This happened on two attempts
  ([#2549](https://github.com/unwired-dev/product/issues/2549)). Mac, iPad attachments,
  the star, IDLE and relaunch, offline queueing, uncertain-move recovery and large-folder
  backfill stay on #632.
- **2026-11-20, iPad attachments
  ([#2567](https://github.com/unwired-dev/product/issues/2567)).** Target, toolchain and
  operator as in the iPad connect record, on a new iPad Pro 11-inch (M5) Simulator on iOS
  27.0. Build: the app source of `6322b2a96c20a65e815c44d16c8f4960341a5088`. Google
  Product Sign-In found the certification Product Account, this device was unlocked with
  its Recovery Key, and both certification mailboxes were connected through the app as in
  the iPad connect record. Attachment: one synthetic PNG image (`image/png`, 173,158 bytes,
  shown as `169,1 KB` in the simulator's Czech region format), added with the composer's
  **Attach Photo**. Result: pass. From each mailbox, a new message with the attachment
  went through the Outbox and arrived in the other mailbox. The connections send through
  `smtp.mail.me.com` 587 (STARTTLS) and `smtp.seznam.cz` 465 (SSL/TLS). Over
  IMAP, `imap.mail.me.com` 993 and `imap.seznam.cz` 993 (TLS), the delivered message and
  the sender's single Sent copy each carried one attachment part with the source file's
  name, content type, decoded size and SHA-256 prefix (first 16 hex digits). In each
  receiving mailbox, the reader beside the list showed the attachment with its name and
  size, **Download** saved a file with the same size and prefix, and **Open** showed it
  in Quick Look. After the preview was closed, the reader's **Forward** listed the
  attachment in the composer and carried it back to the other mailbox. The delivered
  forward and its single Sent copy had the same decoded size and prefix. Afterwards no run
  message remained in any folder of either mailbox. Limitations: Contacts access was
  denied before composing, so the system prompt of the iPad connect record did not
  appear. Mac, Share and Save to Files
  ([#2469](https://github.com/unwired-dev/product/issues/2469)), inline images,
  attachments over the 25 MiB download limit, IDLE and relaunch on iPad, recovery and
  large-folder backfill stay on #632.
- **2026-11-20, iPad IDLE freshness and relaunch
  ([#2569](https://github.com/unwired-dev/product/issues/2569)).** Target, toolchain and
  operator as in the iPad connect, read, send and reply record, on a new iPad Pro 11-inch
  (M5) Simulator on iOS 27.0. Build: the app source of
  `21ef44a3e4aee37dfd5fc5d9ed98758af6071e4a`. Google Product Sign-In found the
  certification Product Account, this device was unlocked with its Recovery Key, and both
  certification mailboxes were connected through the app as in that record. Test messages
  were submitted between the two mailboxes over SMTP from outside the app, and each arrival
  time was read on the server as the message's IMAP `INTERNALDATE`. Result: pass. With the
  app active on All Inboxes, three messages submitted to iCloud Mail, which offers IDLE,
  appeared in the list without pulling it down, 5 to 6 seconds after they arrived on
  `imap.mail.me.com` 993 (TLS). A message submitted to Seznam Email, which does not offer
  IDLE, appeared 3 minutes 17 seconds after it arrived on `imap.seznam.cz` 993 (TLS), with
  no interaction, as the five-minute poll allows. Another was still not listed 37 seconds
  after its arrival and appeared 9 seconds after a pull-down began. The app was then
  terminated, and a message was submitted to each mailbox while it was not running. After
  launch, both connections opened without asking for a password, the Inbox listed the
  earlier run messages, and both new messages appeared 13 seconds after launch. A message
  submitted to iCloud Mail after the relaunch appeared 4 seconds after it arrived,
  consistent with a resumed IDLE wait, and Email Accounts then showed each mailbox as
  **Updated just now**. Afterwards no run message remained in any folder of either mailbox.
  Limitations: the delays include up to a few seconds between the operator's checks of the
  screen. While setting up, the first tap on **Connect** in the iCloud Mail form, with the
  Password field focused, did nothing, and the second tap connected
  ([#2571](https://github.com/unwired-dev/product/issues/2571)). Mac,
  background refresh and push wakes, IDLE interruption, password and connection recovery,
  offline queueing and large-folder backfill stay on #632.
- **2026-11-20, Mac connect, read, send and reply
  ([#2579](https://github.com/unwired-dev/product/issues/2579)).** Target: React Native
  macOS client, development-signed Release build without a Mock Mail Session, on macOS
  27.2.1, with the development Convex deployment. Build: the app source of
  `768201e1362cda75292a6941c56602d82d95b6aa`. Toolchain: Xcode 27.2 (27B52). Operator:
  agent, with credentials read at run time from the approved password manager. Result:
  pass. **Sign in with Google** first showed the system prompt that the app wants to use
  `accounts.google.com` to sign in, then opened Google's sign-in page in the Mac's default
  browser. Product Sign-In found the certification Product Account, and the Mac was
  unlocked with its Recovery Key. **iCloud Mail** connected with the app-specific password
  over `imap.mail.me.com` 993 (TLS) and `smtp.mail.me.com` 587 (STARTTLS). Settings ›
  Email Accounts › **Add an IMAP Mailbox** › **Other IMAP Account** then filled in
  `imap.seznam.cz` 993 (TLS) and `smtp.seznam.cz` 465 (SSL/TLS) from the catalog for the
  Seznam Email address, and that mailbox connected with its mail-client password. Each
  mailbox was listed only after its **Connect**. Before the mailboxes were connected, one
  test message was submitted over SMTP from each mailbox to the other. Each Inbox listed
  real messages, and the test message opened in the reader beside the list in each
  mailbox, which set its `\Seen` flag on the server. A new message from iCloud Mail waited
  in the Outbox for its Undo Send Window and arrived on `imap.seznam.cz` 16 seconds after
  **Send**. It was not yet listed in the Seznam Email Inbox in the app at a check about
  40 seconds after it arrived, and appeared after **View › Refresh**. A reply from Seznam Email showed **Sending soon** with
  **Undo** in the Outbox, left it, arrived on `imap.mail.me.com` 19 seconds after **Send**,
  and was listed in the iCloud Mail Inbox in the app without a refresh. Over IMAP, its
  `In-Reply-To` named the original's Message-ID and its `References` included it. Each
  sending mailbox's Sent folder held exactly one copy, with the same Message-ID as the
  delivered message, and the app listed that one copy in each Sent folder. Afterwards no
  run message remained in any folder of either mailbox, and **Sign Out of This Device**
  removed the account from the Mac and returned it to Welcome. Limitations: the first
  launch restored two Inbox windows, and one was closed before sign-in. The operator drove the app through the macOS
  accessibility interface and synthesized keyboard and mouse input. For the first
  message only the Outbox entry was checked, not its row text. Mac organizing, search,
  attachments, IDLE and relaunch, recovery and large-folder backfill stay on #632.
- **2026-11-21, Mac organize and search
  ([#2585](https://github.com/unwired-dev/product/issues/2585)).** Target, toolchain and
  operator as in the record above. Build: the app source of
  `c55b27879524e52f026f81db368b1d6114fdcaa9`. Google Product Sign-In found the
  certification Product Account, the Mac was unlocked with its Recovery Key, and both
  certification mailboxes were connected through the app as in the record above. Before
  they were connected, one test message was submitted over SMTP from each mailbox to the
  other. Result: pass. Each step below was checked on the server over IMAP as well as in
  the app. In each mailbox, the row menu's **Mark as Read** set the message's `\Seen` flag
  and **Mark as Unread** cleared it. The reader's **Folders** moved the message to a folder
  without a role (iCloud Mail's unmarked `Archive`, Seznam Email's `newsletters`), and
  **Undo** moved it back to the Inbox under a new UID. iCloud Mail offers UIDPLUS without
  MOVE, so the app's move path there is `UID COPY` with `UID EXPUNGE`; Seznam Email offers
  MOVE, so its path is `UID MOVE`. The paths follow from each server's capabilities; the
  IMAP commands themselves were not captured. The row menu's **Delete** moved the message
  to the Trash-role folder (`Deleted Messages`, `trash`), and **Move to Inbox** in the row
  menu of the Trash view, which offered no Delete, brought it back. Seznam Email declares
  `\Archive` and `\Junk`: the row menu's **Archive** moved the message to `archive`, the
  reader's **Move to Spam** moved it to `spam`, and each **Undo** brought it back. iCloud
  Mail declares neither role, and no Spam folder was chosen. Its row menu offered only
  Mark as Read or Mark as Unread, Pin and Delete, the reader's toolbar offered no Archive
  or Move to Spam, and the Command Palette showed Archive as not available and found no
  command for "spam". After those steps, one message was appended over IMAP to the same
  folder without a role in each mailbox. A search for a word only in their subjects found
  no saved mail in All Inboxes, a search that covers only the Inbox copies saved on the
  device; whether the app had saved those two folders was not checked. **Search Mail
  Servers** then listed both under **From mail servers**, from the servers; each opened in the reader with its text. Afterwards no run message
  remained in any folder of either mailbox, **Sign Out of This Device** removed the
  account's keys, Keychain records and mailbox access from the Mac and returned the app to
  Welcome, and the run's caches, HTTP storage and saved window state were removed from
  the app's container. Limitations: the system prompt for Contacts access appeared during
  sign-in and was denied; the app kept running. The operator drove the app through the
  macOS accessibility interface and synthesized keyboard and mouse input. Mac attachments,
  the star, IDLE and relaunch, offline queueing, uncertain-move recovery and large-folder
  backfill stay on #632.
- **2026-11-21, Mac attachments
  ([#2601](https://github.com/unwired-dev/product/issues/2601)).** Target, toolchain and
  operator as in the Mac connect record. Builds: the app source of
  `d7bd6304c782e76926251369a23b5b94b1ea8990`, then the same source with the fixes for
  [#2603](https://github.com/unwired-dev/product/issues/2603) and
  [#2604](https://github.com/unwired-dev/product/issues/2604), and last the app source of
  `47ee9c935ed51347a43dbc444537fc456c69b65a`, which also downloads the file for Attach to
  New Message only after leaving an open composer. Google Product Sign-In
  found the certification Product Account, the Mac was unlocked with its Recovery Key,
  and both certification mailboxes were connected through the app as in the Mac connect
  record. Attachment: one synthetic PNG image (`image/png`, 153,873 bytes, shown as
  `150,3 KB` in the Mac's Czech region format), added with the composer's paperclip
  through the system open panel. Result: pass with the fixes. From each mailbox, a new
  message with the attachment went through the Outbox and arrived in the other mailbox.
  Over IMAP, `imap.mail.me.com` 993 and `imap.seznam.cz` 993 (TLS), the delivered message
  and the sender's single Sent copy each carried one attachment part with the source
  file's name, content type, decoded size and SHA-256 prefix (first 16 hex digits). In
  each receiving mailbox, the reader listed the attachment with its name and size, and
  **Download** offered **Open**, **Share** and **Attach to New Message**; in Seznam Email
  the saved file had the same size and prefix. On the first build, **Open** showed
  nothing (#2603). After the Mac switched to another app and back, Forward marked the
  attachment **Not added: the file could not be read or saved**, and Attach to New
  Message did nothing (#2604). With the fixes, **Open** showed the image in the Quick Look
  panel. After a switch to Finder and back, the reader's **Forward** from Seznam Email
  downloaded the file again and carried it to iCloud Mail. The delivered forward and its
  single Sent copy had the same decoded size and prefix. On the last build, one more
  message with the same attachment, submitted over SMTP from Seznam Email, was opened in
  iCloud Mail: **Download** saved it, **Open** showed the image in the Quick Look panel,
  and after a switch to Finder and back **Forward** carried it to Seznam Email, where the
  delivered forward and iCloud Mail's single Sent copy had the same decoded size and
  prefix. After another switch, Attach to New Message started a Draft listing the file at
  its size. Each Draft from Attach to New Message was discarded unsent, as were the
  Drafts the failed forwards had left. Afterwards no
  run message remained in any folder of either mailbox, **Sign Out of This Device**
  returned the app to Welcome, and the run's caches and HTTP storage were removed from
  the app's container. Limitations: the operator drove the app through the macOS
  accessibility interface and synthesized keyboard and mouse input, and saw the Quick
  Look panel in a window capture. Seznam Email was not connected for the last build's
  checks. **Share**, Save to Downloads ([#1681](https://github.com/unwired-dev/product/issues/1681)),
  inline images, attachments over the 25 MiB download limit, the star, IDLE and
  relaunch, offline queueing, recovery and large-folder backfill stay on #632.
- **2026-11-21, Mac IDLE freshness and relaunch
  ([#2620](https://github.com/unwired-dev/product/issues/2620)).** Target, toolchain and
  operator as in the Mac connect record. Build: the app source of
  `9dd8ef3f828424802b9d487d43e385e0cb80df46`. Google Product Sign-In found the
  certification Product Account, the Mac was unlocked with its Recovery Key, and both
  certification mailboxes were connected through the app as in the Mac connect record.
  Test messages were submitted between the two mailboxes over SMTP from outside the app,
  and each arrival time was read on the server as the message's IMAP `INTERNALDATE`.
  Result: pass. With the app active on All Inboxes, three messages submitted to iCloud
  Mail, which offers IDLE, appeared in the list without **View › Refresh**, 16, 6 and 6
  seconds after they arrived on `imap.mail.me.com` 993 (TLS). A message submitted to
  Seznam Email, which does not offer IDLE, appeared 3 minutes 4 seconds after it arrived
  on `imap.seznam.cz` 993 (TLS), with no interaction, as the five-minute poll allows.
  Another was still not listed 32 seconds after its arrival and was first seen 10
  seconds after **View › Refresh**. The app was then quit, and a message was submitted to
  each mailbox while it was not running. After launch, one Inbox window opened, both
  connections opened without asking for a password, and the Inbox listed the earlier run
  messages; the new iCloud Mail message was listed 12 seconds after launch and the new
  Seznam Email message by 17 seconds, at the first check for it. A message submitted to
  iCloud Mail after the relaunch appeared 9 seconds after it arrived, consistent with a
  resumed IDLE wait. Email Accounts then listed both mailboxes as connected. Afterwards
  no run message remained in any folder of either mailbox, **Sign Out of This Device**
  returned the app to Welcome, and the run's caches and HTTP storage were removed from
  the app's container. Limitations: the operator drove the app through the macOS
  accessibility interface and synthesized keyboard and mouse input, and checked the list
  every 3 to 4 seconds while waiting for a message, so those delays include up to that
  much. A first **Sign in with
  Google** pressed through accessibility while the app was not the active application
  failed with "Setup could not finish"; pressed again with the app active, it showed the
  system prompt. The Keychain records were not inspected directly. In Email Accounts, the
  second mailbox's **Enter the Password…** and **Remove…** buttons carried the first
  mailbox's address in their accessibility labels
  ([#2621](https://github.com/unwired-dev/product/issues/2621)). Background refresh and
  push wakes, IDLE interruption, password and connection recovery, offline queueing and
  large-folder backfill stay on #632.
- **2026-11-21, iPhone large-folder history
  ([#2623](https://github.com/unwired-dev/product/issues/2623)).** Target, toolchain and
  operator as in the first record, on a new iPhone 18 Pro Simulator on iOS 27.0. Build:
  the app source of `6ca5b03971c45c2318e8ddc6d4d01ae70d067e02`. Before the app connected,
  a run folder of 1,500 small synthetic messages was appended over IMAP to each
  certification mailbox, with no SMTP submission. Read over IMAP before the app connected,
  the server counted 1,501 messages across iCloud Mail's selectable folders and 1,502
  across Seznam Email's. Google Product Sign-In found the certification Product Account,
  the device was unlocked with its Recovery Key, and both mailboxes were connected through
  the app as in the first record. Result: partial. The totals matched the server, Seznam
  Email resumed after termination, and both histories completed as far as the app shows;
  the final downloaded counts are not shown on iPhone. **iCloud Mail**: about 25 seconds
  after **Connect**, Sync Status showed **Downloading history · 1,001 of 1,501
  messages**, and the capsule had faded about a minute after connecting. **Seznam
  Email**: when the Inbox was opened, about a minute after connecting, its capsule had
  already faded. The app was then terminated, a second run folder of 6,000 messages was
  appended to Seznam Email, and the server counted 7,502 messages across its selectable
  folders. The app was launched again, and both connections opened without asking for a
  password. Sync Status showed Seznam Email's **1,502 messages** already downloaded until
  the new folder began, then **2,002 of 7,502 messages** 23 seconds after launch, when
  the app was terminated. Launched again, it showed **2,002 of 7,502 messages** at its
  first reading, 8 seconds after launch, and a message opened in the reader while the
  download continued. The next check, about 11 minutes after that launch, found the
  capsule faded, and a further launch showed each connection checking its server and then
  up to date, with no history download. The Mailboxes list showed the three run folders.
  Afterwards the run folders were deleted from both mailboxes, and an IMAP count then
  found each mailbox's original totals; the run folders were not counted again between
  the download and their deletion. The simulator was deleted. Limitations: the iCloud Mail download and
  the first Seznam Email download finished too quickly to interrupt, so resumption after
  termination was observed for Seznam Email only. Sync Status closes with the capsule and
  shows no completed history, so no final downloaded count was on screen: completion is
  read from the capsule fading and from the next launch downloading nothing. The resumed
  download's duration is not known. As in the iPad record, the first tap on **Connect**
  with a field focused did nothing
  ([#2571](https://github.com/unwired-dev/product/issues/2571)). iCloud Mail resumption
  after termination, iPad and Mac backfill, background refresh and push wakes, IDLE
  interruption, password and connection recovery and offline queueing stay on #632.
- **2026-11-21, Mac large-folder history
  ([#2627](https://github.com/unwired-dev/product/issues/2627)).** Target, toolchain and
  operator as in the Mac connect record. Build: the app source of
  `818137bf6b0f643e3649fd7809872a5058dc6d61`. Before the app connected, a run folder of
  6,000 small synthetic messages was appended over IMAP to each certification mailbox,
  with no SMTP submission. Read over IMAP before the app connected, the server counted
  6,001 messages across iCloud Mail's selectable folders and 6,002 across Seznam Email's.
  Google Product Sign-In found the certification Product Account, and the Mac was unlocked
  with its Recovery Key. Result: partial. Each mailbox resumed after the app was quit,
  both histories completed, and a message opened in the reader during a download. No
  sampled iCloud Mail row showed a total, so that check stays outstanding. Times below are
  the operator's one-second Sync Status readings. **iCloud Mail** connected over
  `imap.mail.me.com` 993 (TLS). Sync Status showed **Downloading history · 5,001
  messages** at its first reading, 51 seconds after **Connect**, and **6,001 messages** 7
  seconds later; the capsule faded 2 seconds after that, too soon to quit the app.
  **Seznam Email** was then added in **Settings › Email Accounts** over `imap.seznam.cz`
  993 (TLS). Sync Status showed **Downloading history · 502 of 6,002 messages** 12 seconds
  after **Connect**, and the app was quit with **Quit Unwired Mail** at **1,502 of
  6,002**, 14 seconds after **Connect**. Launched again 9 seconds later, the app opened
  both connections without asking for a password, and Sync Status showed **1,502 of
  6,002** at its first reading, 7 seconds after launch, then **6,002 of 6,002** 25 seconds
  after launch, and the capsule faded. To interrupt iCloud Mail, the operator removed its
  connection with **Remove…** in Email Accounts and connected it again, entering its
  password in the connect form. Reconnecting started a fresh backfill, and the operator
  quit the app at **1,501 messages**, about 28 seconds after **Connect**. Launched again,
  the app showed **1,501 messages** at its first reading, about 7 seconds after launch,
  without asking for a password. An iCloud Inbox message opened in the reader with its
  body, with remote images held back, while the download continued; Sync Status first read
  **6,001 messages** about 45 seconds after launch, and the capsule faded. On a further
  launch, Sync Status showed each connection checking its mail server and then nothing for
  the next minute: no history download. Read over IMAP after the app run, the server still
  counted 6,001 and 6,002 messages, and the Mailboxes list showed both run folders.
  Afterwards the run folders were deleted from both mailboxes, and an IMAP count then
  found each mailbox's original totals. **Sign Out of This Device** returned the app to
  Welcome, and the run's caches and HTTP storage were removed from the app's container.
  Limitations: Sync Status shows a connection's total only once every folder has begun. No
  sampled iCloud Mail row showed a total. iCloud Mail lists the run folder before its Sent
  and Drafts folders and Seznam Email lists it last, which may explain the difference, but
  the run did not confirm it. As on iPhone, Sync Status closes with the capsule, so
  completion is read from the capsule fading and from the next launch downloading nothing.
  iCloud Mail's resume was measured on the second, fresh backfill after its connection was
  removed and connected again. Readings were sampled about once a second, so the times are
  approximate. The Sync Status readings and server counts were captured by the operator's
  scripts; Product Sign-In, the Recovery Key unlock, sign-out and the container cleanup
  are operator observations without a captured record. The operator drove the app through
  the macOS accessibility interface and synthesized keyboard and mouse input. As in the
  Mac IDLE record, the first **Sign in with Google** failed with "Setup could not finish",
  and a second press showed the system prompt. The Keychain records were not inspected
  directly. After the reconnection, iCloud Mail's row read **Downloading history · 1
  messages** for about 8 seconds
  ([#2642](https://github.com/unwired-dev/product/issues/2642)). iPad backfill, iCloud
  Mail resumption on iPhone, background refresh and push wakes, IDLE interruption,
  password and connection recovery and offline queueing stay on #632.
- **2026-11-22, iPad large-folder history
  ([#2653](https://github.com/unwired-dev/product/issues/2653)).** Target, toolchain and
  operator as in the iPad connect, read, send and reply record, on a new iPad Pro 11-inch
  (M5) Simulator on iOS 27.0. Build: the app source of
  `8e00476e70cd4acf07e55265c6c9693cd7a58f54`. Before the app connected, a run folder of
  6,000 small synthetic messages was appended over IMAP to each certification mailbox,
  with no SMTP submission. Read over IMAP before the app connected, the server counted
  6,001 messages across iCloud Mail's selectable folders and 6,002 across Seznam Email's.
  Google Product Sign-In found the certification Product Account, the device was unlocked
  with its Recovery Key, and both mailboxes were connected through the app as in that
  record. Result: pass. Each total matched the server, each mailbox resumed after
  termination without asking for a password, both histories completed, and messages opened
  in the reader during a download. Times below come from the operator's one-second Sync
  Status readings. **iCloud Mail** connected over `imap.mail.me.com` 993 (TLS), and Sync
  Status showed **Downloading history · 4,001 of 6,001 messages** about 45 seconds after
  **Connect**. **Seznam Email** was then added over `imap.seznam.cz` 993 (TLS). Its first
  download was not watched. With the app terminated, a second run folder of 6,000 messages
  was appended, and the server counted 12,002 messages. After launch, Sync Status showed
  **6,002 messages** until the new folder began, then **6,502 of 12,002**, and **12,002 of
  12,002** 35 seconds after launch. With the app terminated again, a third run folder of
  12,000 messages was appended, and the server counted 24,002. After launch, Sync Status
  showed **12,002 messages**, then **12,502 of 24,002** 25 seconds after launch, when the
  app was terminated. Launched again, it opened both connections without asking for a
  password, showed **12,502 of 24,002** at its first reading 8 seconds after launch, and
  reached **24,002 of 24,002** 46 seconds after launch. To interrupt iCloud Mail, the
  operator removed its connection with **Remove…** in Email Accounts and connected it
  again, entering its password in the connect form, which started a fresh backfill. The
  app was terminated 32 seconds after **Connect**, while the capsule read **Updating 1
  account · 25%**. Launched again, it showed **1,501 of 6,001** at its first reading 7
  seconds after launch, without asking for a password. It read **5,501 of 6,001** 40
  seconds after launch, and then Sync Status closed as the capsule faded. On a further
  launch, Sync Status showed each connection checking its mail server and then nothing for
  the next 40 seconds: no history download. Read over IMAP after the app run, the server
  counted 6,001 and 24,002 messages, and the Mailboxes list showed every run folder. For
  the reader check, a second new iPad Simulator was set up the same way with only Seznam
  Email and a 12,000-message run folder; the server counted 12,002. After that connection
  was removed and connected again, a message was tapped 24 seconds after **Connect**, and
  3 seconds later the reader showed its body while the capsule read **Updating 1 account ·
  45%**. A second message, tapped 5 seconds after the first, showed its body at **58%**,
  and the capsule faded within 20 seconds. Afterwards the run folders were deleted from
  both mailboxes, an IMAP count found each mailbox's original totals, and both simulators
  were deleted. Limitations: as on iPhone and the Mac, Sync Status closes with the
  capsule, so iCloud Mail's final count of 6,001 was not on screen; its completion comes
  from the capsule fading and the next launch downloading nothing. iCloud Mail's resume
  was measured on the second, fresh backfill after its connection was removed and
  connected again. That termination point comes from the capsule's percentage in a
  screenshot, because the operator's accessibility reads stalled while the app downloaded.
  The first iCloud Mail run was terminated after a last reading of **5,501 of 6,001**, but
  its readings after relaunch were not captured, so that run is not counted. Seznam Email
  was interrupted in its third run folder, and its first download was not watched. Before
  Seznam Email first connected, one attempt stayed on **Checking the mail server…** and
  the operator removed it. It did not happen again in later connects, and the cause was
  not found ([#2659](https://github.com/unwired-dev/product/issues/2659)). Readings were
  sampled about once a second, so the times are approximate. As in the iPad IDLE record,
  one tap on **Connect** with the keyboard showing did nothing
  ([#2571](https://github.com/unwired-dev/product/issues/2571)). In Email Accounts, an
  IMAP connection's row wraps its address a few characters per line
  ([#2658](https://github.com/unwired-dev/product/issues/2658)). iCloud Mail resumption on
  iPhone, an iCloud Mail backfill total on the Mac, background refresh and push wakes,
  IDLE interruption, password and connection recovery and offline queueing stay on #632.
- **2026-11-22, iPhone iCloud Mail history resume
  ([#2663](https://github.com/unwired-dev/product/issues/2663)).** Target, toolchain and
  operator as in the first record, on a new iPhone 18 Pro Simulator on iOS 27.0. Build:
  the app source of `9f819a0eb7c0c3e05f80c06caf9a89f16cfbd750`. Before the app
  connected, a run folder of 6,000 small synthetic messages was appended over IMAP to the
  iCloud Mail certification mailbox, with no SMTP submission, and the server counted
  6,001 messages across its selectable folders. Google Product Sign-In found the
  certification Product Account, and the device was unlocked with its Recovery Key.
  Result: pass. iCloud Mail resumed its first download after termination without asking
  for a password and the history completed. A later download, after a second run folder
  was added, showed a total that matched the server, and a message opened in the reader
  during it. Times below come from the operator's
  one-second Sync Status readings. **iCloud Mail** connected over `imap.mail.me.com` 993
  (TLS). Sync Status showed **Downloading history · 1 messages** 19 seconds after
  **Connect** and **1,001 messages** 24 seconds after it, when the app was terminated.
  Launched again, it showed **1,001 messages** at its first reading, 8 seconds after
  launch, and **6,001 messages** 41 seconds after launch; then Sync Status closed as the
  capsule faded. On the next launch, Sync Status showed **Checking the mail server…** and
  then nothing for the next 45 seconds: no history download. With the app open, a second
  run folder of 6,000 messages was copied on the server, which then counted 12,001. After
  a further launch, Sync Status showed **6,001 messages** 10 seconds after launch. An
  Inbox message was tapped 13 seconds after launch, and 3 seconds later the reader showed
  its body, with remote images held back. Sync Status then read **6,501 of 12,001
  messages**, 21 seconds after launch, and **11,501 of 12,001** 47 seconds after launch,
  and the capsule faded. On a final launch, the capsule read **Updating 1 account** and
  then showed no history download for the next 50 seconds. Read over IMAP after the app
  run, the server counted 12,001 messages, and the Mailboxes list showed both run
  folders. Afterwards both run folders were deleted, an IMAP count found the mailbox's
  original folders and total, and the simulator was deleted. Limitations: Sync Status
  shows a total only once every folder has begun, and no sampled reading of the first
  download showed one, so the total was checked in the later download. The first
  download's last reading, **6,001 messages**, equals the server's count; the later
  download was last sampled at **11,501 of 12,001**. As on the other hosts, Sync Status
  closes with the capsule, so completion comes from the capsule fading and the next launch
  downloading nothing. During the first resumed download, the reader check began 9
  seconds after launch and still read **Loading message…** 4 seconds later, when the
  operator went back, so the reader was verified only in the later download. Readings
  were sampled about once a second, so the times are approximate. An earlier attempt on
  another new simulator is not counted: it had no reading before termination. An iCloud Mail
  backfill total on the Mac, background refresh and push wakes, IDLE interruption,
  password and connection recovery and offline queueing stay on #632.
- **2026-11-22, Mac iCloud Mail history total
  ([#2674](https://github.com/unwired-dev/product/issues/2674)).** Target, toolchain and
  operator as in the Mac connect record, on macOS 27.2.1. Build: the app source of
  `b179e944beeadfc1998bd0e93093af210e15182e`. Before the app connected, the iCloud Mail
  certification mailbox held 1 message across its six selectable folders. A run folder
  of 6,000 small synthetic messages was then added over IMAP, with no SMTP submission:
  2,177 appended messages, then copied within the folder on the server, because iCloud
  Mail slowed the appends; copies share their originals' Message-IDs. The server counted
  6,001. Each server count below is the sum of every selectable folder's IMAP message
  count. Google Product Sign-In found the certification Product
  Account, and the Mac was unlocked with its Recovery Key. Result: pass. A later download,
  after a second run folder was added, showed a total that matched the server, a message
  opened in the reader during it, and the history completed. Times below come from the
  operator's Sync Status readings. **iCloud Mail** connected over `imap.mail.me.com` 993
  (TLS). Sync Status showed **Downloading history · 501 messages** 26 seconds after
  **Connect** and **6,001 messages** 54 seconds after it, with no total, and the capsule
  faded 3 seconds later. With the app quit, a second run folder of 6,000 messages was
  copied on the server, which then counted 12,001 across eight folders. Launched again,
  the app showed **Checking the mail server…** 5 seconds after launch and **6,001
  messages** 8 seconds after launch, then **6,501 of 12,001 messages** 20 seconds after
  launch, when the new folder had begun, and **11,501 of 12,001** 50 seconds after launch;
  then Sync Status closed as the capsule faded. An Inbox message was clicked 32 seconds
  after launch, while the capsule read **Updating 1 account · 70%**, and 9 seconds later
  the reader showed its body, with remote images held back, at **83%**. On the next
  launch, Sync Status showed **Checking the mail server…** and then nothing for about
  the next 70 seconds: no history download. Read over IMAP after the app run, the server still
  counted 12,001 messages, and the Mailboxes list showed both run folders. Afterwards both
  run folders were deleted, an IMAP count found the mailbox's original folders and total,
  **Sign Out of This Device** returned the app to Welcome, and the run's caches and HTTP
  storage were removed from the app's container. Limitations: as in the earlier Mac
  record, no sampled reading of the first download showed a total; Sync Status shows one
  only once every folder has begun. As on the other hosts, Sync Status closes with the capsule, so
  the final count of 12,001 was not on screen; completion comes from the capsule fading
  and the next launch downloading nothing. The operator's accessibility reads were
  sampled every 1 to 3 seconds, so the times are approximate. iCloud Mail answered the second folder's copy with NO while it went on filling the folder to 6,000
  over about 3 minutes, and kept that folder at 5,900 messages for over a minute after
  reporting its deletion complete. A second deletion returned `NO [UNAVAILABLE] Internal
  server error`, and the IMAP count that followed found only the original folders. As in the Mac
  IDLE record, the first **Sign in with Google** failed with "Setup could not finish",
  and a second press showed the system prompt. The operator drove the app through the
  macOS accessibility interface and synthesized mouse and keyboard input. Background
  refresh and push wakes, IDLE interruption, password and connection recovery and offline
  queueing stay on #632.
- **2026-11-22, iPhone lost connection to iCloud Mail
  ([#2683](https://github.com/unwired-dev/product/issues/2683)).** Target, toolchain and
  operator as in the first record, on a new iPhone 18 Pro Simulator on iOS 27.0. Build: the
  app source of `c20dc0119168cf59625a5ad97c667de274ead18e`. Google Product Sign-In found the
  certification Product Account, the device was unlocked with its Recovery Key, and both
  certification mailboxes were connected through the app as in the first record. Outage
  method: a temporary rule in the Mac's packet filter, which carries the Simulator's
  traffic, refused TCP to and from `17.0.0.0/8` on ports 993 and 587, which covers every
  address `imap.mail.me.com` and `smtp.mail.me.com` resolved to, in both directions and
  for connections already open. The packet filter was off before the run and was turned
  off again after each outage. In a check before the run, the rule refused a connection to
  `imap.mail.me.com` 993 while `imap.seznam.cz` 993 still connected. Test messages were submitted to iCloud Mail
  over SMTP from Seznam Email outside the app, and each arrival time was read on the
  server as the message's IMAP `INTERNALDATE`. Result: the app's behaviour passed; the
  credential-handling and outage-scope criteria did not (see the limitations). Before any outage, with the
  app active on All Inboxes, a message appeared in the list at most 5 seconds after it
  arrived. **IDLE interruption and offline queueing:** the outage was started with the
  app waiting on iCloud Mail's Inbox. A message submitted 9 seconds later arrived on the
  server 24 seconds after the start and was not listed while the outage lasted. A new
  message from iCloud Mail, sent from the app 10 seconds after the start, left the Undo
  Send Window and waited: the Outbox read **1 waiting**, and its row **Waiting to send.
  It sends when this device can reach the mail server and your Unwired Mail account.**
  The Mailboxes list showed no warning for iCloud Mail during the outage. The outage
  lasted 4 minutes 2 seconds. Without a relaunch or any interaction, the waiting message
  was filed in iCloud Mail's Sent folder 25 seconds after the outage ended and arrived on
  `imap.seznam.cz` a second later. Exactly one copy was in each, with the same
  Message-ID. The list read **Updating 2 accounts** 45 seconds after the outage ended,
  and 2 seconds later listed the message that had arrived during the outage and the sent
  message in the Seznam Email Inbox. Whether that catch-up came from the interrupted IDLE
  wait trying again or from the five-minute poll was not distinguished. A message submitted next appeared 5 seconds after it
  arrived, consistent with a resumed IDLE wait. **Connection recovery:** with a second
  outage in place, the app was terminated and launched again. It opened the Inbox with
  iCloud Mail's saved messages and asked for no password. The list header then read **All
  Inboxes · Offline** with **1 account needs attention** and **Try Again**, and Email
  Accounts showed iCloud Mail as **Saved mail only until the mail server can be checked**
  and Seznam Email as updated just now. A message submitted during this outage arrived on
  the server before it ended. The outage lasted 2 minutes 49 seconds. Without a relaunch
  or any interaction, the list read **Syncing** and then listed that message 2 minutes
  26 seconds after the outage ended, the attention notice was gone, and Email Accounts
  showed iCloud Mail as updated just now. A message submitted next appeared 6 seconds
  after it arrived. Afterwards no run message remained in any folder of either mailbox,
  each mailbox's folder counts matched those before the run, **Sign Out of This Device**
  returned the app to Welcome, and the Simulator was deleted. Limitations: the rule
  covered every Apple address on ports 993 and 587, more than iCloud Mail's two servers,
  and that it closed the already open IDLE connection is inferred from the message not
  being listed during the outage, not observed on the connection. The outage
  cut the path to iCloud Mail's servers on the Mac, so the Simulator kept its own network
  connection and saw no network change, as a device leaving Wi-Fi would. A header of
  **Offline** while Seznam Email was up to date follows the subtitle rule, which names
  Offline when a shown mailbox cannot be reached. The operator's screen readings were
  sampled every 2 to 3 seconds, so the times include up to that much. The XCTest runner
  that drove the Simulator wrote the text it entered, including the passwords and Recovery
  Key, to its own diagnostic log on the Mac, so credentials were written to a log there,
  though not by the app; those files were deleted minutes later, and a scan after the run
  found none left. Background refresh and push wakes,
  password recovery, Seznam Email outages and connection loss on iPad and Mac stay on
  #632.
- **2026-11-22, iPhone credential entry through the pasteboard
  ([#2685](https://github.com/unwired-dev/product/issues/2685)).** Target, toolchain and
  operator as in the first record, on a new iPhone 18 Pro Simulator on iOS 27.0, with
  Simulator closed. Build: the Release app of the #2663 record. Result: the sign-in
  passed and no file this run wrote held a credential, but the Mac was not clean (see
  the limitations). Every credential was entered with pasteboard steps 1 to 3 above, and
  nothing was typed: the Google address and password in the Google sign-in sheet, with
  no paste permission prompt, the Recovery Key, then the iCloud Mail address and
  app-specific password and the Seznam Email address and mail-client password in
  **Connect your mail** and **Other IMAP Account**. Google Product Sign-In found the certification Product Account, **Unlock
  with Recovery Key** unlocked the device, and Email Accounts showed both mailboxes
  **Updated just now**. The Mac's pasteboard did not change. **Sign Out of This Device**
  returned the app to Welcome, and the Simulator was deleted. The scan then covered
  `~/.agent-device`, including this run's runner result bundle, `~/Library/Logs`,
  Xcode's DerivedData, the shell history, the temporary directory, the repository's
  `artifacts`, the operator's scratch files and the agents' session transcripts and
  state on this Mac. No file this run wrote held a password or the Recovery Key.
  Limitations: the scan found the Recovery Key, and in one session the iCloud Mail
  password, in agent session transcripts, their logs and T3 Code's state database,
  all written by earlier runs, the latest about 80 minutes before this one. The scan
  criterion of #2685 waits on their removal and a clean rescan
  ([#2688](https://github.com/unwired-dev/product/issues/2688)).
- **2026-11-23, iPhone lost connection to iCloud Mail, rerun
  ([#2683](https://github.com/unwired-dev/product/issues/2683)).** This rerun repeats the
  three cases of the 2026-11-22 record under a rule narrowed to iCloud Mail's servers
  and with pasteboard credential entry. Target, toolchain and operator as in the first record, on a new iPhone 18 Pro Simulator on
  iOS 27.0, with Simulator closed. Build: the app source of
  `1ac442d43fae08e8ef53bb50e24bc2597f30070d`. Every credential was entered with
  pasteboard steps 1 to 3 above; Google Product Sign-In found the certification Product
  Account, **Unlock with Recovery Key** unlocked the device, and both mailboxes
  connected. Outage method: a temporary anchor in the Mac's packet filter refused TCP to
  and from the addresses `imap.mail.me.com` and `smtp.mail.me.com` resolved to, on ports
  993 and 587 only. The addresses were resolved several times through the Mac's resolver
  and two public resolvers when the rule was loaded and again after a 5-second pause between sweeps while it was
  in place (17 and 18 addresses). Loading the rule also cleared the packet filter's states for those
  addresses, so connections already open passed no more packets. The packet filter was off before the
  run and was turned off again after each outage. During the first counted outage,
  `imap.mail.me.com` 993 and `smtp.mail.me.com` 587 timed out while `imap.seznam.cz` 993
  and `smtp.seznam.cz` 465 connected; during the second, `imap.mail.me.com` 993 timed out
  while `imap.seznam.cz` 993 connected. During both, the packet filter held no state for an
  iCloud Mail address.
  Test messages were submitted to iCloud Mail over SMTP from Seznam Email outside the
  app, and each arrival time was read on the server as the message's IMAP `INTERNALDATE`.
  Result: the three cases and the outage scope passed, and no scanned file this run wrote held a
  credential; the scan still found earlier runs' copies (see below). Before any outage, a message appeared in the list at most 6 seconds after
  it arrived. **IDLE interruption and offline queueing:** the outage was started with All
  Inboxes open and the app's iCloud Mail connection waiting on the Inbox. That connection
  was last sampled open 40 seconds after the start and was gone 43 seconds after. A message submitted 85 seconds after the start arrived
  on the server 20 seconds later and was not listed while the outage lasted. The list
  header read **All Inboxes · Offline** with **1 account needs attention** and **Try
  Again**. A reply from iCloud Mail, sent from the app 2 minutes 2 seconds after the start,
  left the Undo Send Window and waited: the Outbox read **1 waiting**, and its row
  **Waiting to send. It sends when this device can reach the mail server and your
  Unwired Mail account.** The outage lasted 2 minutes 49 seconds. Without a relaunch, the
  app connected to iCloud Mail 6 seconds after the outage ended, the list read **Syncing**
  with **Updating 2 accounts** 10 seconds after, and listed the message that had arrived
  during the outage 13 seconds after. The waiting reply was filed in iCloud Mail's Sent
  folder 28 seconds after the outage ended and arrived on `imap.seznam.cz` 3 seconds
  later, exactly one copy in each, with the same Message-ID. The app then held no
  lasting iCloud Mail connection until one opened 5 minutes 17 seconds after the outage
  ended and stayed open, consistent with an IDLE wait resuming after a retry pause grown
  to five minutes. Meanwhile a message arriving 1 minute 57 seconds after the end was
  listed 59 seconds after it arrived, just after brief connections whose trigger was not
  determined. Once the lasting connection had opened, a message appeared 5
  seconds after it arrived. **Connection recovery:** a second outage was started with
  the app waiting on iCloud Mail's Inbox, and 10 seconds later the app was terminated and
  launched again. It opened All Inboxes with iCloud Mail's saved messages and asked for
  no password. The header read **All Inboxes · Offline** with **1 account needs
  attention** and **Try Again**, and Email Accounts showed iCloud Mail as **Saved mail
  only until the mail server can be checked** and Seznam Email as **Updated just now**. A
  message submitted during this outage arrived on the server 61 seconds after its start.
  The outage lasted 2 minutes 57 seconds. Without a relaunch or any interaction, the app
  began connecting to iCloud Mail 2 minutes 26 seconds after the outage ended and was
  connected 2 seconds later, when the list read **Syncing**; it listed that message 6
  seconds after the first attempt. The attention notice was gone,
  and Email Accounts showed both mailboxes **Updated just now**. A message submitted
  next appeared 4 seconds after it arrived. Afterwards no run message remained in any
  folder of either mailbox, **Sign Out of This Device** returned the app to Welcome, and
  the Simulator was deleted. The scan of step 5 then covered `~/.agent-device`, `~/Library/Logs`,
  Xcode's DerivedData, the shell history, the temporary directories, the repository's
  `artifacts`, the operator's scratch files, this run's session transcript and T3
  Code's state database and logs; the Simulator's own files were deleted with it and not
  scanned. No scanned file this run wrote held a password or the Recovery Key; the only matches were the earlier runs' copies in T3 Code's state
  database and three of its logs, the latest written about four hours before this run
  ([#2688](https://github.com/unwired-dev/product/issues/2688)). Limitations: a first attempt loaded the
  rule without clearing the packet filter's states, and the open IDLE connection was
  still sampled established 71 seconds after the rule was loaded; it is not counted, but its reply, sent from the app during
  it, was sent once, 43 seconds after it ended. The app's closing of the
  open connection is read from the socket table, sampled every 2 seconds. The operator
  sent the first outage's reply from the reader and read the Outbox, which was still
  shown 6 seconds after that outage ended; All Inboxes was first sampled again 10 seconds
  after the end, and whether leaving the Outbox prompted the reconnection was not
  distinguished. The rule
  depended on the addresses those names resolved to on this Mac; every iCloud Mail
  address the app connected to on ports 993 and 587 during the run was in it. As in the
  2026-11-22 record, the outage cut the path on the Mac, so the Simulator saw no network
  change, and the screen readings were sampled every 1 to 3 seconds. Background refresh
  and push wakes, password recovery, Seznam Email outages and connection loss on iPad
  and Mac stay on #632.
- **2026-11-23, iPad lost connection to iCloud Mail
  ([#2707](https://github.com/unwired-dev/product/issues/2707)).** This run repeats the
  three cases of the iPhone rerun above on iPad. Target, toolchain and operator as in the
  first record, on a new iPad Pro 11-inch (M5) Simulator on iOS 27.0, with Simulator
  closed. Build: the app source of `6d21e32eb60d0083a071bbf4c89775bde84f9884`. Every
  credential was entered with pasteboard steps 1 to 3 above; Google Product Sign-In found
  the certification Product Account, **Unlock with Recovery Key** unlocked the device, and
  both mailboxes connected. Outage method: the iPhone rerun's packet-filter anchor, ports
  and state clearing, with the server names also looked up through the Mac's own
  resolver, which the Simulator uses and which can answer with addresses the direct
  queries do not return; 18 addresses were in the rule during both counted outages. The
  packet filter was off before the run and was turned off again after each outage. During
  both, `imap.mail.me.com` 993 and `smtp.mail.me.com` 587 timed out while
  `imap.seznam.cz` 993 and `smtp.seznam.cz` 465 connected, and every iCloud Mail address
  the app held open or tried on ports 993 and 587 was in the rule. Test messages were
  submitted and timed as in the iPhone rerun. Result: the three cases and the outage scope
  passed. Before any outage, a message appeared in the list 4 seconds after it arrived.
  **IDLE interruption and offline queueing:** the outage was started with All Inboxes open
  and the app's iCloud Mail connection waiting on the Inbox. The packet filter drops
  packets without answering, so that connection stayed in the socket table until after
  the outage; the app tried new iCloud Mail connections from 72 seconds after the start,
  and none completed. A message submitted 62 seconds after the start arrived on the server
  24 seconds later and was not listed while the outage lasted. The list header read **All
  Inboxes · Offline** with **1 account needs attention** and **Try Again**. A reply from
  iCloud Mail, sent from the app 1 minute 46 seconds after the start, waited: the Outbox
  read **1 waiting**, and its row **Waiting to send. It sends when this device can reach
  the mail server and your Unwired Mail account.** The app tried to reach the sending
  server about every 40 seconds. The outage lasted 3 minutes 19 seconds. Without a
  relaunch, the app reached the sending server 1 second after the outage ended; the reply
  was filed in iCloud Mail's Sent folder 5 seconds after the end and arrived on
  `imap.seznam.cz` 2 seconds later, exactly one copy in each, with the same Message-ID.
  The app replaced its stale Inbox connection 53 seconds after the end and listed the
  message that had arrived during the outage 5 seconds later, 58 seconds after the end. A
  message submitted next appeared 4 seconds after it arrived. **Connection recovery:** a
  second outage was started with the app waiting on iCloud Mail's Inbox, and 21 seconds
  later the app was terminated and launched again. It showed **Opening your mail…**, then
  All Inboxes with iCloud Mail's saved messages 26 seconds after the launch, and asked for
  no password. The header read **All Inboxes · Offline** with **1 account needs
  attention** and **Try Again**, and Email Accounts showed iCloud Mail as **Saved mail
  only until the mail server can be checked** and Seznam Email as **Updated just now**. A
  message submitted during this outage arrived on the server 70 seconds after its start.
  The outage lasted 4 minutes 8 seconds. Without a relaunch or any interaction, the app
  connected to iCloud Mail 79 seconds after the outage ended; the list read **Syncing**
  2 seconds later and listed that message 85 seconds after the end. The header then read **Updated
  just now** without the attention notice, Email Accounts showed both mailboxes **Updated
  just now**, and a message submitted next appeared 4 seconds after it arrived.
  Afterwards no run message remained in any folder of either mailbox, **Sign Out of This
  Device** returned the app to Welcome, and the Simulator was deleted. The scan of step 5
  then covered `~/.agent-device`, `~/Library/Logs`, Xcode's DerivedData, the shell
  history, the temporary directories, the repository's `artifacts`, the operator's
  scratch files, this run's session transcript and T3 Code's state database and logs;
  the Simulator's own files were deleted with it and not scanned. No scanned file this
  run wrote held a password or the Recovery Key; the only matches were the earlier runs'
  copies in T3 Code's state database and three of its logs, the latest written about 11
  hours before this run ([#2688](https://github.com/unwired-dev/product/issues/2688)).
  Limitations: a first attempt, whose rule held only the addresses the direct queries
  returned, missed the address of the app's open connection, left the probes connecting
  and was removed after 15 seconds; it is not counted, and the app was launched again
  before the first counted outage. The socket table was sampled every 2 seconds and the
  list several times a second. As in the iPhone rerun, the outage cut the path on the
  Mac, so the Simulator saw no network change. Background refresh and push wakes,
  password recovery, Seznam Email outages and connection loss on Mac stay on #632.
- **2026-11-23, Mac lost connection to iCloud Mail
  ([#2713](https://github.com/unwired-dev/product/issues/2713)).** This run repeats the
  three cases of the iPad record above on the Mac. Target, toolchain and operator as in
  the Mac connect record, on macOS 27.2.1. Build: the app source of
  `773f8f103f58164630490450427c03d59d875ff8`. No XCTest runner drove the app: the
  operator read and pressed controls through the macOS accessibility interface and
  posted keyboard and mouse events. Each credential went from the password manager,
  under `op run`, straight into key events for the focused field, without the pasteboard
  and without being printed. Nothing read the screen while the **Recovery Key** field
  held the key: **Unlock with Recovery Key** was pressed through accessibility, and the
  field was then confirmed gone by a check that returned only a count. **Sign in with
  Google** opened Google's account chooser in the Mac's default browser, which already
  held the certification Product Account's session, so no Google password was entered.
  **Unlock with Recovery Key** unlocked the Mac, and both mailboxes connected as in the
  Mac connect record. Outage method: the iPad record's packet-filter anchor, ports,
  resolvers and state clearing, on this Mac, which runs the app; 18 addresses were in
  the rule during both outages. The packet filter was off before the run and was turned
  off again after each outage. During both, `imap.mail.me.com` 993 and `smtp.mail.me.com`
  587 timed out and no iCloud Mail connection of the app completed. During the first,
  `imap.seznam.cz` 993 and `smtp.seznam.cz` 465 connected; during the second, the app
  connected to Seznam Email and listed its new mail. Test messages were submitted and timed as in the iPhone rerun.
  Result: the three cases and the outage scope passed. Before any outage, a message
  appeared in the list 5 seconds after it arrived. **IDLE interruption and offline
  queueing:** the outage was started with All Inboxes open and the app's iCloud Mail
  connection waiting on the Inbox. That connection was last sampled open 2 seconds after
  the outage ended. A message submitted 70 seconds after the start arrived
  on the server 20 seconds later and was not listed while the outage lasted. Opening an
  earlier message 83 seconds after the start; in the same second the socket samples
  showed new iCloud Mail connection attempts, none of which completed. The list header read **All Inboxes · Offline**,
  and the list showed **One change is saved on this device and waits for IMAP.** for the
  message's read state. A reply from iCloud Mail was sent from the app 1 minute 46
  seconds after the start; from then on the header also showed **1 account needs
  attention** and **Try Again**. After the Undo Send Window, its Outbox row read
  **Sending…** at one sample and **Waiting to send. It sends when this device can reach
  the mail server and your Unwired Mail account.** one second later, with the Outbox
  reading **1 waiting**. The app tried to reach the sending server about every 40 seconds.
  The outage lasted 3 minutes 34 seconds. Without a relaunch, the app replaced its stale
  Inbox connection 4 seconds after the end, without the attention notice, and listed the
  message that had arrived during the outage 10 seconds after the end. Its next attempt
  reached the sending server 23 seconds after the end; the reply was filed in iCloud
  Mail's Sent folder 27 seconds after the end and arrived on `imap.seznam.cz` 3 seconds
  later, exactly one copy in each, with the same Message-ID. The saved read state reached
  the server. A message submitted next appeared 4 seconds after it arrived.
  **Connection recovery:** a second outage was started with the app on iCloud Mail's
  Inbox, its connection waiting, and 18 seconds later the app was quit with Command-Q and
  launched again. It showed **Opening your mail…**, then All Inboxes with iCloud Mail's
  saved messages 13 seconds after the launch, and asked for no password. The header read
  **All Inboxes · Offline** with **1 account needs attention** and **Try Again**, and
  Email Accounts showed iCloud Mail as **Saved mail only until the mail server can be
  checked**. The app tried iCloud Mail just after the launch and, at the 1-second socket
  samples, not again during the outage. A message submitted during this outage arrived
  on the server 84 seconds after its start. The outage lasted 4 minutes 19 seconds.
  Without a relaunch or any interaction, the app connected to iCloud Mail 63 seconds
  after the outage ended, 5 minutes after its attempt at launch; the list read
  **Syncing** 2 seconds later and listed that message 71 seconds after the end, with the
  header reading **Updated just now** without the attention notice. A message submitted
  next appeared 5 seconds after it arrived. Afterwards no run message remained in any
  folder of either mailbox, **Sign Out of This Device** returned the app to Welcome, and
  the run's caches and HTTP storage were removed from the app's container. The scan of
  step 5 above then covered the files written since the run began under
  `~/Library/Logs`, Xcode's DerivedData, the repository's `artifacts`, the shell
  history, the temporary directories, the operator's scratch files, this run's session
  transcript, T3 Code's state, the app's container, `~/.agent-device` and the browser's
  profile. No scanned file held a password or the Recovery Key written by this run; the only matches
  were the earlier runs' copies in T3 Code's state database, the latest written about 15
  hours before this run ([#2688](https://github.com/unwired-dev/product/issues/2688)).
  Limitations: the operator's first entry of the Seznam Email credentials used key
  events that carried only text, which the Settings window's fields ignored; nothing
  entered a field, and the entry was repeated with key codes. Email Accounts showed
  Seznam Email as **IMAP**, with no status line. The socket table and the list were
  sampled every second. Background refresh and push wakes, password recovery and
  Seznam Email outages stay on #632.
- **2026-11-23, Mac lost connection to Seznam Email
  ([#2718](https://github.com/unwired-dev/product/issues/2718)).** This run repeats the
  three cases of the Mac record above for Seznam Email, which offers no IDLE, so the app
  reads it at the five-minute poll and files its Sent copies itself. Target, toolchain,
  operator and credential entry as in that record, on macOS 27.2.1. Build: the app
  source of `f257226c0c8786b58784c9a4f497ee2ec8ed5a38`. Each credential went from the
  password manager, under `op run`, into key events with the keyboard layout's key codes.
  The screen watcher was stopped while the **Recovery Key** field held the key, and the
  field was then confirmed gone by a check that returned only a count. **Sign in with
  Google** showed the system prompt, then Google's account chooser in the Mac's default
  browser, which already held the certification Product Account's session; no Google
  password was entered. Both mailboxes connected as in the Mac connect record. Outage
  method: the Mac record's packet-filter anchor, resolvers and state clearing, for
  `imap.seznam.cz` and `smtp.seznam.cz` on ports 993 and 465 only; the same 4 addresses
  were in the rule during both outages. The packet filter was off before the run and was
  turned off again after each outage. During both, `imap.seznam.cz` 993 and
  `smtp.seznam.cz` 465 did not connect while `imap.mail.me.com` 993 and
  `smtp.mail.me.com` 587 connected. Test messages were submitted to Seznam Email over
  SMTP from iCloud Mail outside the app, and each arrival time was read on the server as
  the message's IMAP `INTERNALDATE`. Result: the three cases passed, and the outage
  blocked new connections to Seznam Email only; its refusal of an established
  connection was not exercised (see the limitations). Before any outage,
  a message appeared in the list 4 minutes 54 seconds after it arrived, at the next poll.
  **Poll interruption and offline queueing:** the outage was started with All Inboxes
  open, 29 seconds after a poll. A message submitted 68 seconds after the start arrived
  on the server 5 seconds later and was not listed while the outage lasted. A reply from
  Seznam Email, sent from the app 81 seconds after the start, waited: the Outbox read
  **1 waiting**, and its row **Waiting to send. It sends when this device can reach the
  mail server and your Unwired Mail account.**, reading **Sending…** at two samples in
  between. The app tried to reach the sending server five times, about every 40 seconds,
  the last 4 minutes 12 seconds after the start, and not again, at the 1-second socket
  samples, until the outage ended. The next
  poll's connection attempt timed out 4 minutes 44 seconds after the start; the header
  then read **All Inboxes · Offline** with **1 account needs attention** and **Try
  Again**, and the app tried Seznam Email again about every 43 seconds. The outage lasted
  7 minutes 26 seconds. Without a relaunch or any interaction, the app connected to
  Seznam Email 22 seconds after the outage ended and listed the message that had arrived
  during the outage a second later, without the attention notice. In the same second the
  app connected to the sending server; the reply was filed by the app in Seznam Email's
  Sent folder 26 seconds after the end and arrived in iCloud Mail 43 seconds after the
  end, exactly one copy in each, whose Message-IDs matched in the part the operator's
  check compared, before the domain. A message submitted next appeared 68 seconds after
  it arrived.
  **Connection recovery:** a second outage was started with the app on All Inboxes, and
  25 seconds later the app was quit with Command-Q and launched again. It showed
  **Opening your mail…**, then All Inboxes with Seznam Email's saved messages 14 seconds
  after the launch, and asked for no password. The header read **All Inboxes · Offline**
  with **1 account needs attention** and **Try Again**, and Email Accounts showed Seznam
  Email as **Saved mail only until the mail server can be checked**. The app tried Seznam
  Email just after the launch and, at the 1-second socket samples, not again during the
  outage. A message submitted during this outage arrived on the server 72 seconds after
  its start. The outage lasted 4 minutes 19 seconds. Without a relaunch or any
  interaction, the app connected to Seznam Email 72 seconds after the outage ended, 4
  minutes 59 seconds after its attempt at launch; the list read **Syncing** and listed
  that message 78 seconds after the end, with the header reading **Updated just now**
  without the attention notice, and Email Accounts showed Seznam Email without the saved
  mail line. A message submitted next appeared 4 minutes 36 seconds after it arrived, at
  the next poll. Afterwards no run message remained in any folder of either mailbox,
  **Sign Out of This Device** returned the app to Welcome, and the run's caches and HTTP
  storage were removed from the app's container. The scan of step 5 above then covered
  the files written since the run began under the locations the Mac record lists. No
  scanned file held a password or the Recovery Key written by this run; the only matches
  were the earlier runs' copies in T3 Code's state database, the latest written about 18
  hours before this run ([#2688](https://github.com/unwired-dev/product/issues/2688)).
  Limitations: the app holds no Seznam Email connection between polls, so none was open
  when either outage began, and the rule's refusal of an established connection was not
  exercised. The cleanup marked the run messages deleted and expunged each folder that
  held them, which would also have removed a message another client had marked deleted
  there; whether any such message existed was not checked. The browser
  ignored synthesized clicks in Google's account chooser, so the operator chose the
  account and **Continue** with the keyboard. The socket table and the list were sampled
  every second. Background refresh and push wakes, password recovery and Seznam Email
  outages on iPhone and iPad stay on #632.
- **2026-11-23, iPhone lost connection to Seznam Email
  ([#2722](https://github.com/unwired-dev/product/issues/2722)).** This run repeats the
  three cases of the iPhone rerun for Seznam Email, which offers no IDLE: the app reads
  it at the five-minute poll and files its own Sent copies. Target, toolchain and
  operator as in the first record, on a new iPhone 18 Pro Simulator on iOS 27.0, with
  Simulator closed. Build: the app source of `f257226c0c8786b58784c9a4f497ee2ec8ed5a38`.
  Every credential was entered with pasteboard steps 1 to 3 above, and the Recovery Key
  also with step 4: the snapshot was taken before pasting, **Unlock with Recovery Key**
  was pressed at its coordinates, and nothing read the screen until the field had gone.
  Google Product Sign-In found the certification Product Account, the Recovery Key
  unlocked the device, and both mailboxes connected as in the first record. Outage
  method: the iPhone rerun's packet-filter anchor, resolvers and state clearing, for the
  addresses `imap.seznam.cz` and `smtp.seznam.cz` resolved to (2 IPv4 and 2 IPv6), on
  ports 993 and 465 only. The packet filter was off before the run and was turned off
  again after each outage. During both, `imap.seznam.cz` 993 and `smtp.seznam.cz` 465
  timed out while `imap.mail.me.com` 993 and `smtp.mail.me.com` 587 connected. Test
  messages were submitted to Seznam Email over SMTP from iCloud Mail outside the app,
  and each arrival time was read on the server as the message's IMAP `INTERNALDATE`.
  Result: the three cases passed, within the limitations below: no established
  connection was refused, and the reply's Message-ID was compared by its local part.
  Before any outage, a message was listed 9 seconds after it arrived, at a poll. **Poll
  interruption and offline queueing:** the outage was started with All Inboxes open; no
  Seznam Email connection was open. A message submitted 78 seconds after the start
  arrived on the server 7 seconds later and was not listed while the outage lasted. The
  app's first Seznam Email connection, 15 seconds after the start, did not complete, and
  when the list was shown again 88 seconds after the start, the header read **All
  Inboxes · Offline** with **1 account needs attention** and **Try Again**. A reply from
  Seznam Email, sent from the app 1 minute 54 seconds after the start, left the Undo
  Send Window and waited: the Outbox read **1 waiting**, and its row **Waiting to send.
  It sends when this device can reach the mail server and your Unwired Mail account.**
  The app tried the sending server about every 40 seconds for four attempts and not
  again during the outage, and tried Seznam Email's IMAP server about every 43 seconds
  from 4 minutes 40 seconds after the start. The outage lasted 7 minutes 2 seconds.
  Without a relaunch or any interaction, the app connected to Seznam Email 34 seconds
  after the end and listed the message that had arrived during the outage in the same
  second, with no attention notice. The reply was filed by the app in Seznam Email's
  Sent folder 38 seconds after the end and arrived in iCloud Mail 5 seconds later,
  exactly one copy in each, with the same Message-ID local part. **Connection
  recovery:** a second outage was started with All Inboxes open, and 21 seconds later
  the app was terminated and launched again. It showed **Opening your mail…**, then All
  Inboxes with Seznam Email's saved messages, and asked for no password. The header read
  **All Inboxes · Offline** with **1 account needs attention** and **Try Again**, and
  Email Accounts showed Seznam Email as **Saved mail only until the mail server can be
  checked** and iCloud Mail as **Updated just now**. The app tried Seznam Email just
  after the launch and, at the 1-second socket samples, not again during the outage. A
  message submitted during this outage arrived on the server 61 seconds after its start.
  The outage lasted 4 minutes 2 seconds. Without a relaunch or any interaction, the app
  connected to Seznam Email 88 seconds after the outage ended, 5 minutes 2 seconds after
  its attempt at launch, and listed that message 3 seconds later, without the attention
  notice; Email Accounts showed both mailboxes **Updated just now**. A message submitted
  next was listed 4 minutes 34 seconds after it arrived, at the next poll. Afterwards
  the run's messages were removed from both mailboxes with `UID EXPUNGE`, which removes
  only the listed messages, and a search of every folder found none, **Sign Out of This
  Device** returned the app to Welcome, and the Simulator was deleted. The scan of step
  5 above then covered the files written since the run began under `~/.agent-device`, T3
  Code's state and device sessions, `~/Library/Logs`, Xcode's DerivedData, the shell
  history, the temporary directories, the repository's `artifacts`, the operator's
  scratch files and this run's session transcript. No scanned file this run wrote held a
  password or the Recovery Key. T3 Code's state database still matched, through the
  copies earlier runs left
  ([#2688](https://github.com/unwired-dev/product/issues/2688)); none of its rows
  written since the run began held one. Limitations: no Seznam Email connection was open
  at either outage's start, because the app holds none between polls, so refusal of an
  established connection was not exercised. The Message-ID comparison covered the part
  before the domain. The first attempted Send tapped the composer's Close, which saved
  the reply as a Draft; the operator reopened the Draft and sent it 48 seconds later,
  and no Draft copy remained on the server. After the Recovery Key unlock, Google
  refused the Gmail authorization the app then requested for this Product Account
  (**Access blocked**, error 403), which was cancelled; no Gmail mailbox is part of this
  run. The socket table was sampled every second and the screen every 1 to 2 seconds.
  Seznam Email outages on iPad, background refresh and push wakes, server-closed
  sessions without a network loss, password recovery and a changed UIDVALIDITY on a live
  provider stay on #632.
- **2026-11-23, iPad lost connection to Seznam Email
  ([#2728](https://github.com/unwired-dev/product/issues/2728)).** This run repeats the
  three cases of the iPhone record above on iPad. Target, toolchain and operator as in
  the first record, on a new iPad Pro 11-inch (M5) Simulator on iOS 27.0, with Simulator
  closed. Build: the app source of `a34e6caa876089b4b6cf4635471ec1cfa60ce487`. Every
  credential, including the Google password in Google's sign-in sheet, was entered with
  pasteboard steps 1 to 3 above, and the Recovery Key also with step 4, except that the
  field was not emptied before the next read: the field's and **Unlock with Recovery
  Key**'s coordinates came from a snapshot taken before pasting, and the first read
  afterwards, 12 seconds after Unlock was pressed, was a snapshot that returned only a
  count and showed the field gone. Had the field stayed, that read could have kept the
  Recovery Key; the scan below found it nowhere. Google Product Sign-In found the certification
  Product Account, the Recovery Key unlocked the device, and both mailboxes connected as
  in the first record. Outage method: the iPhone record's packet-filter anchor, resolvers
  and state clearing, for the addresses `imap.seznam.cz` and `smtp.seznam.cz` resolved to
  (2 IPv4 and 2 IPv6), on ports 993 and 465 only. The packet filter was off before the
  run and was turned off again after each outage. During the first, `imap.seznam.cz` 993
  and `smtp.seznam.cz` 465 timed out while `imap.mail.me.com` 993 and `smtp.mail.me.com`
  587 connected; during the second, the app's connections to Seznam Email's IMAP server
  stayed unanswered while its iCloud Mail connections were established. Test messages were submitted to Seznam Email over SMTP from iCloud Mail
  outside the app, and each arrival time was read on the server as the message's IMAP
  `INTERNALDATE`. Result: the three cases passed, within the limitation below that no
  established connection was refused. Before any outage, a message was listed 2 minutes
  53 seconds after it arrived, at a poll. **Poll interruption and offline queueing:** the
  outage was started with All Inboxes open, 33 seconds after a poll; no Seznam Email
  connection was open. A message submitted 70 seconds after the start arrived on the
  server 3 seconds later and was not listed while the outage lasted. The operator opened
  an earlier Seznam Email message 75 seconds after the start; the app's connection to
  save its read state did not complete, and 10 seconds later the header read **All
  Inboxes · Offline**. A reply from Seznam Email was sent from the app 1 minute 51
  seconds after the start; the header then also showed **1 account needs attention** and
  **Try Again**, before the app first tried the sending server 11 seconds later. The
  reply left the Undo Send Window and waited: the Outbox read **1 waiting**, and its row
  **Waiting to send. It sends when this device can reach the mail server and your
  Unwired Mail account.** The app tried the sending server about every 40 seconds for
  four attempts and not again during the outage. The poll's connection, 4 minutes 32
  seconds after the start, did not complete; the app tried Seznam Email's IMAP server
  again 15 seconds later and then about every 43 seconds. 12 seconds after the poll's
  connection, the message list and the sidebar also showed **Mail saved on this device
  can’t be shown. It has been kept. Choose Try Again to show it again.** with **Try
  Again**, while the earlier Seznam Email message stayed listed; this storage notice for
  a lost network path is
  [#2731](https://github.com/unwired-dev/product/issues/2731), and it stayed until the
  app reconnected. The outage lasted 7 minutes 14 seconds. Without a relaunch or any interaction, the app
  connected to Seznam Email 24 seconds after the end, read **Syncing** and listed the
  message that had arrived during the outage 31 seconds after the end, with no attention
  notice. It reached the sending server 34 seconds after the end; the reply was filed by
  the app in Seznam Email's Sent folder a second later and arrived in iCloud Mail 43
  seconds after the end, exactly one copy in each, with the same Message-ID.
  **Connection recovery:** a second outage was started with All Inboxes open, and 20
  seconds later the operator terminated the app and launched it again; the old process
  was first sampled gone 25 seconds after the start and the new one running 2 seconds
  later. At the first readable snapshot, 20 seconds after that, it showed All Inboxes
  with Seznam Email's saved messages, and it asked for no password. The header read
  **Syncing** with **1 account needs attention** and **Try Again**, and 3 seconds later
  **All Inboxes · Offline** with the same notice, and
  Email Accounts showed Seznam Email as **Saved mail only until the mail server can be
  checked** and iCloud Mail as **Updated just now**. The app tried Seznam Email just
  after the launch and, at the 1-second socket samples, not again during the outage. A
  message submitted during this outage arrived on the server 54 seconds after its start.
  The outage lasted 4 minutes 3 seconds. Without a relaunch or any interaction, the app
  read **Syncing** 92 seconds after the outage ended, 5 minutes after its attempt at
  launch, and listed that message 4 seconds later, still reading **Syncing**; 7 seconds
  after that the header read **Updated just now** without the attention notice, and
  Email Accounts showed both mailboxes **Updated
  just now**. Afterwards the run's messages were removed from both mailboxes with `UID
  EXPUNGE`, which removes only the listed messages, and a search of every folder found
  none, **Sign Out of This Device** returned the app to Welcome, and the Simulator was
  deleted. The scan of step 5 above then covered the 11,668 files written since the run
  began under `~/.agent-device`, T3 Code's state and device sessions, `~/Library/Logs`,
  Xcode's DerivedData, the temporary directories, the repository's `artifacts`, the
  operator's scratch files and this run's session transcript, and the whole shell
  history. None held a password or the Recovery Key. T3 Code's state database was
  checked by row instead, and none of its rows written since the run began held one.
  Limitations: no Seznam Email connection was open at either outage's start, because the
  app holds none between polls, so refusal of an established connection was not
  exercised. In the app's fields a long press did not open the edit menu, so the operator
  opened the **Paste** callout by tapping the focused field; in Google's sign-in sheet
  the keyboard's Paste key pasted nothing and the long-press menu was used. The reply
  carried no typed text, because the operator's text entry did not reach the composer's
  body. The screen was not readable while the app launched, and was otherwise sampled
  every 1 to 3 seconds; the socket table was sampled every second. Background refresh
  and push wakes, server-closed sessions without a network loss, password recovery and a
  changed UIDVALIDITY on a live provider stay on #632.
- **2026-11-23, iPhone recreated iCloud Mail folder
  ([#2734](https://github.com/unwired-dev/product/issues/2734)).** A folder that iCloud
  Mail deletes and creates again under the same name gets a new UIDVALIDITY and starts
  its UIDs at 1 again, so a new message can carry the UID of one the app already read.
  Target, toolchain and operator as in the first record, on a new iPhone 18 Pro Simulator
  on iOS 27.0, with Simulator closed. Build: the app source of
  `50debb80de04eab21693a3d91c60d6e4fa166e87`. Every credential was entered with
  pasteboard steps 1 to 3 above, and the Recovery Key also with step 4. Google Product
  Sign-In found the certification Product Account, the Recovery Key unlocked the device,
  and both mailboxes connected as in the first record. The operator created a run folder
  in iCloud Mail over IMAP and appended two synthetic messages, A1 with a 3,000-byte
  file and A2. A pull-down of the iCloud Mail Inbox listed the folder; it showed A1 and
  A2, A1 opened, and **Download** saved its file with the bytes appended. After returning
  to the folder, the operator deleted the folder over IMAP, created it again under the
  same name and appended message B with a different 5,000-byte file. The recreated
  folder reported a changed UIDVALIDITY, and B had A1's UID. Result: pass. **Superseded
  message:** A2, still listed from the cache and never opened, opened as **Couldn’t load
  this message** with **This message is no longer in this folder on the mail server.**
  **Folder listed again:** a pull-down of the folder listed B, and neither A1 nor A2,
  12 seconds later, without relaunching. **Nothing reused:** B opened with its own
  subject, text and attachment row, and **Download** saved its file under its name with
  exactly the bytes appended; A1's saved file was no longer in the app's container.
  **Relaunch:** after the app was quit and launched again, the folder listed only B.
  Afterwards the operator deleted the run folder, **Sign Out of This Device** returned the
  app to Welcome, and the Simulator was deleted. The scan of step 5 above covered the
  files written since the run began under `~/.agent-device`, T3 Code's device sessions,
  `~/Library/Logs`, Xcode's DerivedData, the temporary directory, the repository's
  `artifacts`, the operator's scratch files and this run's session transcript, and the
  shell history, 46,234 files in all, then T3 Code's logs written since the run began
  and its state database's write-ahead log; none held a password or the Recovery Key.
  The state database file itself, which holds earlier runs' copies
  ([#2688](https://github.com/unwired-dev/product/issues/2688)), was not scanned.
  Limitations: a Draft from an earlier Outlook.com run, synchronized through Product
  Sync, was listed above the folder's messages throughout. Seznam Email cannot exercise
  this case: a folder it deleted and created again kept its UIDVALIDITY and continued
  assigning UIDs. A changed UIDVALIDITY on iPad and Mac, of the Inbox, with a reader or
  download still open, or during a history download stays on #632, with background
  refresh and push wakes, server-closed sessions without a network loss and password
  recovery.
- **2026-11-23, iPad recreated iCloud Mail folder
  ([#2740](https://github.com/unwired-dev/product/issues/2740)).** This run repeats the
  iPhone record above on iPad. Target, toolchain and operator as in the first record, on
  a new iPad Pro 11-inch (M5) Simulator on iOS 27.0, with Simulator closed. Build: the app
  source of `acffc78d429a2a0ad86e35f83cddc60b08f37d2b`. Every credential was entered
  with pasteboard steps 1 to 3 above, and the Recovery Key also with step 4: the field's
  and **Unlock with Recovery Key**'s coordinates came from a snapshot taken before
  pasting, and the field was emptied with `fill` before the next read. The first two
  presses of **Unlock with Recovery Key** showed **That Recovery Key does not unlock this
  Unwired account.**, because the keyboard's Paste key had pasted nothing and the focused
  field lay under the software keyboard
  ([#2743](https://github.com/unwired-dev/product/issues/2743)); scrolled clear of it, the field's own **Paste**
  pasted the Recovery Key, which unlocked the device. Google Product Sign-In found the
  certification Product Account, and both mailboxes connected as in the first record. The
  operator created a run folder in iCloud Mail over IMAP and appended A1, with a
  3,000-byte file, and A2. A pull-down of the iCloud Mail Inbox listed the folder in the
  sidebar; it showed A1 and A2, A1 opened in the reader pane and **Download** saved its
  file with the bytes appended. With A1 still in the reader pane, the operator deleted
  the folder over IMAP, created it again under the same name and appended message B with
  a different 5,000-byte file. The recreated folder reported a changed UIDVALIDITY, and B
  had A1's UID. Result: pass. **Superseded message:** A2, still listed from the cache and
  never opened, was opened 7 seconds after B was appended and within 9 seconds showed **Couldn’t load this message** with **This
  message is no longer in this folder on the mail server.** **Folder listed again:** a
  pull-down of the folder listed B, and neither A1 nor A2, 8 to 11 seconds later, without
  relaunching; the reader pane then read **Message unavailable** with **Choose another
  message from the Inbox.** **Nothing reused:** B opened with its own subject, text and
  attachment row, and **Download** saved its file under its name with exactly the bytes
  appended; A1's saved file was no longer in the app's container. **Relaunch:** after the
  app was quit and launched again, the folder listed only B. Afterwards the operator
  deleted the run folder, **Sign Out of This Device** returned the app to Welcome, and the
  Simulator was deleted. The scan of step 5 above covered the files written since the run
  began under `~/.agent-device`, T3 Code's device sessions and logs, `~/Library/Logs`,
  Xcode's DerivedData, the temporary directory, the repository's `artifacts`, the
  operator's scratch files and this run's session transcript, and the shell history and
  T3 Code's state database write-ahead log, 35,688 files in all; none held a password or
  the Recovery Key. Other tasks' temporary worktrees, which changed during the scan, and
  the state database file itself, which holds earlier runs' copies
  ([#2688](https://github.com/unwired-dev/product/issues/2688)), were not scanned.
  Limitations: the Outlook.com Draft of the iPhone record was listed above the folder's
  messages throughout, and Seznam Email cannot exercise this case, as on iPhone. A
  changed UIDVALIDITY on Mac, of the Inbox, or during a history download stays on #632,
  with background refresh and push wakes, server-closed sessions without a network loss
  and password recovery.
- **2026-11-24, Mac recreated iCloud Mail folder
  ([#2773](https://github.com/unwired-dev/product/issues/2773)).** This run repeats the
  iPad record above on the Mac. Target, toolchain and operator as in the Mac connect
  record, on macOS 27.2.1. Build: the app source of
  `f792c0426f0036fa0e21c3429e323ae49ce833c8`. The operator drove the app and entered
  each credential as in the Mac record of #2713. The **Recovery Key** field lay below the
  visible part of the window, so the first entry reached no field and **Unlock with
  Recovery Key** showed **That Recovery Key does not unlock this Unwired account.**;
  scrolled into view, the field took the key, which unlocked the Mac. **Sign in with
  Google** used the browser's existing session of the certification Product Account, and
  both mailboxes connected as in the Mac connect record. The operator created a run
  folder in iCloud Mail over IMAP and appended A1, with a 3,000-byte file, and A2.
  **View › Refresh** of the iCloud Mail Inbox listed the folder in the sidebar; it showed
  A1 and A2, A1 opened in the reader beside the list and **Download** saved its file with
  the bytes appended. With A1 still in the reader, the operator deleted the folder over
  IMAP, created it again under the same name and appended message B with a different
  5,000-byte file. The recreated folder reported a changed UIDVALIDITY, and B had A1's
  UID. Result: pass. **Superseded message:** A2, still listed from the cache and never
  opened, was opened 8 seconds after B was appended and within 3 seconds showed **This
  message is no longer in this folder on the mail server.** **Folder listed again:** 9
  seconds after **View › Refresh**, the folder listed B, and neither A1 nor A2, without
  relaunching; the reader then read **Message unavailable** with **Choose another
  message from the Inbox.** **Nothing reused:** B opened with its own subject, text and
  attachment row, and **Download** saved its file under its name with exactly the bytes
  appended; A1's saved file was no longer in the app's container. **Relaunch:** after
  the app was quit with Command-Q and launched again, the folder listed only B.
  Afterwards the operator deleted the run folder, and **Sign Out of This Device** returned
  the app to Welcome. The scan of step 5 above covered the 7,183 files written since the
  run began under `~/Library/Logs`, Xcode's DerivedData, the repository's `artifacts`,
  the temporary directories, the operator's scratch files and this
  run's session transcript, T3 Code's state and logs, the app's container,
  `~/.agent-device`, `~/Library/Caches` and the browser's profile. No file held a password
  or the Recovery Key written by this run, and a separate scan of the whole shell history
  found none: the only match was T3 Code's state database
  file, whose matching entries were all written on 22 November
  ([#2688](https://github.com/unwired-dev/product/issues/2688)). Other tasks' worktrees
  were not scanned. Limitations: an Outlook.com Draft from an earlier run was listed
  above the folder's messages before the recreation and after the relaunch. When A1
  first opened, the list header read **Offline** with **1 account needs attention** and
  **Try Again**; about 6 seconds after **Download** it read **Syncing**, and the next
  check showed no notice. Seznam Email cannot exercise this case, as on
  iPhone. A changed UIDVALIDITY of the Inbox or during a history download stays on #632,
  with background refresh and push wakes, server-closed sessions without a network loss
  and password recovery.
- **2026-11-24, Mac iCloud Mail folder recreated during a history download
  ([#2778](https://github.com/unwired-dev/product/issues/2778)).** Target, toolchain and
  operator as in the Mac connect record, on macOS 27.2.1. Build: the app source of
  `7372eadb538a227f4eb8549477308498ef0fce25`. The operator drove the app and entered each
  credential as in the Mac record of #2713, with the **Recovery Key** field scrolled into
  view first, which unlocked the Mac. **Sign in with Google** opened the browser, whose
  renderers had all crashed; relaunched, it showed the account chooser, which ignored
  synthesized clicks, so the certification Product Account was chosen with the keyboard.
  Before the app connected, the iCloud Mail certification mailbox held 1 message across
  its six selectable folders. A run folder of 6,000 small synthetic messages was added
  over IMAP as in #2674: 4,678 appended, the rest copied within the folder, and the
  server counted 6,001. Each server count below is the sum of every selectable folder's
  IMAP message count, and times come from the operator's Sync Status readings. **First
  attempt:** **iCloud Mail** connected over `imap.mail.me.com` 993 (TLS), and the first
  Sync Status reading of the history, about 50 seconds after **Connect**, was already
  **Downloading history · 6,001 messages**, the whole mailbox, so the recreation that
  followed was not during a download. With the app quit, the run folder was deleted and
  created again under the same name with 6,000 messages, under a new UIDVALIDITY. **Run:**
  launched again, the app downloaded the run folder's history again from the start:
  **Downloading history · 1 messages** 14 seconds after launch, then **501 of 6,001
  messages**, and **2,001 of 6,001** 26 seconds after launch. The operator then deleted the
  run folder over IMAP, created it again under the same name within the same second,
  and appended 1,500 new messages over the next 91 seconds. The recreated folder reported
  a UIDVALIDITY other than the one the download had begun under. Readings of **2,501** and
  **3,001 of 6,001**, the second a second after the deletion, were followed 3 seconds
  later by **Downloading history · 1 messages**, with no total: the folder's 3,000
  downloaded messages were discarded and only it restarted. The capsule faded 2 seconds
  later, while the folder was still filling. Result: pass for the restart and for the
  count after relaunch; completion at the server's count without a relaunch was not
  observed. **Restarted, not reused:** the restarted pass ended before most of the 1,500
  messages arrived. The engine reads later arrivals of a completed folder without Sync
  Status showing history, which may explain why no reading showed them; no reading shows
  which session read them. **View › Refresh** 45 seconds after the fill and a relaunch
  showed only **Checking the mail server…**. To read the count, the operator added a
  second run folder of 500 messages and launched the app again: 10 seconds after launch,
  before the new folder had begun, Sync Status showed **Downloading history · 1,501
  messages**, the server's count before that folder, and the capsule faded 6 seconds
  later. As the count had dropped to 1 at the restart, it counted only messages read
  since, so none of the 6,000 earlier messages was counted. **Complete after relaunch:**
  the next launch showed only **Checking the mail server…**, and 7 seconds after launch
  the check ended with the list header reading **Updated just now** and no history
  download. Afterwards both run folders were deleted, an IMAP
  count found the mailbox's original six folders and 1 message, **Sign Out of This
  Device** returned the app to Welcome, and the run's caches and HTTP storage were removed
  from the app's container. The scan of step 5 above covered the 14,995 files written
  since the run began under `~/Library/Logs`, `~/Library/Caches`, the temporary
  directories, the operator's scratch files and this run's session transcript, T3 Code's
  state database and logs, the app's container, `~/.agent-device` and the browser's
  profile; a second scan after the record was written covered the session transcript, the
  operator's scratch files and the shell history. No file held a password or the
  Recovery Key. Other tasks' worktrees were not scanned. Limitations: the count's completion after the
  recreation was read at a later launch, not before a relaunch, because the restarted pass
  ran while the folder was still filling; Sync Status closes with the capsule, so the
  final count of 2,001 was not on screen. The operator reopened the Sync Status popover
  every 1 to 3 seconds and missed readings while it was closed, so the times are
  approximate. **View › Refresh** and the relaunch before the second run folder each showed
  **1 account needs attention** with the list header reading **Offline** for about
  2 seconds before **Syncing**; the cause was not established. A run whose recreated folder
  is full before the restarted pass begins, to show completion at the server's count
  without a relaunch, is the rerun below. A changed UIDVALIDITY of the
  Inbox, during a history download on iPhone and iPad, background refresh and push wakes,
  server-closed sessions without a network loss and password recovery stay on #632.
- **2026-11-24, Mac iCloud Mail folder recreated during a history download, rerun
  ([#2778](https://github.com/unwired-dev/product/issues/2778)).** Target, toolchain and
  operator as in the Mac connect record, on macOS 27.2.1. Build: the app source of
  `8d5bdaa015222a84e2f7a5767fc861d63df13072`. Sign-in, unlock and credential entry as in the
  record above; this time the browser's account chooser took a click. Before the app
  connected, the iCloud Mail certification mailbox held 1 message across its six selectable
  folders, and a run folder of 6,000 small synthetic messages was added over IMAP as in
  #2674 (400 appended, the rest copied within the folder); the server counted 6,001. Server
  counts and times come from the same sources as in the record above, with Sync Status
  read every 0.3 to 2 seconds. **iCloud Mail** connected over `imap.mail.me.com` 993
  (TLS), and Sync Status read **Downloading history · 1 messages** 16 seconds after
  **Connect**, then **501**, **1,001** and **1,501 messages** 24 seconds after it. So that
  the recreated folder was full before the app read it again, the operator then stopped the
  app's process (`SIGSTOP`) with that reading on screen, deleted the run folder over IMAP 2
  seconds later, created it again under the same name within the same second and filled it
  with 1,500 new messages (10 appended, the rest copied within the folder). The recreated
  folder reported a UIDVALIDITY other than the first one, and its count held at 1,500 for 5
  seconds before the operator continued the process, 63 seconds after stopping it. Result:
  pass. **Restarted, not reused:** at once Sync Status showed **1 account needs
  attention** with "The mail server could not be reached. Showing mail saved on this
  device." With no input from the operator, the app tried again 82 seconds later: the list
  header read **Syncing**, Sync Status read **Downloading history · 1,501 messages**, the
  count from before the stop, then **1 messages** 6 seconds later, **501**, **1,001** and
  **1,501 messages** 14 seconds later, and the capsule faded 7 seconds after that. The count
  had dropped to 1 at the restart, so it counted only the Inbox message and the recreated
  folder: 1,501, the server's count across its seven selectable folders after the
  recreation, read again over IMAP 2 minutes later; every other folder was empty. No
  reading showed a total, which Sync Status shows only once every folder has begun. **Complete after relaunch:** the app was quit with Command-Q and launched again;
  Sync Status read **Checking the mail server…** 5 seconds after launch, the check ended
  with the list header reading **Updated just now** 7 seconds after launch, and no history
  download followed in the 76 seconds sampled after that. Afterwards the run folder was deleted, an IMAP
  count found the mailbox's original six folders and 1 message, **Sign Out of This Device**
  returned the app to Welcome, and the run's caches and HTTP storage were removed from the
  app's container. The scan of step 5 above covered the 509 files written since the run
  began under the locations of the record above, including this run's session transcript
  and T3 Code's state database; no file held a password or the Recovery Key.
  Limitations: the attention notice appeared as soon as the process continued, and the
  restarted pass began in the app's own retry rather than in the pass the stop interrupted;
  the folder's absence between the deletion and the creation was not visible to the stopped
  app. Sync Status closes with
  the capsule, so completion comes from the capsule fading and the relaunch downloading
  nothing.
- **2026-11-24, iPhone iCloud Mail folder recreated during a history download
  ([#2852](https://github.com/unwired-dev/product/issues/2852)).** The Mac rerun above,
  on iPhone. Target, toolchain and operator as in the first record, on an iPhone 18 Pro
  Simulator on iOS 27.0 created for this run, with Simulator closed. Build: the app source of
  `1852c56a18afbf77c85206f5e2d4df87654723be`. Every credential was entered with pasteboard
  steps 1 to 3 above, and the Recovery Key also with step 4. Google Product Sign-In found
  the certification Product Account, the Recovery Key unlocked the device, and only iCloud
  Mail was connected. Before the app connected, the iCloud Mail certification mailbox held
  1 message across its six selectable folders, and a run folder of 6,000 small synthetic
  messages was added over IMAP as in the Mac rerun; the server counted 6,001. Sync Status
  was opened from the capsule as soon as it appeared and read about twice a second; times
  are from **Connect**. Result: pass. **iCloud Mail** connected over `imap.mail.me.com` 993
  (TLS), and Sync Status read **Downloading history · 1 messages** 24 seconds after
  **Connect**, then **501** and **1,001 messages** 32 seconds after it. With **1,001
  messages** on screen the operator stopped the app's process (`SIGSTOP`), deleted the run
  folder over IMAP 7 seconds later, created it again under the same name within the same
  second and filled it with 1,500 new messages (10 appended, the rest copied within the
  folder). The recreated folder reported a UIDVALIDITY other than the first one, and its
  count read 1,500 over IMAP. 24 seconds later the server counted 1,501 messages across
  its seven selectable folders. The operator continued the process 21
  seconds after that count, 53 seconds after stopping it. **Restarted, not reused:** Sync Status read **1,001
  messages** for a second, then **1 messages** 3 seconds after the process continued,
  **501**, **1,001** and **1,501 messages** 11 seconds after it, the server's count after
  the recreation, and the capsule faded 3 seconds later. No reading showed a total,
  **Offline** or an account needing attention, and a check of the mail server about 3
  minutes later downloaded no history. **Complete after relaunch:** the app was terminated and
  launched again; Sync Status read **Checking the mail server…** 9 seconds after launch,
  the capsule faded 2 seconds later, and no history download followed in the 69 seconds
  sampled after that. Afterwards the run folder was deleted, an IMAP count found the
  mailbox's original six folders and 1 message, **Sign Out of This Device** returned the
  app to Welcome, and the Simulator was deleted. The scan of step 5 above covered the
  43,543 files written since the run began under `~/.agent-device`, T3 Code's data
  directory (its device sessions, state database and logs), `~/Library/Logs`, Xcode's
  DerivedData, the shell history, the temporary directories, the repository's `artifacts`,
  the operator's scratch files and this run's session transcript; no file held a password
  or the Recovery Key. Limitations: two earlier attempts are not counted, one on another new
  Simulator and one on this one: each downloaded the run folder in under a minute before
  Sync Status was open, and each was signed out before the next. Unlike on the Mac, the restarted pass began as soon as the
  process continued, with no attention notice. In step 4, the tap that empties the Recovery
  Key field landed on the next screen once the device had unlocked, opening Google's
  sign-in prompt for **Gmail**, which the operator cancelled. As on the other hosts, Sync
  Status closes with the capsule, so completion comes from the capsule fading and the
  relaunch downloading nothing.
- **2026-11-24, iPad iCloud Mail folder recreated during a history download
  ([#2872](https://github.com/unwired-dev/product/issues/2872)).** The iPhone record
  above, on iPad. Target, toolchain and operator as in the first record, on an iPad Pro
  11-inch (M5) Simulator on iOS 27.0 created for this run, with Simulator closed. Build:
  the app source of `8dbd5578251d7f57757e36a41305e3cb9e731cf2`. Every credential was
  entered with pasteboard steps 1 to 3 above, and the Recovery Key also with step 4, with
  its field scrolled clear of the software keyboard. Before each credential was copied, the
  edit menu's **Paste** was located with a placeholder on the pasteboard. Google Product
  Sign-In found the certification Product Account, the Recovery Key unlocked the device,
  and only iCloud Mail was connected. Before the app connected, the iCloud Mail
  certification mailbox held 1 message across its six selectable folders. The operator's
  script opened Sync Status from the capsule whenever the capsule showed and read it about
  once a second. Times are from launch. Result: pass for the restart and the relaunch; the
  completed count was not on screen. **Counted attempt:** iCloud Mail was already connected
  from the attempts below, so this history download began at launch, not at **Connect**.
  With the app terminated, a run folder of 6,000 small synthetic messages was added over IMAP, and the
  server counted 6,001 across seven selectable folders. After launch, Sync Status read
  **Downloading history · 1 messages** at 14 seconds. The operator stopped the app's process
  (`SIGSTOP`) at 15 seconds, but that reading did not show the run folder had begun, so the
  process was continued at 28 seconds. Sync Status read **501 of 6,001 messages** at 34
  seconds, and the operator stopped the process again. 10 seconds later the run folder was
  deleted over IMAP and created again under the same name, then filled with 1,500 new
  messages (10 appended, the rest copied within the folder). The recreated folder reported
  a UIDVALIDITY other than the first one, and 28 seconds after the deletion the server
  counted 1,501 messages across its seven selectable folders. The operator continued the
  process 43 seconds after stopping it. **Restarted, not reused:** Sync Status read **501
  of 6,001 messages** for a second, **1 messages** 2 seconds after the process continued,
  then **501 of 1,501** and **1,001 of 1,501 messages**. The total matched the server's
  count after the recreation, and the capsule faded 10 seconds after the process continued.
  No reading showed **1,501 of 1,501**.
  No reading showed **Offline** or an account needing attention. **Complete after
  relaunch:** about 2 minutes later the app was terminated and launched again. Sync Status
  read **Checking the mail server…** 15 seconds after launch, and the check ended with
  **Updated just now** 2 seconds later. No history download followed in the 73 seconds
  sampled after that. Afterwards the server still counted 1,501, the run folder was
  deleted, an IMAP count found the mailbox's original six folders and 1 message, **Sign
  Out of This Device** returned the app to Welcome, and the Simulator was deleted. The scan
  of step 5 above covered the 46,010 files written since the run began under
  `~/.agent-device`, T3 Code's data directory, `~/Library/Logs`, Xcode's DerivedData, the
  shell history, the temporary directories, the repository's `artifacts`, the operator's
  scratch files and this run's session transcript; no file held a password or the
  Recovery Key. Limitations: two earlier attempts on this Simulator are not counted. In
  the first, Sync Status was not open while the run folder downloaded. Before the second,
  the operator removed the iCloud Mail connection with **Remove…** in Email Accounts and
  connected it again. The capsule first showed 7 seconds after **Connect**, and Sync Status
  read **Checking the mail server…** and then nothing. Opened again 55 seconds after
  **Connect**, Sync Status read
  **Downloading history · 5,501 messages**, and the operator stopped the process there and
  recreated the folder with 1,500 messages, under a new UIDVALIDITY. Once continued, Sync
  Status read **6,001 messages** and closed. One batch of 500 remained in the displayed
  count, and the operator could not tell whether the app had already read it before the
  recreation, so this attempt is not counted. Deleting that folder and creating it again
  at once then left iCloud Mail reporting the name as existing while LIST and STATUS did
  not find it. It was listed again, empty, about 4 minutes later and deleted, so the counted
  attempt used a run folder under another name. With the software keyboard hidden but a field
  still focused, the first tap on **Connect** did nothing
  ([#2571](https://github.com/unwired-dev/product/issues/2571)). As on the other hosts, Sync
  Status closes with the capsule, so the final count was not on screen. Completion is inferred
  from the total of 1,501, the capsule fading and the relaunch downloading nothing; the
  final downloaded count is unverified.
- **2026-11-27, iPhone credential entry with a clean scan
  ([#2685](https://github.com/unwired-dev/product/issues/2685)).** Target: Expo client,
  Release build without a Mock Mail Session, a new iPhone 18 Pro Simulator on iOS 27.0.
  Build: the app source of `f37589913f36101ccfe8f52d81329280108d6209`. Toolchain: Xcode
  27.2 (27B52). Operator: agent, with credentials read at run time from the approved
  password manager. Result: pass. All four credentials were pasted through the pasteboard
  steps above, none typed: Google Product Sign-In took the certification Product Account's
  Google password, the app then unlocked with its Recovery Key, **iCloud Mail** connected
  with its app-specific password, and **Other IMAP Account** connected Seznam Email with
  its mail-client password. Both IMAP mailboxes read **Updated just now**. **Sign Out of
  This Device** returned the app to Welcome, and the Simulator was deleted. The scan of
  step 5 above then listed the files written since the run began under `~/.agent-device`,
  `~/Library/Logs`, Xcode's DerivedData, CoreSimulator's directory, the temporary
  directories with the operator's scratch files, this checkout's `artifacts`, the agents'
  session transcripts, T3 Code's data directory with its state and logs, and
  `~/Library/Caches`, and added the whole shell history. Of the 33,078 files listed,
  11,741 still existed when the scan began; the rest had been deleted. None of the files
  it read held any of the four values. These included the four plain diagnostic files this
  run's runner result bundle held when the files were listed, among them the runner's
  session log; the runner had replaced that bundle before the result bundles were scanned.
  The 14 other result bundles written since the run began were then scanned as bundles,
  and none held a value. Limitations: the scan's last batch exited with status 2, a read
  error; scanned again one file at a time, 4 of its files had been deleted and the other
  737 held none of the values. The run predates the snapshot rule of step 1 above:
  accessibility snapshots ran while the keyboard could offer a pasted value. Afterwards
  the driver's working directory was empty, and no PNG or JPG written since the run began
  was found under `~/.agent-device`. After pasting the Recovery Key, a clearing tap made
  at the field's old coordinates landed on a mailbox button once the screen had changed;
  its sheet was dismissed. A text scan cannot see a credential in a screenshot
  ([#3053](https://github.com/unwired-dev/product/issues/3053)). Earlier that day, once
  the copies earlier runs left were removed
  ([#2688](https://github.com/unwired-dev/product/issues/2688)), a partial rescan of the
  Mac for these values and the Outlook.com password found none in what it completed: 41 of
  45 Simulators, a plain search with ripgrep of 91 of 93 checkouts' `artifacts`, and a
  separate one-process zstd search of their 299 result bundles in place of the script's.
- **2026-11-28, iPhone meeting invitation responses
  ([#3089](https://github.com/unwired-dev/product/issues/3089)).** Target, toolchain and
  operator as in the record above, on a new iPhone 18 Pro Simulator on iOS 27.0. Build:
  the app source of `65a4d1ad98c0a5e0be0adef0de5082462926da5b`. Google Product Sign-In
  found the certification Product Account, the app unlocked with its Recovery Key, and
  both certification mailboxes were connected through the app as in the first record,
  each credential pasted through the steps above. Each mailbox, as organizer, sent the
  other one meeting request over SMTP from outside the app, with one
  `text/calendar; method=REQUEST` part. Result: the invitation responses pass; credential
  entry did not follow step 1, as the limitations say. In each mailbox the request opened
  in the reader with the invitation card, **Invited, You, {address} · IMAP**, **Not
  answered yet** and **Accept**, **Maybe** and **Decline**. In iCloud Mail, **Accept**
  went through the Outbox and the card then read **Accepted. iCloud’s mail server
  accepted your response…**. In Seznam Email, **Maybe** went through the Outbox and the
  card then read **Tentatively accepted. The mail server accepted your response…**. Over
  IMAP, each organizer's mailbox received exactly one `METHOD:REPLY`, with the
  invitation's UID, the attendee's address and `PARTSTAT=ACCEPTED` or
  `PARTSTAT=TENTATIVE`, and each responder's Sent folder (`Sent Messages`, `sent`) held
  exactly one copy. Afterwards no run message remained in any folder of either mailbox,
  **Sign Out of This Device** returned the app to Welcome, and the Simulator was
  deleted. `simulator-credentials.zsh scan` then found none of the three passwords or the
  Recovery Key in `~/.agent-device`, `~/Library/Logs`, T3 Code's device directory, the
  shell history, the operator's scratch files, this checkout's `artifacts` with this
  run's DerivedData, this run's session transcripts, or the 17,475 files written to the
  temporary directories since the run began that still existed. Limitations: against step 1,
  accessibility snapshots ran and one screenshot was taken while the keyboard was open
  after the Seznam Email password was copied; the screenshot showed no suggestion bar
  and the driver saved no screenshot of its own, but a text scan cannot show that no
  credential was captured in an image. In the Other IMAP Account form the
  keyboard covered **Password** and **Connect**, so the form was dragged up by hand and
  **Return** ended editing ([#3090](https://github.com/unwired-dev/product/issues/3090)).
  **Decline**, refused and unconfirmed responses, Undo, offline and relaunch, cancelled
  invitations and series revisions on a live mailbox, the controlled standards server,
  Add to Calendar, Mac and iPad were not run.
- **2026-11-28, Mac meeting invitation responses
  ([#3118](https://github.com/unwired-dev/product/issues/3118)).** Target: React Native
  macOS client, development-signed Release build without a Mock Mail Session, on macOS
  27.2.1, with the development Convex deployment. Build: the app source of
  `432b580029ca19df4919509cef9d70406940bf7f`. Toolchain: Xcode 27.2 (27B52). Operator:
  agent, with credentials read at run time from the approved password manager. Each
  address, password and the Recovery Key went in through the Mac pasteboard, marked
  concealed and transient and cleared after each paste; no driver typed one. **Sign in
  with Google** showed the system prompt for `accounts.google.com`, then Google's page in
  the Mac's default browser; Product Sign-In found the certification Product Account, and
  the Mac was unlocked with its Recovery Key. **iCloud Mail** and then, from Settings ›
  Email Accounts › **Add an IMAP Mailbox** › **Other IMAP Account**, Seznam Email
  connected with the servers of the Mac connect record above. Before either connected,
  each mailbox, as organizer, sent the other one meeting request over SMTP from outside
  the app, with one `text/calendar; method=REQUEST` part. Result: pass. In each mailbox
  the request opened in the reader with the invitation card, **Invited, You, {address}**
  (with **· iCloud** for iCloud Mail and **· IMAP** for Seznam Email), **Not answered
  yet** and **Accept**, **Maybe** and **Decline**. In iCloud Mail, **Decline** showed
  **In the Outbox. Your Decline response is queued. Undo is available.** with **Undo**
  and **View in Outbox**, then **Waiting to send** once the Undo Send Window ended, and
  about 16 seconds after the press **Declined. iCloud’s mail server accepted your
  response…**. In Seznam Email, **Accept** went the same way to **Accepted. The mail
  server accepted your response…** about 15 seconds after the press. Over IMAP, each
  organizer's Inbox received exactly one `METHOD:REPLY`, with the invitation's UID, the
  attendee's address and `PARTSTAT=DECLINED` or `PARTSTAT=ACCEPTED`, and with
  `In-Reply-To` naming the request's Message-ID; each responder's Sent folder
  (`Sent Messages`, `sent`) held exactly one copy. Afterwards no run message remained in
  any folder of either mailbox, **Sign Out of This Device** returned the app to Welcome,
  and the app was quit. `simulator-credentials.zsh scan` then found none of the three
  passwords or the Recovery Key in `~/Library/Logs`, the app's container, the build's
  `artifacts/macos-inbox`, the shell history, the operator's scratch files or this
  run's session transcripts, nor in the 5,840 files written to the temporary
  directories since the run began. Limitations: the operator drove the app through the
  macOS accessibility interface and synthesized mouse and keyboard input. The
  accessibility read of the first-mailbox iCloud Mail form did not list **Connect**,
  which was clicked at its position on screen; this was not investigated. **Maybe**,
  refused and unconfirmed responses, Undo, offline and relaunch, cancelled invitations
  and series revisions on a live mailbox, the controlled standards server, Add to
  Calendar and iPad were not run.
- **2026-11-28, iPad meeting invitation responses
  ([#3121](https://github.com/unwired-dev/product/issues/3121)).** Target: Expo client,
  Release build without a Mock Mail Session, ad hoc signed for the Simulator, on a new
  iPad Pro 11-inch (M5) Simulator on iOS 27.0, with the development Convex deployment.
  Build: the app source of `aeaa393d8778ffac10847f21b5a806cf5a7e1a72`. Toolchain: Xcode
  27.2 (27B52). Operator: agent, with credentials read at run time from the approved
  password manager. Each address, password and the Recovery Key went in through the
  Simulator's pasteboard as in the steps above, with the exception the limitations name.
  **Sign in with Google** showed the system prompt for `accounts.google.com`; Product
  Sign-In found the certification Product Account, and the iPad was unlocked with its
  Recovery Key. **iCloud Mail** and then, from Settings › Email Accounts › **Add
  Account…** › **Add an IMAP Mailbox** › **Other IMAP Account**, Seznam Email connected
  with the servers of the iPad connect record. Before either connected, each mailbox, as
  organizer, sent the other one meeting request over SMTP from outside the app, with one
  `text/calendar; method=REQUEST` part. Result: the invitation responses pass; credential
  entry did not follow step 1, as the limitations say. In each mailbox the request opened
  in the reader beside the list with the invitation card, **Invited, You, {address}**
  (with **· iCloud** for iCloud Mail and **· IMAP** for Seznam Email), **Not answered
  yet** and **Accept**, **Maybe** and **Decline**. The card was read every 3 to 4 seconds
  after each press. In iCloud Mail, **Maybe** showed **In the Outbox. Your Maybe response
  is queued. Undo is available.** with **Undo** and **View in Outbox**, then **Waiting to
  send** once the Undo Send Window ended, then **Sending**; the first read showing
  **Tentatively accepted. iCloud’s mail server accepted your response…** came 17 seconds
  after the press. In Seznam Email, **Decline** showed the same queued state with
  **Undo**, then **Waiting to send**; the first read showing **Declined. The mail server
  accepted your response…** came 15 seconds after the press. Over IMAP, each organizer's
  Inbox received exactly one `METHOD:REPLY`, with the invitation's UID, the attendee's
  address and `PARTSTAT=TENTATIVE` or `PARTSTAT=DECLINED`, and with `In-Reply-To` naming
  the request's Message-ID; each responder's Sent folder (`Sent Messages`, `sent`) held
  exactly one copy. Afterwards no run message remained in any folder of either mailbox,
  **Sign Out of This Device** returned the app to Welcome, and the Simulator was deleted.
  `simulator-credentials.zsh scan` then found none of the three passwords or the Recovery
  Key in `~/.agent-device`, `~/Library/Logs`, T3 Code's device directory, the shell
  history, the operator's scratch files, this checkout's `artifacts` with this run's
  DerivedData, or this run's session transcripts and temporary directory, nor in the
  3,667 other files written to the temporary directories since the run began that still
  existed, other agent sessions' directories aside. Limitations: against step 1, after
  each mailbox password was pasted, one accessibility snapshot checked that the fields
  held values while the keyboard was open; a search of `~/.agent-device` and T3 Code's
  device directory found no PNG or JPEG file created since the run began, but a text scan
  cannot show that no credential was captured in an image. The first press on the iCloud Mail form's
  **Connect** left the form on screen, and a second one connected. Right after iCloud
  Mail connected, the sidebar showed **The mail server could not be reached. Showing mail
  saved on this device.** and the Inbox **Offline**; the next read, about 10 seconds
  later, showed it cleared without any action. The first press on the sign-out
  confirmation showed no change for about 18 seconds, and a second one signed out. None
  of these was investigated. **Accept**, refused and unconfirmed responses, Undo, offline
  and relaunch, cancelled invitations and series revisions on a live mailbox, the
  controlled standards server and Add to Calendar were not run.
- **2026-11-28, iPhone meeting invitation response on the controlled standards server
  ([#3146](https://github.com/unwired-dev/product/issues/3146)).** Target: Expo client,
  Release build without a Mock Mail Session, ad hoc signed for the Simulator, on a new
  iPhone 18 Pro Simulator on iOS 27.0, with the development Convex deployment. Build: the
  app source of `17fe0cfae2134b027f14517ac24fbacf95848daa`. Toolchain: Xcode 27.2 (27B52).
  Server: the [controlled standards server](#controlled-standards-server) image (Dovecot
  2.3.19.1 and Postfix 3.7.11) on Docker Engine 29.9.3, with its ports published on the
  Mac's loopback address only and a certificate for `mail.localhost` from a certificate
  authority made for the run, which only this Simulator trusted
  (`simctl keychain add-root-cert`). Operator: agent. The Product Sign-In address and
  password and the Recovery Key were read at run time from the approved password manager
  and went in through the Simulator's pasteboard as in the steps above, with the exception
  the limitations name; the synthetic mailboxes' password is the image's own. **Sign in with Google** showed the system prompt for
  `accounts.google.com`; Product Sign-In found the certification Product Account, and the
  iPhone was unlocked with its Recovery Key. **Other IMAP Account** connected
  `alex@example.test` with the servers entered by hand: IMAP `mail.localhost` on the port
  published for 993 (TLS), and SMTP `mail.localhost` on the port published for 465 with
  **SSL/TLS**. Before it connected, `sam@example.test`, as organizer, sent it one meeting
  request over SMTP from outside the app, whose body was one `text/calendar;
  method=REQUEST` part. Result: pass. The request opened in the reader with the
  invitation card, **Invited, You, {address} · IMAP**, **Not answered yet** and
  **Accept**, **Maybe** and **Decline**. After **Accept**, the server received the
  submission 10 seconds later, at the end of the Undo Send Window, and the card's next
  recorded read, 29 seconds after the press, showed **Accepted. The mail server accepted
  your response…**. Over IMAP, the organizer's Inbox held exactly one message, a
  `METHOD:REPLY` with the invitation's UID, the attendee's address and
  `PARTSTAT=ACCEPTED`, whose `In-Reply-To` named the request's Message-ID; the
  responder's `Sent` folder held exactly one copy with the same Message-ID, and the app's
  Sent folder listed it. The server logs showed every IMAP login on 993 over TLS, two
  authenticated app sessions on SMTP 465, one when the mailbox connected and one that
  submitted the reply, and no connection to 143. Afterwards **Sign Out of This Device**
  returned the app to Welcome, the Simulator was deleted, and the container, its image and
  the run's certificate authority and keys were removed. `simulator-credentials.zsh scan`
  then found neither the password nor the Recovery Key in `~/.agent-device`,
  `~/Library/Logs`, T3 Code's device directory, the shell history, this checkout's
  `artifacts` with this run's DerivedData, the operator's scratch files or this run's
  session transcripts. A plain text search, which does not read compressed result bundle
  data, found neither in the 6,194 files written to the temporary directories since the
  run began. Limitations: against steps 1 and 4, after the Product Sign-In address was
  pasted, accessibility snapshots ran while the keyboard was open, and one recorded the
  address on Google's password page; no screenshot was taken while a credential was on
  screen. The form accepts only host names with a dot, so the server was entered as
  `mail.localhost`, which resolves to the loopback address, not `localhost`. The published
  SMTP port is not 465, so SMTP security defaulted to **STARTTLS**, and **SSL/TLS** was
  chosen by hand. The queued, **Waiting to send** and **Sending**
  states were not recorded. This is not provider certification. **Maybe**, **Decline**,
  refused and unconfirmed responses, Undo, offline and relaunch, cancelled invitations and
  series revisions, Add to Calendar, Mac and iPad were not run on this server.

Registration Mock Mail Sessions connect any IMAP login to a synthetic server that marks
only its Sent folder, which the
[Mac](native-journeys.md#mac-imap-spam-and-trash-folder-journey) and
[iPhone and iPad](native-journeys.md#iphone-and-ipad-imap-spam-and-trash-folder-journey)
Spam and Trash folder journeys use; it is not provider qualification, and neither is the shared controlled-provider fixture.
