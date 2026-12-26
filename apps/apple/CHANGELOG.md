# @private-email/apple

## 0.3.0

### Minor Changes

- 9f70616: iPhone and iPad offer each unsaved message the previous run kept (#2379, part of #1989).

  - Once the Drafts open after a relaunch, and while no composer is open, the app asks **Recover unsaved message?** in a system alert for each composer recovery record the previous run left in the shown Mail Profile. **Restore** opens the composer on the recovered version, which Close then asks to save; **Discard** removes the record unless a composer has the Draft open, and keeps the stored Draft as it was. Records this run writes are never offered.

- 9054e1a: iPhone and iPad disable Send while the Draft cannot be sent as it is, and say why before Send is pressed (#2396, part of #2092).

  - **Add a recipient to send.** shows under To, or on one line above a docked iPad reply's From and Send; text that is not an address says it is not a complete address once its field is left. VoiceOver reads the reason with Send.
  - A sending mailbox that needs sign-in again shows the Authorization Needed banner under From, with **Sign In…**; the Sent folder, file and other sender problems show among the composer's notices.

- 0f25336: Each Trusted Device reports its kind and when it was last active in an end-to-end encrypted
  Trusted Device Record (ADR 0079). The Trusted Devices list in the registration snapshot includes
  the device in hand, marked `current`, and gives each device its reported `kind` and `activeAt`.
  On iPhone and iPad, Account & Devices lists every Trusted Device with its kind's symbol, its name
  and "This iPhone" or "This iPad" with Current Device, "Last active …" with the exact time, or
  "Added …" with a neutral symbol until the device reports. VoiceOver reads each row as one element
  with Remove as its action. The Mac still lists only the devices it can remove (#2607).
- 746507f: On the Mac, typing `/` first in a body block opens the Slash Command Menu with its Basic Blocks, each ending with its Markdown marker. Typing filters the rows, Up and Down move the highlight, Return, Tab or a click sets the caret's block as one edit that one Undo reverts, and Escape, a caret move or leaving the body closes the menu.
- 6149408: On the Mac, the Slash Command Menu lists Attach File… and Insert Image… under Insert after the Basic Blocks, then, with Mail Assistance on, the Writing tools that apply in the format bar's groups. Typing filters them, and choosing one removes the typed command as one Undo step and runs it as the format bar does. The Draft editor page shows the same menu (#2791).
- ed3e5d8: On iPhone and iPad, Message Zoom… in the reader's More menu zooms the open formatted message alone until it closes, and Use … for All Messages keeps the level as Settings › Reading's Message Zoom (#2806).
- 82e8d34: On iPhone and iPad, the reader's sender menu offers Block Domain… under Block Sender…: its sheet blocks the sender's exact domain, with its subdomains or alone, and can exempt the person's contacts there. Settings › Blocked Senders lists each Mail Profile's Domains before its Addresses, shows an `xn--` domain with the characters it displays, and unblocks a domain by swipe or Edit. Mail core adds `offeredDomain`, `parentDomain`, `addressesAtDomain` and `shownDomain`.
- 4032e6a: On the Mac, the reader's sender menu offers Block Domain… under Block Sender…: its sheet blocks the sender's exact domain for the Mail Profile, with its subdomains or alone, and can exempt the person's contacts there. Settings › Blocked Senders lists each Mail Profile's Domains before its Addresses, shows an `xn--` domain with the characters it displays, and − unblocks the selected domain.
- 70e2779: Settings › Reading on iPhone, iPad and Mac offers **Mark as Read** for each Mail Profile: **Immediately** (the default), **After 2 seconds** or **Manually**. The reader marks Gmail, Microsoft and IMAP mail read on opening as the Profile chose, and the choice syncs to the Profile's other devices (#2829).
- 3c710f3: On the Mac, the body's @ also works in written text, where choosing a person replaces only the query with their given name, else display name, else address, and it lists people already in To, Cc or Bcc with their role, keeping that role and never adding them twice. `@private-email/mail-core` adds `bodySuggestionSections` and `recipientRole`, and `addBodyRecipient` takes the `name` it inserts in written text (#2976).
- 67a8f0a: The Mac reminder menu offers Choose Date and Time… (#2980, part of #658). It opens a popover with AppKit's calendar and time field, starting at the Draft's reminder or tomorrow at 9:00; a time that has passed dims Set Reminder, and Set Reminder stores the chosen time with the Mac's time zone.
- 432b580: On iPhone and iPad, the body's @ also works in written text, where choosing a person replaces only the query with their given name, else display name, else address, and it lists people already in To, Cc or Bcc with their role at the row's trailing edge, keeping that role and never adding them twice. On the Mac, iPhone and iPad, people already on the Draft always follow the other recent people, once each, under their newest name from their mail, else the Draft's, and match either name. `@private-email/mail-core` drops `bodyRecipientSuggestions`, which `bodySuggestionSections` replaced (#3108).
- 9afe5a5: iPhone and iPad Settings' Email Accounts add a mailbox from **Add Account…**, which opens **Add a Mailbox** as the approved frames draw it (#3185).

  - iPhone pushes the Add a Mailbox page: Gmail, iCloud Mail, Microsoft 365 and Outlook when configured, and Other IMAP Account, each acting at once.
  - iPad presents a centred sheet whose chosen row, Gmail at first, **Continue** connects; iCloud Mail and Other IMAP Account open the IMAP form in Email Accounts.

- 599b193: A Microsoft message's row in the message list now starts its preview with the message's Outlook categories, as the approved #1684 frames draw it: "Travel · Planning — The offsite is confirmed…", or only the names when the message has no preview, and the row's VoiceOver label names them after the subject (#3608). Mail-core adds `messageRowPreview` for that line, and `messageRowLabel` reads a message's `labels`. Other rows keep their preview.
- 5b3ddf1: Favorites list **Pins** after All Inboxes on the Mac, iPad and iPhone: it lists the saved mail of the window's pinned Threads from every mailbox, and Edit Favorites shows, hides and moves it like the other rows (#3611).
- 6e2dd7c: iPhone and iPad Settings › Accounts lists each Mail Profile's Mailbox Connections in their order (#3864, part of #2821). **Edit** lets a connection be dragged within its Profile, **Use Standard Order** returns every Profile to the order its connections were added, and a change that cannot be saved keeps the last order and offers **Try Again**.

  `@private-email/mail-core/settings-destinations` exports the Settings destinations and sidebar groups both clients show.

### Patch Changes

- 9d395a4: Preview Inbox builds read a fixed clock from the `-UnwiredNow` launch argument, so the visual report captures the same times and dividers on every run (#1061).
- 8101627: SwiftMail moves to release 1.18.0. An IMAP search whose server completes without
  reporting its matches now fails and can be retried, instead of reading as no
  matches. Closing an IMAP session no longer waits for a command still in flight:
  the command is cancelled and its connection closes. A server that refuses the
  listing of another user's or a shared namespace no longer fails the folder list;
  the mail cached under that namespace stays, for now even after its folders are
  removed, while only listed folders appear and serve as Sent or Drafts. When the wait for new mail ends,
  events the server sends before it acknowledges the end still reach the wait.
- 282b41c: Cancelling an IMAP attachment download, or closing a message's last reader while
  one downloads, now ends the mail server's transfer of the message source instead
  of letting it finish in the background, so a new download can start sooner.
- 63d5dcc: IMAP reads of message lists, flags and header fields now stop as soon as a mail
  server sends more replies than the messages they asked for, or header fields
  larger than their budget, instead of keeping everything the server sends.
- ebb70f1: On the Mac, closing a New Message window that Expand opened asks **Save this Draft?**. **Save Draft** reopens the Draft in the overlay of the Inbox window it came from and brings that window forward. If that window has closed, another Inbox window of the same Mail Profile is used, or a new one opens. When that overlay already holds another Draft, the app first asks **Save Other Draft and Return**. **Discard Draft** deletes the Draft and brings the Inbox window forward, and **Cancel** keeps the window open (#1671).
- 8d5bdaa: The Mac Link Editor popover now backs its fields, hint and buttons with a nearly
  opaque panel surface over the glass, so its hint stays readable where the
  popover overlaps a dark window behind the app.
- f6bdbd4: When Gmail has expired a mailbox's history, the next synchronization asks Gmail again for each online search result and Show Latest message the app holds, and drops those Gmail deleted meanwhile: a search no longer lists a deleted message, and an older invitation stops offering **Show Latest** for a deleted newer revision. Results Gmail still has, and their open reader, stay (#1859).
- d5b1d4c: iPad Command Palette: the esc key cap that closes it takes a 44pt touch target at every text size, so it passes the hit-area audit (#1873).
- f85260d: Composer: the header title, which offers **Open Command Palette** to VoiceOver, is a 44pt accessibility element, so it passes the hit-area audit on iPad (#1873).
- 37fb753: When the Mac composer cannot read the Draft's Mail Profile's templates and has none read before, the Templates menu says **Templates unavailable** with **Try Again**, which reads them again, instead of showing the Profile as having no templates (#2048).
- 9eb341e: iPhone Mailboxes shows a Mailbox Connection's problem as a warning triangle beside its
  header, which VoiceOver reads with the header, and the connection's Inbox row keeps its unread
  count. While the connection needs sign-in again, a banner above its folders says so and offers
  Sign In…, or Enter the Password… for an IMAP account (#2099).
- ce04f2c: Message dates follow the device's time zone instead of UTC. The reader's header on Mac and iPad
  says `Today, 8:12`, `Yesterday, 8:12`, `Sun 11 Oct, 21:14`, or the date with its year, in the
  interface language's conventions; iPhone's compact header names the day as its list row does.
  VoiceOver reads the full date and time. Message rows, the list's day dividers and Only Mail from
  Today use the same day, which changes at local midnight and with the device's time zone. The
  native language settings now report `timeZone`, and `messageDateSections` and `filterMessages`
  take it. A response still quotes a full UTC date for a message without a Date header (#2102).
- 21f5b6a: On iPhone the message body fills the composer, with attachments at its bottom, and Subject, To and Cc follow it below the fold (#2119). Send while it waits for a recipient scrolls to the fields and focuses To, or the field whose text it refuses, with its reason.
- 22026ed: In a compact iPad window the reader shows the Command input in its navigation bar, beside Back
  with the mailbox's unread count, and the composer sheet ends its From row with the input as the
  command symbol alone (#2133).
  Composer navigation counts the leaves it allowed, so a command waiting on a closing composer can
  tell when another destination was chosen.
- 2e994bd: The iPhone and iPad Remind Me to Send choices name the time zone in full on device, as in "Times in
  Central European Standard Time (Prague)", instead of only "Central": Hermes on Apple splits
  `formatToParts` at each space, so the line now takes the name from the formatted date. The iPad
  popover takes its frame's width, so the line stays on one line (#2147).
- 6a38208: iPad at the accessibility text sizes: Mailboxes hides in Portrait and Landscape, so the list and the reader keep their words whole, and **Show Sidebar** shows Mailboxes in the list's place beside the reader. Choosing a Mailbox shows its list again (#2193).
- e662cb5: On the Mac, a search that matches nothing shows the **No Results** empty state, naming the scope and the query, and the subtitle reads "No results · Travel" for the searched folder or mailbox, or "No results · All Mailboxes" for several; while the mail servers are searched, skeleton rows hold their answer's place and the subtitle names the mailboxes searched, as in "Searching All Mailboxes…" (#2346, part of #2090). A Unified Mailbox now reports `unlisted` while a mailbox is opening or a folder has listed nothing yet because its first listing is still to arrive or failed. `inboxUnlisted` says whether a mailbox has listed its Inbox yet.
- 9b3b88c: With no message selected, the Mac and iPad reader shows only **No Thread Selected** (#2349).
- d974c57: On the Mac, a Gmail, Microsoft or IMAP server search result's row menu and accessibility actions offer
  **Pin** or **Unpin**. The reader and the Command Palette also offer it for a Gmail or Microsoft result no
  saved view lists, whose other organizing actions still wait until it is listed (#2351).
- 0f3fba1: **More from Mail Servers** no longer drops another mailbox's failed search. A
  mailbox whose first page failed keeps its reason and **Try Again** until it is
  searched again, so the online results no longer read as **No Results** when that
  mailbox was never searched.
- fd50bbb: Searching a Unified Mailbox such as Sent now settles on its results on the Mac, iPad and
  iPhone. Before, the list was rebuilt on every render, so the search asked again which results
  had saved bodies and never stopped re-rendering (#2355).
- 43405df: On iPad, search shows the first saved result directly under **Top Results**. The other results keep their date sections beneath it (#2372).

  On iPhone and iPad, a row that Undo restores no longer appears at full height for a moment before its motion starts.

- e015cfb: A composer whose Draft update the store declines, as when its sender moved into another Mail Profile, no longer counts that version as saved: Save keeps the composer open and its recovery record stays. On the Mac, an idle Inbox window offers a recovery record once a mailbox moves into its Profile (#2373, part of #1989).
- e74502a: Composer recovery waits for a pending New Message and tries a refused record removal again (#2381, part of #1989).

  - iPhone and iPad no longer ask **Recover unsaved message?** while a new Draft is being created, so **Restore** cannot open a composer that the new message then replaces. The record is offered once that composer closes.
  - On iPhone, iPad and Mac, an open composer keeps a recovery record it could not remove and removes it with the next write. A removal that finishes after newer edits were journaled leaves their record in place.

- 92f1de1: The iPhone composer uses the iOS text styles: Compose Fields are 44pt rows of Body 17/22 under a 1pt rule, recipient tokens show their name in Body, the From pop-up is a 34pt capsule of Subheadline, Attachment Chips space their parts 10pt apart, and the On device marker is Caption 1 Emphasized (#2384, part of #2088).
- ec16f71: Connecting an Outlook.com mailbox no longer stops at **Mailbox access was interrupted** after consent: the app accepts the authorization callback Microsoft returns with a trailing slash (#2389).
- 6d7c277: The iPhone and iPad reader show a body that is still loading and one that cannot be shown as their frames draw them: on iPad **Downloading from Gmail…** above still placeholder lines, on iPhone a centred **Loading message…**, and on both a **Couldn’t load this message** banner with the reason and **Try Again** (#2395, part of #2091).
- ae9692a: IMAP mailboxes find a message's Sent copy by its Message-ID instead of a Content-Type search, so Seznam Email, whose server drops the connection on that search, files Sent copies and **Check Again** can confirm a message whose delivery was unknown (#2402).
- 2e70718: iPhone reader: in a Gmail mailbox the bottom toolbar sits 8pt lower, where the approved frames place it. The closed New Label… sheet had lifted it (#2409, #3188).
- 2c8dd33: On iPad a docked reply stops growing at 720pt, so in Portrait it is 442×720 across the reader as the Portrait Compose Inline frame draws it; Landscape keeps two thirds of the window.
- ec47cb4: On iPad, rotating to Landscape and back returns Portrait to its default and hides Mailboxes again, keeping the list at the window's edge beside the reader; before, a rotation could leave Mailboxes shown, narrowing the list (#2414, part of #2095).
- e6be4e9: iPhone Mock Mail Session builds offer the German test catalog as **Deutsch**, as Mac ones do; shipped builds never carry it. A recipient field's placeholder that does not fit beside Cc/Bcc now ends with an ellipsis instead of clipping (#2415, part of #2096).
- 98f27cb: iPhone says a Trusted Device removal in two sentences: “{name} loses access to your Unwired account and sync, and you save a new Recovery Key. Mail it already holds can’t be erased remotely.” iPad and Mac keep the full explanation (#2416, part of #2100).
- 592c536: The iPhone Command Palette hint at the top of the Inbox list is drawn as the approved frames show: a quiet card with a 10pt radius and no shadow, and a 44pt round Dismiss. VoiceOver reads its title and detail as one element, then Dismiss (#2418, part of #2100).
- e1948d0: On iPhone and iPad, Settings › Blocked Senders that this device couldn’t read says **Couldn’t Load Blocked Senders** in the middle of the page, as the approved frames draw it, and **Try Again** reads them again; before, the page asked to leave it and open it again (#2420, part of #2100).
- d6a124c: On Mac the Outbox is a sidebar row after Sent while the window's Mail Profile has a message in it, instead of rows at the top of the Inbox column. Selecting it lists the messages under the heading Outbox with a subtitle counting those waiting and those not sent; when the last one leaves, the list returns to All Inboxes. VoiceOver hears where each message stands whichever list the window shows (#2421, part of #2101).
- 31951ed: iPad All Inboxes: the subtitle under the heading shows only the unread count and sync status, as drawn, instead of repeating "All Inboxes" (#2424, part of #2096).
- cba213b: On iPhone and iPad, a search that matches nothing shows the **No Results** state: centred on iPhone with its icon tile above "No mail saved on this device matches “…”", and at the top of iPad's list naming the scope and the query. While the mail servers are searched, an activity indicator stands above "Searching All Inboxes…" on iPhone, naming the shown scope, and above the mailboxes searched on iPad, as in "Searching All Mailboxes…". No Results waits until the list has listed and the mail servers have answered completely (#2435, part of #2090).
- 5246109: On iPhone and iPad, **New Label…** after a Gmail message's labels opens **Labels**: type a name, and **Create “Acme” inside “Clients”** creates the nested label in Gmail and applies it, while a name a label already has applies that label. A name another label has in a different case offers **Use “clients/acme”** or **Edit Name** instead of creating a duplicate (#2441, part of #1683).
- 1872d39: On the Mac, **New Label…** in a Gmail message's **Labels** menu opens the **Labels** popover in place of the name alert: type a name, and **Create “Acme” inside “Clients”** creates the nested label in Gmail and applies it, a listed label applies at once, and a name another label has in a different case offers **Use “clients/acme”** or **Edit Name** in a sheet. iPhone, iPad and Mac share the naming rules through `typedLabel` in `@private-email/mail-core/gmail-actions` (#2442, part of #1683).
- 16ef069: On the Mac, an invitation in an IMAP mailbox that can send offers **Accept**, **Maybe** and **Decline**: the response waits in the Outbox for the Undo Send Window with **Undo** and **View in Outbox**, then goes through the mailbox's own mail server, and the card names that server when it accepts, refuses or doesn't confirm the response. The Outbox shows the response in its own row with its meeting, choice and status, **Undo**, **Check Again** and **Open Invitation**, and no Edit. `invitationResponding` takes an IMAP mailbox's `server` from the new `imapServer`, and `outboxCopy` words an Invitation Response's status as a response (#2446, part of #1279).
- 4698039: An open online search stops listing a message once its provider confirms it deleted (Gmail's history or its expired-history check, or an IMAP change made on this device that moves it out of its folder or finds it no longer on the server), without searching again. The other results keep their order and their next page. IMAP Inbox snapshots now carry their held search results as `found`, as Gmail's do (#2451).
- dbb1218: An IMAP mailbox's open Sent folder now shows the copy the app just filed there, without a
  pull-down to refresh: once filing succeeds, the Sent folder saved on this device is read again
  before the message leaves the Outbox (#2454).
- 3b19eb2: On iPhone and iPad, the Send menu (a long press on Send) offers **Send Now**, "No Undo": it sends through the same Outbox checks as Send but without the Undo Send Window, with no confirmation. While a file is still being added, Send Now is dimmed and says "Waiting for <file> to finish". The Outbox's `send` takes a third `delay` argument, the Undo Send Window in milliseconds, which Send Now sets to 0 (#2457, part of #1674).
- 572f624: On the Mac, the Labels popover that More › Labels › New Label… opens stays inside the reader's window at any width, and its name field no longer draws the placeholder under a typed name (#2459).
- 21d2d85: On iPhone and iPad, an invitation in an IMAP mailbox that can send offers **Accept**, **Maybe** and **Decline**: the response waits in the Outbox for the Undo Send Window with **Undo** and **View in Outbox**, then goes through the mailbox's own mail server, and the card names that server when it accepts, refuses or doesn't confirm the response. **View in Outbox** ends a search and shows the Outbox at the top of the message list. The Outbox shows the response in its own row with its meeting, choice and status, **Undo**, **Check Again** and **Open Invitation**, and no Edit (#2460, part of #1279).
- 44a7672: On Mac, iPhone and iPad, when storage refuses Undo for a waiting IMAP invitation response, the invitation card says **Couldn’t undo your response** and the Outbox row says _Couldn’t undo. Still waiting to send._, each with an amber warning triangle and **Try Again** in place of **Undo**. The notice clears once the response stops waiting (#2462).
- 0afa87f: When an IMAP mailbox's mail server refuses the password for an invitation
  response, the invitation card offers **Mailbox Settings…** below Accept, Maybe and
  Decline. It opens Settings at the mailboxes, scrolled to that mailbox's password entry
  (#2463).
- c416829: On iPhone and iPad, **Outdent** and **Indent** follow the list buttons in the Format panel and the format bar, and a hardware keyboard's Tab and Shift-Tab do the same inside a list. Lists nest three levels deep, each change is one Undo step, and sent mail nests the lists. The Semantic Message Document's list blocks gain an optional `indent` (1 or 2), `listIndentAt` and `indentList` change it, and `listNumbersOf` counts numbered items per level (#2465, part of #1679).
- 61a81c1: iPhone and iPad: Send and Send Now with files that were not added ask “Send without 2 attachments?”, naming each file and why, then remove them and send the rest.
- 17eb728: On iPhone and iPad a downloaded attachment's context menu is titled with its file name and offers **Save to Files…**, which saves a copy through the system document picker. The reader then shows a toast naming the folder and the copy's file name, with **Show** to open it in Files; cancelling says nothing, and when nothing was saved the reader says so and offers **Save to Files…** again (#2469, part of #1681). The inbox store's `saveAttachmentCopy` resolves the saved copy, `'cancelled'` or `'failed'`.
- 72aec6f: On iPad, the Filters popover opened in Portrait lines its leading edge up with the "Filtered by" control again after rotating to Landscape shows the sidebar, and centres on the control again after rotating back; before, it kept the placement it opened with (#2472).
- 005823d: On iPhone and iPad, **Settings › Notifications** offers an **App Icon Badge** pop-up with **Off** and **Unread in Inbox**. It starts **Off** and stays on this device. With **Unread in Inbox**, the app icon shows how many unread messages this device lists in the Inbox of every open mailbox, updated as mail arrives, is read or is archived, also during background synchronization, and cleared when the choice is **Off**, notifications are turned off, the last mailbox is removed or the person signs out. Asking for notification permission now includes the badge; while notifications are off, the choice stays, dimmed (#2478, part of #1723).
- de5f548: On iPhone and iPad, Settings has a **Reading** page under a new Mail group. **Message Zoom** (100% by default) zooms each received formatted message as you read it. The choice stays on this device; app text keeps following the system Text Size, and the message and your Drafts don't change (#2483, part of #1728).
- 191b6d3: Reader: VoiceOver reads the header's sender details as one element with **Copy Address** and **Block Sender…**, which in iPad's two-line header is large enough to press (#2484).
- f93b580: iPad: the Sync Status Capsule fits a list narrower than itself, as beside the sidebar in portrait, wrapping its message instead of being clipped, and its buttons keep their 44pt targets (#2484).
- 345644a: On iPhone and iPad, Settings › Reading has **Fit Wide Messages to the Screen**, on by default and kept on this device. A received formatted message wider than the reader now shrinks to the reader's width at every Message Zoom instead of scrolling sideways; turned off, it scrolls sideways as before (#2485, part of #1728).
- 21ef44a: Gmail's usage limit (a 429, or a 403 for a daily or rate limit) now pauses a Gmail Inbox's synchronization instead of retrying at once: until the time Gmail named, or after a wait that grows with each limit in a row, keeping saved mail and changes made meanwhile. The Gmail Inbox state reports the pause as `limit`, with Gmail's time and the day's count. On iPhone and iPad the Sync Status capsule says **Gmail paused** with that time, and the connection's details keep **Try Again** unavailable until it (#2488).
- 9a7cf95: iPhone, iPad and Mac composers share one composer recovery journal from mail-core (#2492).

  - mail-core adds the `recovery-journal` entry point: `createRecoveryJournal` keeps an open composer's unsaved version in its recovery record two seconds after an edit and on return to the foreground, through an Effect-managed wait that disposing the composer cancels.
  - Recording, removal retries and Mac Quit waiting for removal behave as before.

- 41140eb: Gmail's usage limit on the grant verification that activation and refresh run (a 403 for a daily or rate limit, like a 429) now keeps the saved Inbox open from its cache instead of asking to authorize Gmail again. A usage limit's automatic resume first verifies that connection again, as a push wake does, so a connection whose verification met the limit synchronizes at Gmail's time; `createInboxStore` takes that verification as its `verify` option (#2502).
- 7f14b01: A Gmail push wake now verifies only the mailbox it synchronizes with its provider. It still checks the Product Account and this Trusted Device, but no longer refreshes every other connection's grant or logs into every IMAP server within the wake's 25 seconds. After a wake that launched the app, the other mailboxes open their saved Inbox until the next activation or background refresh verifies them; in a running app they keep the access they had (#2506).
- 4f84d5a: The concluded DeBERTa categorization spike is removed: the `categorization-spike` Mock Mail Session, its page on Mac, iPhone and iPad, the `@private-email/mail-core/testing/categorization-spike` entry point and the Core ML runner are gone. The reports remain the record (#2516).
- 08f38d8: On iPhone and iPad, while the Inbox's search field has focus, one tap on **Search Mail
  Servers** now starts the server search and one tap on a result opens it, instead of the first
  tap only ending editing. Opening a message ends search editing, so the keyboard does not stay
  over the reader (#2549).
- 768201e: On iPhone and iPad, touching and holding an inline image's row in the composer offers Small (320 px), Medium (640 px), Large (1024 px) and Original, with a checkmark at the current size, then Remove Image; VoiceOver offers the sizes as actions. A size applies to every use of the image in the body as one Undo step. mail-core adds `imageWidthOf` and `withImageWidth` (#2577, part of #1735).
- abd9eec: On iPhone and iPad the Outbox is a row after Sent, in Mailboxes on iPhone and in the sidebar on iPad, while the Mail Profile has a message in it, instead of rows at the top of the Inbox column. Selecting it, or View in Outbox, ends a search and lists the messages under the heading Outbox with a subtitle counting those waiting and those not sent; when the last one leaves, the list returns to All Inboxes. VoiceOver hears where each message stands whichever list shows (#2589, part of #2101).
- f7ca447: On iPhone and iPad, toasts are Liquid Glass capsules instead of deep graphite: 48pt tall with a 24pt radius, the symbol and message in the primary text color and the action in the accent ink in Light. On iPhone a message that does not fit one line wraps to a 64pt toast. The refused Undo or Edit toast shows the frames' shorter "Couldn’t return the message to Drafts." (on iPad with the subject); VoiceOver still hears the full sentence (#2591, part of #2104).
- b2ff343: On the Mac, **Edit Favorites…** in the Favorites header's menu, or Edit Favorites in the Command Palette, lets the sidebar show or hide each Favorites row and reorder them until **Done**; All Inboxes stays shown. The Profile's choice is kept in its Inbox preferences and synchronized through Private Sync, and each Unified Mailbox can be opened from the Command Palette (#2593, part of #2106). `createInboxPreferences` adds `favorites` and `setFavorites`; `favoriteRows`, `toggleFavorite`, `moveFavorite` and `sidebarCommands` are new.
- d0be5d8: On the Mac, the Send menu (a right click on Send) offers **Send Now**, "No Undo": it sends through the same Outbox checks as Send but without the Undo Send Window, with no confirmation. While a file is still being added, Send Now is dimmed and reads "Send Now — waiting for <file>" (#2594, part of #1674).
- d7bd630: On Mac, **Outdent** and **Indent** follow the list buttons in the composer's format bar, **Format › Increase Indent** (Command-]) and **Decrease Indent** (Command-[) do the same, and Tab and Shift-Tab do it inside a list. Lists nest three levels deep and each change is one Undo step (#2597, part of #1679).
- f539826: Mac: Send and Send Now with files that were not added (failed, too large, cancelled, interrupted) no longer stay unavailable. They ask “Send without 2 attachments?” in a sheet, naming each file and why, then remove them as one edit and send the rest; **Keep Editing** leaves the Draft as it was (#2598).
- a1e183e: On Mac, **Open** on a Downloaded Attachment shows it in the Quick Look panel again; it showed nothing (#2603, part of #632).
- a1e183e: **Forward** and **Attach to New Message** download again an attachment saved before the mailbox's access was renewed, as happens on every Mac activation, and attach the received file. Forward marked it "Not added" and Attach did nothing (#2604, part of #632).
- 4f99450: On the Mac, **Settings › Notifications** offers a **Dock badge** pop-up with **Off** and **Unread in Inbox**. It starts **Off** and stays on this Mac. With **Unread in Inbox**, the Dock icon shows how many unread messages this Mac lists in the Inbox of every open mailbox, and the badge is removed when the choice is **Off**, notifications are turned off, the last mailbox is removed or the person signs out. While notifications are off, the choice stays, dimmed (#2605, part of #1723).
- 97c347a: On iPhone the composer is the system sheet over the mail it was started from. Swiping the sheet down is the same as **Close**: an unchanged Draft closes, an empty one is removed, and changed content asks **Delete Draft** or **Save Draft** first while the sheet stays open. The sheet's downward swipe belongs to the system, so the composer no longer opens the Command Palette on iPhone, as the app's other sheets do not (#2610).

  On iPhone and iPad, **Delete Draft** and **Save Draft** open over **Close** and visibly grow out of it, from a fifth of their size, as a system menu opens over its button; a tap outside them keeps editing (#2610).

  On iPhone the composer header matches the Compose frame: Send sits 16pt from the edge rather than 24pt, the title is centred, and in the sheet From sits directly under the header (#2610).

- 811634a: On iPhone and iPad, **Edit** in Mailboxes, beside Account on iPhone and the sidebar toggle on iPad, lets Favorites show or hide each row and reorder them until **Done**; All Inboxes stays shown. The rows are the Profile's synchronized Inbox preference the Mac already edits, hiding the selected Unified Mailbox selects the first row still shown, and the Command Palette opens each Unified Mailbox, leaving a reader or composer that covers the list first, and, while the iPad sidebar shows, Edit Favorites (#2611, part of #2106). Edit also shows or hides each Mailbox Connection and its folders and reorders them: connections in the Profile's shared order, where a refused order says so, and each connection's visibility and folders in synchronized Inbox preference fields of their own (`showSection`, `changeFolders` and `sections`, which is undefined until read and after a failed read; `sectionShown`, `sectionFolders`, `folderRows`, `showFolder`, `moveFolder`, and `showFavorite`, so a tap stores the opposite of what its row showed even when another write lands first and leaves every other folder in its stored place, even one this device has yet to list, and a tap that changes nothing stored, as on a connection's Inbox or on All Inboxes, which stay shown, writes nothing, so another device's newer choice stands). A hidden connection leaves All Inboxes and its search, and posts no New Mail Notifications on any device, the Mac included, as each delivery pulls the preferences from Private Sync once the notification settings are read, then checks the Profile its connection is in in the same step that hands them to the host (`arrived` takes `settle` and `eligible(profile)`), so a hide or move counts for every delivery checked after this device stores it, and none posts while that pull fails, the Profile's record does not open, or another device's write overtakes every pass (`pulled`); until the preferences are read, and while a later read fails, none posts, even one already pending. Hiding the selected connection or folder selects All Inboxes. A drag scrolls Mailboxes near its edges once the row moves, and changes nothing when another device reorders the rows meanwhile: `arrangeMailboxes` takes the order it was made `from` and writes nothing when the stored order differs, and an arrangement made during foreground verification is stored once it finishes; a Favorites or folder move onto rows whose order this device stored after showing them writes nothing either, as a `changeFavorites` or `changeFolders` change that returns undefined writes nothing. After a relaunch, All Inboxes lists no account's mail, nor Mailboxes any account, and Edit, from its button or the Command Palette, is unavailable, until the preferences are read, and All Inboxes names no hidden account, not even one waiting for or needing sign-in, nor counts one in its Sync Status Capsule, its subtitle, Filters, loading state, search progress or answer, or pull to refresh, and an account's own Inbox is named as its scope; All Inboxes takes its loading state, readiness and row motion only from the accounts it shows, none of them hidden, so a row leaving as an account is hidden leaves at once; while the preferences are read it shows it is loading, and after a failed read (`unreadable`, for each account whose read failed) it says so with Try Again, which, like pull to refresh, reads them again, a pull while they are read or unreadable then synchronizing the accounts they show; with every account hidden, even one waiting for sign-in, it names itself, not the provider, and shows No Mail and search answers once the preferences are read, without waiting for any account to list; a drag whose account another device removes ends with it; search widened from a connection's Inbox to every Inbox answers once the preferences are read, which a pull there reads again; signed out, `sections` hides none. `sidebarCommands` takes `unified` as optional, as it takes `favorites`.
- 6a9034c: iPhone and iPad: the Save your Recovery Key step offers **Copy** and **Save to Files** under the key. Copy puts the key on this device's clipboard only, where it stays for two minutes; Save to Files hands a plain-text file with the key to the system's save panel and keeps no copy. Neither confirms the key (#2616).
- 1250d61: On the Mac, a downloaded received attachment's menu offers **Save As…**, which opens the system save panel on the reader's window. The reader then shows a toast naming the saved copy and its folder, with **Show in Finder**, or, when nothing was saved, **Couldn’t save to** the chosen folder beneath its header. Cancelling says nothing, and a result is dropped once the reader left the message or storage locked (#2625, part of #1681).
- 98348fc: A Favorites or folder move, or a checkmark, made from an order that another Trusted Device has since changed and published now gives way to that change when this device synchronizes, so the other device's reorder is no longer lost. Moves made on one device before it publishes all stay (#2628).
- 884e20c: In a compact iPad window (Slide Over, a narrow Split View or a narrow window) the composer is the
  system sheet, as on iPhone: swiping it down is Close, and it offers no Command Palette. A composer
  keeps where it opened while the window changes width, with its Draft, selection and Undo history
  (#2645).
- 4ea743b: While a shown mailbox needs sign-in again, the Mac Inbox subtitle names it after the unread count, such as **12 unread · Gmail needs sign-in**, in place of the mailboxes and the update time, as iPad does (#2647).
- 9f819a0: Warnings, such as Authorization Needed and the Pin indicator, are amber in Light (`#9A5B00`) so they no longer look like the cinnabar On device seal. In Dark the unread dot is lighter (`#7A7E88`) and reaches 4.10:1 on the message list. iPad text uses whole-point sizes in place of the 1.15× fractions, and the shared tokens gain 24pt and 40pt spacing steps and lose the unused sheet and duplicate inset-group radii (#2650).

  The On device marker shows the `cpu` symbol in place of the lock, so it no longer reads as Profile Lock or encryption.

- 677485c: On iPad and iPhone, typing `/` at the start of a body block opens the Slash Command Menu with the Basic Blocks: Text, Heading 1 to 3, Bulleted List, Numbered List, Quote and Code Block. Typing filters them; a tap, Return or Tab sets the block and removes the typed command as one Undo step. An iPad hardware keyboard moves the highlight with Up and Down Arrow and closes the menu with Escape (#2656).
- 270175e: On iPad, the reader's More menu lists Move to Spam directly after Mark as Read or Unread and before Move to…, as the approved frame draws it. On iPhone and iPad, mail in Spam offers Not Spam there instead of Move to Inbox; Trash keeps Move to Inbox (#2662).
- ce6b413: On the Mac, once a received attachment is saved to Downloads with **Save As…**, its Profile remembers Downloads on this Mac and the attachment's menu offers **Save to Downloads**, which saves a copy there directly. A name already in Downloads asks to **Keep Both**, **Replace** or **Cancel** (#2664, the last slice of #1681).
- 8c26803: On iPad and iPhone, the Slash Command Menu lists Attach File… and Insert Image… under Insert, after the Basic Blocks. Typing filters both sections. Choosing one removes the typed command and opens the same picker as the format bar, which places an inserted image at the caret when it returns (#2668).
- 6ab54a8: In a compact iPad window, the Command input in the reader's navigation bar and on the composer sheet's From row ends in the ⌘K key cap (#2670).
- 1f68c5c: A Gmail or Microsoft Inbox whose synchronization the app's return to the foreground interrupted synchronizes again once the restore ends. A newly connected Outlook.com mailbox on iPhone no longer stays on **Loading Inbox** until the app is relaunched (#2676).
- ac45565: On the Mac, Settings gains a Mail group with **Reading**: Text Size follows macOS, and **Message zoom** zooms received formatted mail in the reader from 50% to 300%, kept on this Mac only. The message and Drafts don't change, and an open message keeps its selection as the zoom changes. Remote images further down a message taller than the reader now load as they come near on the Mac too (#2678, #2680).
- 98770d0: Message zoom keeps the text at the top of the reader in place on Mac, iPhone and iPad,
  also across the reader's 20,000-point cap; iPhone and iPad zoom the open document in
  place instead of reopening it.
- 9cba349: On iPad and iPhone, the Slash Command Menu lists the Writing tools that apply after Insert, in the format bar's groups: Generate a Draft…, Suggest Reply on a reply, and the text tools while the body has text. Typing filters them, and choosing one removes the typed command and runs it as the format bar does (#2687).
- a0b02eb: On the Mac, Control-clicking an inline image's row in the composer opens an Image Size submenu: Small · 320 px, Medium · 640 px, Large · 1024 px and Original, with a checkmark at the current size, then Remove Image; VoiceOver offers the sizes as actions. A size applies to every use of the image in the body as one Undo step (#2696, part of #1735).
- aa9ba6e: Outlook.com and Microsoft 365 meeting invitations show the invitation card on Mac, iPhone and iPad, read from the message's MIME, and **Accept**, **Maybe** or **Decline** sends one reply through the owning Microsoft connection. **Check Again** finds an unconfirmed reply in Sent Items by its Message-ID, and the card names the provider Outlook.com or Microsoft 365 (#2703).
- 4b51584: An IMAP folder refresh now fails, keeping the previous folder list, when the mail
  server's session ends during the listing and the new session reports different
  namespaces. Before, one of the ways the mail library logs in again went unnoticed,
  and the listing combined folders from both sessions.
- 2ed2a21: An inline image's size menu now names the image's own size under Original: its width and height on iPhone and iPad, and its width on the Mac, read on the device with the row's thumbnail (#2729, part of #1735).
- b291d02: At the accessibility text sizes Settings rows on iPhone and iPad put their value and controls
  beneath the title, so titles such as Language keep the row's width, and pop-up choices, the
  destinations, the account name and Profile mailbox addresses wrap instead of truncating; account and Profile monogram
  letters keep the circle's size (#2730).
- 9776ab0: An IMAP mailbox whose server times out while the app checks its account again now stays
  offline with its saved mail shown, instead of saying the mail saved on this device can't be
  shown. Work that a registration restore invalidates keeps the open IMAP Inbox, which opens
  again once the restore ends, as a Gmail Inbox already does (#2731).
- 1852c56: On iPhone and iPad, a recipient field whose entry wraps beneath its recipients, as at the largest accessibility text sizes, keeps the entry one line tall, so the composer no longer stretches it to the sheet's height and its recipients and **Show Cc and Bcc** scroll into reach again (#2736).
- b402364: On Mac, Gmail's usage limit now reads as a pause instead of a connection that cannot be reached: the sidebar says **Gmail paused** with Gmail's time, or **2 accounts paused by Gmail**, in the Sync Status capsule's place, and Sync Status keeps the connection's **Try Again** unavailable beside **Available at** that time (#2738).
- a2e3173: On iPad, focusing the Recovery Key field on Add this device scrolls it and Unlock with Recovery Key above the software keyboard (#2743).
- c164dce: While Gmail's usage limit pauses a Gmail Inbox until the time Gmail named, registration verification no longer asks Gmail about that connection: activation, Refresh, every Try Again and push wakes skip it, including while its storage is locked or unreadable, and it keeps the access this process verified, so changes made meanwhile are still saved; while any Gmail mailbox is paused, full registration verification also skips push watch renewal for every connection. It verifies again at Gmail's time. `createRegistration` and `createRegistrationFlow` take the `paused` connections, which the host reads from the new `Mailboxes.paused` and Inbox store `paused`; native `forgetMailboxAccess` takes the connections whose access it keeps (#2745).
- 2c4a3ac: On the Mac, a Sync Status popover with more connections than the window has room for scrolls its connection list and keeps its title and footer in view, so every Try Again stays reachable (#2746).

  A paused connection's Try Again is the frames' 28pt capsule: filled when it can try, a grey title beside the time Gmail named while it waits.

- 3d607da: On the Mac, Sync Status names each connection in 13pt semibold, as the approved frames draw it (#2746).
- 592aac1: On the Mac, toasts are Liquid Glass capsules instead of deep graphite: 48pt tall with a 24pt radius and the glass's own shadow, the symbol and message in the primary text color and the action in the accent ink in Light. The refused Undo or Edit toast shows the frames' shorter "Couldn’t return “<subject>” to Drafts."; VoiceOver still hears the full sentence (#2751, part of #2104).
- fe92fe9: **Forward** and **Attach to New Message** keep a downloaded attachment on the device until the Draft has copied it, so a reader that closes first, as when the iPhone composer replaces it, no longer leaves the file **Not added** (#2763).
- 191b6d3: iPad: Mailboxes shown with **Show Sidebar** stay shown after the text size goes to an accessibility size and back (#2768).
- 4fda2a6: Writing tools can now say when a rewrite needs clarification. A `needs-clarification` rejection from the native model reads as a text-free `{ kind: 'clarification' }` Draft assistance state for Rewrite, Expand Text, Shorten Text, Make More Friendly and Make More Neutral, and as `failed` for every other operation. On Mac, iPhone and iPad the composer shows the approved card: "Couldn’t rewrite this. Your Draft is unchanged — edit your original to make it clearer, then try again." It offers Try Again and Close and leaves the Draft and its Undo history unchanged (#2776).
- 1f9abc9: A Gmail reader's labels open in native presenters instead of a glass panel: on iPhone, More's
  Labels and the Reply sheet's Labels open a system sheet, and New Label… opens its own sheet once
  that one closes; on iPad, the toolbar's Labels opens a system popover, where New Label… takes the
  labels' place. A tap outside closes either one, as the system does (#2781, part of #1056).
  The labels follow the #1683 frames: a Labels title over the Gmail account, grouped rows with a
  checkmark on applied labels and, on iPad, a folder button to move; New Label's Cancel and disabled
  Apply draw a visible capsule on iPhone too. In Light, the labels and New Label keep the system's glass.
- f5b82b9: In the composer on iPhone, iPad and Mac, Tab and Shift-Tab indent and outdent the selected list items whenever Indent and Outdent would, including a selection that starts in a quote and runs into a list (#2782).
- 055aa6c: iPhone Settings rows draw their symbols at 15pt, Signature's at 12.5pt, within the frames' 24pt slot, and Delete Unwired Account… is a 52pt row, its 36pt button in 8pt padding (#2783).
- 00ee1d1: The evaluation composer opens Attach on iPhone, and Writing tools on iPhone and iPad, as system menus, as the regular composer does.
  On iPhone, both composers' Attach and Writing tools menus end at the trailing edge and bottom of the composer controls, which hide while a menu is open, and list their actions top-down. The regular composer's iPhone controls now end 16pt from the trailing edge, as the frames draw them. The iPhone compose sheet shows the system grabber. On iPhone, the evaluation composer's header, From and body sit where the frames place them, and its body text uses the primary text colour. Paste Image shows two pages. iPad and Mac keep their sheet top and editor text as before.
- 7def2c1: On iPhone and iPad, a file that wasn't added names why, or says "Wasn't added", and offers Try Again, which adds the same file again without a picker. An importing file reads "Importing… 64%" with a progress bar, and while it imports the reason above the body names it and VoiceOver reads it with Send (#2795).
- c995d5d: On the Mac, Settings › Account & Devices lists every Trusted Device with its kind's symbol and
  name: the Mac in hand reads "This Mac" with Current Device and offers no Remove, a device that
  has reported reads "Last active …" with the exact time, and one that has not reads "Added …" with
  a neutral symbol. VoiceOver reads each row as one element, and the group's footer says the devices
  hold the keys for sync, as on iPhone and iPad. VoiceOver no longer reads the Mac's decorative SF
  Symbols as images of their own. The shared palette adds `labelSecondary`, the Mac's
  secondary label (#2800).
- f05195f: On iPhone and iPad, each Trusted Device in Account & Devices ends in a chevron and opens its
  detail: its name, its kind, when it was added and the exact time it was last active, or Added
  alone until it reports. The device in hand shows Current Device. Remove moves from the row into
  the detail, where it keeps its confirmation and the new Recovery Key's last four characters, and
  iPad's confirmation now says it in iPhone's two sentences. VoiceOver reads a row as one element
  that opens the detail, and each field of the detail as one element. A removal settled by Cancel leaves the list even when the list cannot be read again
  (#2802).
- ea52abb: On the Mac, Settings › Reading has **Fit wide messages to the screen**, on by default and kept on this Mac. A received formatted message wider than the reader now shrinks to the reader's width at every Message zoom instead of scrolling sideways; turned off, it scrolls sideways as before (#2803, part of #1728).
- b789ff7: On the Mac, each Trusted Device's row in **Account & Devices** ends with a chevron and opens the device's detail: its name, kind, when it was added and when it was last active. **Remove…** moved there from the row, with its new Recovery Key confirmation, and **Back** or Command-[ returns to the row (#2805).
- 6851cf1: On the Mac, the Save your Recovery Key step offers **Copy** and **Print…** under the key. Copy puts the key on this Mac's clipboard only, where the app clears it after two minutes or when it quits; Print… opens the system print panel with the key on one page. Neither confirms the key (#2807).
- f14bf7b: On the Mac, More › Message Zoom… and View › Zoom In, Zoom Out and Actual Size zoom the open message alone until it closes, and Use … for All Messages keeps the level as Message zoom. The Command Palette offers the same Zoom In, Zoom Out and Actual Size (mail-core's `zoomCommands`) while the reader shows formatted mail. Show Inbox moves to Shift-Command-0 (#2808).
- 5f1fa3a: On iPhone and iPad, **Settings › Notifications** lists each Mail Profile with a **Badge and sound** switch. A Profile switched off adds nothing to the App Icon Badge, and its New Mail Notifications play no sound. Every switch starts on and stays on this device; while notifications are off, the group is hidden and the choices are kept (#2809, part of #1723).
- 1ff7a94: On the Mac, **Settings › Notifications** groups **Dock badge** and a new **New mail sound** pop-up under **On this Mac**, and lists each Mail Profile's **Badge and sound** switch. New mail sound offers **Default**, the Mac's alert sounds (such as Glass) and **None**; shown New Mail Notifications play the chosen sound. A Profile switched off adds nothing to the Dock badge and its notifications play no sound. The choices stay on this Mac; while notifications are off they stay, dimmed (#2811, part of #1723).
- eaa3ffc: On iPhone and iPad, **Settings › Notifications** offers a **New Mail Sound** pop-up under **App Icon Badge** with **Default** (the system notification sound) and **None**. It starts at **Default** and stays on this device. New Mail Notifications play the chosen sound, or none; while notifications are off, the choice stays, dimmed (#2812, part of #1723).
- b14694f: The Mac reader's More menu lists **Move to Spam** first, for every connection that can move mail to
  Spam, and **Not Spam** in Spam, which moves the message back to the Inbox. The toolbar no longer shows
  a Spam button, nor **Move to Inbox** in Spam; Trash keeps it. On the Mac a move's outcome shows in the
  toast above the search bar instead of the list, and **Undo** also reverses Not Spam. The toast keeps the
  frames' 26pt before its action, and its accessibility frame is where it is drawn (#2814).
- e42849e: Native error-reporting metadata now always carries the fixed public app namespace
  `dev.unwired.mail`. A host whose bundle identifier differs, such as a Mock Mail
  Session qualification build, previously showed error reporting as unavailable
  because the shared schema rejected its namespace (#2819).
- ae1ee73: Synchronize each Draft's Send Reminder between the Product Account's Trusted Devices through Private Sync (#2830, part of #658).

  - Each reminder is a sealed `send-reminder.` record under an identifier derived from its Mail Profile's and Draft's, holding the Draft and Mail Profile identifiers, the due instant, the time zone and a random write identifier, never Draft content; a removal leaves a sealed tombstone. Native code adds `pullSendReminders` and `pushSendReminder`.
  - `createSendReminders` takes an optional `NativeSendReminderSync` and gains `synchronize`. A reminder set, changed or removed offline is published by compare-and-set once Private Sync is reachable. A removal wins over a concurrent change, and of two concurrent changes the first written wins, so devices converge on one reminder. Cancelling a reminder that has not arrived yet publishes its removal, and cancelling one Profile's reminder never touches another Profile's reminder for the same Draft.
  - The Mac and iPhone/iPad mailbox screens synchronize reminders when they open and when the app becomes active or goes to the background, so a reminder removed by Send or Discard on one device is removed on the others.

- 209dfa9: The assistance qualification build now runs a separate on-device clarification check before Rewrite, Expand Text, Shorten Text, Make More Friendly and Make More Neutral, and its corpus (version 5) adds cases that must and must not ask for clarification (#2849).
- 9f0a58e: Every build that runs the on-device model now asks it whether a text can be edited without guessing before Rewrite, Expand Text, Shorten Text, Make More Friendly and Make More Neutral, adding a median of 0.6 s to an edit. Text the model flags as contradicting itself or unreadable shows the clarification card instead of a rewrite. One German contradiction the check misses is an accepted known limitation and is edited as before (#2849).
- ea9225a: Writing tools ask the on-device model for plain prose that keeps who asks whom, so Shorten and Make More Neutral no longer wrap a long note in JSON and Make More Friendly no longer turns a request into an offer. A Draft assistance result that is a JSON object now fails like a malformed result and leaves the Draft unchanged. The assistance qualification corpus (version 6) adds a long note under Rewrite, Shorten and Make More Neutral and fails a Make More Friendly request that comes back reversed (#2854).
- 9322f52: Drafts now keep tables, with their header cells, merged cells and formatted cell
  text, through saving and reopening. The composers do not show a table yet, but
  editing a Draft's text, subject or recipients no longer removes it, and sent mail
  writes header cells as table headers.

  In mail-core, `DraftSchema.body` is a `TableDocument`; `textOf` gives the text a
  composer edits and `withText` writes an edit back without removing the tables.

- 37dd285: The Tiptap Draft editor page edits a Draft's tables: Tab and Shift-Tab move
  between cells, Tab leaves the last cell without adding a row, Return adds a line
  in a cell, Backspace after a table selects it and a second deletes it as one Undo
  step, and the caret's cell is outlined. A table the page cannot edit unchanged is
  kept as it is. The composers still give the page the Draft's text without its
  tables.

  The page's `draftEditor.document`, its `update` message's `document` and the
  `replace` command now carry a `TableDocument`.

- 6375e5f: iPad composer: at the accessibility text sizes a docked reply's From takes a row of its own beneath the header, so its address no longer breaks into a column of letters that fills the reply and hides the body and fields (#2882).
- 972916c: The Tiptap Draft editor page keeps a Draft's alignment, list levels, text colors, backgrounds,
  font families and sizes through opening, editing and saving, and shows them as the current
  composer does, with Dark colors and per-level list numbering. Typing, Return, joined blocks,
  edits of a selection, marks and block kinds keep them as the current composer does; pasted HTML
  still carries none. mail-core's new `body-display` entry
  point holds `formatStyleOf`, `isListKind`, `listNumbersOf` and `markersOf` without a schema
  library, so the page can bundle them; `semantic-document` still exports the first three (#2884).
- 1ecb7f0: On iPad, the expanded composer keeps its body, Subject and To laid out through software keyboard show and hide transitions, including ones made while the Link Editor is open. Before this fix, a keyboard reported with no height could make the composer's keyboard padding grow without limit, so the body left the screen until the composer closed (#2885).
- f946a72: On iPad, a long Text style title such as **Numbered List** truncates on a narrow format bar instead of pushing **More Files and Templates** off the bar, in a docked reply and in the Draft editor page composer (#2892).
- 8dd9f59: Open composers show a Send Reminder another device changed (#2897, part of #658).

  - `createSendReminders` gains `subscribe`, which tells a listener after each change this device stores, including a reminder a synchronization pass took from another device, and after each synchronization, so a read that failed meanwhile is made again.
  - The Mac and iPhone/iPad composers read their Draft's reminder again on each change, so a reminder another device set, changed or removed appears in, changes in or leaves an open composer's banner as soon as this device synchronizes.

- b183689: On iPhone and iPad, when the system closes a message link's confirmation without a choice, the
  link is discarded as Cancel discards it, so choosing a link again asks again (#2909).
- cf500a3: A message stays shown in the reader while a composer opens over it and after the composer
  closes: on iPhone beneath the New Message sheet, on iPad above a docked reply or beneath the New
  Message card. It no longer turns into a spinner and lays its body out again, and it keeps its
  scroll position (#2917).
- 4ed9390: On iPad, narrowing the window to compact width while the evaluation composer is open no longer
  pushes Send and the Command Palette input out of the header: the title truncates first, as in the
  regular composer (#2924).
- 76aedd1: On iPhone the composer's body matches the approved compose frames: its first line starts 12pt below From, and an empty line between two paragraphs draws as a 12pt gap (#2925).
- 63ea1f3: On Mac, pasting images or files into the Draft editor page adds them from the pasteboard, as the current composer does: images go inline, other files become Attachments.
- 01c5041: On Mac, the Draft editor page of `registration-draft-editor` builds keeps unsaved edits in a
  composer recovery record, as the current composer does, and **Restore** after a force quit
  reopens them in the page instead of the current composer (#2933).
- c181143: iPhone and iPad Settings › Signatures keeps taking keys while the account is verified in the background. A verification that started mid-word used to end the edit and store the signature typed so far (#3562, #2934). Signature saves now run in the order they were made, also across identities, and a refused save keeps text typed since.
- 1eb19dc: On iPhone and iPad, the Draft editor page of `registration-draft-editor` builds keeps unsaved
  edits in a composer recovery record, as the current composer does, and **Restore** after the app
  ends reopens them in the page instead of the current composer (#2944).
- a2d2027: On Mac, files dropped on the Draft editor page of `registration-draft-editor` builds are
  attached, as on the current composer: native code reads them from the drag pasteboard, and the
  page still never reads their data (#2950).
- b9e1782: On iPhone and iPad, the Draft editor page opens the current composer's Slash Command Menu when `/` is typed first in a body block. The menu hangs under the caret's line, the page hands it Return, Tab, the arrows and Escape, and its choice is one page edit that one Undo reverts.
- 90c6a63: On the Mac, a message with a one-click unsubscribe offer shows an Unsubscribe banner naming its mailing list, and **Unsubscribe…** in the reader's More menu. **Unsubscribe…** asks first, naming the list and the receiving address, and only **Unsubscribe** sends the request, once. The banner then says the request was sent, dated, or that it failed or got no clear answer, with **Try Again**, which sends again without asking, and **Block Sender…**. A list the Mail Profile asked to leave in the 14 days before the message arrived shows as sent. A message whose only offer is `mailto:` shows neither yet (#2967). The theme gains `fillBanner`, the banner's opaque fill.
- 33508c9: On Mac, a message whose list unsubscribes by email offers Unsubscribe… too: it emails the request from the receiving mailbox through the Outbox, shows it waiting with the Undo Send toast, then sent and dated, refused or unknown, and says when the mailbox must sign in again or receives only. The Outbox keeps the request's Mail Profile and list and records a confirmed send through `unsubscribe.record` before the request leaves it; its Outbox row offers Undo and no Edit.
- f6e54e4: On iPhone and iPad, the Send Reminder choices end with Choose Date and Time…, which shows the system's calendar and time in the same sheet or popover. It starts at the Draft's reminder or Tomorrow Morning, refuses days before today and times that have passed, and Set Reminder stores the picked instant with the device's time zone.
- 320d3e9: On iPhone and iPad, a message with a one-click unsubscribe offer shows an Unsubscribe banner naming its mailing list, and **Unsubscribe…** in the reader's More menu. **Unsubscribe…** asks first in a system alert, naming the list and the receiving address, and only **Unsubscribe** sends the request, once. The banner then says the request was sent, dated, or that it failed or got no clear answer, with **Try Again**, which sends again without asking, and **Block Sender…**. A list the Mail Profile asked to leave in the 14 days before the message arrived shows as sent. A message whose only offer is `mailto:` shows neither yet (#2985).

  The `registration-unsubscribe` Mock Mail Session lists three one-click newsletters, and mock builds answer a one-click request with the outcome its URL names.

- 2dd6518: On the Mac, a file that wasn't added keeps its copy while it can be tried again: its row names why, or says "Wasn't added", and offers Try Again, which adds the same file without a picker; while a file imports, the reason above the body names it and VoiceOver reads it as Send's help. Send's question names a received attachment that couldn't be downloaded (#2991).
- e343f79: On the Mac, a file being added to a Draft reads **Importing…**, then its percentage with a progress bar as native code reads it, also after Try Again (#2992).
- 03daf9b: On the Mac, the Slash Command Menu lists Translate to… while the body has text that fits the translation limit. Choosing it removes the typed command and opens the languages; the chosen one translates the whole authored body (#2999).
- bba3bab: Mac, iPhone and iPad offer the same Send Reminder times (#3001): This Evening at
  18:00 while it is still ahead, Tomorrow Morning at 8:00, This Weekend on Saturday
  at 9:00 from Sunday to Thursday, and Next Week on Monday at 8:00. The Mac gains
  This Weekend and Next Week and moves to 18:00 and 8:00, so Choose Date and Time…
  starts tomorrow at 8:00; iPad gains This Weekend. Mail-core's `reminderTimes`
  returns these times and replaces `mobileReminderTimes`.
  The Mac reminder menu shows each time on its title's line, right-aligned, through
  the new menu item `detail`, and wraps its note in small type; the iPhone sheet
  shows its grabber and separates its rows. The iPad popover's Cancel is primary text
  on the quiet fill.
- 7be517a: Update Expo to the 58.1.0 releases `expo install --check` expects (#3007): `expo`, `@expo/ui`, `expo-dev-client`, `expo-glass-effect`, `expo-router`, `jest-expo` and `babel-preset-expo`, carrying the `@expo/ui`, `expo-dev-launcher` and `expo-glass-effect` patches unchanged and moving the release notices' Expo licence supplements to the new versions. Expo Router 58.0.33 makes `@react-native-masked-view/masked-view` an optional peer, so the app, which does not use it, no longer links its native module.
- e97ad73: On the Mac, the Draft editor page opens the Mac composer's Slash Command Menu when `/` is typed first in a body block. The menu hangs under the `/`, whose left edge the page now reports with the caret's line, the page hands it Return, Tab, the arrows and Escape, and a chosen block is one page edit that one Undo reverts.
- a7717ba: On iPhone and iPad, the Settings rows that run one action (Enter the Password…, Remove…, Delete, Add Profile…, Duplicate Profile and Remove Profile…) are system buttons, so VoiceOver reads each as one button with its disabled state and the system draws the press feedback (#3029).
- 3966b92: On iPhone and iPad, Error Reporting's Delete My Error Reports and its deletion follow-up (Check Deletion Status, Try Again) are system buttons, so VoiceOver reads each as one button with its disabled state and the system draws the press feedback. A disabled Settings action row now dims to the 45% the frames draw (#3041).
- 932dce0: On iPhone and iPad, Settings push buttons (such as Add Gmail…, Remove and Allow Notifications) are system buttons, so VoiceOver reads each as one button with its disabled state and the system draws the press feedback. A destructive push button keeps its label without a fill, as the frames draw it. A long title wraps inside its group, and at larger text sizes push buttons side by side stack (#3045).
- 757d89c: On iPhone and iPad, a message whose list unsubscribes by email offers Unsubscribe… too: it emails the request from the receiving mailbox through the Outbox, shows it waiting with the Undo Send toast, then sent and dated, refused or unknown, and says when the mailbox must sign in again or receives only.
- d2ff3f5: On iPhone and iPad, the Labels rows that run one action (New Label…, Create “…”, a matching label and iPad's Move to a label) are system buttons, so VoiceOver reads each as one button with its disabled state and the system draws the press feedback (#3061).
- 1682cc3: On iPhone and iPad, the New Label form matches its approved frames: the Create row's height and detail ink, iPad's 1.15-scaled rows, inset separators, the accent tag icon, caret and Cancel, the iPhone header and footer type, the iPad footer's wording, and the iPhone sheet's position (#3064).
- 91a6618: The Move picker's Back, Close and Cancel on iPhone and its selectable folder rows on iPad are system buttons, so VoiceOver reads each as one button and the system draws the press feedback (#3073).

  At the largest text sizes, and after the text size changes while they are open, the Move picker's rows and the Settings action rows fit their labels, truncating a long name with an ellipsis instead of clipping it.

- 22e2d1f: On iPhone, the Reply sheet's Close, tiles and action rows are system buttons, so VoiceOver reads each as one button and the system draws the press feedback (#3074).
- febc5b0: On iPhone and iPad, the Sync Status details' Done, each connection's Try Again, Enter the Password… or Allow Access…, and a paused Gmail connection's Try Again are system buttons, so VoiceOver reads each as one button with its disabled state and the system draws the press feedback (#3075).
- 5dfed4b: On iPhone, a sheet drag that starts on a system button in the sheet, such as the Labels sheet's New Label…, no longer runs that button when the drag is released before the sheet closes (#3077).
- 157176d: On iPhone, the Settings list's account card and destination rows are system buttons, so VoiceOver reads each as one button and the system draws the press feedback. Settings rows that run one action now keep their height when the text size changes while Settings is open (#3079).
- 4b48adb: On iPhone and iPad, Settings › Privacy's Error Reporting row and, on iPhone, each Spam and Trash Folders row in Email Accounts are system buttons, so VoiceOver reads each as one button with its status or folders and the system draws the press feedback (#3080).
- 7e73380: On iPhone and iPad, a focused field in Settings stays above the software keyboard, and the IMAP form's Connect scrolls into reach while the keyboard is open (#3090).
- 20dffd7: Forward opens its Draft at once on Mac, iPhone and iPad: each original file that isn't downloaded yet shows as importing while the Draft downloads it, and one that couldn't be downloaded is Not added with Try Again. The reader no longer shows Preparing to forward… (#3119). While a file downloads, saving a Draft and its recovery writes no longer wait for it, so text typed meanwhile survives the app closing.

  The `registration-forward` Mock Mail Session lists a message whose attachment downloads after 30 seconds, to show a forward's importing file in native captures.

- faa5e93: iPhone Move sheet: the folder rows are system buttons, as the iPad popover's already are.
- b1e3e55: The Filters sheet's and popover's Apply is a system button on iPhone and iPad, so VoiceOver reads it as one button and the system draws its press feedback (#3127).
- 50eac67: On iPhone and iPad, the reader's Translate is a system button, so VoiceOver reads it as one button and the system draws the press feedback (#3129).
- f74c6ea: On iPad in landscape, the Filters popover hugs its rows and stays in place instead of growing and moving while it is open, so **Apply** takes a tap (#3132).
- 17fe0cf: On iPhone and iPad, Remind Me to Send's **Choose Date and Time…** and, on iPhone, its times are system buttons, so VoiceOver reads each as one button and the system draws the press feedback (#3135).
- 0bbef9d: An Outlook.com or Microsoft 365 invitation card whose mailbox Microsoft refused reads **{provider} needs your permission** and **Sign in to {address} again and allow sending mail. Nothing has been sent.**, as the approved M3 frame shows; Gmail keeps **needs you to sign in again** (#3136).
- f17b79b: On iPhone and iPad, the mailbox provider rows in onboarding and in Add an IMAP Mailbox are system buttons, so VoiceOver reads each as one button with its detail as the hint and the system draws the press feedback (#3139).

  At the largest text sizes, and after the text size changes while the list is open, the provider rows wrap their details instead of clipping them.

- d64afd6: On iPhone and iPad, the organizing notice's Undo, Try Again and Discard Change are system buttons, so VoiceOver reads each as one button and the system draws the press feedback (#3140).
- 178355a: On iPhone and iPad, a change that took a message out of the Inbox shows its outcome and Undo in the glass toast above the search bar, as the approved frames draw it, instead of the inline notice. The toast stays until the next outcome, and an IMAP Undo pressed while the move is still being sent runs once the server answers (#3141).
- 7c8975f: On iPad, the sidebar toggle is a system button, so VoiceOver reads it as one button and the system draws the press feedback; its symbol takes the approved frames' primary text colour (#3143).
- 2fd2e9e: On iPhone, the Authorization Needed banner's Sign In… or Enter the Password… is a system button, so VoiceOver reads it as one button and the system draws the press feedback (#3147).
- eb79014: On iPhone and iPad, the Command Palette's **Back to commands** and, where the palette is attached to the top, its **Cancel** are system buttons, so VoiceOver reads each as one button and the system draws the press feedback (#3149).
- 86cf090: On iPhone and iPad, Settings › Appearance's Light, Dark and System and List density's Comfortable and Compact are system buttons, so VoiceOver reads each as one button, the chosen one as selected, and the system draws the press feedback (#3154).
- 9661406: iPhone and iPad Block Domain: the subdomain choice rows are system buttons, and VoiceOver reads the chosen one as selected.
- 26497e9: On iPad, Remind Me to Send's times are system buttons, so VoiceOver reads each as one button, the chosen one as selected, and the system draws the press feedback (#3157).
- 4a57c01: iPhone and iPad reader: the links listed below a message body are system buttons that VoiceOver reads as links.
- f01f644: On iPhone and iPad, Other IMAP Account's SMTP **Security** is a system pop-up, as the approved frames draw it: its menu checks **SSL/TLS** or **STARTTLS**, replacing the two chips (#3162).
- 8998ab2: On iPhone and iPad, Settings › Signatures' address rows and Settings › Profiles' Profile rows are system buttons, so VoiceOver reads each as one button, the chosen one as selected and a failed signature save as the row's hint, and the system draws the press feedback (#3165).
- 58ea8c6: On iPad, the Settings sidebar's account row and destination items are system buttons, so VoiceOver reads each as one button, the shown destination as selected, and the system draws the press feedback (#3166).
- ea815f2: On iPhone and iPad, Inbox search's **Search Mail Servers**, **More from Mail Servers** and **Try Again** are system buttons, so VoiceOver reads each as one button and the system draws the press feedback (#3169).
- 70f277f: On iPhone and iPad, the Mailboxes rows are system buttons, so VoiceOver reads each as one button with its unread count or notice, the shown mailbox as selected, and the system draws the press feedback (#3172).
- 418320e: On iPhone and iPad, the end of the Inbox and search list scrolls fully clear of a floating notice such as **1 account needs attention**, at every text size, instead of staying beneath it (#3173).
- 997cc41: On iPhone and iPad, onboarding's Continue, Sign in with Apple, the other sign-in actions and Welcome's Privacy & Data link are system buttons, so VoiceOver reads each as one button and the system draws the press feedback (#3179).
- be5faed: On Mac, iPhone and iPad, a forwarded file that Gmail or Microsoft is still downloading shows its progress in the Draft: its row reads Downloading 1.9 of 3.1 MB, with a progress bar (#3181). The `registration-forward` Mock Mail Session's attachment is now 3.1 MB and reports its progress each second.
- 14ebaa9: On iPhone and iPad, the glass toast's action (**Show**, **Save to Files…**, **Undo** and **Try Again**) is a system button, so VoiceOver reads it as one button and the system draws its press feedback (#3182).
- b66d84e: On iPhone, the Command Palette swipe hint's **Dismiss** is a system button, so VoiceOver reads it as one button and the system draws the press feedback (#3190).
- 07bf99d: iPhone and iPad Filters: the checkbox rows are system buttons, and VoiceOver reads a checked one as selected.
- f46eccd: iPhone and iPad Labels: each Gmail label in the list is a system button, and VoiceOver reads an applied one as selected.
- f9f93ba: On iPad, the Command Palette's **esc** key cap is a system button, so VoiceOver reads it as one button, "Cancel", and the system draws the press feedback (#3198).
- 3a5eebc: On iPhone and iPad, the shared push button (**Retry**, **Allow Access**, **Enter the Password…**, the setup and trust-step buttons, **Choose Folders…**, Remind Me to Send's **Change** and **Remove Reminder**, and the composer's close alerts) is a system button, so VoiceOver reads it as one button and the system draws its press feedback (#3202). A downward swipe released early from a system button in the composer, such as **Change**, no longer presses it.
- 3db9ec8: iPhone and iPad Search: the scope choice between All Mailboxes and Current Mailbox is the system segmented control.
- 5776130: iPhone and iPad Command Palette: the command and choice rows are system buttons.
- d42a5f1: On iPad and iPhone, the Slash Command Menu lists Translate to… while the body has text that fits the translation limit. Choosing it removes the typed command and opens the translation panel on the whole authored body (#3217).
- e5aca89: Gmail messages labelled `SENT` keep the addresses in their To, Cc and Bcc in the device's encrypted mailbox cache, for a later automatic choice of From. Nothing is shown yet, and Sent mail saved before this change is not listed again (#3223).
- 68096df: Microsoft messages in Sent Items keep the addresses in their To, Cc and Bcc in the device's encrypted mailbox cache, as Gmail's Sent mail does, for a later automatic choice of From. Nothing is shown yet, and Sent mail saved before this change is not listed again (#3227).
- c568e4a: IMAP messages in the folder the server marks `\Sent` keep the addresses in their To, Cc and Bcc in the device's encrypted mailbox cache, as Gmail's Sent mail does, for a later automatic choice of From. Nothing is shown yet, and Sent mail saved before this change is not listed again (#3231).
- 259b6a6: The Gmail and Microsoft Inboxes answer, from the device's encrypted mailbox cache alone, which saved Sent message to an address is the latest, for a later automatic choice of From. Nothing is shown yet (#3234).
- b8b6e3f: iPhone and iPad no longer freeze for good when a sheet opens while React Native measures text. A text storage edited off the main thread no longer waits for UIKit's leftover search field observer on the main queue (#3239).
- 43c399e: IMAP Inboxes answer, from the device's encrypted mailbox cache alone, which saved Sent message to an address is the latest, as Gmail and Microsoft Inboxes do, for a later automatic choice of From. Sent mail also keeps when its sender says it was sent. Nothing is shown yet (#3245).
- b789b14: Writing tools: on Mac, iPhone and iPad, the On device marker of Shorten Text, Expand Text, Make More Friendly and Make More Neutral reads Rewrite · Shorter, Rewrite · Longer, Rewrite · Friendlier and Rewrite · More Neutral. In the iPhone and iPad composer, Show and Hide Quoted Text are Footnote Emphasized (#3258).
- 39e75bf: The Draft editor page indents and outdents list items as the current composer does: Outdent and Indent beside the list buttons, Tab and Shift-Tab in a list, and Format › Increase Indent and Decrease Indent on the Mac, each as one Undo step (#3261).
- f738688: iPhone and iPad Sync Status Capsule: the capsule and its Try Again are system buttons.
- ccffd71: After the text size grows to an accessibility size and returns, the iPhone Inbox's Command Palette hint wraps again beside its **Dismiss**, and the message rows keep their dates on iPhone and iPad (#3263).
- 69a31b3: iPhone composer: the Format panel ends 8pt above the screen's bottom edge, with its last row in full, in both composers.
- 220c0da: On the Mac the Draft editor page draws its body as the current composer's: 32pt in, in Reading Body's 22pt lines at 15pt, in the primary text colour, with no space between paragraphs beyond their lines. On every host a bullet is the body font's `•`, about 4pt across, and a list follows a paragraph 4pt below it, as the #1679 frames draw them (#3266).
- dcc9072: The composers on the Draft editor page open a Draft with its tables, and save and send the tables as edited there. Rewrites, translation, reply suggestions, links, the Slash Command Menu and placed images act on the text around the tables; while the selection is in a table, the Link control, Writing tools and the Slash Command Menu are unavailable. The page's `update` message carries `table` for such a selection, `knownAssets` takes and returns a body with tables, no image added or moved inline replaces a table, `withText` takes the replaced text range so a rewrite stays on its side of a table, and `linkAt` finds the link the Link control edits.
- 2662c7f: iPhone and iPad: the reader's and composer's text actions are system buttons.
- 72b38d1: iPhone and iPad composer: the Close question's Delete Draft and Save Draft are system buttons.
- 2d7d34a: On the Mac, the Writing tools card in the composer sits where its frames place it: at the body inset, 20 pt below the format bar, with 12 pt corners, 14 pt side and 12 pt vertical padding and no rim. Its On device marker uses Caption 1 Emphasized, as the frames draw it (#3278).
- e31c2ea: On the Mac, a running Writing tools request shows the on-device card its W4a frames draw: the tool's marker, a 16 pt activity indicator with "Rewriting on this Mac…" for the Rewrite tools, and a Cancel push button alone on its row. Cancel or Escape stops the request and closes the card with the Draft unchanged (#3280).
- 28c399f: iPhone and iPad composer: the Writing tools card matches its frames, with the frame's inset, padding, corners, marker and message type and no separator rim.
- a7b831b: iPhone and iPad composer: the Recipient Suggestions rows are system buttons.
- cdd7657: iPhone and iPad composer: the Slash Command Menu rows are system buttons.
- 3289424: On the Mac, a send of the window's Mail Profile that is refused or whose outcome
  becomes unknown shows a toast, "Message wasn’t sent" or "Sending status
  unknown", with View in Outbox.
- f99bce6: When a Draft's save or discard fails, the iPhone and iPad composer scrolls its content back to the top, so the notice with **Try Again** shows even after the person scrolled down to the recipient fields or Subject (#3295).
- 0be5b1d: Draft editor page: a reply or forward shows its quoted text behind Show Quoted Text, as in the current composers.
- fca0fbc: iPhone and iPad Block Domain sheet: at the largest text sizes, and in iPad landscape, the form scrolls and Cancel and Block stay in the sheet. At accessibility text sizes, a domain longer than 24 characters is named by the title alone and Block reads "Block".
- ea18caa: Draft editor page on iPhone and iPad: Writing tools offer Generate a Draft and every text tool, and the Slash Command Menu offers Generate a Draft…, as in the current composer.
- 7711091: iPhone and iPad composer: the recipient tokens are system buttons.
- bd64000: Update Expo to the 58.1.1 releases and `@expo/ui` 58.1.0 that `expo install --check` expects.
- 6c3a0f2: The Mac reader shows the opened Gmail or Microsoft message's whole Thread in one flat scroll, newest first, as the approved Mac Thread frames draw it: the opened message keeps its header with the Thread's message count, and every other message has a compact header above its body (#3322).
- bc129d3: The open Inbox's `findThread(id)` reads the rest of a message's Thread from Gmail (`threads/<id>`, which the native Gmail read now admits) or Microsoft (messages with its `conversationId` in every folder, at most 100) and holds those messages as search results are held, so the Thread lists them. No reader calls it yet (#3323).
- 005ce24: IMAP envelope reads now also fetch each message's References field and return its Message-ID, In-Reply-To and first References id. mail-core names a listed IMAP message's Thread from them, the first References id, else the In-Reply-To, else its own Message-ID, and `threadRows` groups IMAP mail of one connection by it, across folders. A References field larger than the header budget is skipped rather than stalling the folder. A message naming no valid RFC 5322 id, or cached before Threads were kept, stays a row of its own; Pins stay on their message (#3326).
- 67401fe: Untrusted messages can no longer stall or crash reading and Reply preparation. CSS escapes in sender styles validate in linear time on any property; sender and recipient address headers, and recipients entered in a Draft, parse in linear time when long, whitespace-heavy or missing angle brackets; the sanitized document nests no deeper than WebKit's 512-element parser depth, replacing deeper elements by a space, so the rest of the message renders instead of overflowing the call stack; and nested narrow boxes check for text once per element (#3329).
- b5d6906: An open composer, including the Draft editor page on iPhone, iPad and Mac, now stops showing its Draft as soon as another Product Account opens or signs out, and unlocking storage never brings back the earlier account's version (#3331).
- 72ff9cf: A Mac composer's Mail Assistance now follows the consent of the Mail Profile that owns the sender it shows, saved or not, also after its Draft is removed on another device or in another window, instead of falling back to the Default Profile's consent; opening another Draft follows that Draft's sender (#3332).
- 9043f3f: Sign-in, device and sync calls to the Unwired backend no longer keep cookies or cached responses,
  never follow a redirect, and fail on a reply larger than 40 MiB. Verifying a
  Gmail authorization reads its profile the same way, bounded to 1 MiB.
- 0932e3c: Recovery, enrollment and Device Revocation now refuse a Private Sync key ring with an epoch below 1, a repeated epoch, a key that is not 256 bits or a current epoch that is not the newest. A removal's ring must also move to a newer epoch than the device holds and keep the earliest epoch's key, which derives every record identifier (#3336).
- fee0b2c: Sending now refuses a sender or recipient address that holds a comma, semicolon,
  quote, angle bracket or other character that would delimit or quote another
  address, and IMAP setup and SMTP submission refuse the same addresses. IMAP
  reads refuse folder names with control characters and zero message identifiers,
  and every sent message and invitation response gets a full-length MIME boundary.
- b3c5409: Loading a remote image or sending a one-click unsubscribe request now always
  stops at its timeout or when cancelled, even while the server's certificate is
  still being checked. Cancelling right before the connection starts no longer
  leaves the request waiting forever, and looking up the server's address no
  longer holds up other work in the app.
- f5ffcae: Opening a cached mailbox no longer freezes the app while a background save holds private storage (#3349). Private storage reads and writes run on one queue of their own, off the main thread and Swift's shared worker threads, and a storage lock interrupted by a signal is retried instead of failing.
- be9158c: Native menus, alerts and Mail Profile monograms no longer crash the app when a title, letter, color or item id is missing or an alert's button index is out of range. A native label missing from every catalog shows its key instead of crashing, a locale without a language takes the interface language, and looking up the Mac's menu labels no longer resets the system time zone, which only a settings read refreshes (#3350).
- 997766d: A Microsoft Graph `410 Gone` on a read outside a delta round now fails the synchronization for a later retry instead of leaving it stuck in Syncing. A tapped New Mail Notification that fails to open is logged, and later taps still open. Releasing a reader's message twice no longer releases the body another reader still holds, in Gmail, Microsoft and IMAP Inboxes (#3353).
- 504337b: A malformed synchronization time no longer shows "Updated NaN days ago", and a message with a malformed arrival time no longer crashes the message list: it is listed after the dated mail under a divider without a month. A two-digit year or an impossible date such as 31 February counts as malformed instead of landing in 1999 or March, years before 100 keep their century when the list counts days, and the list's month sections follow the display calendar its dividers name, so a Hebrew month is one section (#3354).
- df52e0f: On the Mac, a new Draft, reply or forward starts with its From identity's
  signature, shown as its own text after the body. Changing From swaps an unedited
  signature in the same Undo step, offers Replace, Remove or Keep Edited Signature
  for an edited one, and an unreadable signature shows a warning with Try Again
  (#3366). On iPhone and iPad, changing From on a Draft the Mac signed swaps its
  unedited signature too, and adds none to a Draft without one.

  A multiline text input on the Mac, such as the composer body and the Settings
  signature editor, no longer draws its text 14pt above its top, VoiceOver reads its label on the text it focuses, and text set
  from the app, such as a signature restored by Undo, is measured again at its full
  height.

- 5d9918c: On the Mac, each restored Inbox window shows its own chosen view and selected message again, from the mail this device holds. The place is kept for the window's Mail Profile in an encrypted, device-local document for the signed-in Product Account; a window that shows another Profile, or whose message has gone, starts at All Inboxes or with nothing selected (#3369).
- c54e8d9: Draft editor page on iPhone and iPad: the Templates menus insert a Mail Template after the selection and save the Draft as one, as in the current composer.
- a63ed37: Draft editor page on the Mac: the format bar's Templates pull-down inserts a Mail Template after the selection and saves the Draft as one, as in the current composer.
- 2adc9d1: An iPhone or iPad composer's Mail Assistance now follows the consent of the Mail Profile that owns the sender it shows, saved or not, also after its Draft is removed elsewhere or followed to a conflicting copy, instead of the stored Draft's sender; a shown sender with no mailbox gets no assistance (#3379).
- d8ab5ac: Mac: a click in another window no longer drops the marks the focused composer shows for typed text, composer formatting installs once, and the Mailboxes sidebar keeps its own KVO context and follows a later width change (#3399).
- bdaca10: iPhone and iPad drop a text storage change still queued for a removed observer, keep the navigation bar title's size observation to itself, and style segmented controls once the app has launched (#3400).
- cb4ddc9: On iPhone and iPad, a relaunch shows the Mail Profile's last chosen view and selected message again, from the mail this device holds. The place is kept for each Profile in the encrypted, device-local window places document; a link, including a Draft's, or a notification or Draft opened while the place is read shows instead, and a message that has gone, or whose mailbox the Profile no longer connects or awaits authorization, leaves nothing selected (#3406). On the Mac, a restored window no longer keeps a saved message selected once its Mail Profile no longer connects that message's mailbox, or the mailbox awaits authorization.
- 234ffa1: Mac composers: once Save Drafts in the Inbox stores a version an open composer or Draft editor page holds, the composer removes its recovery record and Close no longer asks to save it, as on iPhone and iPad. A Save the store declines keeps the composer's edits unsaved. A recovery record stays while any other open editor that wrote it may still need it, as after a conflict moves two windows on one Draft to a copy (#3409).
- 572df8a: Draft editor page composer: on the Mac it offers the Compose actions menu's Discard and the Command Palette's Draft commands, as the current composer does; on every host a Discard or Delete Draft that storage rejects offers to try discarding again instead of saving.
- 3840d92: On Mac, a Contacts read for the body's @ suggestions or Block Domain that a newer read
  replaced no longer overwrites it when it finishes late, and the addresses read are dropped
  once the suggestions close, as on iPhone and iPad. Reading Contacts without asking no longer
  counts as having asked for access on either host (#3418).
- 6069451: Draft editor page on iPhone and iPad: Close on a changed Draft is a system menu with Delete Draft and Save Draft, which finish without a further question; an unchanged Draft closes and an empty one is removed at once, and leaving with changes asks in a system alert.
- 4acf2da: On iPhone and iPad, both composers scroll back to the top when they show the Discard question, a refused Send or a Save Draft refused for an invalid address, so a person scrolled down to the recipient fields sees it, even when the same notice already shows; the Draft editor page composer also scrolls back to a failed save or discard (#3421).
- 9b9041e: iPhone and iPad composer: new messages, replies and forwards start with the sender's signature, shown apart from the body under "Signature for {address}" or "Edited signature". A From change swaps an unedited signature, offers Replace or Remove Signature and Keep Edited Signature for an edited one, and a signature that cannot be read shows a warning with Try Again. With a hardware keyboard, Down Arrow from the body's last line moves into the signature, on iPad Tab outside a list does too and Shift-Tab moves back, and Command-Z and Shift-Command-Z undo and redo, including a From change with its signature swap; Insert Image is unavailable while the signature has the caret. On every platform, VoiceOver hears each From change that keeps an edited signature, not only the first. mail-core now holds the signature area, From-change offer and banner-history rules both composers use.
- b5bcbdc: Draft editor page on the Mac: Send opens the Send menu with Send Now and Remind Me to Send…, the editor shows the Draft's Send Reminder banner, and Send, Don't Save or closing an empty Draft removes its reminder, as in the current composer.
- 2239139: Draft editor page on iPhone and iPad: Send opens the Send menu with Send Now and Remind Me to Send…, the editor shows the Draft's Send Reminder banner, and Send, Delete Draft or closing an empty Draft removes its reminder, as in the current composer.
- 5745f9b: Search asks the mail servers on its own half a second after the last keystroke, so Search Mail Servers for “…” is gone on iPhone, iPad and Mac. Their results still appear below the saved ones under From mail servers. Until they answer, the search reads as Searching, so No Results never shows early. Closing search before the pause asks nothing (#3432).
- 0b20fe5: View › Next Message (J) and Previous Message (K) open the message below or above the selected one in a Mac Inbox window's list and scroll it into view. They work only outside text, so J and K still type into fields and the Draft editor page (#3436).
- ef425f4: On the Mac, Command-1 shows All Inboxes in an Inbox window and Command-F focuses its search field, as the sidebar row and the Command Palette's Search Mail command do. Their menu items stay hidden, as the approved menus draw neither (#3437).
- c7e7f71: On Mac, opening a `mailto:` link now opens a new Inbox window of the Startup
  Profile with a New Message holding the link's recipients, subject and body.
- aad7b6e: On the Mac, Command-Return sends the open Draft in an Inbox or New Message window, as its Send button does, and does nothing while Send is unavailable. Its File menu item stays hidden, as the approved menus draw none (#3440).
- 55d6f28: On the Mac, R, Shift-R and F start a Reply, Reply All or Forward to the open message, as the reader's toolbar buttons do. They work only outside text, so the keys still type into fields and the Draft editor page (#3442).
- 11fd74d: On the Mac, E archives, Delete deletes and Shift-L pins or unpins the open message in an Inbox window, as the reader toolbar's Archive, Delete and Pin buttons do. Outside text fields only, so E, Delete and L still type; their Edit menu items stay hidden, as the approved menus draw none (#3444).
- a04d349: On the Mac, V opens the Command Palette at Move to…'s folder choice for the open message, as the palette's Move to… command does. It works only outside text, so the key still types into fields and the Draft editor page (#3446).
- f632169: On the Mac, **Print…** leads the reader's More menu and **File › Print…** (Command-P) prints the open message. The system print panel opens as a sheet on the window with a page holding the subject, the sender, the date and the body as the reader shows it; printing loads nothing from the network (#3449).
- da8c82a: On the Mac, the Draft editor page opens the Mac composer's Recipient Suggestions when `@` is typed at a paragraph start or after whitespace. The menu hangs under the `@`, whose line the page now reports, the page hands it Return, Tab, the arrows and Escape (only Escape for No Matches), and a choice is one page edit that adds the person to To; one Undo restores the `@` and removes that person, and Redo applies both again.
- 0a9676e: On the Mac, a Draft sent while Close or Quit asks to save it, as from the sheet about files that were not added, now lets the window close and Quit go on instead of cancelling Quit. A refused Send keeps the window open (#3452).
- 8857e7a: On Mac, returning to the app verifies registration before reloading the mailboxes whenever an
  open window can refresh through the account, even when the Settings window opened first, and
  the Draft, Mail Template and Send Reminder sync runs the open windows' current callbacks rather
  than those of the window that opened first.
- cbf4919: A width change in the Mac reader withdraws the remote images its replaced message view had brought near, and late scrolls from that view are ignored, so images the new view never brings near are no longer loaded. On every host, a near-image check that runs after such a replacement no longer reports the replaced view's images (#3459).
- 4ec8a84: Draft editor page: Close, Save Draft, Expand and Send wait at most 5 seconds for the page to
  confirm its last edits. A page that never answers, or no page view at all, now fails the
  finish with Try Again and resumes editing, instead of leaving the editor saving and a pending
  navigation, window close or Quit waiting for good (#3461).
- 0c252d3: On iPhone and iPad, a reply sent from a notification and the background delivery task ask iOS for background time before the Outbox resumes, instead of a moment after (#3462).
- f055fd7: On iPhone and iPad, Block Sender's confirmation and Remove device's confirmation open again after the system closes them without a choice, and a late close from Block Sender's confirmation no longer closes the failure notice that replaced it (#3470).
- 5934029: On iPhone and iPad, a send of the shown Mail Profile that is refused or whose
  outcome becomes unknown shows a toast, "Message wasn’t sent" or "Sending status
  unknown", with View in Outbox. Mail-core's `outboxNotices` decides which sends
  each toast tells of, on Mac and mobile alike.
- 29dccb5: The iPhone and iPad composer's template menu no longer looks empty when the Draft's Profile's templates cannot be read: it keeps the Profile's last list, or says Templates unavailable and offers Try Again, as on Mac (#3474). Its Insert Template and Templates unavailable headings are now the system menu's section titles, which a `MenuSection` can now carry.
- 90f3cd4: On iPhone, iPad and Mac, a message body that fails while it is drawn shows "This message didn’t open" with Try Again in its place, instead of emptying the whole window, and the failure goes to opt-in error reporting (#3475).
- 2d544c9: Microsoft Inbox rows on Mac, iPad and iPhone show a paperclip before the time when the message has an attachment that isn't inline, and VoiceOver reads "Attachment" in the row's label. Graph's `hasAttachments` joins the listing, delta and search reads, and listed messages carry `attachment: true` (#3478).
- 5ff138d: On iPhone and iPad, Command-K from a hardware keyboard opens the Command Palette, with or without a field focused. While a composer sheet is up, it opens the sheet's palette (#3484).
- 4c86bff: On iPhone and iPad, opening a `mailto:` link now starts a New Message from the
  Startup Profile's Default Sending Identity holding the link's recipients,
  subject and body.
- a1b044b: iPhone Settings follows its frames more closely: rows are divided by 1pt rules, the Settings list's disclosure chevrons are the frames' 17pt semibold tertiary chevrons, pop-up chevrons draw at the frames' height and lighter weight, and a long page title such as Account & Devices stays centred in the bar (#3495).
- 341a2fc: On iPhone and iPad, a send refused or left uncertain while the app is not
  active posts a system notification, "Message wasn’t sent" or "Sending status
  unknown", with nothing of the message; tapping it opens the sending Mail
  Profile's Outbox. Mail-core adds `followOutboxNotifications`, the host's
  `followOutboxNotifications` and the `postOutboxNotification` native call.
- 7b93ddf: IMAP Inbox rows on Mac, iPad and iPhone show the attachment paperclip when the message's top-level Content-Type is `multipart/mixed`. The envelope read fetches Content-Type beside References, so no request is added, and listed messages carry `attachment: true` (#3504). The sign is approximate, and a folder whose header read is refused as too large lists without it, as do rows saved before this change until they are listed again.
- 95a48b5: An iPad launched in landscape shows Mailboxes beside the list, as the landscape frames draw it, instead of starting with the sidebar hidden (#3515).
- 72f9f63: On the Mac, Select in the message list's title row selects messages: a click selects a row, Shift-click selects the rows from the last click, and Select All or Edit › Select All (Command-A) selects every listed message. The reader pane names how many and from whom, with Mark as Read or Unread and Pin or Unpin, and the toolbar offers Archive and Delete when every selected message takes them. One toast reports the change, with one Undo when every mailbox can undo its part (#3527).
- 85ad685: On iPhone, the Inbox's navigation bar has More (…) beside Back with Select Messages. While selecting, Select All, the selection's count and Done take the bar, each message row shows a selection circle that a tap toggles, and the system toolbar offers Mark as Read or Mark as Unread, Archive and Delete when every selected message takes them. A change asks each connection once and shows one toast, such as "Archived 2 Messages", with one Undo when every connection offers one.
- fca5ed0: On the Mac, **Export as PDF…** follows Print… in the reader's More menu. The system save panel opens as a sheet on the window, named after the subject, and saves the page Print… prints as a PDF; exporting loads nothing from the network (#3530).
- f2af5ee: On iPad, **Print…** leads the reader's More menu and prints the open message in the system print panel, with the page the Mac prints: the subject, the sender, the date and the body as the reader shows it. Printing loads nothing from the network (#3535).
- a8fcd22: On iPhone and iPad, the Draft editor page opens the current composer's Recipient Suggestions when `@` is typed at a paragraph start or after whitespace. The menu hangs under the `@`'s line, spanning the sheet on iPhone and starting under the `@` on iPad; a tap, or a hardware keyboard's arrows with Return or Tab, chooses, and Escape closes it. A choice is one page edit that adds the person to To; one Undo restores the `@` and removes that person, and Redo applies both again.

  In every composer, a body holding a table no longer counts as empty, so choosing a person for an `@` there inserts their name, not the greeting.

- ee49b8f: On the Mac, an edit the Draft editor page reports as the host's own replacement, such as a link, a writing tool, a template or a recipient choice, closes Recipient Suggestions and the Slash Command Menu instead of reading an `@` or `/` it inserts as typing.
- 53429c7: On iPhone and iPad the Draft editor page draws its body as the #2071 frames do: a paragraph adds no space beyond its lines, so a greeting, an empty line and the caret sit on three consecutive lines, and the caret takes the accent fill. On iPhone a short body ends its last line where the frames' body box does, so its first line moves up as lines are added until it reaches the top. In the regular iPad layout the body starts 36.8pt in and 24pt below the format bar, in 25pt lines of the primary text colour, as the current composer's; a compact window and a resize follow the layout. Regular-width iPad recipient tokens in both composers are their name alone, 23.6pt tall in the list's body type, as on iPhone, and the new message card sits 30pt below the status bar and 36pt above the screen edge or keyboard, with the frames' 1.15× Mac Sheet corners, stroke and shadow (`cardShadow`). The Mac page keeps its body styling (#3540).
- 0df6fe0: On iPad, beside the reader, the Inbox's command row has Select. While selecting, Done replaces it, the title row offers Select All and its status line counts the selection ("2 of 12 selected"), each message row shows a selection circle that a tap toggles, and the reader's place shows the selection: its count, the selected senders, Mark as Read or Mark as Unread and a hint, with Archive and Delete in its toolbar. A change asks each connection once and shows one toast, with one Undo when every connection offers one.

  On iPhone and iPad, a selected message that a filter hides leaves the selection instead of returning selected.

- 783bce8: Pins synchronize through Private Sync: each Mailbox Connection's Pins and Unpins reach the account's other Trusted Devices as one sealed record, the later change winning per Thread and an Unpin winning at the same instant. A change made offline is published at the next synchronization after Product Sync is back, such as when the Inbox opens or returns to the foreground (#3548).
- e25266d: On the Mac, a send refused or left uncertain while Unwired Mail is not the
  active application posts a system notification, "Message wasn’t sent" or
  "Sending status unknown", with nothing of the message; clicking it shows the
  sending Mail Profile's Outbox in an Inbox window. Mail-core's
  `followOpenedNotifications` takes `openOutbox` for a tapped Outbox notification.
  Clicking any notification while Unwired Mail is hidden or its Inbox window is
  minimized now brings that window back instead of opening a second one.
- c5cb4cd: On iPad, **Export as PDF…** follows Print… in the reader's More menu and saves the page Print… prints as a PDF, named after the subject, where the person chooses in Save to Files (#3553).
- 8faf65a: The Unsubscribe banner on Mac, iPhone and iPad says how many messages a Gmail
  list sent to this Inbox in the last 30 days, under the list's name. Gmail's
  Inbox listing now keeps each message's Mailing List Identity from its `List-Id`
  header, on this device only. The line is left out until the listing covers the
  whole 30 days, and for IMAP and Microsoft mail for now (#3555).
- dfd0d3d: On iPad, the selection pane beside the list offers Pin after Mark as Read, or Unpin when every selected message's Thread is pinned. Pin pins each selected Thread once and ends selecting; messages whose Threads this device's storage refused stay selected, and one alert explains the refusal. On iPad and Mac, the pane keeps its Pin or Unpin label and ignores another press while that change is written, and a selection's Pin or Unpin starts once the one before it is written, so it changes each Thread from what storage holds.
- 43f9744: The Unsubscribe banner on Mac, iPhone and iPad also counts an IMAP list's
  messages in this Inbox over the last 30 days (#3567, #2978). IMAP envelope reads
  now fetch `List-Id` beside References and Content-Type, and the Inbox cache keeps
  each message's Mailing List Identity. The line shows only while the cache holds
  the whole Inbox and the last synchronization completed.
- 326bf91: On the Mac, Shift-Down and Shift-Up select the message row below or above the last one selected, starting from the open message when not yet selecting, and Escape ends selecting as Done does (#3576).
- 5416daa: On iPad in landscape, the New Label form keeps its name field, Cancel and Apply above the software keyboard: the form fits into the room above the keyboard, and its list of matching labels gives up its height while the keyboard is up (#3578).
- 29a5664: The Unsubscribe banner on Mac, iPhone and iPad now says how many messages a
  Microsoft list sent to this Inbox in the last 30 days, as it does for Gmail.
  The Microsoft Inbox listing reads each message's headers and keeps only its
  Mailing List Identity, on this device. The line is left out until the listing
  covers the whole 30 days (#3581).
- 6c64aa2: Move to Folder on iPhone and iPad follows its frames: unavailable folders show in the secondary ink instead of dimmed, dividers are 1pt, the 36pt avatar rim is 1pt wherever it shows, the tray and paperplane symbols are smaller, and the iPad popover's account header, search text and the message's own folder row sit and read as drawn (#3583).
- 5348724: A disabled toolbar or format control dims to 35% opacity, as the approved frames draw it.
- baf4b93: The iPhone Format panel draws Undo, Redo, Underline, Strikethrough and Link at the approved frame's sizes, and a disabled Link control dims to 35% like the other format controls.
- bad5156: On iPhone and iPad, the reader's Show Quoted Text and Hide Quoted Text use Footnote Emphasized and sit 10pt below the message's text, as the approved Thread frame draws them.
- 5adf32e: Choosing Pin, Unpin or another action from an Inbox row's long-press menu on iPhone and iPad no longer crashes the app when the list redraws or removes the row before the menu finishes closing (#3620).
- f8d6b6b: iPhone Thread view: each message is a block 8pt from the screen's edges above a 1pt separator, message text is Body 17/22, and a read message's header names its recipients beneath the sender, as the approved Thread frame draws them (#3622).
- e21b6f6: The reader hands the system only web, mail and telephone links, refusing any
  other scheme at the point it opens them. On iPhone and iPad, Show in the saved
  toast opens the saved copy through its own Files-only helper.
- 84fbd68: Save to Files on the Recovery Key step, and Export as PDF… in the iPad reader, stage their temporary copy in folders and a file only this user can read, under a name with no slash or colon. A Recovery Key file name that is empty, `.` or `..` fails the save instead of writing outside its folder (#3631).
- f5f20eb: On-device assistance: a summary, Writing tool, reply suggestion or translation started again under the same request stays cancellable, so Cancel stops it instead of letting it run on to a result.
- 53c957f: A badge count that is NaN, infinite or too large is refused instead of stopping the app, and the Mac composer refuses a character index it cannot convert instead of casting it (#3643).
- e935089: Signing in with Apple or Microsoft, and choosing photos or files for a Draft on
  iPhone and iPad, answer the app once even when the system calls back twice. A
  second callback no longer stops the app, and a second photo or file callback no
  longer adds copies of its files.
- 4ca868c: Closing a Mac window now also forgets the Mail Profile and place it kept for
  restoring that window, and a released Error Reporting store invalidates its
  network session, so neither stays in memory for the rest of the session (#3647).
- 9e1a34d: Search also finds saved mail by its body: a listed message whose body is saved on this device and holds every word of the query is a saved result on iPhone, iPad and Mac, for Gmail, Microsoft and IMAP, offline too. The bodies' text is read from the encrypted cache and kept in memory only while that Inbox is open, and No Results waits for it (#3649).
- 267e253: A message's remote images stay within its 20-image limit when a rich view fails while its remote images are still loading. The loader now counts a message's remote images from the ones it retains, so an image released or reserved twice can no longer push the count below or above what is actually held (#3653).
- 0a1a9b2: The iPad window bar no longer notifies its bar, reader toast and selection pane when a render sets the value they already show (#3660).
- 63cbdf3: Composers on iPhone, iPad and Mac register how they finish once while open
  instead of again on every keystroke; leaving still runs the composer's latest
  Close.
- d06f186: Mac Inbox rows draw again only when what they show changes, not on every Inbox
  render; a click, menu item or accessibility action still runs the Inbox's
  latest handler.
- f2ce0f6: A mail server search result now offers the organizing actions of the place it is in, on its row and in the reader, on iPhone, iPad and Mac: the Inbox's, Restore in Spam or Trash, All Mail's for other Gmail mail, and its folder's for Microsoft and IMAP mail. Gmail and Microsoft results outside every saved view show a change at once, send it like any organizing change, show what the server confirmed, and leave the open search once a change moves them out of the place they were found in (#3683).
- 84e9dca: Move to… on iPhone and iPad mounts only the folder rows near the screen, so an
  account with hundreds of folders opens the picker and searches it without
  mounting every row first.
- e38e7d0: The Mac Command Palette's Move to… folder choice mounts only the folder rows
  near its visible part, so a long folder list opens and filters without
  mounting every row; Up and Down still reach and reveal any folder.
- b748334: The iPhone and iPad Inbox list reports its scroll position at most every 50 ms
  instead of every frame, and still reads where scrolling stopped: at the top new
  mail appears above, below it the visible row stays in place, and at the end
  older mail loads.
- afded55: Mac Settings › Blocked Senders mounts only the rows near its visible part, so a long list of Blocked Senders and Blocked Domains opens without rendering every row (#3691).
- 7e568f8: On the Mac, Help › Keyboard Shortcuts opens a sheet in the window listing the keys that work in the Inbox. Done or Escape closes it (#3694).
- c8ae421: Move to… in the iPhone and iPad Command Palette mounts only the folder rows near
  the visible part of its list, so an account with hundreds of folders opens the
  folder choice and narrows it without mounting every row first.
- 54df24c: The iPad Command Palette's Type a command field has a 44pt touch target around its 36pt field, which keeps its place and size.
- 15c58c4: The Command Palette's Go To offers **Pins** on the Mac, iPad and iPhone, after Inbox and before Sent, so Pins stays reachable while Favorites hides it (#3705).
- e1b63d9: Pins lists a pinned Gmail or Microsoft Thread this device has not saved, such as one pinned on another device that is older than the downloaded history: the Thread is read once from its provider and its messages open and offer their folder's actions like the rest. Offline, the list keeps what is saved and asks again after the next synchronization (#3713).
- b397d63: Applying a Mail Template now fills its built-in variables from the Draft: `{First Name}` and `{Full Name}` from the first To recipient's name, `{Profile Email}` from the From address and `{Today’s Date}` with today's date, in the subject and body, keeping the formatting of the variable each replaces. A variable without a value, `{My Name}`, a name in doubled braces and variables people add stay as written. `applyTemplate` now takes the Draft's From address, recipients and locale (#3724).
- fa750a0: On iPhone and iPad, a hardware keyboard's Escape or Command-period closes the Command Palette, and in Move to… returns to the commands, as on the Mac (#3726).
- 0704db7: On the Mac, a Recent recipient suggestion's context menu in To, Cc and Bcc offers
  Don’t Suggest This Address, which hides it from that Mail Profile's Recent
  suggestions on every Trusted Device, iPhone and iPad included, and Copy Address.
  Sending a message to a hidden address, from any device, suggests it again
  (#3732, #1733).
- e3f279f: Expand Text restates what the text says in fuller sentences and no longer adds a time, place, reason, urgency or request it does not state. The assistance qualification corpus (version 7) fails an Expand result that invents such a detail and records the changed details the composer's review would flag for each rewrite (#3733).
- 77f1c08: On the Mac, a Draft the composer opens takes keyboard focus: To while it has no recipient, as a New Message or Forward does, and otherwise the body, as a Reply does. J, R, typing and Command-Return now answer a message without the pointer (#3734).
- bf43274: Mac Settings has a Templates page after Signatures: one group per Mail Profile, an editor for each template's subject and formatted body with Insert Variable and Add Link, New Template, and a save prompt before leaving unsaved changes. Mail Templates' `save` takes the version an edit started from and refuses to replace a template another device changed or removed since; `sameContent`, `randomId` and `templateVariables` are exported for the editor (#3739).
- 9462c55: iPad: beside the reader, a hardware keyboard's J and K open the next and previous message, as on the Mac. On the Mac, a Next or Previous Message scroll that retries for a row not yet measured no longer looks up a list that has since changed.
- e4fa6be: On Mac, Down and Up in the Inbox search field open the next and previous result, as J and K do, and the field keeps its text and focus (#3745).
- d05eb2f: On the Mac, while selecting messages, E archives, Delete deletes and Shift-L pins or unpins the selection, as the selection pane's Archive, Delete and Pin buttons do (#3746).
- 6cfb6db: On iPhone and iPad, a Draft the composer opens takes keyboard focus in its body, which comes before Subject, To and Cc there, so a New Message or reply is typed at once, from a hardware keyboard on iPad without touching the screen (#3748).
- 3a3dd9b: On the Mac, the Keyboard Shortcuts sheet lists Writing Tools (/), which opens the composer's Slash Command Menu (#3750).
- 4cb6fd5: Update Expo to the 58.1.2 releases, `@expo/ui` 58.1.1 and React Native Screens 4.31.0 that `expo install --check` expects.
- fd69aea: On the Mac, each Command Palette command with a working keyboard shortcut shows it at the end of its row while the command can run, and VoiceOver reads it after the name (#3754).
- cbef92a: On iPhone and iPad, a hardware keyboard's Up and Down Arrow move the Command Palette's highlight through the commands, or the Move to… picker's folders, that can run, scrolling it into view, and Return runs or chooses the highlighted row, as on the Mac. A new query, opening the picker or going back highlights the first row again (#3755).
- efb3cae: On iPhone and iPad, a hardware keyboard's Command-Return in a composer field presses Send, as a tap does (#3758).
- 6dab8f4: iPad: a hardware keyboard's R, Shift-R and F start a Reply, Reply All or Forward to the open message, as on the Mac.
- 51a5545: iPhone and iPad: a hardware keyboard's Command-F opens search, as the Command Palette's Search Mail does, and Command-1 shows All Inboxes, as on the Mac.
- 3b2095c: On the Mac, an IMAP message whose Thread this Mac saved other messages of, in any folder but Drafts, Sent included, opens the whole Thread in one flat scroll, as a Gmail or Microsoft message does. It reads only the saved mail; a message opened outside Spam and Trash leaves out the Thread's messages there, and one opened from Spam or Trash lists only that folder's. Mail-core's IMAP Inbox adds `savedThread` (#3768).
- db9bbd7: On iPhone and iPad, touching and holding a Recent recipient suggestion in To, Cc
  or Bcc opens the system context menu with Don’t Suggest This Address, which hides
  it from that Mail Profile's Recent suggestions on every Trusted Device, and Copy
  Address (#3774, #1733).
- c5d4a27: On the Mac, Control-clicking a recipient token offers **Remove “kestrel.studio” Recipients…** for that token's domain. A sheet first lists every address on the Draft at that domain with its field; **Remove** takes them all out of To, Cc and Bcc as one edit that Undo restores, and Cancel changes nothing (#3779).
- 9722d9c: Update React Native to 0.88.2, the release `expo install --check` expects.
- 71103c3: On iPhone and iPad, the Thread view lists an IMAP message's Thread as this device saved it, in any folder but Drafts, Sent included, as it does for a Gmail or Microsoft message. It reads only the saved mail; a message opened outside Spam and Trash leaves out the Thread's messages there, and one opened from Spam or Trash lists only that folder's. Opening marks only the opened message read (#3785).
- 7638839: Searching a Gmail view also matches the older mail this device downloaded into its history, beyond the messages the list shows, without asking Gmail; No Results waits until that history has been read (#3787).
- 2a664c8: iPhone and iPad: Settings › Templates edits each Mail Profile's templates, with Insert Variable, Add Link, New Template and Save Template, as on the Mac.
- 4524ddf: iPhone and iPad: saving a template in Settings › Templates keeps its To, Cc and Bcc recipients; signing out forgets the changes kept there and the saves under way; and the iPad composer's overflow menu keeps its width at large text sizes.
- 1f9690a: Searching Gmail also matches saved mail a paused or replacement backfill has not yet joined to the list, while the list itself, in every window, stays contiguous with its downloaded mail (#3791).
- 1d00832: The iPad format bar draws its Link glyph at the approved frame's size, like the format controls beside it.
- a8ae252: The iPad format bar draws Bold, Italic and Underline at the approved frame's size.
- c5ba7cc: On the Mac, Settings › Accounts lists each Mail Profile's accounts in their order and gives each a color: No color, Blue, Indigo, Purple, Teal or Green, named in words as well as shown. A chosen color syncs to the other devices and colors that account's unread dots in the message list. A save that fails keeps the last color and offers Try Again in a toast (#3802).
- 08d5465: In the Mac Draft editor page, Send waits while a file is still being added and names that file. When files were not added, Send first asks to send without them, as the current composer does.
- 11c0889: On iPhone and iPad, a hardware keyboard's Command-Return in the Draft editor page composer presses Send, as a tap does (#3807).
- b23f183: Update dependencies to their latest compatible releases, including Effect 4.2.1, Tiptap 3.35.2, the Noble cryptography libraries 2.5.0 and i18next 27.2.11.
- 0630470: Searching saved mail reads `from:`, `has:attachment`, `after:` and `before:` as Gmail does: they narrow the results by sender, attachment and day received in the device's time zone, and the other words match as before (#3819).
- c963e2d: iPad: a hardware keyboard's E, Delete and Shift-L archive, delete and pin the open message, as the reader toolbar's Archive, Delete and Pin do.
- 31df4ab: iPad: a hardware keyboard's V opens the Command Palette at Move to…'s folder or label choice for the open message, as on the Mac.
- 27c0392: iPhone and iPad: a hardware keyboard's Command-N starts a New Message, as the New Message button does and as on the Mac.
- c1c26db: Searching saved mail reads `subject:` and `is:unread` as Gmail does: they narrow the results to mail whose subject holds the text, or to unread mail, and the other words match as before (#3836).
- 6563df3: iPhone: while the reader is open, the Command Palette's New Message starts from the reader's mailbox, as the reader's own New Message does, also while a search waits beneath it (#3840).
- 4c5803e: IMAP's online search now reads `from:`, `after:`, `before:` and `has:attachment`: the first three reach the mail server as its own `FROM`, `SINCE` and `BEFORE` search keys, and `has:attachment` keeps the matches the row marks with an attachment, so mail server results narrow by sender, day received and attachment. Unlike the saved search, dates are read by the server's clock rather than the device's time zone, and a year before 1900 or after 2500 stays search text (#3845).
- c2881ea: In the iPhone and iPad Draft editor page, Send, Send Now and Command-Return first ask to send without files that were not added, as the current composer does.
- c2881ea: In the Mac Draft editor page, Send reports a missing recipient or another refusal before asking to send without files that were not added, and sends nothing when the page stops while that question is open.
- 7f50fed: On iPhone and iPad, a hardware keyboard's Command-Z undoes the newest change the Inbox's Undo toast offers, as its Undo does.
- eeb2d96: On iPhone and iPad, the toast after Not Spam offers Undo for Gmail, Microsoft and IMAP mail, as the Mac's notice does, and Undo moves the message back to Spam (#3853).
- f2870a0: iPad: beside the reader, Down and Up Arrow in the Inbox search field open the next and previous result, as J and K do.
- b86d122: iPhone and iPad: while selecting messages, a hardware keyboard's Command-A selects every message and Escape ends selecting.
- 8419d8f: VoiceOver on the Mac reads the reader's mailbox line, a Toast's message, the Outbox's recovery notice and the invitation heading as text instead of an unknown role (#3863).
- da5cec6: iPhone and iPad: while selecting, a hardware keyboard's E and Delete archive and delete the selected messages, and on iPad Shift-L pins or unpins their Threads, as the selection's buttons do.
- a20efe7: iPhone and iPad Draft editor page: a Draft the composer opens takes keyboard focus in its page body, as the current composer does, so a New Message or reply is typed at once (#3871).
- e825671: Mac search results offer Save Search…, and the sidebar's Saved Searches section reopens, renames and deletes each Mail Profile's Saved Searches; the Saved Searches store renames a search it holds. The Mac list heading places the title 22pt down with the subtitle 9pt under it, as the frames do (#3875).
- cd87ad7: iPhone and iPad: while selecting messages, a hardware keyboard's Shift-Down and Shift-Up extend the selection to the message below or above.
- a624d90: On the Mac, a Draft the Draft editor page composer opens takes keyboard focus, as the current composer does: To while it has no recipient, and otherwise the page body once the page is ready, so a reply is typed without the pointer (#3878).
- b73eb9b: On the Mac, Command-Return from the Draft editor page's body sends the Draft, as it does from the current composer's fields; Return still edits the page (#3880).
- b0d0d36: Saved Searches synchronize through Private Sync: `createSavedSearches` takes an optional `sync` (with the new `NativeSavedSearchSync` native module), the host wires it, and `savedSearches.synchronize()` merges other Trusted Devices' changes and publishes this device's, renames included. Each listed Saved Search now carries `pending`, and an edit another device changed first stays as a `conflict` copy. Mail Template and Saved Search sync share one implementation. On Mac, each window's Saved Searches section reads them again after a pass on opening and on returning to the app (#3884, part of #847).
- 98e6855: A device-local store commit whose flush to the drive fails after the file was replaced now tries to put the previous file back, or remove a first one, before reporting the failure. When that restore succeeds, Saved Searches, Pins, Mail Templates, Send Reminders, Drafts and the mail caches no longer report "not saved" for a change a later read shows as applied (#3885).
- a2dcae3: On the Mac, files dropped anywhere on the Draft editor page composer, such as on **Subject**, are attached, as in the current composer; before, only files dropped on the page body were (#3890).
- 74dfcee: Settings › Accounts on the Mac now arranges each Mail Profile's connections: drag a connection within its Profile, move a focused one with Command-Option-Up and Down or VoiceOver's Move Up and Move Down, or choose Use Standard Order to return every Profile to the order its connections were added. An order that cannot be saved keeps the previous one and offers Try Again (#3891). `@private-email/mail-core/registration` adds `orderedProfiles` and `refusedOrders`, which the Mac and iPhone and iPad share.
- d9639d0: On iPhone and iPad, the Draft editor page composer says when an edit in its page drops a Writing tools result, with the current composer's stale-result card, **Rewrite Again** and **Close** (#3893).
- f3d23eb: On the Mac, the reader's ⋯ menu offers **Thank {introducer} and Reply to {introduced}** for an introduction. It opens the Reply All Draft with a **Review these changes** card; **Apply Changes** moves the introducer to Bcc and the introduced person to To and adds the thank-you line, and the **Recipients changed** toast's **Undo**, or Command-Z, puts the Draft back (#3897). The palette adds `textOnGlass`, the review card's opaque ink, and `macCardGlassShadow`, its rim and shadow.
- dd197c7: On the Mac, the Draft editor page composer says when an edit in its page drops a Writing tools result. It shows the current composer's stale-result card with **Rewrite Again** and **Close** (#3898).
- 099e9f9: Mac Draft editor page: closing a New Message window asks **Save this Draft?** and returns the Draft to its Inbox window, whose open page composer saves first, as the current composer does (#3899).
- 301a36e: iPhone and iPad Draft editor page: a New Message, reply or forward starts with its From identity's signature, which the composer shows and edits after the page body's last line and follows through From changes, as the current composer does. The page reports where its last line ends in a `height` message (#3902).
- f8de7a8: On the Mac, Escape in the Draft editor page body now stops a running Writing tools request and closes its card, as **Cancel** does and as the current composer does. It applies only while no menu shows. The body losing focus stops nothing: the page marks the Escape it posts as it loses focus as `left` (#3903).
- 39adc3f: On iPhone and iPad, the composers' signature caption draws its symbol at the approved S1 frames' size, aligned with the body text, and the signature text starts at the frames' gap below the caption, without the text field's extra 5pt top inset (#3905).
- 0eb2a78: iPhone and iPad Mailboxes list each Mail Profile's Saved Searches, reopen one as a search of its view headed with its name and result count, and rename or delete one from its context menu, saying so when storage refuses. The Saved Searches store's change-watching wrapper moves to mail-core, shared by both apps (#3907).
- 3c68330: On the Mac, the Draft editor page composer keeps **Send** unavailable while the Draft cannot be sent, and says why before anything is pressed, as the current composer does: **Add a recipient to send.** under To, and the other reasons above the body (#3909).
- dac0c37: On iPhone and iPad, the Draft editor page composer makes Send, Send Now and Command-Return unavailable while the Draft cannot be sent, and says why, as the current composer does. To says **Add a recipient to send.**, and the other reasons show before Send is pressed (#3911).
- aef3ae8: On the Mac, the Draft editor page composer shows **Checking…** on each file while Send checks the Draft's files, as the current composer does. VoiceOver hears **Checking attachments** once, and a file that fails the check shows why (#3913).
- 169a772: Mac Draft editor page: a New Message, reply or forward starts with its From identity's signature, which the composer shows and edits after the page body's last line and follows through From changes, as the current composer does (#3916).
- d5a4716: An invitation card's **When** row adds the organizer's own time beneath the meeting time, such as "Your time (Prague). For Lena in Lisbon: 13:00–14:00.", when the invitation's time zone differs from this device's, on Mac, iPad and iPhone (#3923).
- d25a447: On iPhone, the reader's navigation bar ends in Previous and Next, which open the Inbox's message above or below the open one and are disabled at the list's ends (#3926).
- bae8d24: Once a Draft's Send Reminder time has passed, its composer banner says "This reminder is due. Nothing has been sent." on Mac, iPad and iPhone (#3935).
- f12f033: On the Mac, the Draft editor page composer shows Thank and Reply's **Review these changes**; **Apply Changes** adds the thank-you line as one page edit and moves the recipients once the page reports it, and the **Recipients changed** toast's **Undo**, or the page's Command-Z, puts them back. The page's `undo` command takes an optional body revision and does nothing once the body has moved past it (#3948).
- 0e2e734: On iPhone and iPad, the Draft editor page composer shows the Authorization Needed banner under From, where it stays in view, as the current composer does; at the accessibility text sizes it scrolls with the Draft among the notices (#3951).
- b57678c: On iPhone, the Draft editor page composer's Send, or Command-Return, while it waits for a recipient scrolls to the field it waits for and focuses it, with its reason, as the current composer does. On iPhone and iPad, Cc and Bcc show for their unfinished text, as in the current composer, so a Draft opened with an incomplete Cc address shows it (#3954).
- 578e748: iPhone lists Drafts on their own Drafts screen, opened from a Drafts row with their count at the end of Mailboxes, and no longer in the Inbox list (#3957).
- 56fbef8: While one window searches a Microsoft folder, another window's list and unread count of that folder stay as they were; only the search results leave out mail the folder's history saw leave (#3958).
- d374520: Draft editor page: Tab and Shift-Tab indent and outdent the selected list items whenever Indent and Outdent would, including a selection that starts in a quote or paragraph and runs into a list, as the current composers do since #2782 (#3959).
- 81b38a7: The Mac lists Drafts on their own Drafts screen, opened from a Drafts row with their count above Settings at the bottom of the sidebar, and no longer in the Inbox list. mail-core adds `draftRowLabel`, the VoiceOver name of a Draft's row that the Mac and iPhone clients share (#3966).
- 2fcad33: iPad lists Drafts on their own Drafts screen, opened from a Drafts row with their count above Settings at the bottom of the sidebar, and no longer in the Inbox list. Choosing Drafts during a search ends the search, and the Drafts screen offers no Filter (#3975).
- 477531e: Searching an IMAP Inbox or folder also lists the matching mail of its downloaded history on this device, offline too, without asking the mail server; other windows' lists and unread counts leave those rows out (#3977).
- f2e2f9c: Draft editor page: Cc and Bcc stay shown once either is edited, even after the edit removes their last recipient. On the Mac they also stay shown while either holds unfinished text, as the current composers do (#3982).
- de67986: Mac: the row of the message open in the reader starts its menu with the reader's Reply, Reply All and Forward and adds Move to… after Archive, as on iPhone and iPad (#3984).
- 1608b80: On the Mac, the Inbox row menus and the open message's header menu show the keys the app answers in the menus' shortcut column: R, Shift-R and F for Reply, Reply All and Forward, E for Archive, Delete for Delete, and Shift-L for Pin and Unpin (#3986).
- 1289467: On the Mac, the composer's Templates menu ends with **Manage Templates…**, which opens Settings at Templates; the Draft stays open and unchanged (#3987).
- e2dbb76: Update Expo to the 58.1.3 releases, `@expo/ui` 58.1.2, `expo-dev-client` 58.0.23 and Expo Router 58.1.0 that `expo install --check` expects.
- e3e174b: On iPhone and iPad, the composer's Templates menu ends with **Manage Templates…**, which opens Settings at Templates: a regular iPad window keeps the composer and its Draft beneath Settings, and the iPhone and compact iPad sheet leaves the composer first, asking about a changed Draft (#3996).
- 44fa5c9: On iPhone and iPad, Settings › Accounts names each account's color in words beside its dot, and a row opens its Color page: No color, Blue, Indigo, Purple, Teal or Green, with a check on the saved one. A chosen color syncs to the other devices and colors that account's unread dots in the message list. A save that fails keeps the last color and offers Try Again in a toast (#3997).

  `@private-email/mail-core/registration` exports `connectionColorName`, `connectionColorFailure` and `connectionFill`, which the Mac and mobile clients share for a connection's Color name, its failed-save message and its unread-dot fill. A connection's Color chosen, or retried, during foreground verification is now stored once verification finishes, as a signature and an account order already are, on the Mac as well as iPhone and iPad.

- 881b1b5: On iPad, the reader's ⋯ menu offers **Thank {introducer} and Reply to {introduced}**, with **Moves {introducer} to Bcc** beneath it, for an introduction. It opens the Reply All Draft with a **Review these changes** card over the body; **Apply Changes** moves the introducer to Bcc and the introduced person to To and adds the thank-you line, and the **Recipients changed** toast's **Undo** puts the Draft back (#3999). `thankedIn` and `calledBy` move from the Mac app to `@private-email/mail-core/introductions`, with the `Introduced` type.
- b63c7f4: Thank and Reply on the Mac now answers an introduction that several people
  could have made: the reader's ⋯ menu offers **Thank and Reply to Lena**, which
  asks who made the introduction before it opens the reviewed Reply All. Not Now
  opens a plain Reply All (#4002).
- 4b52262: Inbox rows match the approved frames more closely on iPhone, iPad and Mac: an
  unread row's subject is now regular under its semibold sender, iPhone sets every
  sender outside search semibold, each row's separator is a 1pt line (1.15pt on
  iPad) across the row's full width, drawn as the row's last point on iPhone rather
  than 2pt above the next row and left out of the lifted menu preview, and iPad rows end in their separator's own band, so they stand
  1.15pt further apart (#4024).
- 5b0a3e7: Pins now lists each message once when Microsoft repeats it across pages of a Thread (#4053).
- 11a1025: Keep IMAP replies in the same Thread when a malformed ID precedes the first valid ID in References (#4143).
- 247efa6: Scroll past the most recent 200 messages in an IMAP folder or Unified Mailbox to see older downloaded mail, even offline.
- a379897: The Swift pilot and the maintained clients now share the encrypted mailbox storage and Gmail operations. The pilot can read a mailbox, commit a revision and archive a message without receiving a credential.
- e67e1cc: The Swift pilot can prepare cached Gmail text and a restricted rich document
  without loading remote images. The maintained readers are unchanged.
- 3913438: The Swift pilot keeps Gmail Archive and Undo pending across restarts and checks
  the original mailbox and message before applying them on reconnect.
- 8fc31ce: The signed Swift pilot opens encrypted cached Gmail messages in an isolated reader
  and shares offline Archive changes across windows while keeping selection local.
- fd7007a: The Swift clients now share Google and Apple sign-in, mailbox consent and
  account removal with the existing credential vault. An interrupted removal
  keeps mailbox access closed until the request is settled.
  A different sign-in's deleted account can no longer clear the saved account
  during a switch, link or removal. If the saved account is deleted during linking,
  the device removes its local data when completion confirms the deletion.
  Linked deletion now checks the saved account
  even when an earlier request already completed.
- aa8972c: The Swift port adds vault-backed trusted-device approval,
  Recovery Key entry and encrypted mailbox sync. A Profile move invalidates old
  mailbox handles, and interrupted key rotation resumes from the saved proposal.
  This change enables no new UI or rollout in the maintained clients.
- db64b38: The shared Swift reader decodes bounded IMAP messages, checks attachment
  downloads against the opened message and blocks remote images until authorized.
  The maintained clients also verify that a downloaded IMAP body matches its
  requested UID, section and size.
- baa4aa3: The Swift engine can reopen encrypted Drafts and attachments offline, recover unsaved edits after an interruption and keep both versions when two devices edit the same Draft. The maintained clients keep their existing composer and storage format.
- 10c28e4: The shared Swift composer checks the native editor’s final text before closing, saving or handing a Draft to Send. A refused operation leaves the message open for editing. The maintained apps keep their current composers.
- 246e989: The Swift engine keeps queued Gmail messages and their Undo deadlines across restarts. When Gmail may have accepted a message, the engine checks Sent and never automatically submits that message again.
- e7c355d: The Swift engine now syncs Microsoft mail, searches folders, handles Outlook categories and attachments, and checks Sent Items after an interrupted send without submitting the message again.
- 4d89175: The Swift engine now syncs and searches IMAP folders, resumes interrupted moves safely, and files accepted SMTP messages in Sent without resending them after an interrupted save.
- 543714c: The Swift engine now combines mail by Profile, searches saved mail and mail servers separately, and groups bulk changes and Undo by connection.
- a8893dd: The Swift clients share Inbox refresh, notification and Send Reminder decisions. The Outbox keeps its Undo deadline when mobile background time ends and can continue after the last Mac window closes.
- ed17d7e: The Swift reader and composer can request summaries, writing help, reply suggestions and installed-language translations on this device. Changing the message, editing the Draft or withdrawing consent discards the preview. The maintained apps share the same Apple providers.
- 70d9801: The Swift iPhone and iPad client keeps each window’s Inbox and composer together across size changes. Open commands, follow mail links, move messages to Spam, manage mailbox alerts and review an edited Draft before switching destinations.

  Account & Devices shows when each trusted device was last active using encrypted reports from that device. You can remove another device after signing in again and confirming a new Recovery Key.

  Set quiet hours for a Mail Profile on iPhone or iPad. New mail and reminder alerts pause during those hours while mail and badge counts keep updating.

  The Swift storage service can measure and clear downloaded mail without deleting message lists, Pins, Drafts, the Outbox or changes waiting to sync.

  Choose a default sending connection in Email Accounts or select an address for one Draft in the iPhone or iPad composer. Replies and forwards recognize aliases in To and Cc. The Swift service can verify a Microsoft or SMTP alias with a one-time code sent from the address to itself. The Outbox checks the selected alias again before sending and stops if the mailbox no longer offers it.

  Changing the default sender preserves open Drafts. If another device changes the default or moves the mailbox first, the original choice cannot overwrite that change.

  In the Swift iPhone and iPad client, add an iCloud Mail or other IMAP mailbox by entering its address and password. Known providers fill in their own servers.

  On iPad, choose Export as PDF in the reader’s More menu to save the message to Files.

  On iPhone and iPad, use Message Zoom in More to resize one formatted message or save the zoom level for this device. Settings → Reading lets you set the default zoom and choose whether wide messages fit the screen.

  In the Swift iPhone and iPad composer, type `/` at the start of a paragraph to choose a block style or attach a file. Type part of a command to narrow the list.

  The Swift client compares dates, times, amounts, numbers, links, addresses and quotes in a proposed rewrite with the selected Draft text on the device. Editing the Draft retires the suggestion, and accepting it registers one undoable edit.

  The iPhone and iPad reader shows the meeting time, organizer, location and invited mailbox above the message. Responses use the mailbox that received the invitation.

  The Swift export service can save cached mail as readable EML files with a JSON manifest. It requires confirmation that the files will be unencrypted and never requests missing mail from a server.

- 70d9801: Privacy & Data says that images sized like tracking pixels are never loaded, which matches the size check (#1995, #4290).
- 679c5cc: Keep helpers and types used only within their defining files private. The shared package entry points and client behavior stay the same (#4297).
- 0cfa053: The Swift clients share saved mailbox history, folder routing and sync status. Each window can reveal older mail independently. A Gmail pause no longer hides a storage failure in the combined status.
- ff147e9: The Swift Gmail reader can open a newly arrived message and keep its body and attachment list in the encrypted cache for offline reading.
- 1925652: Update Expo to 58.1.4 and align its dependencies with `expo install --check`, including `@expo/ui` 58.2.0, Expo Router 58.1.1 and React Native Worklets 0.13.3.
- 8b602a9: In the Swift iPhone and iPad Settings, Trusted Devices end their rows with the same chevron and spacing as the approved design and the other Settings pages. On iPhone, so does the list of pages, the Tracking Pixels row takes the approved height, the values in Export take the app's secondary text color in Dark, and storage and export details grow to the full system size with larger text.
- 25a4fea: On the Swift iPad client, the message list is as wide as the approved design. On iPhone and iPad, the pages with one Try Again button, the iPhone message header and the gaps between Settings groups match it too (#4346).
- 25a4fea: On the Swift iPhone and iPad clients, the reader's toolbar has a **Move to…** button, and the symbols in the More menu take the approved gray (#4346).
- 794aac8: The Swift engine can move a Gmail message into a folder of an iCloud or other IMAP mailbox in the same Profile. It copies the original message unchanged, with its read state, star and date. It moves the Gmail message to Trash only after the copy arrives. An interrupted move resumes without making a second copy. Undo returns the message and moves only that copy to Trash. The Move pickers will list these folders in a later release.

  Filing a Sent copy on an IMAP server now keeps every byte of the message, including 8-bit text that is not UTF-8.

- 5fbe584: VoiceOver reads each mailbox in the Swift mailbox list by its address, without the decorative tray icon.
- 7442d51: The Swift client reads its Keychain items in the background at launch and keeps them in memory, updating them on every write, so sending, Drafts, preferences and push wakes usually read them without waiting on the Keychain on the main thread. iOS drops that copy while the device is locked and reads the items again in the background after unlock; a read in the moments before that finishes, such as an early push wake, still queries the Keychain. The Swift client also looks up notification sounds and prepares the synthetic pilot off the main thread, and reads its interface text once per launch rather than for every window.
- d6a81a0: Cancelled mail work in the Swift client stops promptly. A cancelled action, category change or message read leaves its queue at once instead of waiting for the work ahead of it, and a refresh or history download stops when nothing waits for it any more. A cancelled search of saved mail no longer returns a partial result, and push wakes and remote image requests end their timers when they finish.
- c8ae8c0: A mailbox or sync store that cannot be read is no longer mistaken for an empty, deleted or disabled one. Saving a synced Draft reports a failed check instead of treating the Draft as deleted, and adding a mailbox stops when the saved sync keys cannot be read. A mailbox whose sign-in was refused asks for it again even when the first attempt to save that request fails. In the Swift client, background delivery retries a failed Outbox read, a locked device pauses Mail Assistance without losing its settings, an open Draft moves to its conflict copy only once the move succeeds, and unreadable notification rules post nothing. With error reporting on, the Swift client records a fixed code for these failures and no mail content.
- a7f7631: A push registration that fails while its mailbox watch is being renewed is tried again at the next check instead of waiting for the next renewal. In the Swift client, a failed push registration or background refresh request is made again when the app next opens. With error reporting on, the Swift client records a fixed code, and no mail content, when one of these requests, a new-mail alert, a Draft reminder or the badge is refused.
- 115df74: A sign-in token whose contents cannot be read is now refused as an invalid identity instead of failing as unavailable. In the Swift client, a Gmail Sent lookup whose reply cannot be read leaves the message's outcome unknown until the next check, as Microsoft's already did, instead of repeating the lookup every 30 seconds. Neither sends the message again.
- 5285eca: The Swift Inbox, Reader, Composer and command palette take their visible and spoken text from the shared catalogs. English wording is unchanged, and counts follow the interface language's plural and number formats.
- 7d7987b: In the Swift client, a file that cannot be opened from the composer's file picker now shows the composer's "files not ready" notice instead of doing nothing. The shared theme adds `dockShadow`, the shadow above the Mac composer docked over the reader.
- 15f5930: In the Swift client, text directly followed by a combining mark or joiner is now handled like any other: a slash or colon in a Downloaded Attachment's name is always replaced, a line break in composed or quoted text always starts a new paragraph, and an HTML entity in a Gmail preview is always decoded.
- b53bfc0: In the Swift client, Draft, Thread, mailbox connection and IMAP session identifiers now have their own types, so one cannot be passed where another is expected. Stored documents and Private Sync records keep their format.
- c4a4b04: In the Swift client, mailbox and Mail Template rows and the selected mailbox follow their mailbox or template instead of a list position, and a Mail Template carries its stored identifier.
- ab59b90: The Swift Mac composer body scales with AppKit's preferred body size, which macOS 27 keeps at its default for apps, so the body stays 15 pt there today. At the accessibility text sizes attachment names, the iPhone Inbox title, the Inbox filter addresses and the iPad composer's From address wrap instead of truncating, and the iPhone composer shows the From address on its own lines below From. Text that joined pieces, such as the composer's From pop-up at the usual sizes and Try Again — Discard Draft, now comes from one catalog string each. English wording is unchanged.
- cae269d: In the Swift iPhone and iPad client, replace your Recovery Key from Settings → Account & Devices. After you sign in again, the app shows a new key, and your previous one keeps working until you enter the last four characters of the new one. If the request gets no answer, the same new key stays on screen and Try Again finishes the replacement. You can replace only a Recovery Key you have confirmed.
- 853dc86: In the Swift iPhone and iPad client, verify an alias that your provider doesn't list. Open Settings → Email Accounts and choose Verify… under Sending Identities. The app sends a message from the address to itself, and you enter the code from it. The verified alias then appears under Sending Identities and in From. This works for iCloud Mail, Microsoft 365 and other IMAP accounts. Gmail aliases still come from Gmail's own settings.
- 8b2046b: In the Swift iPhone and iPad client, Privacy & Data now has Storage & Export. See how much space downloaded mail takes in each mailbox and clear the downloaded copies. Export the text of mail already on the device as MBOX or EML files, without a network request. Each export goes to a new folder in On My iPhone or On My iPad › Unwired Mail. The files aren't encrypted, and attachments are not included.
- c06b8fe: Bring the Swift Mac composer up to its approved design: a formatting bar, the recipients and Subject at the bottom, and a single title bar in the New Message window.
- 7df2f5e: In the Swift Mac client, the Profile menu shows each Profile’s icon, providers, unread count and whether it needs sign-in, and creates a new Profile. Settings › Profiles lists the providers of each Profile, adds Profiles and changes a Profile’s name, color and icon. The changes sync to your other devices, end-to-end encrypted.
- b47ba94: In the Swift Mac client, the reader's More menu offers Export as PDF…, Move to Spam with Undo, and Message Zoom… with its current level. Message Zoom… opens a panel to zoom the open message or use its level for all messages. The notice with Undo after a change now shows above the Search bar, not behind it (#4381).
- 165a953: In the Swift client on the Mac, Drafts shows overdue and upcoming Send Reminders, with the Drafts that need attention first, and says when notifications are off. One click shows a Draft in the reader; a double-click, Return or a click on its text edits it. The Outbox says why a message was not sent and offers **Edit Draft**, **Try Again** and **Delete**. Try Again sends the message as a new attempt with Send's checks and its Undo time. Deleting a message, and any action on one whose delivery is unknown, asks first (#4382).
- cb92d86: In the Swift client, choosing Discard on “Recover unsaved message?” for a new message no longer leaves an empty “No subject” Draft in Drafts or syncs it to your other devices. A Draft saved with content returns to its saved version, as before, and a Draft open in another window, or changed on another device that this one has received, stays (#4386).
- eb5c88f: In the Swift client on iPhone, iPad and Mac, opening an unread message marks it read, as its Mail Profile's Mark as Read setting says: Immediately, the default, After 2 seconds with the app in front, or Manually. It makes the same change as Mark as Read for Gmail, Microsoft and IMAP mail, without a notice, and keeps the latest notice and its Undo. Mark as Unread stands while the message stays open, in every window (#4387).
- c355f84: In the Swift client on iPhone and iPad, a new mail notification or an `unwired-mail://` message or thread link opens the message even when it is older than the first Inbox page or has since been archived or moved, for Gmail, Microsoft and IMAP mail this device has saved. For IMAP moves made on this device, the app follows the message to its new folder. After another app moves it out of the Inbox, a notification or message link can open it when the device finds one matching saved copy (#4447). The reader's actions follow the message's current folder, and the Inbox list loads no extra pages (#4388).
- 745b64a: The Swift Mac Move picker lists the folders of the Profile's other mailboxes, such as iCloud, under their own heading, in every view. Choosing one moves the Gmail message there, and the notice offers Undo. If the server refuses the move, the Inbox shows "Couldn't update Inbox". It also shows that line while any change, a move included, has stopped and waits for someone to act. The Mac sidebar now names an iCloud mailbox iCloud instead of IMAP.
- 1d2c97e: The Swift iPhone and iPad Command Palette's Move to… now opens a picker; on iPad it is drawn as the Mac's. It lists the message's own folders, then the folders of the Profile's other mailboxes, such as iCloud, each under its own heading. Choosing one moves the message, and the notice offers Undo. On iPhone that notice now sits above the search bar, where Undo can be seen and tapped; before, the bar covered it (#4456). If the server refuses a move into another mailbox, or the move stops until someone acts, the Inbox shows "Couldn't update Inbox".
- 027432e: Move to another mailbox now works between every pair of Gmail, iCloud or other IMAP, and Microsoft mailboxes in the same Profile. Gmail and Microsoft messages, and IMAP messages, can be moved, and the Move pickers list Gmail's Inbox and labels as destinations. A Microsoft work or school mailbox is listed as a destination only once its tenant administrator grants the app `Mail-Advanced.ReadWrite`. The app asks for it once per session without a prompt and never during sign-in. Personal Microsoft accounts cannot hold it. Microsoft's import of a moved message uses Graph's beta `importMime` API and takes messages of at most 3 MB. The copy keeps its read state, and its received date becomes the time of the move. A Gmail mailbox that already holds the same message refuses the move, so nothing is duplicated or merged.
- 72fe216: The Swift Mac client can send from verified aliases. New Message uses an alias chosen as the Profile's default, From lists each mailbox's verified aliases under the Profile's name with their provider, and Reply and Reply All use the alias the message was sent to. A Draft from a verified alias no longer shows a warning.
- 3009866: On the Swift iPhone and iPad clients, Forward no longer creates a Draft without the original files when a message's attachments are unknown, as for some Microsoft mail opened offline. It says that the attachments couldn't be checked and to open the message again online (#4396).
- 7fedce7: When a mailbox is added, removed or moved on the Swift iPhone and iPad clients, the text of every open composer is offered back, even if its window closed or was in the background. If two iPad windows show the same Draft, the newest text is offered. On every Swift client, a second mailbox change or a device lock right after the first change no longer loses that text (#4397).
- 2fb41c2: The Swift clients never offer back a Draft that is being discarded, even when mailboxes change before the Discard finishes. If the Discard fails, the last saved edit is still offered. On the Mac, the Command Palette's Move picker says No longer available when its message leaves the reader (#4399).
- 567c2de: The Swift Mac sidebar counts unread mail beside a Gmail label or Microsoft folder whose view this device has saved, as the React Native sidebar does, and the counts no longer wait for an Inbox to be on screen. A folder whose last read failed shows a warning in place of its count. An IMAP mailbox lists its folders even when the server cannot move messages, and leaves out the folders Favorites already lists, such as its Trash.
- d3ec9d3: In the Swift Mac client, the Inbox and Settings sidebars are an inset glass panel with the window buttons inside it, as in the approved design. The Inbox panel also holds Hide Sidebar. A window at most 900pt wide hides the Inbox sidebar until it is widened, and the fade behind Search no longer covers the sidebar. The Swift iPad Inbox sidebar is the same panel, below the status bar and with Hide Sidebar inside it.
- 2e8ad8a: The Swift iPhone reader's Back shows the mailbox's unread count on a disk beside its chevron, in one button, instead of in a second circle next to it.
- c59baee: In the Swift iPhone and iPad client, a new account now shows its first Recovery Key after you connect a mailbox. Copy it or save it to Files, then enter its last four characters to open the Inbox. The key stays on screen after a relaunch until you confirm it, and it is hidden while the app is in the background. Replacing the key, approving a device and removing a device work once it is confirmed.
- 2ea71ce: Stop showing an unconfirmed first Recovery Key in the Swift clients once a sync finds that another device replaced it. The old key can no longer recover the account, so the device deletes its copy and the Inbox opens (#4424).
- 7318793: In the Swift client, the highlight in the composer's Slash Command Menu, attachment actions and the paragraphs of the Mac Draft and Outbox previews follow their element instead of a list position. A saved message body that lists two attachments at the same place is refused as damaged.
- 2d75e5f: At the accessibility text sizes the Swift iPhone composer shows its title in small text instead of only "…", and touching and holding it shows it large. The iPad composer's Send button leaves space around its label at those sizes, and on both a long address in To, Cc or Bcc wraps without a hyphen that is not part of it (#4435).
- a02d72f: The Swift Mac reader's More menu, View menu and Command Palette now offer Show Original Message. It opens the message's exact source as plain text in its own window, with Copy Source. The source is downloaded when the window opens, loads no remote content and is never saved.
- dacfd5e: In the Swift client on iPhone, iPad and Mac, choose when opening a message marks it read for each Mail Profile in Settings › Reading. Choose Immediately, After 2 seconds or Manually. Offline changes sync with your other devices when you reconnect.
- 5edfa12: On iPhone, iPad and Mac, the Swift client keeps an `is:unread` search result open when it marks the message read or you choose Mark as Read. The row stays in the results until you leave the message or change the search (#4445).
- d337e09: On iPhone and iPad, the Swift client can open an IMAP message from a notification or message link after another app moves it out of the Inbox. If the device cannot identify a single saved copy, it opens nothing (#4447).
- 9ac3218: In the Swift client on iPhone and iPad, a pending mail lookup no longer interrupts a newer selection. Messages opened outside the Inbox list keep their reader actions available when other mail changes (#4449).
- f407f67: The Swift Mac Inbox now shows which mailbox and message need attention when a change stops. Retry checks the provider again. Discard restores a message moved between mailboxes and leaves any copy already at the destination. An unconfirmed IMAP move stays blocked if the server cannot verify it.
- 47f79ee: On iPad, press V on a hardware keyboard to open the Swift Move picker for the open message. The shortcut leaves typing in Search, the composer and the Command Palette alone.
- 797733e: The Swift Mac, iPhone and iPad clients now sync message Categories, corrections and the Mail View configuration between Trusted Devices, end-to-end encrypted. The apps do not show them yet.
- a1a70fd: The Swift Mac, iPhone and iPad clients now sort new mail into People, Invites, Orders, Newsletters & Promotions and Flights on the device. Categories stay encrypted on the device, and the apps do not show them yet.
- 05bd6bc: Opening a Gmail label or Microsoft folder in a Swift Mac window now saves its view and reads it from the provider while the connection is online, as the React Native client does, so the sidebar counts the label's unread mail. Later synchronizations keep up to eight saved views current. A view Gmail cannot read marks only its folder, keeps its saved rows readable and no longer stops the Inbox synchronization.
- 30a8d29: In a short window of the Swift Mac client, the sidebar's rows no longer show through Drafts and Settings. Every row scrolls above them, moving through the sidebar with the keyboard keeps the focused row in view, and choosing a mailbox no longer sends the sidebar back to its top (#4479).
- 7f51ade: Opening other Gmail labels or Microsoft folders in a second Swift window no longer clears the first window’s mail. Syncing Microsoft folders also preserves the order you opened them in.
- 48dc47c: In the Swift clients, a Send Reminder no longer notifies under a Mail Profile that no longer owns the Draft's mailbox, which could show the Draft during its current Profile's quiet hours (#4490).
- 79bc55a: On iPhone, iPad and Mac, Mark as Read and Mark as Unread in the Swift client do what the menu says when the message's read state changes while the menu is open, for example because the mailbox refused to mark the message read. A choice that needs no change leaves the notices on screen (#4491).
- ea1ff83: On the Swift Mac client, switching to Drafts or the Outbox no longer marks the message left behind as read. Coming back to it starts the 2 seconds again (#4492).
- 3f0142b: The Swift clients no longer show an empty or partial Drafts list when they cannot read which Mail Profile a mailbox belongs to. The list says that Drafts could not be loaded, and the stored Drafts stay unchanged (#4494).
- 0d0f0c4: Searching in the Swift clients now also asks the mail servers. Their matches appear under From mail servers, the list shows Searching until every server answers, and No Results appears only when neither saved mail nor a server matches. A mailbox whose server could not be searched says why, with Try Again.
- 557e7e1: Show Archive and the other message actions at once in the Swift clients. Undo and the next action no longer wait for the mail server's reply, and a second Archive during a slow reply is no longer lost. If this device takes a moment to save a change, the list says so, and a change it cannot save returns the message.
- 4e231b8: Undo in the Swift clients now stays available after you start, edit, clear or close a search in the same mailbox. Before, the first letter typed in Search took it away.
- d9dd8df: A device that was removed from the account now closes its mail windows even when deleting the saved mail fails at first. The deletion is tried again the next time the app restores the account.
- d589ccc: Update Expo to 58.1.5 and align its dependencies with `expo install --check`, including `@expo/ui` 58.2.1 and Expo Router 58.1.2.
- f77a459: A search in the Swift clients offers More from Mail Servers when a mail server has more matches than it sent. The next matches join the list, and a page that fails can be asked for again (#4574).
- 8113b38: Remove a revoked device's account as soon as the Outbox checks its mailbox in the Swift clients, even while Drafts are synchronizing. That overlap could skip the check until a later retry and delay a queued message by 30 seconds.
- d82b443: In the Swift clients, To, Cc and Bcc no longer keep an address after it becomes a recipient, so adding a second address no longer shows a false "Already added". On iPhone and iPad, Return after an address keeps the keyboard open for the next one (#4601).
- c689f00: The Swift iPhone and iPad composer follows its approved frames. Recipients are tokens that a tap, or Delete on a hardware keyboard, removes, Subject, To and Cc have right-aligned labels, and the iPad keeps them at the bottom. The iPad has a format bar and the iPhone a Format panel, both with a Link Editor. Attach Photo and templates are in the iPad bar and in the iPhone Add files menu.
- 567a723: One Outbox message from a mailbox whose Mail Profile is not available no longer affects other mailboxes in the Swift clients. On Mac, Drafts and Outbox load again in every Mail Profile. On iPhone and iPad, invitations in other IMAP mailboxes can be answered again. Only that mailbox's messages are hidden until its Mail Profile is available again, and they stay stored (#4611).
- 5d41043: One mailbox whose Mail Profile is not available no longer stops mail for the whole Product Account in the Swift clients. The other mailboxes load, sync and send. That mailbox keeps syncing and sending too, but no Mail Profile shows its mail, badge count or alerts until its Mail Profile is available again (#4633).
- 04b71c2: In the Swift Mac client, the Command Palette's "No matching commands" and "No longer available" lines use the palette's secondary text color, so they are readable in Light and Dark (#4643).
- 10a3bad: Suggested replies, Writing tools results and summaries no longer show a literal `\n` where a line
  break belongs, or extra backslashes before quotes and in paths. A `\n` the person wrote, as in
  `C:\new`, stays as written (#4650).
- fe3bf7b: Name each message's mailbox on its own line in the Swift iPhone and iPad views of several mailboxes: Gmail or iCloud, or the address when two mailboxes share a provider. While adding the first mailbox, Back on iPhone and Cancel on iPad sign out of this device after a confirmation, which for a new account includes confirming its Recovery Key, and iPad shows the setup sheet over an empty Inbox. Sign In Again shows only when setup was interrupted or the account could not be verified.
- 9571a00: The Swift iPhone and iPad message rows show the Pin in the warning color and a paperclip for attachments beside the time, and VoiceOver reads the attachment too. In the Command Palette, Move to… ends in a chevron, and on iPad also shows its V shortcut. The lines in Filters and the provider list, the spacing of an iPad invitation and of Add this device, the space between paragraphs in plain messages on iPad, and the top of the iPhone's swipe hint match the approved design.
- 774249d: On the Swift iPad client, the heading of an Inbox says how long ago it was last updated, after the unread count (#4658).
- 2436755: On the Swift iPhone client, Previous Message and Next Message in the reader open the message above or below in the list, unless the list is beside the reader (#4658).
- 4cc0584: On the Swift iPhone and iPad clients, Settings › Notifications offers Preview Sample Notification, which shows a notification with the Lock Screen and sound choices of the device (#4658).
- 5550e94: Keep the highlighted command in view in the Slash Command Menu on iPhone and iPad while moving with the arrow keys, and when the keyboard or rotation resizes the menu.
- 28c0e41: In the Swift iPhone and iPad client, the message menu lists every attachment when names repeat. Rows with the same name add their size and position, such as "4 KB · 1 of 2".
- 11c9a69: In the Swift clients, the Command Palette draws the approved frames' shadow on the Mac, iPad and iPhone, at every panel height, in Light and Dark (#4667). The shared theme's `macPaletteShadow` and `ipadPaletteShadow` are gone; the Mac and iPad palettes use `macMenuGlassShadow`.
- 29e2d02: In the Swift clients, After 2 seconds starts again when you leave the app just before the 2 seconds end, also when the app is busy at that moment. Before, the message could be marked read anyway.
- 95bc5af: The Swift iPhone, iPad and Mac readers show every saved message of the open message's Thread, newest first, with received and sent mail together. On iPhone, older messages wait behind an earlier messages button (#4680).
- d763316: Show the Outbox in the Swift iPhone and iPad client. While a Mail Profile has a message that waits, failed or may have been sent, Outbox follows Sent in Mailboxes and the sidebar with a count. Each message says where it stands and offers the Mac's actions: Undo or Edit, Try Again and Delete. A message with an unknown outcome is never sent again without asking, and an Outbox that cannot be read says so.
- 013703a: On the Swift iPhone, iPad and Mac clients, Welcome and Settings › Privacy & Data show the error reporting choice and Delete My Error Reports. An updated device keeps the choice or deletion request it had (#4689).
- ed12e6a: Offer the provider's star in the Command Palette on iPhone, iPad and Mac. With a message open, choose Star, or Remove Star when it has one. Microsoft mail has no star, so the palette leaves it out there.
- 8fd8fe5: Keep a message out of an IMAP history page that did not ask for it. When another client changed a message's flags during the download, the history could save that message twice, once without its sender and subject. One such change no longer makes a read fail or lose the Thread and attachment details of its messages.
- b797d11: On the Swift iPhone and iPad clients, an open message lists its recipients without naming the mailbox it arrived in, which its All Inboxes row still names. The iPad Inbox leaves more room above each day, and the iPhone Inbox title and its subtitle take their approved line heights (#4695).
- ff89f4b: In the Swift app on iPhone and in narrow iPad windows, the section titles in Mailboxes leave the approved space above each list (#4699).
- b1b7a1e: Keep the reader's background behind a message on iPhone and iPad while its body loads. In Dark, the body no longer shows as a black rectangle first.
- 51d5024: On the Swift iPhone and iPad clients, a finished sign-in opens the next page instead of staying on Sign In (#4712).
- 09a2712: The Swift Mac app opens its first Inbox in two steps, which shortens the main-thread stall at launch (#4714).
- 8bafd81: The Send button in the Swift iPhone composer has a name for VoiceOver. The name was on the arrow inside it, so the button itself had none. On iPhone and iPad, the To, Cc and Bcc fields keep their names after a recipient is added.
- fdbe3b3: Browse every mailbox in the Swift iPhone and iPad client. Mailboxes lists All Inboxes, Pins, Sent, Archive, All Mail, Spam and Trash, then each connection's Inbox and folders with unread counts, and switches Profiles. A relaunch reopens the same mailbox and message. Unread counts and failed-folder marks now follow every mailbox while another one is shown, on Mac too. A message opened from a folder, Pins or Search keeps working while its mailbox synchronizes, instead of asking to try again.
- c74c5f9: Move mail out of Trash and Spam in the Swift clients. Move to Inbox replaces Archive for mail in Trash, and Not Spam replaces Move to Spam for mail in Spam, where the provider allows the move. Not Spam returns the whole Thread and offers Undo. On iPad, the toast for the last change now sits above the search bar, which covered it.
- 972ec5b: Show Sync Status in the Swift clients. A capsule above the search bar shows update progress, mailboxes that need attention and Gmail's pauses, and opens details for each connection with its own Try Again. On Mac a pause shows at the foot of the sidebar, and on iPhone in Filter's place. Pulling down the list and Try Again now ask the provider again on iPhone and iPad.
- b40aa2d: When switching back to the Expo app on iPhone or iPad, remove temporary attachment previews and exports left in separate Swift storage. Saved drafts and Outbox messages stay in place.
- 09423fb: A message opened while another one with large images is being forwarded with its files shows its own images, instead of placeholders until the files finish downloading.
- 09423fb: A Gmail sender whose display name holds an escaped quote, an angle bracket or a comment shows by name with its address, instead of the whole raw header, so **Block Sender** is offered and an existing block takes its mail. A header that names several senders still offers none to block.
- 09423fb: Logs name the reason when an IMAP server refuses or lacks a command, or the connection drops during a change, instead of "unrecognized code".
- 09423fb: An attachment in an IMAP message keeps its name when the sender encoded it, as most do for names outside ASCII, instead of showing **attachment** or raw encoded text. An inline file named only that way is listed too, even when its name cannot be decoded, and is not downloaded ahead of time.
- 09423fb: An IMAP message whose body part carries no headers shows all its text, instead of losing everything up to the part's first blank line.
- 09423fb: A search on an IMAP mail server that ends just as the app returns to the foreground keeps its results, instead of saying nothing was found. Results from a folder the server has since renumbered no longer stay on screen.
- 09423fb: Signing in from an invitation card, after Gmail or Microsoft refused a changed answer, shows the response that was already delivered instead of an unanswered card, so choosing it again sends nothing.
- e00133f: A meeting invitation that names its time zone, as Google Calendar, Outlook and Exchange write them, shows the right time on the Expo iPhone and iPad app and the React Native Mac app, and a weekly series that ends after a number of meetings no longer freezes the app.
- 09423fb: A Gmail or Microsoft invitation response whose delivery is unknown stays unknown when **Respond Again…** is refused, finds no connection or needs a new sign-in, so the next choice still asks before a second response can reach the organizer.
- 09423fb: Pressing All Inboxes in Edit Favorites on the Mac no longer saves a change, so it can't bring back a row you hid on another device.
- 1f87b84: The Swift Mac sidebar lists Favorites (All Inboxes, Pins, Sent, Archive, All Mail, Spam and Trash), each mailbox's Inbox, folders and Archive, and Saved Searches, in sections you can collapse. All Inboxes and each Inbox show their unread count, and a window reopens in the view it showed.
  Message rows show a Pin and an attachment paperclip beside the time. Refresh moves to View ▸ Refresh (⌘R).
  With Mail Assistance on, the reader offers Summarize and shows the on-device Summary card, in All Inboxes too.
- 40a2b05: The Swift Mac client keeps each Inbox window’s Profile and selection separate.
  It shares delivery across windows and checks for unsaved edits before closing a Draft or quitting.
  Search keeps keyboard focus as results load. Gmail’s Move picker identifies the current Inbox and offers Archive.
  The Profile menu lists Profiles directly. More offers Print, Mark as Read or Unread and Move to…. Keyboard Shortcuts lists the main shortcuts. The composer covers the Search bar.
  A sent Draft’s Outbox row shows its delivery status and Undo. ⇧⌘A attaches a file.
  Text you are still typing when a mailbox is added or removed is kept and offered back.
- 33f0b5e: Open sign-in on a fresh Swift Mac installation, resume device approval and Gmail setup after a restart, and keep unreadable account data protected.
- fd4980d: Only one app process can open local mail for writing. Startup pauses when another process owns the encrypted store, a required database key is missing, or a saved registration or mail document is incompatible.
- 0302409: Refresh dependencies to the latest compatible versions: Effect 4.1.5, Convex 1.51, jose 6.2.18, i18next 27.2 and react-i18next 18.0, parse5 8.1, the CSS parser 4.0.3 and Tiptap 3.34 in the Draft editor page. The Mac app moves to React Native macOS 0.83, with React Native 0.83.10 and React 19.2, and to WebView 14.0.1, the version iPhone and iPad use. In Effect 4.1 a request that waits for a lock can no longer take a free lock ahead of an earlier waiter, so a history backfill step in a Gmail, Microsoft or IMAP Inbox now steps aside for any Inbox request that is waiting, such as a synchronization, a change being sent or Discard Change, so a history read no longer delays them. Each tagged error class now carries a type brand, so another class with the same fields no longer type-checks as it.
- 64181bd: Preview rewrites, generated text, suggested replies and translations in the Swift
  composer on iPhone and iPad. Check changed details before accepting a rewrite
  and undo an accepted result in one step.
- 7a31113: Keep a message that the provider is known to have accepted in the Outbox until that answer is saved. While the app keeps running, Edit Draft, Try Again and Delete can no longer return or remove it in that time, so they cannot cause a second send. After a restart the app checks Sent again, and a message it cannot find there still offers these actions with a warning.
- 1a12be9: In the Swift clients, a Gmail sender whose display name holds an angle bracket, an escaped quote or a comment shows by name with its real address, so blocking the sender matches its mail. A header that names several senders gives no single address to block (#4729).
- e292ec6: Declare all four iPad orientations required for multitasking in Swift TestFlight builds.
- 92dde79: In the Swift app on iPhone, iPad and Mac, a message with a folded header or a malformed header parameter, such as a trailing semicolon or an unquoted file name with spaces, opens with its text and lists its attachments.
- be9fe3e: Add Writing tools to the Swift Mac composer. Rewrites, generated text, suggested
  replies and translations show their progress and result above the Draft, and
  change it only when accepted. One Undo restores the Draft.
- 1a12be9: In the Swift Mac composer, **Format › Increase Indent** (Command-]) and **Decrease Indent** (Command-[), and Tab and Shift-Tab in a list, move the selected list items in or out within three levels. One **Undo** takes the change back (#4729).
- c65534b: The Swift engine handles invitation replies, confirmed unsubscribe requests,
  attachment export and message printing for the Apple clients. Both maintained
  clients preserve the unsubscribe retry window when reopening Swift mail.
- 91e3c59: On iPhone and iPad, Notifications shows which Quiet changes are waiting to sync.
  If two devices changed the same setting, compare both versions and choose which
  to keep. Until then, either version can silence an alert.
- b40aa2d: Show sign-in on iPhone and iPad when no account is saved, even if private mail storage fails to open. When an update can’t open existing mail, explain the failure and offer separate storage without deleting earlier drafts or pending sends.
- c2267c4: Allow internal TestFlight builds of the Swift iPhone, iPad and Mac apps.
- 9331ce1: Open sign-in on iPhone and iPad without creating a mailbox cache. Only ask to unlock the device when iOS reports protected data is unavailable.
- b2aa3f3: Edit signatures and templates in Swift Settings, use them when composing, and choose the app appearance and message list layout.

  When Try Again or switching back to a sender confirms there’s no signature, Undo and Redo keep that result so reopening the draft leaves it unsigned.
