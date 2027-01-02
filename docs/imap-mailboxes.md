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

In the Swift iPhone and iPad client, **iCloud Mail** and **Other IMAP Account** open the
form in a sheet, and **Sign In** connects. **Username** under **Outgoing (SMTP)** stays
**Same as incoming** until the person chooses **Other…**, which adds the SMTP user name
and password. A mailbox that is already connected is refused before any server is
contacted, and its saved password stays as it was. When the server refuses the saved
password, at a start or while the mailbox synchronizes, **Email Accounts** says so on the
mailbox's row, also in the Swift Mac client, and **Enter the Password…** opens a form for the
new one. The row does the
same while the Outbox holds a message that the SMTP server refused for its password. A
message refused before its mailbox got the new password does not count, until the app
starts again.
The form shows the address but cannot change it or the servers, which its notes name. It
closes when the mailbox is removed or replaced, and the password is refused before any server
is contacted if the saved servers are no longer those. The form also has a field for
the SMTP password; left empty, it is the same as the incoming password. iCloud Mail and
Fastmail use one app-specific password for both of their servers, so a mailbox on those has
that field only if it was added with a separate SMTP password. Both servers must accept
before anything is saved, and a refusal keeps the mailbox and its saved mail. A mailbox
saved before SMTP shows the status without the action, because this client cannot add the
missing SMTP server to it.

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
  dropped, except that the Swift apps keep the To and Cc of Inbox mail apart as `addressees` for
  [Mail Rules](architecture/product/organization.md#mail-rules), but not in downloaded history or queued changes, also when that folder is the server's `\All` folder. A move out of it drops
  them too, also from the message's row in Sent's downloaded history, which is saved
  with an empty list with the move and goes with that folder's next expunge check. The
  Swift client also keeps a moved message without its recipients until the folder it went
  to is read again or is gone. Which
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
  never taken for it. The Swift clients leave out the same connections without a notice yet
  ([#4570](https://github.com/unwired-dev/product/issues/4570)). The connection can instead store chosen Spam and Trash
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
lists the connection's selectable folders under it, whether or not the server can move
messages; choosing one shows that folder, and each Mac window chooses its folder
independently. The Swift sidebars on the Mac, iPhone and iPad leave out a folder that Favorites already lists,
such as the Trash, Junk, Sent or Archive folder its role resolves to, as the approved
frames show; the React Native sidebar lists every selectable folder. An IMAP folder
shows no unread count; the Inbox counts its saved mail ([#4402](https://github.com/unwired-dev/product/issues/4402)). A folder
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
- The React Native app saves no Message-ID with a listed message, nor did Swift builds
  before [#4524](https://github.com/unwired-dev/product/issues/4524). The Swift client
  reads the envelopes of the rows without one again: those of each saved segment, and then
  the folder's cached rows that history lacks
  ([#4693](https://github.com/unwired-dev/product/issues/4693)). It keeps only the
  Message-IDs. These reads take turns with the history reads above, so frequent Inbox
  synchronizations, after which every folder is checked again, do not hold them up. After
  each failure in a row, twice as many history reads come first. Each bounded read has its
  own commit, so an interruption repeats one read. A message that the server says has none
  is saved as `nameless`, and a segment with nothing left to ask as `identified`. A row
  that the server does not answer for, as when its message left the folder, is saved with
  `nameless` false, and each later launch asks for it alone, so that no other message is
  read again with it. A changed UIDVALIDITY discards the folder's history as above. The
  React Native app drops the marks and the Message-IDs when it saves, and the next upgrade
  reads them again.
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
  UIDVALIDITY is skipped until the next Inbox synchronization. The device first lists the
  folders again, without opening the Inbox, so a removed folder's mail leaves at once.
  It does so for at most ten folders between two Inbox synchronizations.

At the end of a cached IMAP folder, including Inbox, each page request reveals
up to 50 more downloaded messages without contacting the server. On iPhone and
iPad, a single scroll can request another page when scrolling stops. In a Unified
Mailbox, each contributing IMAP folder supplies its own page. Reaching the end of search
results leaves the ordinary list unchanged ([#4183](https://github.com/unwired-dev/product/issues/4183)).

`showOlder(folder, count)` defaults to that page size. It lists the newest
remaining messages, skipping pending moves. Each new segment records its
latest receipt time in the encrypted checkpoint. The store reads older
segments without that timestamp first, then stops once the remaining segments
cannot change the page. A failed read leaves the existing list in place for a
retry.

When another window changes a flag or moves a message, the next cache refresh
reads the replacement segment from this device. Messages already shown stay
on the page with their updated flags. A message that left the folder drops out.
If a second change removes the replacement during the read, the store checks
the latest cache revision and retries once. Rows that remain unavailable stay
out of the list until a later page request can read them
([#4311](https://github.com/unwired-dev/product/issues/4311)).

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

Opening a message downloads its source (up to 40 MiB). After checking
UIDVALIDITY, UID and advertised size, the vault reads the whole-message section
in ranges of at most 1 MiB. It checks each response UID, section and offset
and reads until a range comes back short. The advertised size is a minimum,
because Seznam Email reports 2 bytes too few for each multipart section nested
in another ([#4902](https://github.com/unwired-dev/product/issues/4902)). A source
shorter than advertised or over 40 MiB never reaches MIME parsing. Inconsistent
ranges leave the read unavailable without invalidating the folder.

SwiftMail limits each FETCH group separately. The parser refuses declarations
above 1 MiB before buffering them. The ranged fetch rejects duplicate literals
in a matching group. Two separate matching groups can each buffer a range
before SwiftMail rejects the command. Neither range enters the assembled
message in that case.

The reader retains the parsed readable body and admitted inline images in the Bounded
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
  UIDVALIDITY and saves the attachment only if its position, type and size are
  unchanged and its bytes decode to that size. A UID's message never changes, so the
  name may differ: a body saved by an earlier version can list a name that version
  read wrongly. Attachments over 25 MiB are listed as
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

A preflight also refuses, as too large, more replies or header literals than the
[engine's receive bounds](#engine-and-dependencies) allow.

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
  After UID EXPUNGE the worker checks that the source UID is gone before recording
  a move. If the source remains marked for deletion, the saved copy stays pending.
  If removal fails for a copy saved before the queue recorded its Profile, the
  maintained client keeps the receipt on the original change. **Discard Change**
  rechecks the source and releases later changes only when no deletion is outstanding.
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
or older matches were left out; a folder the server no longer selects is skipped. In the Swift
client **More from Mail Servers** then searches the folders left out and lists the older matches
([#4574](https://github.com/unwired-dev/product/issues/4574)), so only a skipped folder shows the note. The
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
- SwiftMail itself refuses some addresses before they reach the server: a name of more
  than 64 characters before the `@`, and a domain whose last part is Punycode, such as
  `.xn--p1ai`, although that one is valid
  ([#4937](https://github.com/unwired-dev/product/issues/4937)). The Swift apps check
  this on Send. The Draft stays open, each such recipient is marked as invalid, and the
  composer says to use a plain address. When it is the mailbox's own address, it asks
  for another mailbox instead. A message that an earlier version left waiting ends as
  not sent with the same words, which do not name the mail server, and can be edited,
  tried again or deleted.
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
resolve` in `native/private-inbox`, and commit both files. Update the
[shared package list](../scripts/private-inbox-pins.test.mjs) only when a
reviewed package location or requirement type changes. `bun run test:tooling`
checks the resolved revisions against the manifest. The synthetic metadata check compiles
the sources without Swift packages and gets an engine stub instead.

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
preflight) receives at most one FETCH reply per message it names and 100 more, because
a server may add the flags of any message that another client changes. A UID-range read
receives at most 200 in all. A read by UID and a read of the newest messages keep one
reply for each message they asked for, and an envelope read drops every reply that
holds only flags or a size, so a history page never holds a message it did not request
([#4691](https://github.com/unwired-dev/product/issues/4691)). When two messages had one
sequence number during a read of header fields, the fields may belong to either: the
envelope read then repeats without them, and the preflight leaves its messages on
demand. No read receives a
streamed section except the envelope read's References, Content-Type and List-Id
fields and the preflight's header fields, at most 256 KiB for each named message, counted
over the whole read. The preflight also holds each reply to 256 KiB across its sections.
SwiftMail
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

Use controlled responses for repeatable store and component checks. The
[earlier validation records](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/imap-mailboxes.md#validate)
include the unified Archive journeys on both clients.

The [Unified Mailbox integration test](../packages/mail-core/test/unified-mailboxes.test.ts)
downloads 251 Archive messages per provider. It checks the recent list and
two page requests against Gmail, Microsoft and IMAP, including tied dates,
folder roles and unchanged provider request counts. The
[mobile](../apps/mobile/test/inbox.test.tsx) and [Mac](../apps/macos/test/inbox.test.tsx)
Inbox tests exercise list-end events during search and ordinary browsing.
These checks use controlled providers and rendered components. They do not
exercise native gestures or live accounts.

From the workspace root:

```sh
mise exec -- bun run --cwd packages/mail-core vitest run test/imap.test.ts test/imap-organize.test.ts test/imap-send.test.ts test/imap-registration.test.ts test/imap-remote-content.test.ts test/imap-attachments.test.ts test/imap-prefetch.test.ts test/imap-history.test.ts test/imap-search-history.test.ts
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer mise exec -- zsh native/private-inbox/integration/test.zsh ios
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer mise exec -- zsh native/private-inbox/integration/history.zsh
```

From `native/private-inbox`:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter swiftMailRefusesAPlaintextServer
```

The [history](../packages/mail-core/test/imap-history.test.ts) and
[saved search](../packages/mail-core/test/imap-search-history.test.ts) suites
cover interrupted downloads, expunges, changing UIDVALIDITY, lost access and
isolation between connections. The Mac history runner repeats them with signed
encrypted storage and controlled responses alongside Gmail and Microsoft.
See [storage validation](private-inbox-storage.md#verification) for signing.

The [provider fixture](../packages/mail-core/src/testing/imap-mailbox.ts)
exercises the shared store without a wire server. Check role mapping, Undo,
unknown moves, COPY recovery and Sent filing in the organizing and send suites.
The native tests separately exercise password custody, session lifetimes,
credential isolation and transport refusal. Live password repair remains a
[release check](https://github.com/unwired-dev/product/issues/855).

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
reply to its bounded window, dropping unsolicited FETCH replies, refusal of a flood of
them and of header literals beyond a message's budget, and IDLE over a session waking on
a change, timing out, and ending when its session closes. A
TLS SMTP fixture beside it, with the same certificate, checks real SwiftMail submission
over implicit TLS and STARTTLS, leaving a server without STARTTLS or with an untrusted
certificate before any password, a refused password, a temporary refusal, a refused
recipient without partial delivery, a permanent refusal after the message, and
interruptions at MAIL FROM, RCPT TO, DATA, during content, and after the message's end. Content-phase interruptions remain unknown;
earlier interruptions remain safe to retry. The IMAP fixture checks
a session's Message-ID search of the Sent folder and a single APPEND that the search
then finds. XCTest can relaunch the tests against the same fixture, so each launch names
itself in its password and the fixture keeps copies, Sent messages and namespace changes
per launch. The hosted IMAP tests wait at least 60 seconds for each reply, because a busy
hosted Mac can pause for longer than SwiftMail's 5-second default; the app keeps that
default. Its certificate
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

The [complete certification run records](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/imap-mailboxes.md#certification-runs-through-the-app)
retain each build, server, operator, result, credential check and limitation.
Use [Certification status](#certification-status) to distinguish accepted gaps
from checks still required for release.

Registration Mock Mail Sessions connect any IMAP login to a synthetic server that marks
only its Sent folder, which the
[Mac](native-journeys.md#mac-imap-spam-and-trash-folder-journey) and
[iPhone and iPad](native-journeys.md#iphone-and-ipad-imap-spam-and-trash-folder-journey)
Spam and Trash folder journeys use; it is not provider qualification, and neither is the shared controlled-provider fixture.
