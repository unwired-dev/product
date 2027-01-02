# @private-email/mail-core

## 0.2.0

### Minor Changes

- ce04f2c: Message dates follow the device's time zone instead of UTC. The reader's header on Mac and iPad
  says `Today, 8:12`, `Yesterday, 8:12`, `Sun 11 Oct, 21:14`, or the date with its year, in the
  interface language's conventions; iPhone's compact header names the day as its list row does.
  VoiceOver reads the full date and time. Message rows, the list's day dividers and Only Mail from
  Today use the same day, which changes at local midnight and with the device's time zone. The
  native language settings now report `timeZone`, and `messageDateSections` and `filterMessages`
  take it. A response still quotes a full UTC date for a message without a Date header (#2102).
- 3f2363b: IMAP invitation responses can go through the Outbox: `imapInvitationResponses` admits an Accept, Maybe or Decline to the Outbox from the invited IMAP mailbox, where it waits out the Undo Send Window (`waiting`, then `queued`) and **Undo** takes it back without creating a Draft. The Outbox's new `respond` hands it to SMTP once and files its Sent copy; when the mail server accepts it, the response is recorded in the mailbox's cache, which the IMAP Inbox's new `recordResponse` and `responses` keep, so it shows after relaunch. A refusal reads as **Not sent** and the next choice replaces it; an unconfirmed handoff stays **Delivery unknown** and is never resubmitted, and **Check Again** looks for it in Sent. Outbox entries carry the response's invitation in `invitation`. No client shows these states yet (#2439, part of #1279).
- d0534ac: Mail-core owns how a window lists a mailbox's folder: `listedFolder` picks the chosen IMAP folder
  or Gmail or Microsoft view, falls back to the Inbox and says when the choice was dropped, and
  `folderListing` gives that folder's messages, title, failure notice, limits and whether it has
  listed anything yet. The Mac, iPad and iPhone lists use them, with no change in what they show.
  `createGmailViewEntries` is removed (#2494).
- 0f25336: Each Trusted Device reports its kind and when it was last active in an end-to-end encrypted
  Trusted Device Record (ADR 0079). The Trusted Devices list in the registration snapshot includes
  the device in hand, marked `current`, and gives each device its reported `kind` and `activeAt`.
  On iPhone and iPad, Account & Devices lists every Trusted Device with its kind's symbol, its name
  and "This iPhone" or "This iPad" with Current Device, "Last active …" with the exact time, or
  "Added …" with a neutral symbol until the device reports. VoiceOver reads each row as one element
  with Remove as its action. The Mac still lists only the devices it can remove (#2607).
- 4fda2a6: Writing tools can now say when a rewrite needs clarification. A `needs-clarification` rejection from the native model reads as a text-free `{ kind: 'clarification' }` Draft assistance state for Rewrite, Expand Text, Shorten Text, Make More Friendly and Make More Neutral, and as `failed` for every other operation. On Mac, iPhone and iPad the composer shows the approved card: "Couldn’t rewrite this. Your Draft is unchanged — edit your original to make it clearer, then try again." It offers Try Again and Close and leaves the Draft and its Undo history unchanged (#2776).
- 07d0ee3: Add `createUnsubscribe`, the host's `unsubscribe`: a one-click request that ends `sent` is recorded on this device, sealed for the Product Account, for the Mail Profile that owns the receiving connection, with the list's Mailing List Identity, name and date but no URI, header or request body. `sentRequest` reads it for 14 days after the request, so the list's messages read as sent on that date and offer Unsubscribe again afterwards. Unsubscribe offers now carry the list's `identity` when their `List-Id` conveys a valid RFC 2919 identifier; an offer without one records nothing (#2823, part of #654).
- 361a4f3: Add the Outbox's `unsubscribe`: a confirmed `mailto:` unsubscribe offer becomes an ordinary message from the receiving Mailbox Connection to the offer's one address, with only its subject and body. It waits out the Undo Send Window, is sent and filed in Sent like any message, and leaves the Outbox at Undo without becoming a Draft. A receive-only or unauthorized connection sends nothing and reports `receive-only` or `authorization`. A subject holding a run of spaces is now sent in encoded words that keep it, instead of collapsing it (#2824, part of #654).
- 70e2779: Settings › Reading on iPhone, iPad and Mac offers **Mark as Read** for each Mail Profile: **Immediately** (the default), **After 2 seconds** or **Manually**. The reader marks Gmail, Microsoft and IMAP mail read on opening as the Profile chose, and the choice syncs to the Profile's other devices (#2829).
- ae1ee73: Synchronize each Draft's Send Reminder between the Product Account's Trusted Devices through Private Sync (#2830, part of #658).

  - Each reminder is a sealed `send-reminder.` record under an identifier derived from its Mail Profile's and Draft's, holding the Draft and Mail Profile identifiers, the due instant, the time zone and a random write identifier, never Draft content; a removal leaves a sealed tombstone. Native code adds `pullSendReminders` and `pushSendReminder`.
  - `createSendReminders` takes an optional `NativeSendReminderSync` and gains `synchronize`. A reminder set, changed or removed offline is published by compare-and-set once Private Sync is reachable. A removal wins over a concurrent change, and of two concurrent changes the first written wins, so devices converge on one reminder. Cancelling a reminder that has not arrived yet publishes its removal, and cancelling one Profile's reminder never touches another Profile's reminder for the same Draft.
  - The Mac and iPhone/iPad mailbox screens synchronize reminders when they open and when the app becomes active or goes to the background, so a reminder removed by Send or Discard on one device is removed on the others.

- 9322f52: Drafts now keep tables, with their header cells, merged cells and formatted cell
  text, through saving and reopening. The composers do not show a table yet, but
  editing a Draft's text, subject or recipients no longer removes it, and sent mail
  writes header cells as table headers.

  In mail-core, `DraftSchema.body` is a `TableDocument`; `textOf` gives the text a
  composer edits and `withText` writes an edit back without removing the tables.

- 972916c: The Tiptap Draft editor page keeps a Draft's alignment, list levels, text colors, backgrounds,
  font families and sizes through opening, editing and saving, and shows them as the current
  composer does, with Dark colors and per-level list numbering. Typing, Return, joined blocks,
  edits of a selection, marks and block kinds keep them as the current composer does; pasted HTML
  still carries none. mail-core's new `body-display` entry
  point holds `formatStyleOf`, `isListKind`, `listNumbersOf` and `markersOf` without a schema
  library, so the page can bundle them; `semantic-document` still exports the first three (#2884).
- 8dd9f59: Open composers show a Send Reminder another device changed (#2897, part of #658).

  - `createSendReminders` gains `subscribe`, which tells a listener after each change this device stores, including a reminder a synchronization pass took from another device, and after each synchronization, so a read that failed meanwhile is made again.
  - The Mac and iPhone/iPad composers read their Draft's reminder again on each change, so a reminder another device set, changed or removed appears in, changes in or leaves an open composer's banner as soon as this device synchronizes.

- 3c710f3: On the Mac, the body's @ also works in written text, where choosing a person replaces only the query with their given name, else display name, else address, and it lists people already in To, Cc or Bcc with their role, keeping that role and never adding them twice. `@private-email/mail-core` adds `bodySuggestionSections` and `recipientRole`, and `addBodyRecipient` takes the `name` it inserts in written text (#2976).
- 4e72a1a: A due Send Reminder now posts a notification on the device that set it, at the Show Sender and Subject level of that device and with no actions; changing or removing the reminder, or sending or discarding its Draft, withdraws it. `createHost` returns `followReminderNotifications`, and the native host module declares `scheduleReminderNotifications` (#2990).
- 2dd6518: On the Mac, a file that wasn't added keeps its copy while it can be tried again: its row names why, or says "Wasn't added", and offers Try Again, which adds the same file without a picker; while a file imports, the reason above the body names it and VoiceOver reads it as Send's help. Send's question names a received attachment that couldn't be downloaded (#2991).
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
- d6e84a2: A tap on a Send Reminder notification now opens its Draft in its Mail Profile on Mac, iPhone and iPad. Reminder notifications name their Draft (`draft`), and notification actions accept `open-reminder` with the owning Product Account and the Draft (#3036).
- 432b580: On iPhone and iPad, the body's @ also works in written text, where choosing a person replaces only the query with their given name, else display name, else address, and it lists people already in To, Cc or Bcc with their role at the row's trailing edge, keeping that role and never adding them twice. On the Mac, iPhone and iPad, people already on the Draft always follow the other recent people, once each, under their newest name from their mail, else the Draft's, and match either name. `@private-email/mail-core` drops `bodyRecipientSuggestions`, which `bodySuggestionSections` replaced (#3108).
- c66d1e5: A Microsoft Inbox's `saveOutOfOffice({ automaticReplies })` saves a change to the mailbox's automatic replies: only the named fields are sent, and without the `MailboxSettings.ReadWrite` grant the save answers `permission` and keeps the Inbox open. `saveOutOfOffice` now takes its change keyed as the read answers it, so a Gmail change is `{ vacation }` (#3124).
- b856a1a: Drafts record whether their signature is unedited, edited or kept, a Draft without that record counting as edited, and mail-core adds the rules for the From identity's signature: `withSignedSender`, which swaps an unedited signature when From changes, `withIdentitySignature`, `withEditedSignature`, `keepSignature` and `signatureChoice`. The mailbox list marks a connection whose signature cannot be read as `signatureUnreadable`, saved Profile state that does not decode reads as unreadable instead of failing the registration, and the native vault adds `signatureIdentifiers` (#3307).
- 5e23449: Gmail and Microsoft stores make one organizing change to several messages at once, each queued as its own pending change in order, with one notice and one Undo that returns every message.
- 5934029: On iPhone and iPad, a send of the shown Mail Profile that is refused or whose
  outcome becomes unknown shows a toast, "Message wasn’t sent" or "Sending status
  unknown", with View in Outbox. Mail-core's `outboxNotices` decides which sends
  each toast tells of, on Mac and mobile alike.
- 7c82211: IMAP stores make one organizing change to several messages at once, each saved as its own pending change in order, with one notice and one Undo that withdraws the moves the server has not received and moves back the ones it applied.
- 341a2fc: On iPhone and iPad, a send refused or left uncertain while the app is not
  active posts a system notification, "Message wasn’t sent" or "Sending status
  unknown", with nothing of the message; tapping it opens the sending Mail
  Profile's Outbox. Mail-core adds `followOutboxNotifications`, the host's
  `followOutboxNotifications` and the `postOutboxNotification` native call.
- 3484387: A selection across Mailbox Connections (`@private-email/mail-core/bulk-selection`) offers only the changes every selected message takes, asks each connection's store once for its part without waiting for the others, and reports one outcome while every connection's latest notice is still its part, with one Undo only when every part offers one.
- 599b193: A Microsoft message's row in the message list now starts its preview with the message's Outlook categories, as the approved #1684 frames draw it: "Travel · Planning — The offsite is confirmed…", or only the names when the message has no preview, and the row's VoiceOver label names them after the subject (#3608). Mail-core adds `messageRowPreview` for that line, and `messageRowLabel` reads a message's `labels`. Other rows keep their preview.
- 5b3ddf1: Favorites list **Pins** after All Inboxes on the Mac, iPad and iPhone: it lists the saved mail of the window's pinned Threads from every mailbox, and Edit Favorites shows, hides and moves it like the other rows (#3611).
- e1b63d9: Pins lists a pinned Gmail or Microsoft Thread this device has not saved, such as one pinned on another device that is older than the downloaded history: the Thread is read once from its provider and its messages open and offer their folder's actions like the rest. Offline, the list keeps what is saved and asks again after the next synchronization (#3713).
- b397d63: Applying a Mail Template now fills its built-in variables from the Draft: `{First Name}` and `{Full Name}` from the first To recipient's name, `{Profile Email}` from the From address and `{Today’s Date}` with today's date, in the subject and body, keeping the formatting of the variable each replaces. A variable without a value, `{My Name}`, a name in doubled braces and variables people add stay as written. `applyTemplate` now takes the Draft's From address, recipients and locale (#3724).
- 8c25620: A Mail Template can now propose To, Cc and Bcc recipients (`to`, `cc` and `bcc`, each refused unless its address is sendable), stored and synchronized with the rest of the template. `applyTemplate` takes the Draft's `cc` and `bcc` too and returns `recipients`, each proposed address once with the field it adds to or the Draft field that already `held` it, and the Draft's `to`, `cc` and `bcc` with only the new ones added. `sameContent` compares recipients as well (#3788).
- 1b79e9b: `@private-email/mail-core/introductions` finds who made an introduction in a received message (`introductionOf`) and plans Thank and Reply on its reply Draft (`thankAndReply`): the introducer moves to Bcc, the introduced person to To, and a thank-you line opens the body (#3803).
- fb83293: Add `@private-email/mail-core/saved-searches` and the host's `savedSearches`: each Mail Profile's Saved Searches (name, query as typed and the view searched) are stored encrypted on this device for the Product Account. `searches(profile)` lists a Profile's own, `save` adds or replaces one by id and `remove` removes one; a blank name or query and another Profile's id are refused. `MailViewSchema` is exported from `profile-windows` (#3865, part of #847).
- b0d0d36: Saved Searches synchronize through Private Sync: `createSavedSearches` takes an optional `sync` (with the new `NativeSavedSearchSync` native module), the host wires it, and `savedSearches.synchronize()` merges other Trusted Devices' changes and publishes this device's, renames included. Each listed Saved Search now carries `pending`, and an edit another device changed first stays as a `conflict` copy. Mail Template and Saved Search sync share one implementation. On Mac, each window's Saved Searches section reads them again after a pass on opening and on returning to the app (#3884, part of #847).

### Patch Changes

- f6bdbd4: When Gmail has expired a mailbox's history, the next synchronization asks Gmail again for each online search result and Show Latest message the app holds, and drops those Gmail deleted meanwhile: a search no longer lists a deleted message, and an older invitation stops offering **Show Latest** for a deleted newer revision. Results Gmail still has, and their open reader, stay (#1859).
- 2b6b0a2: Turning New Mail Notifications on or off, choosing an IMAP connection's Spam and Trash folders, and moving a connection to another Mail Profile are now refused as `profile-changed` when another device has since removed the connection and added it again, so a device that has not synchronized yet can no longer overwrite the new connection's switch, folder choice or owner. The store reports them as `notificationFailure`, `foldersFailure` and `profileFailure` (#1998).
- 22026ed: In a compact iPad window the reader shows the Command input in its navigation bar, beside Back
  with the mailbox's unread count, and the composer sheet ends its From row with the input as the
  command symbol alone (#2133).
  Composer navigation counts the leaves it allowed, so a command waiting on a closing composer can
  tell when another destination was chosen.
- 6d21e32: Error reports for a failed operation whose error carries no JavaScript stack, such as a failed HTTP/envelope response or an asynchronous native rejection, now include the bundle coordinates where the operation was requested. They are taken only while error reporting is on and reach PostHog marked as synthetic operation call-site context, not as the throw site (#2331).
- 643fe96: A Pin whose relocation after an IMAP move Pin storage refused, as while the device is locked, now follows its message once storage accepts writes again: the IMAP cache keeps the move, and the Inbox repeats it in order each time it opens, also after relaunch. A move answered while the cache itself was locked is held in memory until the cache reopens, so quitting before then loses it. The IMAP Inbox's `relocated` option now resolves whether the move was kept, and the Pins store's `move` keeps the moved Pin's date where its destination was pinned again (#2340, part of #2084).
- e662cb5: On the Mac, a search that matches nothing shows the **No Results** empty state, naming the scope and the query, and the subtitle reads "No results · Travel" for the searched folder or mailbox, or "No results · All Mailboxes" for several; while the mail servers are searched, skeleton rows hold their answer's place and the subtitle names the mailboxes searched, as in "Searching All Mailboxes…" (#2346, part of #2090). A Unified Mailbox now reports `unlisted` while a mailbox is opening or a folder has listed nothing yet because its first listing is still to arrive or failed. `inboxUnlisted` says whether a mailbox has listed its Inbox yet.
- 9b3b88c: With no message selected, the Mac and iPad reader shows only **No Thread Selected** (#2349).
- fd50bbb: Searching a Unified Mailbox such as Sent now settles on its results on the Mac, iPad and
  iPhone. Before, the list was rebuilt on every render, so the search asked again which results
  had saved bodies and never stopped re-rendering (#2355).
- e015cfb: A composer whose Draft update the store declines, as when its sender moved into another Mail Profile, no longer counts that version as saved: Save keeps the composer open and its recovery record stays. On the Mac, an idle Inbox window offers a recovery record once a mailbox moves into its Profile (#2373, part of #1989).
- e74502a: Composer recovery waits for a pending New Message and tries a refused record removal again (#2381, part of #1989).

  - iPhone and iPad no longer ask **Recover unsaved message?** while a new Draft is being created, so **Restore** cannot open a composer that the new message then replaces. The record is offered once that composer closes.
  - On iPhone, iPad and Mac, an open composer keeps a recovery record it could not remove and removes it with the next write. A removal that finishes after newer edits were journaled leaves their record in place.

- 6dcbd4b: IMAP Inboxes of one connection share their move receipts through the new `receipts` option (`createImapReceipts`), and `createMailboxes` keeps them for the connection's owner across an authorization gap, so a Pin follows its message through a move one Inbox answered while its cache was locked, or whose answer came after its Inbox closed, and a later move another Inbox made first. No move receipt is handed while a move of the connection waits for the server's answer (#2385, part of #2084).
- 1872d39: On the Mac, **New Label…** in a Gmail message's **Labels** menu opens the **Labels** popover in place of the name alert: type a name, and **Create “Acme” inside “Clients”** creates the nested label in Gmail and applies it, a listed label applies at once, and a name another label has in a different case offers **Use “clients/acme”** or **Edit Name** in a sheet. iPhone, iPad and Mac share the naming rules through `typedLabel` in `@private-email/mail-core/gmail-actions` (#2442, part of #1683).
- 16ef069: On the Mac, an invitation in an IMAP mailbox that can send offers **Accept**, **Maybe** and **Decline**: the response waits in the Outbox for the Undo Send Window with **Undo** and **View in Outbox**, then goes through the mailbox's own mail server, and the card names that server when it accepts, refuses or doesn't confirm the response. The Outbox shows the response in its own row with its meeting, choice and status, **Undo**, **Check Again** and **Open Invitation**, and no Edit. `invitationResponding` takes an IMAP mailbox's `server` from the new `imapServer`, and `outboxCopy` words an Invitation Response's status as a response (#2446, part of #1279).
- 4698039: An open online search stops listing a message once its provider confirms it deleted (Gmail's history or its expired-history check, or an IMAP change made on this device that moves it out of its folder or finds it no longer on the server), without searching again. The other results keep their order and their next page. IMAP Inbox snapshots now carry their held search results as `found`, as Gmail's do (#2451).
- dbb1218: An IMAP mailbox's open Sent folder now shows the copy the app just filed there, without a
  pull-down to refresh: once filing succeeds, the Sent folder saved on this device is read again
  before the message leaves the Outbox (#2454).
- 3b19eb2: On iPhone and iPad, the Send menu (a long press on Send) offers **Send Now**, "No Undo": it sends through the same Outbox checks as Send but without the Undo Send Window, with no confirmation. While a file is still being added, Send Now is dimmed and says "Waiting for <file> to finish". The Outbox's `send` takes a third `delay` argument, the Undo Send Window in milliseconds, which Send Now sets to 0 (#2457, part of #1674).
- 44a7672: On Mac, iPhone and iPad, when storage refuses Undo for a waiting IMAP invitation response, the invitation card says **Couldn’t undo your response** and the Outbox row says _Couldn’t undo. Still waiting to send._, each with an amber warning triangle and **Try Again** in place of **Undo**. The notice clears once the response stops waiting (#2462).
- c416829: On iPhone and iPad, **Outdent** and **Indent** follow the list buttons in the Format panel and the format bar, and a hardware keyboard's Tab and Shift-Tab do the same inside a list. Lists nest three levels deep, each change is one Undo step, and sent mail nests the lists. The Semantic Message Document's list blocks gain an optional `indent` (1 or 2), `listIndentAt` and `indentList` change it, and `listNumbersOf` counts numbered items per level (#2465, part of #1679).
- 17eb728: On iPhone and iPad a downloaded attachment's context menu is titled with its file name and offers **Save to Files…**, which saves a copy through the system document picker. The reader then shows a toast naming the folder and the copy's file name, with **Show** to open it in Files; cancelling says nothing, and when nothing was saved the reader says so and offers **Save to Files…** again (#2469, part of #1681). The inbox store's `saveAttachmentCopy` resolves the saved copy, `'cancelled'` or `'failed'`.
- b981eff: An IMAP invitation response the mail server accepted keeps reading as sending until it leaves the Outbox, while it files its Sent copy and records the response, so the cards on Mac, iPhone and iPad keep Accept, Maybe and Decline unavailable instead of offering a choice that would be ignored (#2470, part of #1279).
- 4a29bf4: Blocked Senders also keep each Mail Profile's Blocked Domains: a domain the person chose, with every subdomain or alone, and the exact addresses it lets through. New arrivals at a Blocked Domain move to Trash without a notification like a Blocked Sender's, and Blocked Domains synchronize through Private Sync in the Profile's existing record.
- 005823d: On iPhone and iPad, **Settings › Notifications** offers an **App Icon Badge** pop-up with **Off** and **Unread in Inbox**. It starts **Off** and stays on this device. With **Unread in Inbox**, the app icon shows how many unread messages this device lists in the Inbox of every open mailbox, updated as mail arrives, is read or is archived, also during background synchronization, and cleared when the choice is **Off**, notifications are turned off, the last mailbox is removed or the person signs out. Asking for notification permission now includes the badge; while notifications are off, the choice stays, dimmed (#2478, part of #1723).
- fb5b3a4: An inline image in a Semantic Message Document can carry a display `width` of 320, 640 or 1024 (Small, Medium or Large; Original without one). Formatting, typing, line breaks, Undo, cut and paste and storage keep it, and outgoing HTML gives the image that `width` while sending its original bytes. The Draft editor page carries the width and takes a `resize` command that sets or clears it for every use of one image as one undoable edit (#2487, part of #1735).
- 21ef44a: Gmail's usage limit (a 429, or a 403 for a daily or rate limit) now pauses a Gmail Inbox's synchronization instead of retrying at once: until the time Gmail named, or after a wait that grows with each limit in a row, keeping saved mail and changes made meanwhile. The Gmail Inbox state reports the pause as `limit`, with Gmail's time and the day's count. On iPhone and iPad the Sync Status capsule says **Gmail paused** with that time, and the connection's details keep **Try Again** unavailable until it (#2488).
- 9a7cf95: iPhone, iPad and Mac composers share one composer recovery journal from mail-core (#2492).

  - mail-core adds the `recovery-journal` entry point: `createRecoveryJournal` keeps an open composer's unsaved version in its recovery record two seconds after an edit and on return to the foreground, through an Effect-managed wait that disposing the composer cancels.
  - Recording, removal retries and Mac Quit waiting for removal behave as before.

- 41140eb: Gmail's usage limit on the grant verification that activation and refresh run (a 403 for a daily or rate limit, like a 429) now keeps the saved Inbox open from its cache instead of asking to authorize Gmail again. A usage limit's automatic resume first verifies that connection again, as a push wake does, so a connection whose verification met the limit synchronizes at Gmail's time; `createInboxStore` takes that verification as its `verify` option (#2502).
- 7f14b01: A Gmail push wake now verifies only the mailbox it synchronizes with its provider. It still checks the Product Account and this Trusted Device, but no longer refreshes every other connection's grant or logs into every IMAP server within the wake's 25 seconds. After a wake that launched the app, the other mailboxes open their saved Inbox until the next activation or background refresh verifies them; in a running app they keep the access they had (#2506).
- e49531b: A push wake that launches the app now opens the other connections' saved Inbox listings behind one Trusted Device revocation check instead of one per connection, through the native module's new `openSavedMailboxes`. An Inbox whose saved listing was skipped because another operation, such as an IMAP folder read or Retry of a blocked Gmail change, held it now shows that listing once the operation ends, so the App Icon Badge counts it. Both Inbox stores' `showSaved` take an optional open that several connections share (#2507, part of #1723).
- 4f84d5a: The concluded DeBERTa categorization spike is removed: the `categorization-spike` Mock Mail Session, its page on Mac, iPhone and iPad, the `@private-email/mail-core/testing/categorization-spike` entry point and the Core ML runner are gone. The reports remain the record (#2516).
- 768201e: On iPhone and iPad, touching and holding an inline image's row in the composer offers Small (320 px), Medium (640 px), Large (1024 px) and Original, with a checkmark at the current size, then Remove Image; VoiceOver offers the sizes as actions. A size applies to every use of the image in the body as one Undo step. mail-core adds `imageWidthOf` and `withImageWidth` (#2577, part of #1735).
- b2ff343: On the Mac, **Edit Favorites…** in the Favorites header's menu, or Edit Favorites in the Command Palette, lets the sidebar show or hide each Favorites row and reorder them until **Done**; All Inboxes stays shown. The Profile's choice is kept in its Inbox preferences and synchronized through Private Sync, and each Unified Mailbox can be opened from the Command Palette (#2593, part of #2106). `createInboxPreferences` adds `favorites` and `setFavorites`; `favoriteRows`, `toggleFavorite`, `moveFavorite` and `sidebarCommands` are new.
- f539826: Mac: Send and Send Now with files that were not added (failed, too large, cancelled, interrupted) no longer stay unavailable. They ask “Send without 2 attachments?” in a sheet, naming each file and why, then remove them as one edit and send the rest; **Keep Editing** leaves the Draft as it was (#2598).
- a1e183e: **Forward** and **Attach to New Message** download again an attachment saved before the mailbox's access was renewed, as happens on every Mac activation, and attach the received file. Forward marked it "Not added" and Attach did nothing (#2604, part of #632).
- 811634a: On iPhone and iPad, **Edit** in Mailboxes, beside Account on iPhone and the sidebar toggle on iPad, lets Favorites show or hide each row and reorder them until **Done**; All Inboxes stays shown. The rows are the Profile's synchronized Inbox preference the Mac already edits, hiding the selected Unified Mailbox selects the first row still shown, and the Command Palette opens each Unified Mailbox, leaving a reader or composer that covers the list first, and, while the iPad sidebar shows, Edit Favorites (#2611, part of #2106). Edit also shows or hides each Mailbox Connection and its folders and reorders them: connections in the Profile's shared order, where a refused order says so, and each connection's visibility and folders in synchronized Inbox preference fields of their own (`showSection`, `changeFolders` and `sections`, which is undefined until read and after a failed read; `sectionShown`, `sectionFolders`, `folderRows`, `showFolder`, `moveFolder`, and `showFavorite`, so a tap stores the opposite of what its row showed even when another write lands first and leaves every other folder in its stored place, even one this device has yet to list, and a tap that changes nothing stored, as on a connection's Inbox or on All Inboxes, which stay shown, writes nothing, so another device's newer choice stands). A hidden connection leaves All Inboxes and its search, and posts no New Mail Notifications on any device, the Mac included, as each delivery pulls the preferences from Private Sync once the notification settings are read, then checks the Profile its connection is in in the same step that hands them to the host (`arrived` takes `settle` and `eligible(profile)`), so a hide or move counts for every delivery checked after this device stores it, and none posts while that pull fails, the Profile's record does not open, or another device's write overtakes every pass (`pulled`); until the preferences are read, and while a later read fails, none posts, even one already pending. Hiding the selected connection or folder selects All Inboxes. A drag scrolls Mailboxes near its edges once the row moves, and changes nothing when another device reorders the rows meanwhile: `arrangeMailboxes` takes the order it was made `from` and writes nothing when the stored order differs, and an arrangement made during foreground verification is stored once it finishes; a Favorites or folder move onto rows whose order this device stored after showing them writes nothing either, as a `changeFavorites` or `changeFolders` change that returns undefined writes nothing. After a relaunch, All Inboxes lists no account's mail, nor Mailboxes any account, and Edit, from its button or the Command Palette, is unavailable, until the preferences are read, and All Inboxes names no hidden account, not even one waiting for or needing sign-in, nor counts one in its Sync Status Capsule, its subtitle, Filters, loading state, search progress or answer, or pull to refresh, and an account's own Inbox is named as its scope; All Inboxes takes its loading state, readiness and row motion only from the accounts it shows, none of them hidden, so a row leaving as an account is hidden leaves at once; while the preferences are read it shows it is loading, and after a failed read (`unreadable`, for each account whose read failed) it says so with Try Again, which, like pull to refresh, reads them again, a pull while they are read or unreadable then synchronizing the accounts they show; with every account hidden, even one waiting for sign-in, it names itself, not the provider, and shows No Mail and search answers once the preferences are read, without waiting for any account to list; a drag whose account another device removes ends with it; search widened from a connection's Inbox to every Inbox answers once the preferences are read, which a pull there reads again; signed out, `sections` hides none. `sidebarCommands` takes `unified` as optional, as it takes `favorites`.
- 1250d61: On the Mac, a downloaded received attachment's menu offers **Save As…**, which opens the system save panel on the reader's window. The reader then shows a toast naming the saved copy and its folder, with **Show in Finder**, or, when nothing was saved, **Couldn’t save to** the chosen folder beneath its header. Cancelling says nothing, and a result is dropped once the reader left the message or storage locked (#2625, part of #1681).
- 98348fc: A Favorites or folder move, or a checkmark, made from an order that another Trusted Device has since changed and published now gives way to that change when this device synchronizes, so the other device's reorder is no longer lost. Moves made on one device before it publishes all stay (#2628).
- ee744fd: When creating, renaming, restyling or removing a Mail Profile, or moving a connection to another Profile, saves the change and then fails, such as on the read of the registration that follows, the store reads the registration again and reports the failure with the state storage holds. Before, it kept the snapshot from before the change, so a connection moved into a Profile that hides it could still post New Mail Notifications under its old Profile (#2632).
- 9f819a0: Warnings, such as Authorization Needed and the Pin indicator, are amber in Light (`#9A5B00`) so they no longer look like the cinnabar On device seal. In Dark the unread dot is lighter (`#7A7E88`) and reaches 4.10:1 on the message list. iPad text uses whole-point sizes in place of the 1.15× fractions, and the shared tokens gain 24pt and 40pt spacing steps and lose the unused sheet and duplicate inset-group radii (#2650).

  The On device marker shows the `cpu` symbol in place of the lock, so it no longer reads as Profile Lock or encryption.

- 3e2a738: Removing a Mailbox Connection everywhere, alone or with its Mail Profile, forgets whether it shows and its folders in every Profile, so added again it shows with its folders in the server's order (#2651).
- 50a787b: Reordering a Profile's connections on a device that has only some of them keeps the others' places and writes positions without ties, so every Trusted Device shows the arranged connections in the same order (#2652).
- 677485c: On iPad and iPhone, typing `/` at the start of a body block opens the Slash Command Menu with the Basic Blocks: Text, Heading 1 to 3, Bulleted List, Numbered List, Quote and Code Block. Typing filters them; a tap, Return or Tab sets the block and removes the typed command as one Undo step. An iPad hardware keyboard moves the highlight with Up and Down Arrow and closes the menu with Escape (#2656).
- ce6b413: On the Mac, once a received attachment is saved to Downloads with **Save As…**, its Profile remembers Downloads on this Mac and the attachment's menu offers **Save to Downloads**, which saves a copy there directly. A name already in Downloads asks to **Keep Both**, **Replace** or **Cancel** (#2664, the last slice of #1681).
- 8c26803: On iPad and iPhone, the Slash Command Menu lists Attach File… and Insert Image… under Insert, after the Basic Blocks. Typing filters both sections. Choosing one removes the typed command and opens the same picker as the format bar, which places an inserted image at the caret when it returns (#2668).
- 1f68c5c: A Gmail or Microsoft Inbox whose synchronization the app's return to the foreground interrupted synchronizes again once the restore ends. A newly connected Outlook.com mailbox on iPhone no longer stays on **Loading Inbox** until the app is relaunched (#2676).
- ac45565: On the Mac, Settings gains a Mail group with **Reading**: Text Size follows macOS, and **Message zoom** zooms received formatted mail in the reader from 50% to 300%, kept on this Mac only. The message and Drafts don't change, and an open message keeps its selection as the zoom changes. Remote images further down a message taller than the reader now load as they come near on the Mac too (#2678, #2680).
- 9cba349: On iPad and iPhone, the Slash Command Menu lists the Writing tools that apply after Insert, in the format bar's groups: Generate a Draft…, Suggest Reply on a reply, and the text tools while the body has text. Typing filters them, and choosing one removes the typed command and runs it as the format bar does (#2687).
- c95a25b: A Microsoft message archived, deleted or moved out of the Inbox or another folder now leaves that folder's list. Graph reads a message by its ID wherever it is now, so a delta change is checked against the folder Graph names for it; before, the message stayed listed in its old folder after the move, after relaunch and after a refresh (#2693, part of #637).
- aa9ba6e: Outlook.com and Microsoft 365 meeting invitations show the invitation card on Mac, iPhone and iPad, read from the message's MIME, and **Accept**, **Maybe** or **Decline** sends one reply through the owning Microsoft connection. **Check Again** finds an unconfirmed reply in Sent Items by its Message-ID, and the card names the provider Outlook.com or Microsoft 365 (#2703).
- a8e8d3f: A Microsoft message with attachments now shows its inline images and lists its attachments in the reader. Graph refuses a list of attachments that selects the Content-ID without naming the file attachment type, so the reader kept an image placeholder and no attachment list for every such message (#2709, part of #637).
- 2ed2a21: An inline image's size menu now names the image's own size under Original: its width and height on iPhone and iPad, and its width on the Mac, read on the device with the row's thumbnail (#2729, part of #1735).
- 9776ab0: An IMAP mailbox whose server times out while the app checks its account again now stays
  offline with its saved mail shown, instead of saying the mail saved on this device can't be
  shown. Work that a registration restore invalidates keeps the open IMAP Inbox, which opens
  again once the restore ends, as a Gmail Inbox already does (#2731).
- c164dce: While Gmail's usage limit pauses a Gmail Inbox until the time Gmail named, registration verification no longer asks Gmail about that connection: activation, Refresh, every Try Again and push wakes skip it, including while its storage is locked or unreadable, and it keeps the access this process verified, so changes made meanwhile are still saved; while any Gmail mailbox is paused, full registration verification also skips push watch renewal for every connection. It verifies again at Gmail's time. `createRegistration` and `createRegistrationFlow` take the `paused` connections, which the host reads from the new `Mailboxes.paused` and Inbox store `paused`; native `forgetMailboxAccess` takes the connections whose access it keeps (#2745).
- c02f7b3: A Gmail connection paused until the time Gmail named keeps that time when its Inbox closes, as when the Product Sign-In cannot be confirmed. A Try Again that succeeds before the time no longer verifies or synchronizes that connection: its Inbox reopens from its cache, still paused, and verifies and synchronizes at the time. Removing the connection, or authorization it needs again, ends the pause. The Inbox store takes the kept pause as `keptPause` and reports its own through `pause()` (#2748).
- 592aac1: On the Mac, toasts are Liquid Glass capsules instead of deep graphite: 48pt tall with a 24pt radius and the glass's own shadow, the symbol and message in the primary text color and the action in the accent ink in Light. The refused Undo or Edit toast shows the frames' shorter "Couldn’t return “<subject>” to Drafts."; VoiceOver still hears the full sentence (#2751, part of #2104).
- fe92fe9: **Forward** and **Attach to New Message** keep a downloaded attachment on the device until the Draft has copied it, so a reader that closes first, as when the iPhone composer replaces it, no longer leaves the file **Not added** (#2763).
- f5b82b9: In the composer on iPhone, iPad and Mac, Tab and Shift-Tab indent and outdent the selected list items whenever Indent and Outdent would, including a selection that starts in a quote and runs into a list (#2782).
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
- f14bf7b: On the Mac, More › Message Zoom… and View › Zoom In, Zoom Out and Actual Size zoom the open message alone until it closes, and Use … for All Messages keeps the level as Message zoom. The Command Palette offers the same Zoom In, Zoom Out and Actual Size (mail-core's `zoomCommands`) while the reader shows formatted mail. Show Inbox moves to Shift-Command-0 (#2808).
- 5f1fa3a: On iPhone and iPad, **Settings › Notifications** lists each Mail Profile with a **Badge and sound** switch. A Profile switched off adds nothing to the App Icon Badge, and its New Mail Notifications play no sound. Every switch starts on and stays on this device; while notifications are off, the group is hidden and the choices are kept (#2809, part of #1723).
- 1ff7a94: On the Mac, **Settings › Notifications** groups **Dock badge** and a new **New mail sound** pop-up under **On this Mac**, and lists each Mail Profile's **Badge and sound** switch. New mail sound offers **Default**, the Mac's alert sounds (such as Glass) and **None**; shown New Mail Notifications play the chosen sound. A Profile switched off adds nothing to the Dock badge and its notifications play no sound. The choices stay on this Mac; while notifications are off they stay, dimmed (#2811, part of #1723).
- eaa3ffc: On iPhone and iPad, **Settings › Notifications** offers a **New Mail Sound** pop-up under **App Icon Badge** with **Default** (the system notification sound) and **None**. It starts at **Default** and stays on this device. New Mail Notifications play the chosen sound, or none; while notifications are off, the choice stays, dimmed (#2812, part of #1723).
- b14694f: The Mac reader's More menu lists **Move to Spam** first, for every connection that can move mail to
  Spam, and **Not Spam** in Spam, which moves the message back to the Inbox. The toolbar no longer shows
  a Spam button, nor **Move to Inbox** in Spam; Trash keeps it. On the Mac a move's outcome shows in the
  toast above the search bar instead of the list, and **Undo** also reverses Not Spam. The toast keeps the
  frames' 26pt before its action, and its accessibility frame is where it is drawn (#2814).
- 0fa2962: **Open** or **Share** tapped again on a Downloaded Attachment before the system shows its preview or share sheet no longer presents a second one on top (#2815, part of #2480).
- 82e8d34: On iPhone and iPad, the reader's sender menu offers Block Domain… under Block Sender…: its sheet blocks the sender's exact domain, with its subdomains or alone, and can exempt the person's contacts there. Settings › Blocked Senders lists each Mail Profile's Domains before its Addresses, shows an `xn--` domain with the characters it displays, and unblocks a domain by swipe or Edit. Mail core adds `offeredDomain`, `parentDomain`, `addressesAtDomain` and `shownDomain`.
- 209dfa9: The assistance qualification build now runs a separate on-device clarification check before Rewrite, Expand Text, Shorten Text, Make More Friendly and Make More Neutral, and its corpus (version 5) adds cases that must and must not ask for clarification (#2849).
- ea9225a: Writing tools ask the on-device model for plain prose that keeps who asks whom, so Shorten and Make More Neutral no longer wrap a long note in JSON and Make More Friendly no longer turns a request into an offer. A Draft assistance result that is a JSON object now fails like a malformed result and leaves the Draft unchanged. The assistance qualification corpus (version 6) adds a long note under Rewrite, Shorten and Make More Neutral and fails a Make More Friendly request that comes back reversed (#2854).
- 90f337b: Deleting or replacing whole lines of a Draft up to the start of a heading, quote, list item or other block now keeps that block's kind, alignment and level instead of turning it into the first line's kind, and a table before that block stays before it (#2869).
- 8fd1735: A Send Reminder whose Draft was sent or discarded is now removed even when the app stopped before removing it or storage refused the removal: the device that sent or discarded the Draft removes it, and Private Sync removes it on the account's other Trusted Devices. The Drafts store gains `removed(id)` (#2899).
- c181143: iPhone and iPad Settings › Signatures keeps taking keys while the account is verified in the background. A verification that started mid-word used to end the edit and store the signature typed so far (#3562, #2934). Signature saves now run in the order they were made, also across identities, and a refused save keeps text typed since.
- a2d2027: On Mac, files dropped on the Draft editor page of `registration-draft-editor` builds are
  attached, as on the current composer: native code reads them from the drag pasteboard, and the
  page still never reads their data (#2950).
- 90c6a63: On the Mac, a message with a one-click unsubscribe offer shows an Unsubscribe banner naming its mailing list, and **Unsubscribe…** in the reader's More menu. **Unsubscribe…** asks first, naming the list and the receiving address, and only **Unsubscribe** sends the request, once. The banner then says the request was sent, dated, or that it failed or got no clear answer, with **Try Again**, which sends again without asking, and **Block Sender…**. A list the Mail Profile asked to leave in the 14 days before the message arrived shows as sent. A message whose only offer is `mailto:` shows neither yet (#2967). The theme gains `fillBanner`, the banner's opaque fill.
- 33508c9: On Mac, a message whose list unsubscribes by email offers Unsubscribe… too: it emails the request from the receiving mailbox through the Outbox, shows it waiting with the Undo Send toast, then sent and dated, refused or unknown, and says when the mailbox must sign in again or receives only. The Outbox keeps the request's Mail Profile and list and records a confirmed send through `unsubscribe.record` before the request leaves it; its Outbox row offers Undo and no Edit.
- 320d3e9: On iPhone and iPad, a message with a one-click unsubscribe offer shows an Unsubscribe banner naming its mailing list, and **Unsubscribe…** in the reader's More menu. **Unsubscribe…** asks first in a system alert, naming the list and the receiving address, and only **Unsubscribe** sends the request, once. The banner then says the request was sent, dated, or that it failed or got no clear answer, with **Try Again**, which sends again without asking, and **Block Sender…**. A list the Mail Profile asked to leave in the 14 days before the message arrived shows as sent. A message whose only offer is `mailto:` shows neither yet (#2985).

  The `registration-unsubscribe` Mock Mail Session lists three one-click newsletters, and mock builds answer a one-click request with the outcome its URL names.

- 06323ec: Microsoft messages now keep their Outlook categories as labels of their own. The `label` and `unlabel` organizing actions with those labels assign or remove one category through Graph and keep the message's other categories as Microsoft has them (#3019).
- f375899: An answer to a meeting invitation now names the meeting's start, and its end when the invitation gives one, so an organizer on Outlook.com or Exchange receives the answer instead of an empty calendar part (#3024).
- 5df441d: The Inbox store can read a Gmail connection's Out of Office reply: `outOfOffice()` returns Gmail's vacation responder setting, or why Gmail could not be asked, under the existing Gmail access. An answer that arrives after the mailbox changed or closed is dropped (#3039).
- 5df441d: A Gmail Inbox's new `outOfOffice()` reads the mailbox's vacation responder as Gmail stores it, under the existing Gmail grant, or says why Gmail could not answer (#3039).
- 3e852e6: The Inbox store's `outOfOffice()` also reads a Microsoft connection's automatic replies as Graph stores them, or says why Graph could not answer: a 403 for the missing `MailboxSettings.Read` grant is unavailable with the reason `permission` and does not ask for mail access again (#3050).
- 2fcf2ba: The Inbox store's `outlookCategories()` reads a Microsoft connection's Outlook category list, each name with its colour preset, or says why Graph could not answer: a 403 for the missing `MailboxSettings.Read` grant is unavailable with the reason `permission` and does not ask for mail access again (#3091).
- 27cd600: A Gmail Inbox's new `saveOutOfOffice(change)` saves a change to the mailbox's vacation responder over what Gmail stores now. Fields the change does not name are kept. Without the `gmail.settings.basic` grant, the save answers `permission` and keeps the Inbox open (#3092).
- 20dffd7: Forward opens its Draft at once on Mac, iPhone and iPad: each original file that isn't downloaded yet shows as importing while the Draft downloads it, and one that couldn't be downloaded is Not added with Try Again. The reader no longer shows Preparing to forward… (#3119). While a file downloads, saving a Draft and its recovery writes no longer wait for it, so text typed meanwhile survives the app closing.

  The `registration-forward` Mock Mail Session lists a message whose attachment downloads after 30 seconds, to show a forward's importing file in native captures.

- 0bbef9d: An Outlook.com or Microsoft 365 invitation card whose mailbox Microsoft refused reads **{provider} needs your permission** and **Sign in to {address} again and allow sending mail. Nothing has been sent.**, as the approved M3 frame shows; Gmail keeps **needs you to sign in again** (#3136).
- be5faed: On Mac, iPhone and iPad, a forwarded file that Gmail or Microsoft is still downloading shows its progress in the Draft: its row reads Downloading 1.9 of 3.1 MB, with a progress bar (#3181). The `registration-forward` Mock Mail Session's attachment is now 3.1 MB and reports its progress each second.
- 1c2229f: A Downloaded Attachment still opens, shares and saves after the app returns to the foreground: on iPhone and iPad a second Save to Files… after Show opened Files no longer fails and turns the attachment back to Download (#3187).
- d42a5f1: On iPad and iPhone, the Slash Command Menu lists Translate to… while the body has text that fits the translation limit. Choosing it removes the typed command and opens the translation panel on the whole authored body (#3217).
- e5aca89: Gmail messages labelled `SENT` keep the addresses in their To, Cc and Bcc in the device's encrypted mailbox cache, for a later automatic choice of From. Nothing is shown yet, and Sent mail saved before this change is not listed again (#3223).
- 171ce0e: Undo of an IMAP move made offline now withdraws it even when a reconnecting refresh had
  already chosen that move to send, instead of letting the move reach the server and leaving
  the message where it went.
- 68096df: Microsoft messages in Sent Items keep the addresses in their To, Cc and Bcc in the device's encrypted mailbox cache, as Gmail's Sent mail does, for a later automatic choice of From. Nothing is shown yet, and Sent mail saved before this change is not listed again (#3227).
- c568e4a: IMAP messages in the folder the server marks `\Sent` keep the addresses in their To, Cc and Bcc in the device's encrypted mailbox cache, as Gmail's Sent mail does, for a later automatic choice of From. Nothing is shown yet, and Sent mail saved before this change is not listed again (#3231).
- 259b6a6: The Gmail and Microsoft Inboxes answer, from the device's encrypted mailbox cache alone, which saved Sent message to an address is the latest, for a later automatic choice of From. Nothing is shown yet (#3234).
- 43c399e: IMAP Inboxes answer, from the device's encrypted mailbox cache alone, which saved Sent message to an address is the latest, as Gmail and Microsoft Inboxes do, for a later automatic choice of From. Sent mail also keeps when its sender says it was sent. Nothing is shown yet (#3245).
- dcc9072: The composers on the Draft editor page open a Draft with its tables, and save and send the tables as edited there. Rewrites, translation, reply suggestions, links, the Slash Command Menu and placed images act on the text around the tables; while the selection is in a table, the Link control, Writing tools and the Slash Command Menu are unavailable. The page's `update` message carries `table` for such a selection, `knownAssets` takes and returns a body with tables, no image added or moved inline replaces a table, `withText` takes the replaced text range so a rewrite stays on its side of a table, and `linkAt` finds the link the Link control edits.
- 2d7d34a: On the Mac, the Writing tools card in the composer sits where its frames place it: at the body inset, 20 pt below the format bar, with 12 pt corners, 14 pt side and 12 pt vertical padding and no rim. Its On device marker uses Caption 1 Emphasized, as the frames draw it (#3278).
- 89920f7: The Inbox store's `changeOutlookCategory()` creates, recolours or deletes a category in a Microsoft connection's Outlook category list, and `outlookCategories()` now answers each category's ID. A 403 for the missing `MailboxSettings.ReadWrite` grant is unavailable with the reason `permission` and does not ask for mail access again (#3292).
- edc4320: `threadRows` groups a newest-first message list into one row per Thread of a connection, shown by its newest listed message with a count of its listed messages and unread when any is. IMAP mail and messages of other connections stay apart, and a subject never groups messages. The message lists do not use it yet (#3316).
- bc129d3: The open Inbox's `findThread(id)` reads the rest of a message's Thread from Gmail (`threads/<id>`, which the native Gmail read now admits) or Microsoft (messages with its `conversationId` in every folder, at most 100) and holds those messages as search results are held, so the Thread lists them. No reader calls it yet (#3323).
- 7e5528f: A Thread opened outside Spam and Trash no longer lists its messages there once
  those views are cached; a Thread opened from Spam or Trash lists only its
  messages in that folder.
- 005ce24: IMAP envelope reads now also fetch each message's References field and return its Message-ID, In-Reply-To and first References id. mail-core names a listed IMAP message's Thread from them, the first References id, else the In-Reply-To, else its own Message-ID, and `threadRows` groups IMAP mail of one connection by it, across folders. A References field larger than the header budget is skipped rather than stalling the folder. A message naming no valid RFC 5322 id, or cached before Threads were kept, stays a row of its own; Pins stay on their message (#3326).
- 67401fe: Untrusted messages can no longer stall or crash reading and Reply preparation. CSS escapes in sender styles validate in linear time on any property; sender and recipient address headers, and recipients entered in a Draft, parse in linear time when long, whitespace-heavy or missing angle brackets; the sanitized document nests no deeper than WebKit's 512-element parser depth, replacing deeper elements by a space, so the rest of the message renders instead of overflowing the call stack; and nested narrow boxes check for text once per element (#3329).
- 82db165: Link inspection reads a web address's authority as WebKit does, ending it at a
  backslash. Received links whose authority holds a backslash, whose host is empty
  or whose IPv6 bracket never closes stay text without a link, a redirect target
  with a backslash in its authority warns as another site, and remote image sources
  with a backslash in their authority or an unclosed IPv6 bracket stay placeholders (#3330).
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
- 234ffa1: Mac composers: once Save Drafts in the Inbox stores a version an open composer or Draft editor page holds, the composer removes its recovery record and Close no longer asks to save it, as on iPhone and iPad. A Save the store declines keeps the composer's edits unsaved. A recovery record stays while any other open editor that wrote it may still need it, as after a conflict moves two windows on one Draft to a copy (#3409).
- 9b9041e: iPhone and iPad composer: new messages, replies and forwards start with the sender's signature, shown apart from the body under "Signature for {address}" or "Edited signature". A From change swaps an unedited signature, offers Replace or Remove Signature and Keep Edited Signature for an edited one, and a signature that cannot be read shows a warning with Try Again. With a hardware keyboard, Down Arrow from the body's last line moves into the signature, on iPad Tab outside a list does too and Shift-Tab moves back, and Command-Z and Shift-Command-Z undo and redo, including a From change with its signature swap; Insert Image is unavailable while the signature has the caret. On every platform, VoiceOver hears each From change that keeps an edited signature, not only the first. mail-core now holds the signature area, From-change offer and banner-history rules both composers use.
- 083d9fb: Opening an Outlook meeting request reads its calendar from the message's MIME without decoding and re-encoding the files attached beside it (#3428). `parseMime` takes an optional `wanted` predicate naming the leaves to decode, and `calendarType` from `@private-email/mail-core/message-body` names the leaves that can hold a meeting's calendar.
- bb88d29: An IMAP message whose rich view fails now keeps its version without trailing
  quoted history in the plain-text fallback, as Gmail and Microsoft messages do
  (#3429).
- 5745f9b: Search asks the mail servers on its own half a second after the last keystroke, so Search Mail Servers for “…” is gone on iPhone, iPad and Mac. Their results still appear below the saved ones under From mail servers. Until they answer, the search reads as Searching, so No Results never shows early. Closing search before the pause asks nothing (#3432).
- c7e7f71: On Mac, opening a `mailto:` link now opens a new Inbox window of the Startup
  Profile with a New Message holding the link's recipients, subject and body.
- eee7fd4: The Draft editor page's inline script escapes `</script` and `<!--` in any case. A word picked from the completion bubble cancels a pick still waiting, so only the last one is applied. `formatStyleOf` shows a text color that is not `#rrggbb` in Dark's `text/primary` instead of looping forever, and its lightening toward white stops at white (#3464, part of #3357).
- 29dccb5: The iPhone and iPad composer's template menu no longer looks empty when the Draft's Profile's templates cannot be read: it keeps the Profile's last list, or says Templates unavailable and offers Try Again, as on Mac (#3474). Its Insert Template and Templates unavailable headings are now the system menu's section titles, which a `MenuSection` can now carry.
- 2d544c9: Microsoft Inbox rows on Mac, iPad and iPhone show a paperclip before the time when the message has an attachment that isn't inline, and VoiceOver reads "Attachment" in the row's label. Graph's `hasAttachments` joins the listing, delta and search reads, and listed messages carry `attachment: true` (#3478).
- 741faaa: Gmail Inbox rows on Mac, iPad and iPhone show the attachment paperclip, and VoiceOver reads "Attachment", when the message's top-level Content-Type is `multipart/mixed`. Gmail's listing, history, search and Thread metadata reads ask for that header, so no further request is made (#3479).
- 7b93ddf: IMAP Inbox rows on Mac, iPad and iPhone show the attachment paperclip when the message's top-level Content-Type is `multipart/mixed`. The envelope read fetches Content-Type beside References, so no request is added, and listed messages carry `attachment: true` (#3504). The sign is approximate, and a folder whose header read is refused as too large lists without it, as do rows saved before this change until they are listed again.
- 72f9f63: On the Mac, Select in the message list's title row selects messages: a click selects a row, Shift-click selects the rows from the last click, and Select All or Edit › Select All (Command-A) selects every listed message. The reader pane names how many and from whom, with Mark as Read or Unread and Pin or Unpin, and the toolbar offers Archive and Delete when every selected message takes them. One toast reports the change, with one Undo when every mailbox can undo its part (#3527).
- f2af5ee: On iPad, **Print…** leads the reader's More menu and prints the open message in the system print panel, with the page the Mac prints: the subject, the sender, the date and the body as the reader shows it. Printing loads nothing from the network (#3535).
- a8fcd22: On iPhone and iPad, the Draft editor page opens the current composer's Recipient Suggestions when `@` is typed at a paragraph start or after whitespace. The menu hangs under the `@`'s line, spanning the sheet on iPhone and starting under the `@` on iPad; a tap, or a hardware keyboard's arrows with Return or Tab, chooses, and Escape closes it. A choice is one page edit that adds the person to To; one Undo restores the `@` and removes that person, and Redo applies both again.

  In every composer, a body holding a table no longer counts as empty, so choosing a person for an `@` there inserts their name, not the greeting.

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
- 2a13f8d: Each Inbox store answers `savedThreadMail`: the saved messages of a list of Threads, as a Pin names them, from the device's saved mail alone, for the Pins mailbox (#3554).
- 834172b: `savedThreadMail` leaves out every message Graph reports as a draft, in any folder, and a saved Microsoft folder's row once that folder's history recorded it leaving, or dropped the folder, which marks the cached row `left` until the folder's own next read, or last saw it as a draft; a move Graph confirms is recorded in its destination folder's history, keeping a known draft mark (#3556).
- dfd0d3d: On iPad, the selection pane beside the list offers Pin after Mark as Read, or Unpin when every selected message's Thread is pinned. Pin pins each selected Thread once and ends selecting; messages whose Threads this device's storage refused stay selected, and one alert explains the refusal. On iPad and Mac, the pane keeps its Pin or Unpin label and ignores another press while that change is written, and a selection's Pin or Unpin starts once the one before it is written, so it changes each Thread from what storage holds.
- 915ceaf: For a Microsoft account, a move Graph confirms now records the message's removal in the history of the folder its saved row was in, and an action that finds the message gone records its removal in every folder's history. Pins and the latest Sent message to an address stop counting it there at once, instead of after that folder's next read (#3568).
- 825c4d7: `createPinsMailbox` lists a window's Pins mailbox: the saved mail of its mailboxes' pinned Threads, newest first across connections, kept current as Pins and the stores change, for the hosts' Pins row (#3593).
- be9a93b: A Microsoft connection can be asked for the `MailboxSettings.Read` or `MailboxSettings.ReadWrite` grant only when a settings feature needs it, through the registration store's `authorizeMailboxSettings`; a cancelled, declined or failed request changes nothing and mail stays available (#3594).
- d89bdc1: A `mailto:` unsubscribe request keeps every `=` in its subject and body, such as a
  token's base64 padding, instead of cutting the value at the second `=` (#3648).
- 9e1a34d: Search also finds saved mail by its body: a listed message whose body is saved on this device and holds every word of the query is a saved result on iPhone, iPad and Mac, for Gmail, Microsoft and IMAP, offline too. The bodies' text is read from the encrypted cache and kept in memory only while that Inbox is open, and No Results waits for it (#3649).
- 267e253: A message's remote images stay within its 20-image limit when a rich view fails while its remote images are still loading. The loader now counts a message's remote images from the ones it retains, so an image released or reserved twice can no longer push the count below or above what is actually held (#3653).
- f8186e6: Private Sync stops a listing whose reply repeats a cursor or runs past 1,000 pages.
  When Graph lists a folder again, Move to leaves it out and says some folders were
  left out, and the history's folder walk ends cut short. The walk also ends cut
  short at a continuation leaving its folder list or naming a page it already read,
  past 10,000 folders or with lists left after 20,000 pages, and a walk saved by an
  earlier release begins anew. A walk cut short keeps every downloaded folder, and
  no folder leaves the history until a new walk completes (#3656).
- f2ce0f6: A mail server search result now offers the organizing actions of the place it is in, on its row and in the reader, on iPhone, iPad and Mac: the Inbox's, Restore in Spam or Trash, All Mail's for other Gmail mail, and its folder's for Microsoft and IMAP mail. Gmail and Microsoft results outside every saved view show a change at once, send it like any organizing change, show what the server confirmed, and leave the open search once a change moves them out of the place they were found in (#3683).
- 7cfcb1f: An older search answer, Thread read or Pins lookup no longer brings back a search result that a later read found gone or a settled change moved, and an IMAP search keeps another client's flag change made after one confirmed here (#3683).
- 15c58c4: The Command Palette's Go To offers **Pins** on the Mac, iPad and iPhone, after Inbox and before Sent, so Pins stays reachable while Favorites hides it (#3705).
- 0704db7: On the Mac, a Recent recipient suggestion's context menu in To, Cc and Bcc offers
  Don’t Suggest This Address, which hides it from that Mail Profile's Recent
  suggestions on every Trusted Device, iPhone and iPad included, and Copy Address.
  Sending a message to a hidden address, from any device, suggests it again
  (#3732, #1733).
- e3f279f: Expand Text restates what the text says in fuller sentences and no longer adds a time, place, reason, urgency or request it does not state. The assistance qualification corpus (version 7) fails an Expand result that invents such a detail and records the changed details the composer's review would flag for each rewrite (#3733).
- bf43274: Mac Settings has a Templates page after Signatures: one group per Mail Profile, an editor for each template's subject and formatted body with Insert Variable and Add Link, New Template, and a save prompt before leaving unsaved changes. Mail Templates' `save` takes the version an edit started from and refuses to replace a template another device changed or removed since; `sameContent`, `randomId` and `templateVariables` are exported for the editor (#3739).
- 3b2095c: On the Mac, an IMAP message whose Thread this Mac saved other messages of, in any folder but Drafts, Sent included, opens the whole Thread in one flat scroll, as a Gmail or Microsoft message does. It reads only the saved mail; a message opened outside Spam and Trash leaves out the Thread's messages there, and one opened from Spam or Trash lists only that folder's. Mail-core's IMAP Inbox adds `savedThread` (#3768).
- eea826a: IMAP Thread downloads now start in the reader’s requested order so a distant reply cannot jump ahead of the opened message (#3770).
- c5d4a27: On the Mac, Control-clicking a recipient token offers **Remove “kestrel.studio” Recipients…** for that token's domain. A sheet first lists every address on the Draft at that domain with its field; **Remove** takes them all out of To, Cc and Bcc as one edit that Undo restores, and Cancel changes nothing (#3779).
- 7638839: Searching a Gmail view also matches the older mail this device downloaded into its history, beyond the messages the list shows, without asking Gmail; No Results waits until that history has been read (#3787).
- 1f9690a: Searching Gmail also matches saved mail a paused or replacement backfill has not yet joined to the list, while the list itself, in every window, stays contiguous with its downloaded mail (#3791).
- c5ba7cc: On the Mac, Settings › Accounts lists each Mail Profile's accounts in their order and gives each a color: No color, Blue, Indigo, Purple, Teal or Green, named in words as well as shown. A chosen color syncs to the other devices and colors that account's unread dots in the message list. A save that fails keeps the last color and offers Try Again in a toast (#3802).
- 0630470: Searching saved mail reads `from:`, `has:attachment`, `after:` and `before:` as Gmail does: they narrow the results by sender, attachment and day received in the device's time zone, and the other words match as before (#3819).
- c1c26db: Searching saved mail reads `subject:` and `is:unread` as Gmail does: they narrow the results to mail whose subject holds the text, or to unread mail, and the other words match as before (#3836).
- 0751886: Microsoft's online search reads `has:attachment`, `after:` and `before:` as the saved search does: they reach Graph as the KQL restrictions `hasAttachments:true`, `received>=` and `received<`, so mail server results narrow by attachment and day received (#3839).
- 4c5803e: IMAP's online search now reads `from:`, `after:`, `before:` and `has:attachment`: the first three reach the mail server as its own `FROM`, `SINCE` and `BEFORE` search keys, and `has:attachment` keeps the matches the row marks with an attachment, so mail server results narrow by sender, day received and attachment. Unlike the saved search, dates are read by the server's clock rather than the device's time zone, and a year before 1900 or after 2500 stays search text (#3845).
- 6e2dd7c: iPhone and iPad Settings › Accounts lists each Mail Profile's Mailbox Connections in their order (#3864, part of #2821). **Edit** lets a connection be dragged within its Profile, **Use Standard Order** returns every Profile to the order its connections were added, and a change that cannot be saved keeps the last order and offers **Try Again**.

  `@private-email/mail-core/settings-destinations` exports the Settings destinations and sidebar groups both clients show.

- e825671: Mac search results offer Save Search…, and the sidebar's Saved Searches section reopens, renames and deletes each Mail Profile's Saved Searches; the Saved Searches store renames a search it holds. The Mac list heading places the title 22pt down with the subtitle 9pt under it, as the frames do (#3875).
- 74dfcee: Settings › Accounts on the Mac now arranges each Mail Profile's connections: drag a connection within its Profile, move a focused one with Command-Option-Up and Down or VoiceOver's Move Up and Move Down, or choose Use Standard Order to return every Profile to the order its connections were added. An order that cannot be saved keeps the previous one and offers Try Again (#3891). `@private-email/mail-core/registration` adds `orderedProfiles` and `refusedOrders`, which the Mac and iPhone and iPad share.
- f3d23eb: On the Mac, the reader's ⋯ menu offers **Thank {introducer} and Reply to {introduced}** for an introduction. It opens the Reply All Draft with a **Review these changes** card; **Apply Changes** moves the introducer to Bcc and the introduced person to To and adds the thank-you line, and the **Recipients changed** toast's **Undo**, or Command-Z, puts the Draft back (#3897). The palette adds `textOnGlass`, the review card's opaque ink, and `macCardGlassShadow`, its rim and shadow.
- 0eb2a78: iPhone and iPad Mailboxes list each Mail Profile's Saved Searches, reopen one as a search of its view headed with its name and result count, and rename or delete one from its context menu, saying so when storage refuses. The Saved Searches store's change-watching wrapper moves to mail-core, shared by both apps (#3907).
- 903d145: A Gmail connection can be asked for the `gmail.settings.basic` grant only when the person edits Out of Office, through the registration store's `authorizeMailboxSettings(connection, 'write')`; reading asks Google nothing, and a cancelled, declined or failed request changes nothing and mail stays available (#3917).
- d5a4716: An invitation card's **When** row adds the organizer's own time beneath the meeting time, such as "Your time (Prague). For Lena in Lisbon: 13:00–14:00.", when the invitation's time zone differs from this device's, on Mac, iPad and iPhone (#3923).
- aa9ec29: A Microsoft folder other than Junk Email or Deleted Items shows the older mail this device downloaded into its history when scrolled past its newest messages. Searching a folder matches that history without asking Microsoft, except messages its history last recorded leaving the folder. A confirmed Mark as Read or Unread on such mail stays shown (#3949).
- aa9ec29: Mail restored to a Gmail view or Microsoft folder that is older than a paused backfill has read stays in saved search when the history folds its recorded changes, until the backfill reaches its date (#3955).
- 578e748: iPhone lists Drafts on their own Drafts screen, opened from a Drafts row with their count at the end of Mailboxes, and no longer in the Inbox list (#3957).
- 56fbef8: While one window searches a Microsoft folder, another window's list and unread count of that folder stay as they were; only the search results leave out mail the folder's history saw leave (#3958).
- c4398db: A Microsoft message revealed from a folder's downloaded history keeps the body opened from it under the shared body budget until it leaves that folder's history, so it reopens offline and saved-body search matches it, as Gmail keeps one opened from All Mail (#3961).
- 81b38a7: The Mac lists Drafts on their own Drafts screen, opened from a Drafts row with their count above Settings at the bottom of the sidebar, and no longer in the Inbox list. mail-core adds `draftRowLabel`, the VoiceOver name of a Draft's row that the Mac and iPhone clients share (#3966).
- b22fb2a: Outbox: `outbox.retry` sends a failed message again as a new attempt (Try Again), and `outbox.discard` deletes it (Delete), for the Outbox reader to offer.
- 477531e: Searching an IMAP Inbox or folder also lists the matching mail of its downloaded history on this device, offline too, without asking the mail server; other windows' lists and unread counts leave those rows out (#3977).
- 1608b80: On the Mac, the Inbox row menus and the open message's header menu show the keys the app answers in the menus' shortcut column: R, Shift-R and F for Reply, Reply All and Forward, E for Archive, Delete for Delete, and Shift-L for Pin and Unpin (#3986).
- e1784c1: A body opened from an IMAP folder's downloaded history, through search, is kept on this device until the message leaves that history, so it reopens offline and saved search finds it (#3992).
- 44fa5c9: On iPhone and iPad, Settings › Accounts names each account's color in words beside its dot, and a row opens its Color page: No color, Blue, Indigo, Purple, Teal or Green, with a check on the saved one. A chosen color syncs to the other devices and colors that account's unread dots in the message list. A save that fails keeps the last color and offers Try Again in a toast (#3997).

  `@private-email/mail-core/registration` exports `connectionColorName`, `connectionColorFailure` and `connectionFill`, which the Mac and mobile clients share for a connection's Color name, its failed-save message and its unread-dot fill. A connection's Color chosen, or retried, during foreground verification is now stored once verification finishes, as a signature and an account order already are, on the Mac as well as iPhone and iPad.

- 881b1b5: On iPad, the reader's ⋯ menu offers **Thank {introducer} and Reply to {introduced}**, with **Moves {introducer} to Bcc** beneath it, for an introduction. It opens the Reply All Draft with a **Review these changes** card over the body; **Apply Changes** moves the introducer to Bcc and the introduced person to To and adds the thank-you line, and the **Recipients changed** toast's **Undo** puts the Draft back (#3999). `thankedIn` and `calledBy` move from the Mac app to `@private-email/mail-core/introductions`, with the `Introduced` type.
- 82b0388: Microsoft Thread reads now follow short pages so a reply on a later page can be included within the 100-message limit (#4004).
- 1dc4424: For a Gmail or Microsoft Thread opened from Spam or Trash, `findThread` now includes missing replies from that same folder (#4006).
- c729474: Keep loaded replies when Gmail or Microsoft returns messages from a different Thread (#4010).
- 6012a23: Keep previously loaded replies when Gmail returns a Thread without messages (#4011).
- 5b0a3e7: Pins now lists each message once when Microsoft repeats it across pages of a Thread (#4053).
- 33911e0: Replies to long Threads now keep the original message ID in References so an IMAP Sent copy stays in the same Thread (#4055).
- 959415e: Count repeated Microsoft messages once so overlapping pages leave room for all 100 messages in a Thread (#4057).
- 2fb4dd3: Keep loaded replies when Gmail returns a missing or incorrect Thread ID (#4063).
- b2fc62b: Discard an IMAP Thread lookup if the Spam or Trash folders change while saved replies load (#4081).
- 3bb8696: Opening the same unread copy of a message in two readers no longer marks it read twice when only Thread history or search holds it (#4085).
- d0ce574: Keep previously loaded messages in Pins when Microsoft cannot find the next page of a Thread (#4089).
- 3429c95: Keep old IMAP replies out of Threads and Pins when a folder is recreated while saved mail loads (#4091).
- 4ba2736: Keep previously loaded replies in Pins when Microsoft returns only part of a Thread (#4095).
- ba3cafe: Exclude pinned Threads from a mailbox as soon as the window removes it or replaces its Inbox store (#4119).
- 9ac4cb0: Replies now keep the IMAP Thread’s parent when References contains no message IDs (#4129).
- 5356ac2: Mark quoted history in the HTML of new replies so the Thread reader can collapse it in Sent copies (#4131).
- 020dd8a: Replies ignore malformed message IDs that could split a Sent reply from its IMAP Thread (#4141).
- 11a1025: Keep IMAP replies in the same Thread when a malformed ID precedes the first valid ID in References (#4143).
- 5ad96a3: A delayed Microsoft search no longer puts a reply back in a Thread after a partial refresh saw it move to Deleted Items or Junk Email (#4149).
- 247efa6: Scroll past the most recent 200 messages in an IMAP folder or Unified Mailbox to see older downloaded mail, even offline.
- f6a7860: IMAP saved search skips downloaded messages with an inconsistent folder, UIDVALIDITY or message ID while keeping the other messages searchable (#4188).
- 8b1e8d2: IMAP saved search now keeps moved messages out of their original folder during the same session if the move succeeded while local history was unreadable (#4190).
- 7d4393f: Stop reading downloaded IMAP history when the last window ends its search of a folder. A late read can no longer supply results to a new search of the same folder.
- 07d0b1d: Skip reading downloaded IMAP history during a saved search until the folder cache matches that history (#4194).
- 5248a8f: Keep other downloaded IMAP messages searchable when one history segment is unavailable (#4196).
- 2accbae: IMAP history now removes messages deleted from an already checked batch when the server reports a further drop in the message count during the check (#4202).
- e67eba1: IMAP saved search now lists each message once when downloaded history segments overlap.
- da0fe69: Retry missing IMAP history segments locally when a saved search requests them again (#4216).
- 6cd5bf3: Hide cached IMAP mail when a saved search encounters locked storage or revoked access (#4220).
- 2ce87d4: IMAP saved search no longer brings back removed messages when downloaded history segments overlap.
- a702ab6: Fixed an IMAP saved search bug that could show a deleted message when downloaded history repeated another message.
- 3f2de97: The IMAP store can now show a requested number of older messages from downloaded folder history without a search or a server request.
- 7776ae5: Microsoft mail no longer reports a complete history download when a new folder appears and its message count is still unknown (#4242).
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
- 4d89175: The Swift engine now syncs and searches IMAP folders, resumes interrupted moves safely, and files accepted SMTP messages in Sent without resending them after an interrupted save.
- 543714c: The Swift engine now combines mail by Profile, searches saved mail and mail servers separately, and groups bulk changes and Undo by connection.
- 679c5cc: Keep helpers and types used only within their defining files private. The shared package entry points and client behavior stay the same (#4297).
- 48f04e1: Keep older IMAP messages visible when another window marks mail as read or moves a message from the same page.
- 7d7987b: In the Swift client, a file that cannot be opened from the composer's file picker now shows the composer's "files not ready" notice instead of doing nothing. The shared theme adds `dockShadow`, the shadow above the Mac composer docked over the reader.
- b2aa3f3: Shared Drafts now follow the same signature rules as Swift. A Draft can record a pending signature lookup only when it has no signature and the signature state is unedited (#4373).
- 2e8ad8a: The shared theme names the Swift Command Palette's shadows and the iPad setup sheet's glass shade, so the Swift clients take them from the same tokens as their other colors. Nothing looks different.
- 11c9a69: In the Swift clients, the Command Palette draws the approved frames' shadow on the Mac, iPad and iPhone, at every panel height, in Light and Dark (#4667). The shared theme's `macPaletteShadow` and `ipadPaletteShadow` are gone; the Mac and iPad palettes use `macMenuGlassShadow`.
- 013703a: Turning error reporting on after an earlier installation's deletion access was lost clears that state, so the new installation can delete its own reports (#4689).
- 8fd8fe5: Keep a message out of an IMAP history page that did not ask for it. When another client changed a message's flags during the download, the history could save that message twice, once without its sender and subject. One such change no longer makes a read fail or lose the Thread and attachment details of its messages.
- 0db5b69: Do not forward a message while its attachment list is unknown. The forward left the files out without saying so.
- 0db5b69: Close an open Outlook draft that was sent or changed elsewhere, and offer Try Again, instead of mixing its files and images with the sent message.
- 0f512e7: Removing a mailbox, connecting it again and removing it again while offline now removes it from your other devices too. The same applies when you add a mailbox that another device already has and remove it before the two synchronize. Before you remove an IMAP mailbox, the app also says that changes still waiting for the mail server are deleted (#4914).
- de60d30: Create Mail Rules in the Swift apps on Mac, iPhone and iPad. Rules match the sender, subject or mailing list of mail as it arrives, then move, label, archive or mark it as read. They run on your devices in the order you choose, and sync between them end-to-end encrypted (#852).
- ab248d7: A change this device could not save now says so and offers Try Again, instead of leaving the control as it was without a word: a Profile's Badge and sound, Don’t Suggest This Address, and showing, hiding or moving Favorites; on iPhone and iPad also List density and the accounts and folders in the sidebar's Edit mode; and on the Mac also Preview lines.
- ab248d7: When the device cannot save the Undo of an emailed unsubscribe request, the reader's toast and the Outbox row now say it is still waiting to send and offer Try Again. Before, nothing said that the Undo failed. VoiceOver hears each refused Undo at once, also for an Invitation Response.
- 894f620: Sync the `Unwired` Figma variable export and design tokens after the 2026-12-01
  design review: promote `status/success` to a Figma variable with an AA Light
  value (`#147A36`, 5.43:1 on white), and add explicit pointer-hover and
  AA-compliant disabled color tokens in Light and Dark modes.
- 09423fb: The Draft editor page is about 87 KB smaller: it no longer carries a schema library it does not use.
- 09423fb: A message opened while another one with large images is being forwarded with its files shows its own images, instead of placeholders until the files finish downloading.
- 09423fb: A Gmail sender whose display name holds an escaped quote, an angle bracket or a comment shows by name with its address, instead of the whole raw header, so **Block Sender** is offered and an existing block takes its mail. A header that names several senders still offers none to block.
- 09423fb: Logs name the reason when an IMAP server refuses or lacks a command, or the connection drops during a change, instead of "unrecognized code".
- 09423fb: An attachment in an IMAP message keeps its name when the sender encoded it, as most do for names outside ASCII, instead of showing **attachment** or raw encoded text. An inline file named only that way is listed too, even when its name cannot be decoded, and is not downloaded ahead of time.
- 09423fb: An IMAP message whose body part carries no headers shows all its text, instead of losing everything up to the part's first blank line.
- 09423fb: A search on an IMAP mail server that ends just as the app returns to the foreground keeps its results, instead of saying nothing was found. Results from a folder the server has since renumbered no longer stay on screen.
- 09423fb: Signing in from an invitation card, after Gmail or Microsoft refused a changed answer, shows the response that was already delivered instead of an unanswered card, so choosing it again sends nothing.
- e00133f: A meeting invitation that names its time zone, as Google Calendar, Outlook and Exchange write them, shows the right time on the Expo iPhone and iPad app and the React Native Mac app, and a weekly series that ends after a number of meetings no longer freezes the app.
- 09423fb: A Gmail or Microsoft invitation response whose delivery is unknown stays unknown when **Respond Again…** is refused, finds no connection or needs a new sign-in, so the next choice still asks before a second response can reach the organizer.
- b109a9b: An older search can no longer bring a deleted reply back into a Thread after a complete refresh (#4059).
- 09423fb: Pressing All Inboxes in Edit Favorites on the Mac no longer saves a change, so it can't bring back a row you hid on another device.
- 373469f: Internal names that only their own module used are no longer exported.
- e7be0d5: The synthetic Mock Mail Session no longer offers a Mail Assistance Enablement provider or its `assistance-disabled` scenario, which no app or test used.
- bf62cd0: Export `mountEditor` internally from `packages/draft-editor/src/editor.ts` so tests can remount the editor without reloading the module, fast-path UTC recurrence expansion and lift nullable registration schema decoding in `@private-email/mail-core`, and cache synthetic mailbox test harnesses to cut workspace test runtime by over 60%.
- 0302409: Refresh dependencies to the latest compatible versions: Effect 4.1.5, Convex 1.51, jose 6.2.18, i18next 27.2 and react-i18next 18.0, parse5 8.1, the CSS parser 4.0.3 and Tiptap 3.34 in the Draft editor page. The Mac app moves to React Native macOS 0.83, with React Native 0.83.10 and React 19.2, and to WebView 14.0.1, the version iPhone and iPad use. In Effect 4.1 a request that waits for a lock can no longer take a free lock ahead of an earlier waiter, so a history backfill step in a Gmail, Microsoft or IMAP Inbox now steps aside for any Inbox request that is waiting, such as a synchronization, a change being sent or Discard Change, so a history read no longer delays them. Each tagged error class now carries a type brand, so another class with the same fields no longer type-checks as it.
- c65534b: The Swift engine handles invitation replies, confirmed unsubscribe requests,
  attachment export and message printing for the Apple clients. Both maintained
  clients preserve the unsubscribe retry window when reopening Swift mail.
- b2aa3f3: Edit signatures and templates in Swift Settings, use them when composing, and choose the app appearance and message list layout.

  When Try Again or switching back to a sender confirms there’s no signature, Undo and Redo keep that result so reopening the draft leaves it unsigned.

- 1c81ac6: Remember each Mail Profile’s choice of Thread rows or single messages and let `threadRows` apply it (#4147).
- 6742f3b: A delayed search can no longer bring a reply back into a Thread after a complete refresh finds it in Spam or Trash (#4079).
- Updated dependencies [7da21d0]
- Updated dependencies [f226b1d]
- Updated dependencies [ebb70f1]
- Updated dependencies [1bd0535]
- Updated dependencies [37fb753]
- Updated dependencies [ce04f2c]
- Updated dependencies [6d21e32]
- Updated dependencies [e662cb5]
- Updated dependencies [9b3b88c]
- Updated dependencies [6d7c277]
- Updated dependencies [9054e1a]
- Updated dependencies [e6be4e9]
- Updated dependencies [98f27cb]
- Updated dependencies [e1948d0]
- Updated dependencies [d6a124c]
- Updated dependencies [5246109]
- Updated dependencies [1872d39]
- Updated dependencies [16ef069]
- Updated dependencies [3b19eb2]
- Updated dependencies [44a7672]
- Updated dependencies [c416829]
- Updated dependencies [17eb728]
- Updated dependencies [768201e]
- Updated dependencies [f7ca447]
- Updated dependencies [b2ff343]
- Updated dependencies [d0be5d8]
- Updated dependencies [d7bd630]
- Updated dependencies [0f25336]
- Updated dependencies [811634a]
- Updated dependencies [6a9034c]
- Updated dependencies [1250d61]
- Updated dependencies [677485c]
- Updated dependencies [270175e]
- Updated dependencies [ce6b413]
- Updated dependencies [8c26803]
- Updated dependencies [ac45565]
- Updated dependencies [a0b02eb]
- Updated dependencies [aa9ba6e]
- Updated dependencies [2ed2a21]
- Updated dependencies [4fda2a6]
- Updated dependencies [746507f]
- Updated dependencies [6149408]
- Updated dependencies [7def2c1]
- Updated dependencies [c995d5d]
- Updated dependencies [f05195f]
- Updated dependencies [ea52abb]
- Updated dependencies [b789ff7]
- Updated dependencies [6851cf1]
- Updated dependencies [f14bf7b]
- Updated dependencies [5f1fa3a]
- Updated dependencies [1ff7a94]
- Updated dependencies [eaa3ffc]
- Updated dependencies [b14694f]
- Updated dependencies [90c6a63]
- Updated dependencies [33508c9]
- Updated dependencies [3c710f3]
- Updated dependencies [f6e54e4]
- Updated dependencies [67a8f0a]
- Updated dependencies [320d3e9]
- Updated dependencies [4e72a1a]
- Updated dependencies [e343f79]
- Updated dependencies [1682cc3]
- Updated dependencies [20dffd7]
- Updated dependencies [0bbef9d]
- Updated dependencies [be5faed]
- Updated dependencies [9afe5a5]
- Updated dependencies [d42a5f1]
- Updated dependencies [b789b14]
- Updated dependencies [e31c2ea]
- Updated dependencies [3289424]
- Updated dependencies [6c3a0f2]
- Updated dependencies [504337b]
- Updated dependencies [c54e8d9]
- Updated dependencies [5745f9b]
- Updated dependencies [0b20fe5]
- Updated dependencies [ef425f4]
- Updated dependencies [aad7b6e]
- Updated dependencies [55d6f28]
- Updated dependencies [11fd74d]
- Updated dependencies [a04d349]
- Updated dependencies [f632169]
- Updated dependencies [72f9f63]
- Updated dependencies [85ad685]
- Updated dependencies [fca5ed0]
- Updated dependencies [0df6fe0]
- Updated dependencies [326bf91]
- Updated dependencies [599b193]
- Updated dependencies [5b3ddf1]
- Updated dependencies [ec16591]
- Updated dependencies [94a8fc3]
- Updated dependencies [7e568f8]
- Updated dependencies [15c58c4]
- Updated dependencies [0704db7]
- Updated dependencies [3a3dd9b]
- Updated dependencies [c5d4a27]
- Updated dependencies [c5ba7cc]
- Updated dependencies [1b79e9b]
- Updated dependencies [0630470]
- Updated dependencies [6e2dd7c]
- Updated dependencies [74dfcee]
- Updated dependencies [f3d23eb]
- Updated dependencies [bae8d24]
- Updated dependencies [578e748]
- Updated dependencies [2fcad33]
- Updated dependencies [1289467]
- Updated dependencies [e3e174b]
- Updated dependencies [44fa5c9]
- Updated dependencies [881b1b5]
- Updated dependencies [b63c7f4]
- Updated dependencies [10c28e4]
- Updated dependencies [70d9801]
- Updated dependencies [70d9801]
- Updated dependencies [5285eca]
- Updated dependencies [ab59b90]
- Updated dependencies [cae269d]
- Updated dependencies [853dc86]
- Updated dependencies [8b2046b]
- Updated dependencies [c06b8fe]
- Updated dependencies [165a953]
- Updated dependencies [c59baee]
- Updated dependencies [a02d72f]
- Updated dependencies [92d9dfb]
- Updated dependencies [fe3bf7b]
- Updated dependencies [013703a]
- Updated dependencies [3bf6fd9]
- Updated dependencies [3bf6fd9]
- Updated dependencies [0f512e7]
- Updated dependencies [de60d30]
- Updated dependencies [1f87b84]
- Updated dependencies [40a2b05]
- Updated dependencies [33f0b5e]
- Updated dependencies [0302409]
- Updated dependencies [974733e]
- Updated dependencies [64181bd]
- Updated dependencies [91e3c59]
- Updated dependencies [b40aa2d]
- Updated dependencies [b2aa3f3]
  - @private-email/localization@0.2.0
  - @private-email/contracts@0.1.1

## 0.1.0

### Minor Changes

- edac772: Browse a Gmail mailbox's labels, All Mail, Spam and Trash from the Mailboxes
  sidebar on iPhone, iPad and Mac. Each view lists its newest 200 messages from
  the encrypted cache, stays current through Gmail history across relaunch and
  offers the organizing actions with the view's own meaning: Move to Inbox in Trash
  and Spam, including the iPhone Reply sheet, and Move to from a label replacing
  that label. Reader actions follow the Inbox fallback after a label is removed,
  and row actions close a reader only when they remove mail from its opened view.
  Share stable Gmail view list entries through the mailboxes entry point.
- 07d8147: Browse a Microsoft mailbox's Sent Items, Archive, Junk Email, Deleted Items and
  own folders from the Mailboxes sidebar on iPhone, iPad and Mac. Each folder lists
  its newest 200 messages from the encrypted cache, stays current through its own
  Graph delta link across relaunch and offers the organizing actions, with Move to
  Inbox in Deleted Items and Junk Email. A folder Microsoft could not read keeps its
  saved mail, and a folder removed in Outlook leaves the sidebar.
- 3184c0f: Add unified Sent, Archive, All Mail, Spam and Trash under Favorites on iPhone, iPad
  and Mac. Each interleaves the matching Gmail label, Microsoft folder or IMAP
  special-use folder of every connection in the window's Profile, names each row's
  mailbox and offers that connection's actions. A connection without the role shows
  as not included instead of being guessed from folder names.
- b5bd44a: Load Remote Message Content in IMAP mail on iPhone, iPad and Mac. The IMAP reader now
  follows the device's remote content policy and the connection's own setting, which
  Settings offers for IMAP mailboxes too, with the same **Load images** consent,
  Authorized Remote Content Cache, tracking-pixel blocking and shared display budget as
  Gmail mail. `createImapInbox` accepts its `connection` and exposes `loadRemoteImages`
  and `forgetRemoteImages`; `NativeImapMailbox` includes the remote content cache calls,
  and the controlled `testing/imap-mailbox` fixture serves remote images. The reader's
  "not loaded yet" notice for IMAP mail is removed.
- 0c7e666: List, download, open and share received attachments of IMAP mail on iPhone, iPad and Mac, with the same rows, limits and protected local storage as Gmail. Downloads read the message source again at its folder's UIDVALIDITY, and a folder synchronization that records a new UIDVALIDITY deletes saved attachments of the folder's earlier messages, including downloads in flight.

  Gmail, Microsoft and IMAP Inboxes now share one attachment download implementation.

- 8eb88f2: Recent IMAP mail reads offline without being opened first. After each Inbox
  synchronization, iCloud Mail, Fastmail and other IMAP connections save the bodies of
  the newest Inbox messages from the last 30 days, within the shared body-cache budget
  and with Gmail's prefetch limits, pauses and failure handling. A header-only read
  chooses which messages to download, so only single plain-text or HTML messages are
  saved and no attachment is downloaded speculatively; other messages stay on demand.
  Opening a message waits for its prefetch instead of reading it twice, a new
  UIDVALIDITY keeps no body read before it, and local search reports prefetched bodies
  as saved. `NativeImapMailbox` gains `imapHeaders`, which the native Registration module
  implements over SwiftMail. Body admission accepts an optional `expectedRevision`;
  IMAP supplies it so a concurrent metadata commit fences stale body writes atomically.
- ecdc0ee: Star IMAP mail with the server's `\Flagged` flag from the reader, Inbox rows, context menus and the Command Palette on iPhone, iPad and Mac, and see stars set in other mail apps. Mail in an IMAP connection's Trash or Spam folder offers Move to Inbox instead of Archive, Move to Trash and Report spam, as Gmail's does.
- 5bbede1: IMAP mail can be answered. On iPhone, iPad and Mac the reader offers Reply, Reply All
  and Forward for a message from an IMAP connection with verified SMTP, as for Gmail; a
  receive-only connection offers none. The Draft sends from the receiving connection
  with In-Reply-To and References headers and the quoted correspondence, and Forward
  carries the received attachments. Saved IMAP bodies now keep the headers a response
  needs; a body saved before them is read from the server again when opened. `ImapInbox`
  gains `responseSource`, and a reply's `response.thread` is optional because IMAP has no
  conversation to join.
- a1c0ccb: Add the Profile Switcher to every window's sidebar. Its system menu lists each
  Mail Profile with its connections and unread mail, switches only that window,
  and names a new Mail Profile, explaining when another device must update first.
  The Default Profile appears as Primary Profile. Windows open a targeted link's
  Profile, then the one they restore, then the device's Startup Profile: AppKit
  restores each Mac window with its Profile, and the iPhone and iPad window
  restores the Profile it last showed.
- ee887ce: Add Settings › Mail Profiles on Mac, iPhone and iPad, opened from the Profile
  Menu's Manage Mail Profiles…. It lists every Mail Profile with its connections
  and the Startup Profile, adds a Mail Profile, renames the selected one (the
  Primary Profile keeps its name), and chooses the device-local Startup Profile
  that new windows open.

  Profile creation and renaming wait for registration verification; changing Startup
  Profile preserves every already-open window. Each Product Account keeps its own
  Startup Profile on this device.

  Match the approved Profile row disclosures and Add action tint, and keep Profile
  name editing and the mobile Startup Profile picker at the platform's minimum
  interaction size.

- 4b9a4b8: Move a mailbox between Mail Profiles and remove a Mail Profile from Settings ›
  Mail Profiles on Mac, iPhone and iPad. Each mailbox of the selected Profile has a
  system pop-up naming its Profile; Remove Mail Profile… asks first and, once
  confirmed, removes the named mailboxes this device still lists in the Profile
  from every Trusted Device. The registration store's `removeProfile` accepts the
  confirmed connections to remove before the Profile, and refused moves and
  removals explain their reason.

  On iPhone and iPad, long mailbox addresses truncate on one line beside the Profile
  pop-up while its accessibility label keeps the full address. Profile pop-ups keep
  a 44-point minimum touch target even for short Profile names.

- 98b2991: Notify privately for newly arrived Inbox mail from IMAP and Microsoft 365 mailboxes too (#1094). Settings › Notifications lists a switch for every mailbox. IMAP notifies for unread mail at or above the last committed UIDNEXT under an unchanged UIDVALIDITY, received no earlier than the previous synchronization began (less five minutes for provider clocks), so older mail moved in never notifies. Microsoft notifies for unread mail a delta page names that this device had not cached; Graph creates moved mail anew in the Inbox, so it counts as created there unless it is older than a full cache. Listings, a UIDVALIDITY change, an expired delta link and updates to known messages never notify. Mark as Read on a notification acts on IMAP and Microsoft mail as on Gmail, and so does Archive, except that on IMAP it needs the server to declare an archive folder and move without expunging other mail; otherwise it changes nothing.
- b139883: Keep the bodies of older Gmail messages opened from downloaded history, so they reopen offline after a relaunch (#1385).

  - **Kept with history:** opening a message revealed from downloaded history saves its body in the Bounded Encrypted Body Cache, within the same budget, eviction order and working-set protection as other opened bodies. The mailbox document names those bodies, so pruning no longer removes them for being outside the recent cached views.
  - **Removed with the message:** the body leaves the device when Gmail reports the message deleted or outside All Mail, or when a new pass after an expired history ID completes without listing it.

- 52a62f7: Show when the Inbox was last brought up to date on iPad and Mac (#1444).

  - **Subtitle:** when the shown mailboxes are neither syncing nor offline, the iPad and Mac Inbox subtitle adds how long ago they were last brought up to date, such as `12 unread · Updated just now` or `Updated 5 minutes ago`. With several mailboxes shown, the oldest last update counts. iPhone's one-line subtitle leaves it out.
  - **Recorded per connection:** Gmail, Microsoft and IMAP connections save when their latest completed synchronization started with their encrypted cache, so the time survives relaunch and later failed attempts. Each successful synchronization saves the time, even when no mail changed.

- 6a2e442: Turn on Private Cloud separately for each Mail Profile on iPhone, iPad and Mac. Settings'
  **Privacy & Data** adds a **Private Cloud** group: its **Use Private Cloud** switch is off by
  default, needs that Profile's Mail Assistance, asks for confirmation before turning on and is
  saved only on this device with Mail Assistance Enablement. **Check** explicitly reports whether
  Apple Private Cloud Compute is ready, without generating anything. Mail Assistance Enablement
  now records `privateCloud` Profiles, `privateCloudEnabled` reads them, `setPrivateCloud`
  saves that consent and `getFailedSave` names a failed save; `NativeMailAssistance`'s
  `setMailAssistance` receives the Private Cloud Profiles, and `createPrivateCloudReadiness`
  checks a `NativePrivateCloud`. No operation uses Private Cloud Compute yet.
- fe54ada: Duplicate a Mail Profile from Settings › Mail Profiles on Mac, iPhone and iPad.
  Duplicate Mail Profile creates `<name> Copy` without asking, selects it and
  shows its page for renaming. It copies only the name; mailboxes, sign-ins, mail
  and Drafts stay with the original. A Profile that owns no mailboxes now says so
  in its Mailboxes group and points to moving one from its current Profile.
  Creating a Mail Profile now resolves with the new Profile's identifier, so
  Duplicate opens its own copy even when another creation finishes first.
- 8e90910: Synchronize an optional Mail Profile Color and Icon inside the end-to-end
  encrypted Profile record. The registration snapshot's Profile list carries each
  Profile's known `color` and `icon`, `createProfile` accepts a style, and the new
  `restyleProfile` changes a published Profile's style through compare-and-set or
  keeps it for a Profile named offline. Older records and keys this client does
  not know read as Graphite and First Letter, and rewrites keep the stored keys.
  The snapshot omits the default style. Edits to an unpublished Profile's style
  survive delayed publication, relaunch and retry conflicts. Duplicate Mail Profile
  copies the Color and Icon with the name.
- d30a3e6: Add Proofread, Break into Paragraphs, Expand Text, Shorten Text, Make More
  Friendly and Make More Neutral to the Mac composer's Writing tools menu, grouped
  as the approved design shows. Each runs its own on-device model operation on the
  selection or the whole authored body and opens the same review panel as Rewrite,
  under its own title. The assistance core exports `textTools`, `TextTool` and
  `isTextTool`; `rewriteInput` takes the tool, and `NativeAssistance.rewrite`
  receives each tool's operation in its request. The Mac pop-up control accepts
  item sections separated in its menu.
- d0de90a: Mac Settings › Mail Profiles chooses a Profile's Color and Icon from system
  pop-ups after its name, and lists each Profile with its styled monogram: a
  circle in its Color with its Icon or first letter in white. The Primary Profile
  shows Graphite and First Letter. Shared mail-core adds the Profile Color tokens
  (`profilePalette`), the ordered `profileColors` and `profileIcons` with each
  Icon's SF Symbol, and a `restyle` refusal. Native pop-up menu items accept a
  `symbolColor`.
- 584f11f: Add Generate a Draft… to the Mac composer's Writing tools menu. It opens a
  popover for a prompt; Generate asks the on-device model, through its own
  `generate` operation, to write email text from the prompt alone, and the result
  opens in the review panel, where Insert places it at the caret as one undoable
  edit without replacing text. The assistance core exports `canGenerate` and
  `capturePrompt` for the prompt-only `generate` operation.
- 99f0818: The Mac Profile Switcher and Profile Menu show each Mail Profile's styled
  monogram: a circle in its Color with its Icon or first letter in white, the
  Primary Profile in Graphite. Shared mail-core adds `profileStyle` and
  `profileLetter`, a `fills` option on `profileMenu`, and an optional `monogram`
  on menu items, which native Mac menus draw as the item image.
- e29e359: Show **Checking…** with an activity indicator on each file of a Mac Draft while
  Send checks its bytes. A checked file returns to its size; the first file that
  does not verify shows why, such as **Damaged on this device**, and nothing sends
  until Send is pressed again. VoiceOver hears **Checking attachments** once.
  `outbox.send` accepts an optional `report` callback that receives each step of
  the file check as a `SendCheck`.
- 2cdecde: Check Mac Writing tools results for the details they change. Before a rewrite
  is applied, the review panel compares links (including where linked words go),
  email addresses, amounts, numbers, dates, times and quotes with the original,
  lists each changed, uncertain, removed or added detail beside the original value and the
  kept ones, and offers **Use rewrite with changes** instead of Replace text when
  anything differs, with Keep original as the Return-key default. Every result notes that the checks compare details only. The
  assistance core exports `checkDetails`, and the semantic document exports
  `selectedLinks`.
- dbb566f: The iPhone and iPad Profile Switcher and Profile Menu show each Mail Profile's
  styled monogram: a circle in its Color with its Icon or first letter in white,
  the Primary Profile in Graphite. The switcher no longer shows two-letter
  initials, and mail-core drops `profileMonogram`.
- d952552: Respond to a single Gmail meeting invitation from the Mac reader (#1640).

  - **Card:** an opened Gmail message with a one-meeting `METHOD:REQUEST` calendar part shows the meeting above its body, with Accept, Maybe and Decline when it names the opened mailbox.
  - **Sending:** a chosen response is one iCalendar REPLY to the organizer in the invitation's thread, sent only on request and never repeated on its own after an unknown delivery.
  - **States:** sending, confirmed, refused, offline, sign-in, delivery unknown with Check Again and Respond Again…, another invited address, and invitations Unwired can't read.

- f5e94fb: Keep Mac Gmail Invitation Responses across relaunch. A response is recorded in
  the mailbox's encrypted cache before it is sent, so after relaunch a confirmed
  response shows its choice and confirmation time, and one the app quit while
  sending, or whose delivery was unknown, shows **Delivery unknown** with
  **Check Again** instead of being sent again. A response that cannot be recorded
  is not sent. Records hold only the invitation's UID and SEQUENCE, the choice,
  the confirmation time and the MIME boundary, and leave with the mailbox. The
  saved response stays unknown if saving Gmail's confirmation fails; Check Again
  can confirm it after relaunch without sending another response. The
  Gmail Inbox exports `recordResponse` and lists recorded `responses`.
- a3579bc: The Mac, iPhone and iPad readers show a cancelled Gmail meeting as cancelled, with its details and nothing to respond to, instead of saying Unwired can’t read the invitation.
- 6bc653c: When a Gmail meeting invitation names two or more addresses of the same Mail Profile, the Mac, iPhone and iPad readers list each of them under Invited and say which address this copy responds for. The response is still sent only from the opened mailbox.
- d2ce522: The Mac, iPhone and iPad readers show a weekly Gmail meeting series that ends on a date or after a number of meetings, with its meeting times and first and last dates, and one response answers the whole series. When the local weekday or times vary, the card names the first meeting instead of presenting its times as recurring.
- c9acd6e: The Mac, iPhone and iPad readers show a Gmail invitation to one meeting of a series with that meeting's date and a **One meeting in a series** line, and a response answers and is recorded for that meeting only.
- 2d0af86: The Mac, iPhone and iPad readers show an older revision of a Gmail invitation, after a newer one was answered, with an **Older version** badge and **There’s a newer version of this invitation**, and offer no response from it.
- 123f78c: An older revision of a Gmail invitation offers **Show Latest** on Mac, iPhone and iPad, which opens the message carrying the newest revision this device answered. A recorded response now keeps the message it answered; records saved before it have no **Show Latest**. A Gmail online search result that Gmail later deletes no longer stays available to the reader.
- 0cdc2f0: The Inbox store reads Gmail and Microsoft mail through a Provider reader for each provider. The `@private-email/mail-core/gmail-inbox` entry point is now `@private-email/mail-core/inbox-store`, and `createGmailInbox` is now `createInboxStore`.
- 03cb431: Keep composer recovery records in device-local encrypted storage (#2031, part of #1989).

  - Native storage keeps one encrypted record per composer for the signed-in Product Account. Records stay on this device, never enter the Drafts document or Product Sync, and keep the files and images they name through saves until removed. Removing one needs no key, another account never reads them, and every account purge removes them.
  - mail-core Drafts gain `journal`, `forget` and `recovered`. A record refused while storage is locked is written with the next one. The composers do not write records yet.

- ae1f039: Store each Mail Profile's Mail Templates on this device (#2035, part of #850).

  - Native storage keeps the signed-in Product Account's templates in one encrypted document, replaced only from the revision read; another account reads none and every account purge removes it.
  - mail-core gains `createMailTemplates` with `templates`, `save` and `remove`, and the host exposes it as `mailTemplates`. Templates are not synchronized yet and no composer offers them.

- 33b4d9d: Synchronize each Mail Profile's Mail Templates through Private Sync (#2043, part of #850).

  - Each template is a sealed `profile-template.` record written by compare-and-set; native code adds `pullMailTemplates` and `pushMailTemplate`.
  - `createMailTemplates` takes an optional `NativeMailTemplateSync` and gains `synchronize`; `templates` reports which templates are pending. When another device changed a template first, its version keeps the id and this device's edit stays as a conflict copy; an edit wins over a removal.
  - The Mac and iPhone/iPad mailbox screens synchronize templates when they open and when the app becomes active or goes to the background.

- 426d8ac: Store each Mail Profile's Blocked Senders on this device (#2062, part of #655).

  - Native storage keeps the signed-in Product Account's Blocked Senders in one encrypted document, replaced only from the revision read; another account reads none and every account purge removes it.
  - mail-core gains `createBlockedSenders` with `blockedSenders`, `block` and `unblock`, and the host exposes it as `blockedSenders`. Blocked Senders are not synchronized or enforced yet.

- 4fce0f5: iPhone's Approve this device step waits for approval by itself: under the code, "Waiting for approval…" replaces the Check for approval button, and the device checks every 10 seconds while the step is on screen, without showing progress. A check that cannot finish, such as offline, leaves the step as it was. An Apple sign-in from before launch cannot check silently, so that step keeps Check for approval. "Use Recovery Key Instead", a text button, opens the Recovery Key as its own step, and "Wait for Approval Instead" returns. The registration store adds `checkForApproval`, and a Pending Device's status reports `approvalSignIn` when its check needs an interactive sign-in (#2066).
- bc7467c: Store each Draft's Send Reminder on this device (#2074, part of #658).

  - Native storage keeps the signed-in Product Account's Send Reminders in one encrypted document, replaced only from the revision read; another account reads none and every account purge removes it.
  - mail-core gains `createSendReminders` with `reminders`, `remind` and `cancel`, and the host exposes it as `sendReminders`. Reminders are not synchronized, notify nobody and appear in no client yet.

- 577933f: Mark an unread message read when the reader opens it, on iPhone, iPad and Mac, for Gmail, Microsoft and IMAP mail (#2080). The reader makes the change Mark as read makes once it can change the message, without announcing it, or a refusal of it, and without replacing the latest notice and its Undo. Each opening marks the message once, even when two windows show it, so Mark as unread stands while it stays open. The Gmail and IMAP stores add `readOpened` for this quiet change.
- 56700cb: Enforce each Mail Profile's Blocked Senders on newly arriving mail (#2120, part of #655).

  - New Inbox mail from a Blocked Sender of its connection's current Mail Profile posts no New Mail Notification and moves to Trash through the reader's queued, quiet change on Gmail, Microsoft and IMAP; without a Trash destination it stays where it is.
  - `createBlockedSenders` gains `screen`, which writes a device-local receipt per moved arrival to the Blocked Senders document so an arrival reported again does not move twice while its receipt is among the newest 1,000 kept. `createMailboxes` takes it as `screen`, and Inbox stores' `organize` accepts `{ quiet }`.

- f93ec59: Set, change and remove a Draft's Send Reminder from the Mac composer's Send menu (#2123, part of #658).

  - A right click on Send opens the Send menu; Remind Me to Send… opens the reminder menu from Send with This Evening (20:00, while still ahead) and Tomorrow Morning (9:00) in the Mac's time zone. Choosing one saves the Draft, keeps the composer open and stores the reminder.
  - The composer shows the Draft's reminder in a banner with Change and Remove Reminder, and Send or Discard removes it. A refused write is reported and changes nothing.
  - mail-core gains `reminderTimes`, `reminderDay` and `reminderCity`. Reminders still notify nobody and are not synchronized.

- e8772e0: Reply from a new-mail notification on the Mac: the Reply field names the receiving
  address, Send queues a threaded reply with only the typed text through the Outbox,
  and a Reply to <sender> notification offers Undo during the Undo Send Window. A
  message no longer listed keeps the text in Drafts and offers Open Draft. Outbox Undo
  can be limited to a message still in one state.
- 63559b4: Set, change and remove a Draft's Send Reminder from the iPhone and iPad composers' Send menu (#2136, part of #658).

  - A long press on Send opens its menu; Remind Me to Send… offers This Evening (18:00, while still ahead), Tomorrow Morning (8:00), Next Week (Monday 8:00) and, on iPhone from Sunday to Thursday, This Weekend (Saturday 9:00) in the device's time zone, from mail-core's new `mobileReminderTimes`, in a sheet on iPhone and a popover from Send on iPad. Choosing one saves the Draft, keeps the composer open and stores the reminder.
  - The composer shows the Draft's reminder in a banner with Change and Remove Reminder, and Send, Discard or an empty Close removes it. A refused write is reported and changes nothing.

- 03229b6: Block and unblock a sender on the Mac (#2141, part of #655).

  - A reader's sender menu gains Block Sender…, which confirms in a sheet and blocks the sender's exact address for the window's Mail Profile.
  - Settings › Blocked Senders lists each Profile's Blocked Senders, newest first, with the date blocked and how many arrivals this device moved to Trash, and − unblocks the selected one.
  - `createBlockedSenders` gains `subscribe`, and each Blocked Sender keeps a `moved` count since it was blocked, and `screen` takes the connection with whether it can move to Trash now.

- 9de3fc7: The Mac Other IMAP Account form fills in the servers, ports, security and user name for an address at a catalogued provider (iCloud Mail, Fastmail, Yahoo, AOL, GMX, WEB.DE, mail.com and Seznam) and says so, until the person changes a server setting (#2176, part of #2004).
- eaef12e: Synchronize each Mail Profile's Blocked Senders through Private Sync (#2184, part of #655).

  - Each Profile's Blocked Senders are one sealed `profile-blocked-senders.` record written by compare-and-set; native code adds `pullBlockedSenders` and `pushBlockedSenders`.
  - `createBlockedSenders` takes an optional `NativeBlockedSenderSync` and gains `synchronize`. Devices merge each address's latest block or unblock, so an unblock is kept as a tombstone; move counts and arrival receipts stay on the device.
  - The Mac and iPhone/iPad mailbox screens synchronize Blocked Senders when they open and when the app becomes active or goes to the background, and after each block or unblock.

- bc23647: Reply from a new-mail notification on iPhone and iPad: the Reply field names the
  receiving address and Send queues a threaded reply with only the typed text, as on
  the Mac. A reply sent while the app is in the background holds bounded background
  time so its Undo Send Window can end and it can reach its provider, and Open Draft
  opens the Draft in the composer. The host's notification action follower reports
  each admitted typed reply.
- f958ad7: Other IMAP Account on the Mac, iPhone and iPad fills in the servers and ports for an address at an uncatalogued domain from the domain's RFC 6186 SRV records, looked up on the device, and says so, until the person changes a server setting (#2200, part of #2004).
- ad88bc7: iPhone and iPad Settings › Appearance chooses each Mail Profile's List density, Comfortable or Compact (#2202, part of #1727).

  - Compact lets a Thread-list row's subject wrap and keeps one preview line at every text size.
  - `createInboxPreferences` keeps each Profile's Inbox preferences in an encrypted device document and synchronizes them as one sealed `profile-inbox-preferences.` record per Profile, merging each preference's latest choice; native code adds `openInboxPreferences`, `commitInboxPreferences`, `pullInboxPreferences` and `pushInboxPreferences`.

- 6e8cfb3: Mac Settings › Appearance chooses how many preview lines Inbox rows show: None, 1, 2 or 3 (#2222, part of #1727).

  - The choice is each Mail Profile's synchronized preview length; the Mac's Settings window sets it for every Profile.
  - Inbox rows follow macOS's sidebar icon size, read at launch.
  - `createInboxPreferences` adds `previewLines` and `setPreviewLines`.

- 97bce84: Store each pinned Thread on this device (#2272, part of #2084).

  - Native storage keeps the signed-in Product Account's Pins in one encrypted document, replaced only from the revision read; another account reads none and every account purge removes it.
  - mail-core gains `createPins` with `pins`, `pin` and `unpin`, and the host exposes it as `pins`. Pins are not synchronized or shown yet.

- 0e752cc: On the Mac, Pin and Unpin a message's Thread from the reader toolbar, the row and reader context menus, VoiceOver's row actions and the Command Palette; every row of a pinned Thread shows a pin and VoiceOver says Pinned. Pins stay on this device and never change a provider flag or star. mail-core adds `pinnedThread`, `subscribe` on the Pins store and the `pin` and `unpin` commands (#2280, part of #2084).
- e22e832: An IMAP message's Pin follows it across a move and its Undo to the UID the server reported, keeping its date; where the server reports none, the Pin is removed instead of being left under the old ID. The Pins store adds `move` (#2283, part of #2084).
- 6d508f9: The Mac composer disables Send while the Draft cannot be sent as it is, and says why before anything is pressed (#2350, part of #2092).

  - No recipient shows "Add a recipient to send." under To; text left in To, Cc or Bcc that is not an address shows a warning and "“…” is not a complete address. Correct it to send." under that field, as the approved frame draws it.
  - A non-ASCII address, an IMAP mailbox without one Sent folder and a file still importing or failed show their sentence above the body without an announcement. The Command Palette's Send and the Send menu's Send are unavailable too; Remind Me to Send… stays available.
  - `Outbox` gains `refusal`, the check Send makes before reading files.

- a6c02e1: Search the Inbox mail saved on iPhone, iPad and Mac by sender name, address or subject, across all Gmail mailboxes or within one. Search reads only this device's encrypted cache, so it works offline and asks Gmail nothing. Each result opens in the reader and says whether its body is already saved on this device or downloads from Gmail when opened. A slower answer for an earlier search never replaces the current results, and a removed mailbox's mail leaves them at once.
- 71e8349: Search Gmail online from the Inbox on iPhone, iPad and Mac. After a search of the mail saved on this device, **Search Gmail for “…”** asks Gmail's own full-text search of the chosen mailbox or of every mailbox, shows the results under **From Gmail** below the saved results, and pages further with **More from Gmail**. Results outside the cached Inbox open in the reader without being saved on this device. A mailbox Gmail cannot search explains why while the other results stay, and an answer for an earlier query, view or Product Account is never shown. Gmail search queries keep a literal `+`.
- e4b6969: Download, open and share received Gmail attachments on iPhone, iPad and Mac (#610).

  - **Listing:** an opened message lists its attachments with names, sizes and availability, without making attachment requests. Rows appear 20 at a time with Show N more for the rest. Gmail can include small attachment bytes in the bounded MIME response needed to open the body; the cache retains only descriptors. The list is kept with the encrypted body, so it also shows offline. Names cannot leave their folder. Very long sender names are reduced before Unicode cleanup. Shortened names keep a short final suffix or use underscores for dots, so an earlier suffix cannot become the file extension.
  - **Download:** each attachment downloads only when asked, through its own mailbox's Gmail connection. It is kept only when its bytes decode to exactly the declared size; incomplete or damaged copies are refused. Downloads can be cancelled and retried, and attachments over 25 MiB are listed without a download.
  - **Open and share:** a downloaded attachment opens in the system's Quick Look preview, or shares through the system share sheet, with only that file.
  - **Cleanup:** downloaded files stay in private Application Support storage, outside backups, bounded to 250 MiB with oldest-file eviction. Reader, message and Inbox cleanup waits until active Quick Look previews and shares finish; those files also stay through eviction and count toward the limit. A download that cannot fit around them can be retried after the presentation ends. Mailbox removal, sign-out, account deletion, device removal and relaunch delete files immediately.

- dfc1f46: Preserve Draft files through attachment-only Close, Undo after image import and
  Discard racing a later edit. Clean abandoned or failed picker copies and keep
  received-attachment creation from changing a newer navigation destination.
- dfc1f46: Add files and inline images to Drafts on iPhone, iPad and Mac. iPhone and iPad attach files and photos through the system pickers, insert a photo inline at the caret, and paste images; Mac attaches through the open panel, attaches dropped files and places pasted images inline. A Downloaded Attachment offers **Attach to New Message**, which copies its bytes into a new Draft without keeping the mailbox it came from. Each file's bytes are encrypted on this device for the signed-in Product Account, verified by size and digest, and kept with their Draft through relaunch, Undo and conflicting edits until the Draft no longer uses them or is discarded. An import can be cancelled; a cancelled, interrupted, failed or oversized file stays listed as not added and is never sent, and damaged bytes show as unavailable.
- f6bf0cb: Reply, Reply All and Forward from the Gmail reader on iPhone, iPad and Mac (#613).

  - **Sender:** a response starts a Draft from the mailbox that received the message, and only while that mailbox can send. Choosing another sender keeps the reply's threading headers but not the receiving mailbox's Gmail thread, which returns when the receiving mailbox is chosen again. The thread stays scoped to that mailbox during a concurrent sender edit, including the first save.
  - **Recipients:** Reply goes to Reply-To or From, or to the original recipients of a message the mailbox sent. Reply All adds the other To and Cc recipients once each, without known Gmail identities belonging to the account unless addressed to the sender alone. Groups and commented headers keep their valid members, and invalid entries are left out.
  - **Threading:** replies keep `Re:` subjects, the Gmail thread, In-Reply-To and up to 20 References, including single-parent ancestry when References is absent. Forwards keep `Fwd:` subjects. Opened bodies now keep their addressing and threading headers.
  - **Quoted text:** the answered message's readable text stays apart from the authored body, read-only behind Show quoted text.
  - **Forwarded files:** Forward downloads every attachment and copies it, with resolved inline images in their original positions and repeated occurrences, into Draft Assets. Files that cannot be copied stay unsendable. Closing the initiating reader, changing accounts or choosing another destination during preparation prevents creation; queued presses start one response.

- 1ccb9af: Synchronize Drafts and their files between a Product Account's Trusted Devices
  through End-to-End Encrypted Product Sync. Conflicting edits and edits racing a
  deletion are kept as conflict copies, files download verified on first use and
  stay visibly incomplete until they do, and Convex stores only sealed records and
  file chunks.

  Discard retains encrypted cloud assets for offline conflict recovery until Product
  Account deletion. Interrupted uploads retry before complete references publish,
  and sealed deletion tombstones prevent previously observed records from replaying.

- 506964e: Send a Draft from the composer on iPhone, iPad and Mac. A sent Draft waits in the
  Outbox for a 10-second Undo Send Window, is claimed through Convex under an opaque
  identifier so only one Trusted Device can submit it, and is handed to Gmail
  as a formatted message with its files, inline images and reply threading. The
  Outbox shows messages waiting to send, refused ones to edit, and handed-off ones
  whose outcome is unknown, which are never sent again automatically.

  A mailbox refresh that prevents handoff keeps the message waiting to retry with
  its held claim, as does a retryable Gmail refusal such as a rate limit.

  If a mailbox changes its address, the composer keeps the Draft's chosen From
  address visible and asks for the mailbox to be chosen again. Queued messages
  stop before Gmail handoff if their chosen sender is no longer available.

  The composer is read-only while Send is pending and becomes editable again if
  admission is refused. Send dismisses any open translation or writing-help preview
  and prevents new requests while admission is pending.

- 8e745d8: Recover interrupted and uncertain Outbox deliveries. A message whose Gmail
  handoff had no answer is looked up in Gmail's Sent mailbox by its MIME boundary
  when it becomes unknown, when the app starts or becomes active, and on
  **Check Again**; exactly one match records it as sent, and anything else keeps it
  unknown without resending. **Edit** on an unknown message warns that Gmail may
  already have sent it before returning it to the Drafts.

  Sent checks also recover locked storage, device removal and refused Gmail access,
  showing the authorization action even after an offline retry while keeping the
  delivery outcome unknown.

  A Sent check interrupted by a mailbox refresh resumes once the mailbox is ready,
  including when readiness returns before the interrupted answer. Overlapping
  **Check Again** requests share the running lookup.

- 3beb5f5: Keep Gmail fresh across app lifecycles. On Mac, synchronization continues every five minutes after the last window closes and stops on Quit, with no helper process. On iPhone and iPad, a five-minute fallback poll runs while active, a background task synchronizes during the refresh opportunities iOS grants, and becoming active always catches up. Each run verifies registration and resumes from each mailbox's committed checkpoint. A shared wake-hint handler reads only a hint's opaque route and synchronizes only that mailbox. It never keeps Gmail's history ID or address, and ignores unknown or removed routes.
- 0c85d0a: Notify privately for newly arrived Gmail Inbox mail on iPhone, iPad and Mac (#619). Settings › Notifications shows this device's notification permission, an off-by-default choice to show sender and subject, and a switch for each Gmail mailbox that synchronizes end-to-end encrypted to every Trusted Device. Only unread mail Gmail reports as newly added to the Inbox notifies, once, after it is saved; listings, backfill and moved mail never do. Tapping a notification opens its message.

  Unreadable synchronized policies turn notifications off locally and cannot be overwritten. Refused changes show the latest learned policy and feedback on the mailbox's row; concurrent changes are handled without logging a registration failure.

- 3afd931: Summarize an opened message on device on iPhone, iPad and Mac (#620).

  - **Explicit and local:** the reader offers Summarize once a message body is on the device. The summary reads only its subject and readable text, cut at 6,000 characters with a notice when the message was longer, through Apple's on-device system language model. It makes no Gmail request and has no cloud fallback.
  - **States:** the reader shows progress with Cancel, the summary as an unsaved preview beside the unchanged message, and why a summary is unavailable: an ineligible device, Apple Intelligence turned off, a model still getting ready, or an unsupported language. Refusals and failures have their own messages, and the message stays readable in every case.
  - **Stale results:** opening another message, switching mailbox or account, or a changed body cancels the request and drops its result. Nothing is stored or written to mail.
  - **Mock Mail Sessions:** their assistance provider follows the native contract with fixed outcomes, and every selected native mock build returns the same synthetic summary.

- a39391a: Rewrite Draft text and suggest replies on device on iPhone, iPad and Mac (#621).

  - **Rewrite:** the composer's Rewrite action rewrites the selected text, or the whole authored body when nothing is selected, through Apple's on-device system language model.
  - **Suggest reply:** a Reply or Reply All Draft can ask for one suggested reply built from its authored text, its To and Cc display names and its already-local quoted message, cut so the complete JSON request, including escaping, stays within 6,000 characters. It never reads recipient address fields or Bcc, drops any address in names or quoted text, makes no Gmail request and has no cloud fallback.
  - **Recipient context:** reply suggestions consider only the first 100 To/Cc recipients in To-then-Cc order and a 500-character name prefix, so large address-only recipient lists cannot stall name collection.
  - **Review first:** the result is an unsaved preview. Replace text or Use reply replaces exactly the captured text as one edit that one Undo reverts, without changing recipients, the sender, the subject, quoted text, attachments or delivery state. Keep original closes it, and nothing is ever sent.
  - **States:** progress with Cancel, refusal, failure and each unavailable reason leave the Draft unchanged. Authored text whose encoded request exceeds 6,000 characters or has Inline Images is refused with guidance. Editing the body or admitted reply context, changing accounts or closing the Draft cancels the request and drops its result.
  - **Mock Mail Sessions:** fixed synthetic rewrite and reply outcomes, matched by every selected native mock build.

  - **Structured model input:** rewrites, replies and message summaries carry an explicit operation and separate JSON fields, so correspondence cannot impersonate request framing. Summaries shorten their context to fit the encoded bound; authored Draft text is preserved in full or refused.
  - **Safe text replacement:** rewrite, reply and translation results containing image placeholder characters fail without changing the Draft, rather than applying text the editor would drop. Reader translations reject these invalid results too.

- 0668ad3: Translate an opened message or selected Draft text on device on iPhone, iPad and Mac (#622).

  - **Explicit and local:** the reader offers Translate once a message body is on the device, and the Draft toolbar offers it for selected text. Nothing runs until a target language is chosen from the languages the device's Apple Translation supports. Translation reads only the local text, makes no Gmail request, uses installed languages only and has no remote fallback or download.
  - **Reader:** a translation is a read-only, unsaved preview beside the unchanged message, naming the source and target languages. Message text is cut at 6,000 characters with a notice.
  - **Draft:** a translation is reviewed first and applied only with Replace selection, as one edit one Undo reverts. Recipients, subject, attachments and delivery state never change, and selections over 6,000 characters are refused rather than cut.
  - **Stale results:** cancelling, opening another message, switching mailbox or account, or editing the Draft body cancels the request and drops its result. Unavailable languages explain why and leave mail usable.
  - **Mock Mail Sessions:** their translation provider follows the native contract with fixed outcomes, and native mock builds return the same synthetic translation.

- e135c7c: Connect IMAP mailboxes and read their folders and messages on iPhone, iPad and Mac.
  **Connect your mail** and the account page's **Mailboxes** section now also offer
  iCloud Mail, Fastmail and another IMAP server. An IMAP connection shows its reviewed
  endpoint before connecting, uses implicit TLS with verified certificates, keeps its
  password in this device's Keychain and stays receive only until SMTP is added. A
  refused, unreachable or insecure server keeps the Product Account and resumes setup
  after relaunch; a refused password is entered again on the account page.

  iCloud Mail retries a refused name-part login once with the full address. Native
  IMAP projections require a valid endpoint for password repair, and shown rows of
  still-selectable evicted folders survive Inbox reloads while their connection remains open.

  IMAP mail synchronizes by folder, UIDVALIDITY and UID into the encrypted cache,
  resumes from its committed checkpoint, and joins the unified Inbox of its Mail
  Profile; choosing an IMAP mailbox on its own shows its folders. Missing or zero
  UIDVALIDITY refuses message reads and cache admission. The reader shows the
  sanitized body and inline images; remote content stays blocked and attachments are
  counted only. `MailProvider` gains `imap`, and `MailGrantProvider` names the
  providers authorized through their own sign-in. `@private-email/mail-core` exports
  `imap-inbox`, `imap-setup` and a controlled `testing/imap-mailbox` provider fixture.
  Local search reports actual IMAP body-cache availability. Folder refresh failures
  keep cached rows with a warning, and a removed folder choice falls back to Inbox.
  Both hosts share the exported `imapFolderName` and `imapFolderFailed` projections.
  Case variants of `INBOX` use one folder identity; other folder names stay distinct.
  Successful folder synchronization prunes bodies of expunged or UIDVALIDITY-reset
  messages while retaining saved bodies for rows still shown from an evicted folder.
  Successfully saved folder listings also retire cached mail and views for removed
  or non-selectable folders. Failed listing commits preserve shown rows; oversized
  lists and unavailable namespace discovery retain prior cached mail for retry.

- 02bb862: Organize, search and refresh IMAP mail. Messages from iCloud Mail, Fastmail and other
  IMAP servers can be marked read or unread, archived, moved to Trash or Spam (the
  folders the server declares by role), moved to any other folder, and moved back with
  Undo. Changes are saved on the device and sent to the server in order, surviving
  outages and relaunch; COPY fallback records its destination before deleting the source. An uncertain
  move without that record waits for explicit discard and is never replayed. A message
  another client moved, a recreated folder, a changed role mapping or a removed destination
  shows as the server has it. Servers without MOVE or UIDPLUS offer only read state.

  Online search also asks each IMAP server, covering up to 50 folders including the Inbox
  without Trash and Spam, and says when folders or older matches were left out. Its copy
  no longer names Gmail. IMAP servers that advertise IDLE report new mail while the Mac
  app runs and while the iPhone or iPad app is active.

- ebcb577: Send from iCloud Mail, Fastmail and other IMAP mailboxes through their SMTP server.
  Connecting or entering the password again now verifies SMTP on its own: iCloud Mail
  uses STARTTLS on 587 and Fastmail SSL/TLS on 465, and another server's form adds its
  SMTP server, port, SSL/TLS or STARTTLS, and an optional separate user name and
  password. A mailbox connected before this stays receive only until its password is
  entered again.

  Messages keep the Outbox's Undo Send, claim and recovery rules. SMTP refusals before
  acceptance are kept apart from an uncertain outcome, which is never sent again
  automatically. After SMTP accepts a message, a copy with its Bcc field is filed in the
  folder the server declares as Sent; filing again after a lost answer or relaunch finds
  that copy instead of adding another, and never resends the message. A mailbox whose
  server declares no Sent folder cannot send.

- a182684: Connect and read Microsoft mail on iPhone, iPad and Mac. Product Sign-In with Google or Apple no longer starts Gmail consent on its own: **Connect your mail** offers **Authorize Gmail**, **Choose another Google mailbox** and **Connect Microsoft mail**, and the account page adds **Add a Microsoft mailbox**. Microsoft actions appear only when the build has a configured Microsoft client ID or a mock provider. A personal Outlook.com or work/school Microsoft 365 mailbox connects through Microsoft's sign-in with read-only mail access, without any Gmail grant, and its Inbox joins the unified Inbox through Microsoft Graph: the newest 200 messages first, then delta changes, with bodies, inline images and attachments read on demand into the same encrypted caches. Cancelled or refused consent, tenant restrictions, an account without an Outlook mailbox, expired delta state and a refused grant each keep the Product Account and show a state to retry or authorize again. A grant refused while reading attachment metadata still asks for authorization when the message also exceeds the MIME metadata budget. Organizing, online search and sending stay Gmail-only for now.

  Microsoft messages without a usable conversation ID stay separate in the Thread view; messages sharing a conversation appear newest first. Malformed native capability replies keep Microsoft authorization unavailable without failing setup.

- a182684: Expose the registration record schema and mailbox descriptor type through the synthetic
  registration vault testing entry point so Product Sync fixtures use the public test contract.
- e9230a2: Organize and search Microsoft mail. Outlook.com and Microsoft 365 messages can be
  marked read or unread, archived, moved to Deleted Items or Junk Email, moved to one
  of the mailbox's own folders (nested ones included, shown by path), and moved back
  with Undo. Changes are saved on the device and sent to Microsoft Graph in order,
  surviving outages, throttling and relaunch, and a message or folder removed in
  Outlook shows as Microsoft has it. Online search covers every folder of each
  Microsoft mailbox beside Gmail's.
  Writes wait for current Trusted Device verification.

  New Microsoft connections ask for `Mail.ReadWrite`. Connections authorized before
  keep reading, and ask for Microsoft permission again the first time a change needs
  it. Organizing copy names the mailbox's provider instead of always saying Gmail.

- e2db13e: Send from Outlook.com and Microsoft 365 mailboxes through Microsoft Graph. Microsoft
  mailboxes are now offered in From, and their messages keep the Outbox's Undo Send,
  claim and recovery rules: the exact message, with its files, inline images, reply
  headers and Bcc, is handed to Graph's sendMail. Only definite non-delivery is retried.
  An accepted message leaves the
  Outbox; an uncertain one is never sent again automatically and is confirmed only from
  one Sent Items copy carrying its own Message-ID. Connecting Microsoft mail now also
  asks for `Mail.Send`; a mailbox connected before keeps reading and organizing, and its
  first refused send asks for Microsoft again. A Microsoft mailbox sends messages of up
  to 3 MB here to fit Graph's 4 MB request limit after base64 encoding.
- 6509f5d: Give every Mailbox Connection an explicit owning Mail Profile. Connections
  recorded before Profiles, which is every connection today, belong to the lossless
  Default Profile without changing any connection, Draft, Outbox or encrypted-record
  identity. Consumers constructing a decoded `MailboxConnection` must supply its
  required `profile`; old-form snapshot JSON remains accepted. Creating another
  Profile remains unavailable.
- 4a4f5cc: Read and search mail through an explicit Mail Profile. Each reading view shows
  one Profile. Native Mac windows currently open Default; mobile message links can
  name another with a `profileId` parameter, retaining it when the reader closes.
  Malformed selectors, a connection owned by another Profile, or an unknown Profile
  show nothing. `inboxMessages` and `createGmailSearch` now take a `{ profile, mailbox? }`
  scope instead of an optional mailbox ID, Inbox listings carry their `profile`, and
  `profileMailboxes` lists one Profile's mailboxes. `readingProfile` decodes
  absent, malformed and repeated `profileId` selectors. Mobile navigation retains
  the window’s Profile through reading, composing and returning to the Inbox. Draft
  senders and reader actions consume #646’s connection-Profile boundaries; the
  unified Inbox creates Drafts from the window’s Profile. Backend/native Profile
  Record Scope routing remains #647 work.

  Gmail and Microsoft Graph reading, cached bodies, attachments and authorization
  notices share that Profile scope. Online provider search remains Gmail-only.

  Reader Mail Assistance uses the reading Profile’s device-local consent, including
  Translation, and cancels retained work when that consent is revoked or the reading
  Profile changes. Account settings and Draft consent retain their staged Default
  Profile paths until #647 supplies their ownership and lifecycle.

- a285337: Keep Drafts and their delivery within one Mail Profile. `profileOf` gives a
  connection's Profile, and `sendingMailboxes` now requires the Profile whose
  senders it lists. The Draft store refuses a sender change into another Profile
  and a received attachment from another Profile, **Attach to New Message** never
  falls back to another Profile's sender, and `startResponse` leaves only the
  sending Profile's addresses out of **Reply All**, so its mailboxes must carry
  `profile`. Storage, Product Sync records and Outbox delivery are unchanged, and
  creating another Profile remains unavailable.
- 043d25c: Prepare both native clients for translated interface text. All interface copy, including registration, private sync, search, organizing, the reader, attachments and the Draft composer, now comes from one shared English catalog with per-key English fallback. The Language control under the Inbox and on the account page offers System default or a saved, device-local override. Dates and file sizes follow the device's regional format, including its calendar, numbering system and 12/24-hour preference, and Mac menus and window titles use the same catalog before JavaScript starts.
- 6ee2629: Removing a Trusted Device now seals the new key epoch separately to each remaining Trusted Device's own encryption key and to a replacement Recovery Key. Nothing the removed device held opens it, not its keys, earlier rings, enrollment secrets or earlier Recovery Keys. Each device binds a long-lived encryption key when it creates the account's keys, confirms admission or first unlocks with the Recovery Key. A bound key is never replaced, and a device that loses its key enrolls again as a new device.

  On iPhone, iPad and Mac, **Remove** now shows the replacement Recovery Key first and asks for its last four characters. Cancelling changes nothing. Confirming removes the device, activates the new epoch and makes the replacement Recovery Key current, all at once, after a recent sign-in. If the account changed meanwhile, a fresh key is shown to save and confirm again. A lost reply keeps the proposal on screen, and confirming again never removes twice.

  Remaining devices no longer have to adopt a removal before it completes. A device that was offline adopts the newest keys directly when it reconnects, without the Recovery Key. Writes sealed at an earlier epoch are refused and sealed again after adopting the new one. The previous Recovery Key stops admitting devices as soon as a removal activates.

  Losing a device encryption key preserves an unconfirmed Recovery Key or unanswered removal until it is settled. Ordinary private sync and enrollment decisions remain unavailable until the installation enrolls again.

- 7aba467: Load a message's remote images on request. Under the default Ask policy, the
  reader explains that loading reveals the device's IP address and when the
  message was opened, and offers Load images for that presentation; Never and
  Always load can be chosen for this device and for each Gmail mailbox on the
  account page. Images load only near the visible part of the message, six at a
  time per message and twelve across the account, through a native HTTPS fetch
  outside WebKit without cookies or credentials that refuses non-public
  destinations, pins one validated address while authenticating the original host,
  and repeats those checks for every redirect. Validated images are kept in a
  separate 250 MB encrypted cache scoped to each account, mailbox, message and
  source, which Clear remote content empties. Known tracking pixels never load.
  IPv6 answers that could translate to a private address are never used; hosts
  reachable only through such addresses keep their images as placeholders.
- 2dae6d7: Register content-free Gmail push wake routes on iPhone, iPad and Mac. After each
  verification, native code registers the APNs token with the relay and keeps a
  Gmail watch and an opaque route for every verified mailbox, renewing it before
  Gmail ends it. Each wake synchronizes only its routed mailbox and completes the
  system's handler. Removing a mailbox stops its watch when no other device needs
  it and removes its route; sign-out and deletion stop watches first. While the Mac
  app is active, its five-minute interval supplements wakes; otherwise it remains a
  fallback until every usable mailbox has a verified route outside the renewal
  window, and resumes when that coverage is lost.

  Register a newly received or rotated APNs token as soon as it arrives after
  restoring the account. Token changes cannot restart watches during sign-out or
  deletion, and a rejected device or deleted account clears its local access. The
  next registration operation closes the account view with its removal notice.

- 3f028f0: Gate every explicit On-Device Mail Assistance action, Summarize, Draft Rewrite and
  Suggest reply, and Translate, behind Mail Assistance Enablement. It defaults off
  on every device, is turned on or off from **On-device assistance** on the account
  page for the Product Account's Default Profile, and is stored only in this
  device's Keychain; sign-out, deletion and device removal purge it. While it is
  off the actions are hidden and nothing reaches Apple's model or Translation;
  turning it off cancels in-flight assistance and forgets shown previews.

  `@private-email/mail-core/assistance-enablement` exports the enablement store, and
  Mock Mail Sessions gain an `assistance-disabled` scenario and a `mailAssistance`
  provider. The hosts' `AssistanceContext` and `TranslationContext` now default to
  no assistance.

  The account page offers an explicit Apple Intelligence availability check only
  while assistance is enabled. It explains unavailable states without generating
  text and discards checks and status when assistance or the account changes.
  Unsaved device choices show saving or failure status and offer a save retry;
  turning assistance off closes the gate even if persistence fails.

- d802688: Add a Thread view to the Expo app at `/thread/[id]?mailbox=`. It stacks every
  locally cached message of the opened message's Gmail thread, newest at the top,
  opens scrolled to the opened message and highlights it. Quoted history in each
  message starts collapsed behind Show quoted text. Gmail's quote container, Apple
  Mail's and Thunderbird's cited blockquotes, an "Original Message" marker and a
  trailing run of `>` lines count as quoted history. The single-message reader still
  shows full bodies.

  Every cached message of the Thread mounts its body at once, and bodies load in
  newest-first mount order within the existing concurrency limits. Bounded
  rendering, viewport priority and off-screen distance ordering remain follow-up work
  in [#862](https://github.com/unwired-dev/product/issues/862);
  an older opened message can wait behind off-screen bodies. This slice does not
  qualify full conversation loading or native scroll anchoring.

- 5fc6fc9: Load Thread bodies by what the reader shows on iPhone and iPad. The opened message loads first, then the messages in view, then the rest by distance from the viewport, and scrolling reorders reads that are still waiting without changing each connection's two concurrent body loads or the device-wide four. After scrolling away, visible messages take priority over the opened message too, and switching Threads puts the current Thread ahead of pending background reads from the previous one. Every message of the Thread is brought onto the device, but only the opened body and bodies within one viewport of the visible range are mounted, so a long Thread no longer creates a body view and rich document for every message at once. The opened message now stays in place while the bodies above it load, until you scroll.
- a3293d1: The iPhone, iPad and Mac apps use the new Graphite palette: a graphite accent for links, tints, focus and unread dots, Apple-style neutral backgrounds, and a quieter selection colour in light and dark mode. Every text colour keeps at least 4.5:1 contrast on the background, sidebar and selected rows.
- fab7a42: Add the Command Palette to the Mac, iPhone and iPad clients. It finds and runs
  the open message's actions (Reply, Reply All, Forward, read state, Star, Archive,
  Trash, Spam and Move to… with its picker), New Message, Search Mail, Inbox and
  Account, with fixed ordering and fuzzy matching. The Mac keeps a command input
  at the top of each window and opens with View › Commands… (Command-P), Up and
  Down, Return and Escape, and a click outside closes it; iPhone opens by a header
  swipe on the Inbox heading, the reader's subject line or the composer's top bar,
  which now stay put while the content scrolls, with a one-time hint and an
  accessibility action; iPad also keeps the input in those headers. On iPhone and
  iPad, Search Mail leaves an open reader or composer before focusing the Inbox
  search field. The palette also stays available on the Account page, with the way
  back to the Inbox.

  On the Mac, Command-P leaves an active link confirmation in control of its
  window until the confirmation closes; other windows keep their palette entry.

  The iPad command input has a 44pt touch target in every header.

- fd7bf6b: Adopt the Graphite & Cinnabar design foundations on iPhone, iPad and Mac. Both
  clients now use the design's Light and Dark colors, spacing, radii and the
  macOS, iOS and reading type ramps. Mailbox and folder filters are chips with
  SF Symbols, blocked remote images show a quiet notice, and the reader's actions
  sit in a Liquid Glass toolbar group.
- 1438300: Rebuild the app shell around a Mailboxes sidebar and a floating search bar (#900).

  Keep the shell's floating sidebar, sidebar toggle and search/New Message controls translucent when combined with the redesigned reader's glass groups.

  - **Mailboxes:** a sidebar column lists **All inboxes** and its unread count, then each Mailbox Connection with its Inbox and unread count and, for IMAP, its selectable folders, and the **Account** page last. It replaces the mailbox and folder chips above the list. On the Mac it is a floating Liquid Glass column that a toolbar button hides and shows; windows at most 900pt wide start without it. On iPad it is the leading split-view column; on iPhone it is one Back away from the Inbox.
  - **Floating bar:** search and **New Message** share a Liquid Glass bar at the bottom of the message list, which rows scroll under. On iPhone and iPad the bar rises above the software keyboard while its search field is in use.
  - **Command Palette:** the Mac window's command bar spans the sidebar, list and reader; the palette's **New Message** follows the floating bar's button, so it is offered only while that button is enabled, and **Search Mail** focuses the floating bar's search field. On iPhone and iPad the Mailboxes title opens the palette by a downward swipe or its accessibility action, and **Search Mail** and **Inbox** bring the message list forward.

  - **Mail core:** export the shared mailbox sidebar projection through `mail-core/mailboxes`, including unread totals, selectable folders, selection, each mailbox's storage or synchronization problem, the IMAP folders whose last read failed, and authorization recovery.
  - **Sidebar status:** a mailbox whose storage is locked or failed, or whose provider could not be reached or needs authorization again, shows a warning beside its Inbox row with the problem as its accessibility value, so the problem is visible while another mailbox is selected. An IMAP folder whose last read failed shows the same warning on its own row, with **Folders could not be listed** as its accessibility value, until it is read again.
  - **Lapsed authorization:** a chosen mailbox whose provider authorization lapses stays chosen, showing its authorization notice and, in the heading, its authorization status, instead of falling back to **All inboxes**, so **New Message** cannot start a Draft from another sender. Any mailbox waiting for authorization keeps its place among the sidebar's mailboxes.

- 172b3cc: Redesign the message list on iPhone, iPad and Mac. Rows are three lines with
  the unread dot, Gmail's star as a flag and the arrival time, grouped under Today,
  Yesterday, Last Week and month dividers. The header subtitle names the shown
  mailboxes with the unread count, Syncing or Offline. Empty, syncing, offline,
  storage and authorization states use the design's No Mail copy, skeleton rows
  and quiet banners with push buttons.

  The default preview occupies one line. iPad uses its own list typography and
  spacing in both orientations. Search headers show the result count.

- 1276608: Redesign onboarding, account setup and device trust on iPhone, iPad and Mac (#907).

  - **Welcome and Sign In:** signed out, the app opens on a deep graphite Welcome with the cinnabar **Continue**. It leads to Sign In: **Sign in with Apple** in Apple's black or white button, then **Sign in with Google**, with the Private Sync fine print and the language choice. Mac and iPad show the brand panel beside the form; iPhone stacks the actions at the bottom and returns to Welcome with **Back**. A removed-device or deleted-account notice opens Sign In directly.
  - **Connect your mail:** the first mailbox is chosen from provider rows: **Gmail**, **iCloud Mail**, **Microsoft 365 and Outlook** when the build supports it, **Fastmail** and **Other IMAP Account**. An IMAP row opens its form in place, and **Cancel** returns to the list. **Choose another Google mailbox** stays below the list. When Microsoft refuses the mailbox, its explanation shows as a warning notice above the providers. **Add an IMAP mailbox** on the account page uses the same rows.
  - **IMAP form:** fields sit in labeled rows, grouped into the account, **Incoming (IMAP)** and **Outgoing (SMTP)**. SMTP security is a pair of choice chips, and blank SMTP credentials show **Same as incoming**. **Cancel** comes before the primary **Connect**.
  - **Trust cards:** **Save your Recovery Key**, **Approve this device**, **Use your Recovery Key**, **Approve a new device** and **Unlock your device** are cards with an icon, a title and description. The four pending trust steps retain their cards on the setup page and in Settings. On iPhone, Save your Recovery Key, device approval and Recovery Key entry keep the deep brand color and large leading title in both appearances. Recovery Keys and approval codes sit on a quiet tile. Trust steps stay together on the existing setup page so approval, recovery, sign-out and account deletion remain available; the frames show separate pages and sheets. Remove Device keeps Settings' confirmation modal and its full safety explanation, with a device icon tile, centered copy and iPhone pill actions. Both hosts name the device in the confirmation title.
  - **Buttons:** setup and trust-card actions use the design's quiet fill, with the accent fill for each step's primary action and destructive text for **Decline**. Other account actions retain grouped Settings controls.
  - **Enrollment codes:** the complete code wraps between monospaced four-character groups, with its original value retained for accessibility and approval.
  - **Mail core:** the theme adds the `appleButton` and `appleOnButton` colors for Sign in with Apple in Light and Dark.
  - **Manual IMAP setup:** the provider row describes compatible IMAP and SMTP providers without promising universal server support.
  - **iPhone setup spacing:** match the approved 24pt side margins and 10pt gaps, and keep the initial heading and final controls clear of the safe area.

- cb69e6d: Match New Mail Notifications to the design (#908). Without sender and subject previews, a notification now shows the app's name with "New mail". Notifications group by Mail Profile and offer Reply, Archive and Mark as Read: Archive and Mark as Read act after unlocking without opening the app, and Reply opens the message and starts a reply.
- 80b3de7: Send Microsoft messages with files larger than Graph's single-request limit, up to 150 MB
  with a body that still fits one Graph request. Before
  its handoff, such a message is saved without its files as an Outlook draft, each file is
  attached from native code (through an upload session when it is 3 MB or larger), and the
  draft is then sent once with the Outbox's existing claim, Undo Send and uncertain-outcome
  rules. A refused or interrupted preparation sends nothing and is tried again, replacing
  any draft an interrupted attempt left; an uncertain send is confirmed only from Sent
  Items by its Message-ID. The Microsoft too-large message no longer names a 3 MB limit.
  Pending cleanup of a known-unsent Outlook draft survives offline Edit and relaunch;
  every upload range requires current device trust.
- e909300: Synchronize Mail Profile definitions and connection ownership through end-to-end
  encrypted Private Sync. The registration store can now create, rename and remove
  Profiles and move a Mailbox Connection between them. A Profile named offline is
  published once Private Sync is reachable. Moving a connection and removing a Profile
  need Private Sync; they report `profile-changed` when another device wrote first,
  and removal reports `profile-in-use` while the Profile still owns a connection.
  Pending Profiles survive authorized re-enrollment after device-key loss. Removal
  fences delayed first publication, and confirmed versions prevent older records
  from reviving a removed Profile or regressing ownership.
  Confirmed reads and writes survive later publication failures and relaunch.

  - The registration snapshot lists the other Profiles (`profilesOf`) and each
    connection's synchronized `profile`.
  - `NativeRegistrationVault` adds `sealProfileRecord`, `openProfileRecords` and
    `recordProfiles`.

  The apps do not offer creating another Profile yet.

- 9aafacb: iPhone's Move picker nests folders beneath their parent, tints their symbols, shows
  unavailable folders dimmed and the Inbox's known unread count, searches by full path, and
  lists the account behind Back. Gmail on iPhone moves through the same picker, with its
  label checkboxes listed under More. IMAP folder listings keep the server's hierarchy
  delimiter.
  Microsoft folder listings preserve path segments so a slash in a folder's own name
  does not create false nesting.
  Microsoft Inbox descendants follow the app's language while custom folder and Gmail
  label names stay literal.
- 76fd227: Redesign search on iPhone and iPad: focusing the search field opens a search mode with Close Search beside the field, results under Top Results with the query's words in bold in each sender and subject, and, in a single mailbox or folder, an All Mailboxes / Current Mailbox choice. Editing or clearing the query keeps search open instead of flashing back to the Inbox. A new Filter button narrows the Inbox to unread mail, mail from today or chosen mailboxes through the Filters sheet, and shows what the Inbox is filtered by. Filters opens as a full-height sheet on iPhone and as a popover above the Filter control in a regular-width iPad window, where the floating bar spans the whole window with a centered 400pt search field. The theme adds the 18pt `radius.popover` token. `matchedRanges` in `mail-core` finds where a query's words appear in a field, matched as search matches them. The shared `filterMessages` projection applies the host's `InboxFilter` settings to validated listed metadata.

  While iPhone search replaces the heading, a downward swipe on its field opens the Command Palette. The field keeps its palette entry methods if private storage locks during search.

- 8d15586: Every device after a Product Account's first now signs in as a Pending Device and joins only when an existing Trusted Device approves its Enrollment Code or the Recovery Key unlocks it. Signing in alone gives a new device no account data, Product Sync, push routing or Gmail authorization. The iPhone, iPad and Mac apps show an enrollment gate instead of "This device cannot join". The gate shows the code with **Check for approval**, offers **Use your Recovery Key**, explains why approval is needed, and allows signing out or deleting the account. A device becomes trusted only after it stores the authorized keys and confirms them.

  After a device removal, new devices can join again. The removed device's own identifier stays refused, and under a new identifier it waits like any other device. While the removal's key rotation is pending, only the replacement Recovery Key admits a new device. Convex now publishes a Recovery Key verifier with each recovery envelope, and the unseen-identifier lock and its identifier migration are removed. Pending Devices are limited to one per installation and three per account, and each ends with its Enrollment Code.

  Convex also removes the Product Sync reads that needed only a Product Sign-In; all Product Sync reads now require a Trusted Device proof. The legacy Swift client can no longer add a second device.

- 84a6f8d: Add Sign in with Apple as a Product Sign-In choice on iPhone, iPad and Mac, continuing into the separate, resumable Gmail authorization. Keep Apple relay addresses as contact information only, never link identities by email, and accept the replacement hosts' bundle IDs as Apple audiences in Convex.
- b45a92b: Compose rich-text Drafts on iPhone, iPad and Mac. **New Message** opens an adaptive composer with the sending mailbox always shown, validated To, Cc and Bcc recipients that refuse duplicates, a subject and a formatted body with headings, lists, quotes, code and inline marks, Markdown shortcuts, and Undo and Redo. Every edit autosaves in order to encrypted storage on this device for the signed-in Product Account; a Draft that cannot be saved stays open. Drafts are listed apart from received mail and reopen after an interruption or relaunch without being sent. A Draft whose mailbox is removed or needs Gmail access again keeps it until another mailbox is chosen. Signing out or deleting the account removes its Drafts from this device.

  Unfinished To, Cc and Bcc text also survives an interruption. Undo and Redo retain earlier recipient typing when correcting text or moving the caret.

- b0b3267: Run the Persistent Inbox and Registration stores as Effect programs with tagged errors. Storage and registration failures are now logged with their cause; Schema causes name the failing path without its value, so no mail content or account data is logged. Persistent Inbox stores no longer expose `dispose`, and the unused `Mailbox` service, `MockMailbox` layer, `listInbox`, `readMessage` and `MessageNotFound` are removed.
- dfab40f: Add Google Product Sign-In and separate, resumable device-local Gmail authorization in both native hosts. Validate Gmail grants before connection, retain accounts after interrupted consent, and keep Google refresh credentials off the backend.
- 7c38123: Link Google and Apple as verified alternate sign-ins for one Product Account. Linking reverifies the current sign-in, issues a short-lived single-use ticket bound to the Trusted Device, and completes only after the other identity signs in recently. It never merges accounts, matches by email or turns a Gmail mailbox into a sign-in. Either provider then opens the same account, and `productAccount:connect` reports its Sign-In Providers and rejects reconnects that would reach another account.
- 819d141: Connect more than one Gmail mailbox on iPhone, iPad and Mac. The account page lists each mailbox with its state, adds another with Gmail consent, and asks before removing one. Adding a Google account that is already connected authorizes it again instead of duplicating it. Each mailbox keeps its own Gmail access, encrypted cache, waiting changes and synchronization, so a refused grant in one mailbox never blocks reading or organizing another. The Inbox shows every mailbox together, newest first in a stable order with each row naming its mailbox, or one mailbox at a time. Removing a mailbox deletes its Gmail access and saved mail from this device, marks it removed in private sync so other trusted devices remove it too, and leaves its mail in Gmail. A mailbox saved before this change keeps its cache and waiting changes.
- 30b173c: Organize Gmail mail from the Inbox on iPhone, iPad and Mac: mark as read or unread, star, archive, move to Trash, report spam, add or remove labels, move to a label, and undo the latest removal. Each action uses Gmail's labels, shows at once and is saved in the encrypted cache while awaiting a result, so outages and relaunches keep saved changes and send them in order later. If only the saved Inbox becomes available before a change can be saved, it rolls back and the Inbox announces that the request could not be saved; reconnect, then repeat it. Confirmation, permanent refusal or an explicit discard removes the pending change. Gmail refusing a change shows the message as Gmail has it and says so; labels changed in Gmail arrive through history. The reader has keyboard-accessible action buttons and label checkboxes, and the Inbox offers Undo after a removal. VoiceOver offers the common actions on each Inbox row and announces every action's outcome. Native code writes the Gmail request and keeps the mailbox credential. A device found removed while organizing opens the account page's removal explanation.

  Competing store instances keep a change pending while its attempt is running, so a later reversal cannot be overtaken by a duplicate write. Completed failures can be retried immediately, including from another instance or after relaunch.

- 15988d9: Persist preview Inbox read state in native encrypted storage. Keep encryption keys and synthetic credentials in device-local Keychain storage, preserve data on storage failures, and share committed changes across independent Mac windows.
- 7048de3: Initialize End-to-End Encrypted Product Sync for a new Product Account. The first Trusted Device creates device-held keys, publishes a Recovery Key envelope through the new `productSync:initialize` mutation, and presents the Recovery Key until its final group is confirmed. Initialization succeeds only for an account with no key material, so a device without local keys for an existing account enters enrollment instead of replacing them. The authorized Gmail mailbox descriptor round-trips as an encrypted record bound to its account, identifier, key epoch and schema.
- ed92255: Add a framework-independent Effect v4 mock mailbox and theme tokens consumed by
  a workspace-managed Expo iPhone/iPad Inbox with native split-view selection.
- ee99e36: Open Gmail message bodies on iPhone, iPad and Mac.

  - **Rich reader:** HTML mail renders in an isolated WebKit view from a sanitized, app-generated document. It runs no page JavaScript, keeps no website data, makes no network loads, and cancels every navigation. Remote images become placeholders, tracking pixels are removed, and visible inline images are shown once their bytes are validated. Plain-text mail, and any message the rich view cannot render, shows as selectable text.
  - **Multiple readers:** windows share the body download while each image presentation stays within the shared budget. Opening another window preserves the document and reading position in existing readers.
  - **Links:** a link opens only after the person confirms its full destination. Suspicious links explain why and offer Copy link or Proceed, and every link is reachable from the keyboard.
  - **Saved bodies:** opened bodies are saved in an encrypted cache on the device, so they reopen offline. After the Inbox is available, recent single-part messages from the last 30 days are prefetched one at a time, yielding to messages the person opens.
  - **Cache limits:** saved bodies are sealed to their mailbox and message and stay within a 500 MB device limit. Opened older bodies are evicted before prefetched ones, and the recent working set is protected as soon as the cached Inbox is interactive. Body storage runs off the main thread; locking or changing the mailbox prevents a suspended read from showing its result. Bodies leave with their message, another mailbox choice, sign-out or deletion.
  - **Unavailable bodies:** a body that cannot be shown says whether it still needs downloading, needs Gmail permission again, or is no longer in Gmail.

- e1d65f9: A device without an available Trusted Device can unlock Product Sync with the
  Recovery Key. It reads the account's recovery envelope and opens it only on the
  device, then adopts the account keys, withdraws its approval request and reads the
  synchronized mailbox list. Gmail still needs its own authorization on that device.
  A wrong or foreign key, or an interrupted attempt, preserves encrypted product
  data and creates no replacement keys. Recovery renews authentication and may renew
  the device's approval request; verified keys saved before an interruption survive
  relaunch. The screen explains that losing every
  trusted device and the Recovery Key leaves encrypted product data unrecoverable,
  and it offers no reset.
- 34651eb: Remove another Trusted Device from the iPhone, iPad and Mac apps. Removal asks for a fresh sign-in and rotates the Product Sync keys, and it replaces the Recovery Key. Remaining devices adopt the new keys. A removed device deletes its account data and credentials when it next connects, including after an Apple relaunch. Saved-account operations check removal before opening sign-in, linking or Recovery Key prompts, so cancelling a prompt cannot retain a removed device's keys or credentials.

  Retrying a removal whose reply was lost shows its adopted replacement Recovery Key. A completion notice applies only to that earlier target; choosing another device preserves the key without claiming that device was removed. Confirm the key before starting another removal.

- 2d82cf4: Sign out of the current device, or permanently delete the Product Account, from the iPhone, iPad and Mac apps. Each action is confirmed first. Sign-out unregisters the device and its push routes, then removes the account's keys, credentials and session data from the device. Deletion asks for a fresh sign-in: with Apple whenever Sign in with Apple opens the account, so its authorization is revoked, and otherwise with Google. Convex adds a recently authenticated `POST /product-account/delete` route, so Google-only accounts can be deleted. Other devices purge a deleted account when they next reach Convex. Mail in Gmail is never deleted.

  Save and confirm an offered Recovery Key before signing out. Interrupted removals stay paused across relaunch and can be retried; acknowledged local cleanup finishes before provider authentication.

  A definite refusal of the first deletion attempt keeps the account usable. Refused retries of an unanswered deletion stay pending until confirmed. If this device learns that Apple also opens the account, its next deletion attempt uses Apple.

- e4bdb26: Show the connected Gmail mailbox's Inbox on iPhone, iPad and Mac. Once setup needs nothing more, launch opens the Inbox; the Account button opens the account page, and Open Inbox returns. The first synchronization lists the Inbox newest first in pages of 50, showing each page as it arrives and keeping the newest 200 messages on the device. Later activations apply arrivals, archiving, deletions and read changes from Gmail history. Every step commits with its checkpoint in an encrypted cache, so relaunch, interruption and expired history neither lose nor duplicate messages. The cached list stays visible while Gmail is checked, when Gmail needs permission again, and when it cannot be reached. Gmail tokens stay in native code, mail metadata stays on the device, and sign-out, deletion and choosing another mailbox remove the cache.
- 6f28fe0: A new device of an existing Product Account asks a Trusted Device for approval and
  shows a one-time Enrollment Code. The trusted device seals the account's Product
  Sync keys to that device with HPKE, using the code as the pre-shared key. Convex
  stores only the request and the sealed approval through the new
  `productSyncEnrollment` functions. It refuses replayed, expired, declined,
  superseded, revoked and mismatched approvals without touching account keys. The
  approved device reads the synchronized mailbox list while Gmail still needs its own
  authorization.

### Patch Changes

- 30829e8: Starting a Draft that fails unexpectedly, for example because a Draft subscriber
  throws, no longer leaves a blank Draft behind. Repeated failed New Message presses
  on iPhone, iPad and Mac no longer accumulate empty Drafts that the next save keeps.
- 2b51737: The shared IMAP Inbox now leaves the Bcc field, with its folded lines, out of
  the copy it submits through SMTP, and native `imapSend` submits the message as
  given. Recipients still see no Bcc recipient, and the Sent copy keeps it.
- b9f0c48: Clients that cannot keep Mail Profiles apart are now fenced out before any Profile is
  published. Each device declares its Mail Profile capability. Convex refuses an account's
  first Profile record while a Trusted Device has not declared it. Once the account holds
  Profile records, it serves Private Sync only to clients that present the capability, so
  older builds must upgrade. Creating, renaming, removing or moving into a Profile now
  reports why it was refused: an upgrade is required, the Profile still owns a connection,
  or another device changed it first.
  An unpublished Profile removed while fenced stays removed when its delayed publication
  arrives empty. If it gains live or unknown ownership first, the stale removal is
  cancelled and the Profile returns without moving its connections into Default.
- 7a9018b: A configured launch on iPhone, iPad and Mac now opens the Inbox when a Trusted Device
  has lost its local keys and only optional Recovery Key entry remains. **Unlock private
  data on this device** stays available in Settings under **Account & Devices**. Recovery
  Key confirmation, an unanswered removal's replacement Recovery Key, device approvals,
  unsaved mailboxes, locked storage and unfinished sign-out or deletion still open the
  account page first.
- f608e2b: While a launch reads the saved registration, the app shows Welcome's breathing seal and **Opening your mail…** instead of Welcome, so an installation with a Product Account no longer flashes Welcome before its Inbox or setup.
- 27d75cc: Keep an Inbox row that an organizing action removes on screen while it collapses and fades, and grow it back from its current height on Undo or when a refused, rolled-back or discarded change returns it, in every window. A scroll, a selection or another action finishes a leaving row; synchronization never moves rows and keeps a scrolled list's topmost visible row in place (#1091).

  Expose the shared organizing-row continuity projection through mail-core/mailboxes so both hosts use the same outcome and placement rules. Rows follow provider message IDs; an IMAP Inbox snapshot now names the ID each verified move started from (`originalIds`). Provider snapshots name the messages with unfinished changes (`organizing`), including an IMAP Undo still moving back, so a restored row stays the same row and a confirmed removal stays quiet even while another message has unfinished work.

  Preserve Undo motion after a failed IMAP destination refresh and ignore a mobile exit completion delivered after the same row has started returning.

  Wait for the native iPhone Inbox column to finish appearing before its row exits, so a slower Back transition cannot conceal the removal.

  Finish leaving rows when notification navigation selects another message, and preserve synchronized message details throughout a later removal. The shared projection takes each row's stable displayed content through `ShownRows.contentOf`.

- 3f6507c: Inbox Filters open in the native SwiftUI sheet on iPhone and compact-width iPad, and in a native popover on the Filter control in a regular-width iPad window. The theme drops the unused `radius.popover` token, since the system popover owns its corner radius.
- f561120: Removing a Trusted Device on iPhone and iPad now asks in the system alert: iOS presents it, moves VoiceOver focus to it and returns focus afterwards, and its message scrolls at large text sizes (#1120). The theme drops `scrimMac`, which only that removed custom confirmation used.
- 844cf27: Return the running download to every caller that asks for the same received attachment, and let Forward await it instead of watching the Inbox for its state.
- 4b314a8: On-device summaries and rewrites ask for the language of the message or authored text (#1164). When it confidently identifies that language, the native binding names it to Apple's model and rejects an unsupported language or a confidently detected output language switch as `unsupported-language`. The preview explains the limitation and mail and Drafts stay unchanged. Rewrite instructions forbid added subject lines, greetings and signatures. The assistance qualification corpus is now version 4, with heuristic checks for language switches and added letter framing. Generated text still needs human review.
- f2d35d2: Deleting a Product Account no longer leaves the device stuck on **Confirm account
  deletion** when Apple refuses the deletion's authorization. Convex now answers that
  refusal as an aborted deletion that kept the account, instead of an unknown server
  failure, and the device returns to the account, saying nothing was deleted, even
  after an earlier attempt whose reply was lost.
- ea786e3: The shared IMAP Inbox now reads the folder list through a short-lived native
  IMAP session: native `imapOpen`, `imapCapabilities`, `imapListFolders` and
  `imapClose` replace `imapFolders`. TypeScript assigns folder roles, recognises
  the Inbox and reads the MOVE, UIDPLUS and IDLE capabilities. Native code runs one
  command at a time on a session and closes it when TypeScript is done, when it
  stays unused, or when its connection generation changes.
- 149d61b: The shared IMAP Inbox now synchronizes folders in TypeScript over a native IMAP
  session: native `imapExamine`, `imapEnvelopes` and `imapFlags` replace
  `imapSynchronize`. TypeScript keeps the checkpoint and UIDVALIDITY reset, counts
  arrivals from UIDNEXT and the folder's message count, and reads the newest window,
  new arrivals and the flags of cached messages. Native code still refuses a folder
  without UIDVALIDITY.
- e953984: The shared IMAP Inbox now searches folders in TypeScript over a native IMAP
  session: native `imapSearch` searches one examined folder of an open session and
  returns its newest matching UIDs and match count, and TypeScript reads their
  envelopes, skips folders the server no longer selects or that lack UIDVALIDITY, and
  says when folders or older matches were left out.
- c6b0be9: The shared IMAP Inbox now plans read-state changes, stars and moves in
  TypeScript over a native IMAP session. Native `imapSelect`, `imapFlags`,
  `imapStore`, `imapMove`, `imapCopy` and `imapExpunge` replace `imapModify`.
  TypeScript checks UIDVALIDITY and presence, chooses MOVE or COPY with
  `UID EXPUNGE`, resumes a saved COPYUID without copying again, and treats a
  command that failed after it was sent as interrupted.
- c509c4b: The shared IMAP Inbox now waits with IDLE over a native IMAP session. Native
  `imapIdle` takes a session handle and reports the kinds of server events it saw,
  and ends when its session closes. TypeScript checks the IDLE capability,
  classifies events as a change, the server closing the connection, or neither,
  and keeps waiting through other events until its five-minute bound. Stopping a
  watch closes its session.
- b337451: The shared IMAP Inbox now finds and files Sent copies in TypeScript over a native
  IMAP session: native `imapSearch` also matches a Sent copy's MIME boundary in the
  Content-Type header, and the new native `imapAppend` appends an Outbox message, read,
  to a folder. TypeScript searches the Sent folder for the boundary and appends only when
  no copy is there, so a lost answer still never files a second copy. The native
  `imapFileSent` and `imapFindSent` operations are removed.
- bbd0635: Renew this launch's Product Sign-In before Mail Profile and notification writes
  after a relaunch: Google renews silently and Apple asks to sign in again, so
  New Mail Profile… no longer fails with an impossible “Try again”.
- 9db4ef4: Secondary text, including section headers, captions and timestamps, uses the approved solid colours: `#4F4F54` in Light and `#B0B0B5` in Dark. These improve contrast on the documented opaque surfaces. Remaining Mac contrast-audit failures, including the Dark sidebar, are tracked in [#1550](https://github.com/unwired-dev/product/issues/1550).
- a35a049: Name reader controls without repeating their role. A blocked image without a description
  shows and reads "Image not loaded" in the app's language instead of showing "Image" under an
  image label, kept to one line within a small sender-sized placeholder, and each message link's keyboard control is named by the link's text or
  destination instead of "Open link: …" and is underlined like other links.
- 5e27303: Add New Label… to the Mac reader's Gmail Labels submenu: a native alert asks for a name, then the label is created in Gmail and applied to the message. Gmail label creation is a new native write that receives only the label's name, and menu submenus can now group their items.
- bb71ffb: On iPhone and iPad, a message sent just before switching apps or locking the device finishes its Undo Send Window and reaches its provider within the background time iOS grants; otherwise it stays queued with its original deadline until the app is active again.
- d65b96e: Settings explains a remote-content choice it couldn't save: the pop-up keeps the saved choice and a warning under the row, announced to VoiceOver, says what is still set until the next change. Clear Saved Remote Content shows Clearing… with an activity indicator, and Check Deletion Status shows Checking deletion status… with an indicator, each disabled while it runs, on Mac, iPhone and iPad.
- 4cda3ac: When storage refuses to return an Outbox message to the Drafts, a toast above the search bar says so with Try Again, and VoiceOver hears it at once. When Check Again finds a message in Sent, VoiceOver hears that it is in Sent, on Mac, iPhone and iPad.
- e451786: Render HTML mail with the sender's phone layout: admit sanitized `max-width` media
  rules for geometry and type, keep a link-only cell's background with a contrasting
  label, keep words whole, and let long URLs wrap at their punctuation.
- b7fc9a4: Removing a mailbox in Settings keeps its confirmation open while the removal runs: Remove shows Removing… with an activity indicator, and Remove and Cancel are disabled. If the mailbox could not be removed, the confirmation stays with a warning, announced to VoiceOver, that says it is still connected and, when this Mac, iPhone or iPad is offline, says so; Remove and Cancel are enabled again. A removal that applied before its reply failed closes as removed. If its outcome cannot be read back, the confirmation stays with an uncertainty warning and allows retry without claiming the mailbox is still connected.
- cc0e828: A valid Gmail connection no longer shows **Gmail needs your permission again**
  when the app returns to the foreground during synchronization. While the
  foreground account check verifies the connection again, its mailbox and body
  reads are pending rather than refused, and the saved Inbox stays shown until the
  synchronization after the check. A grant Gmail actually refuses still asks for
  Gmail access.
- e5614a1: Log why a New Mail Notification was or was not posted, without mail content or identifiers.
- d5badea: Gmail mailboxes download the metadata of their whole All Mail history in the background once the Inbox is current, 100 messages per page, into encrypted history segments beside the mailbox cache. The download resumes after relaunch or an interrupted page, keeps later Gmail changes, and starts a new pass that keeps the earlier history visible when Gmail's history ID expires. Scrolling past the newest 200 messages of the Inbox or a Gmail view reveals older downloaded mail without asking Gmail, and the Gmail Inbox state reports downloaded messages, Gmail's total and whether the history is complete.

  Messages outside the saved cached views open on demand without saving their bodies. An open still succeeds if synchronization moves the message out of those views while its body downloads.

- 1c52450: While a Gmail connection's history is still downloading, its All Mail subtitle shows how much has downloaded, such as "41,210 of 86,400 downloaded", and All Mail ends with a "Downloading older mail…" row that names the month the list has reached instead of the note that older mail stays in Gmail.
- 85bbda1: Show the Sync Status Capsule above the iPhone and iPad Inbox bar: it counts
  accounts still updating, measures All Mail's history download, and replaces
  per-mailbox "could not be reached" notices with one attention summary and
  Try Again for the unreachable mailboxes. A Gmail history download paused by a
  failed read now reports `paused` and asks for Try Again instead of showing progress.
  Authorization failures remain in Attention alongside their access-repair notices,
  including when a refresh interrupts an unfinished history download.
- 12d2688: Folding recorded changes into downloaded Gmail and Microsoft history no longer
  places a changed message whose receipt equals a segment's oldest into that
  segment. Such a message may still be held by a later segment the fold has not
  read yet, so an unfinished fold step saved it twice: history progress counted
  it twice and scrolling could show it twice until the fold finished.

  Restored mail at an unfinished pass's oldest receipt remains available offline
  after folding, even when later listing cannot recover that equal-receipt mail.

- aa6fe44: IMAP mailboxes download the metadata of every selectable folder in the background once the Inbox is current, Inbox first, newest first and at most 500 messages per bounded UID-range read, into encrypted history segments beside the mailbox cache. Each folder's download keeps a durable checkpoint under its UIDVALIDITY and resumes after relaunch or an interrupted read; a changed UIDVALIDITY restarts only that folder. Arrivals during or after the download are added and messages expunged meanwhile are removed. History survives eviction of the bounded opened-folder caches, and the IMAP Inbox state reports downloaded messages, the folders' total and whether the history is complete or paused, which the existing sync status shows.
- 7004e1a: Microsoft mailboxes download the metadata of their Inbox, Sent Items, Archive and own folders in the background once the Inbox is current, 50 messages per page, into encrypted history segments beside the mailbox cache. The download resumes after relaunch or an interrupted page, keeps new, moved, deleted and read mail current through each folder's delta link, and lists a folder again, keeping its earlier history counted, when Graph expires that link. The Microsoft Inbox state reports downloaded messages, the folders' total and whether the history is complete, so the Sync Status Capsule includes it; throttling pauses the download until the next synchronization.
- f1d4a0f: Keep validated link destinations in the Semantic Message Document through edits, Draft storage and Product Sync, and render them in outgoing HTML and plain text.
- 373fbc2: Underline linked Draft text and edit or remove a link's text and destination with the Link Editor on Mac, iPad and iPhone.
  Keep invalid pasted link labels out of the Draft so link edits remain saveable.
- c22af1b: Keep block alignment in the Semantic Message Document through edits, Draft storage and Product Sync, and render it in outgoing HTML.
- 05bf301: Keep text color in the Semantic Message Document through edits, Draft storage and Product Sync, and render it in outgoing HTML.
- 2cb0905: Keep background color in the Semantic Message Document through edits, Draft storage and Product Sync, and render it in outgoing HTML.
- d6ea20d: Keep font family and size in the Semantic Message Document through edits, Draft storage and Product Sync, and render them in outgoing HTML.
- 10ed643: Read Draft HTML from Gmail, Apple Mail, Outlook and outgoing mail into a Semantic Message Document, reporting what the document cannot hold. Outgoing mail keeps a code span's own font.
- 1023672: On Mac in Dark, the Inbox and Settings sidebars lay a 92% graphite backing over their glass, so secondary text such as section headers and account labels keeps 4.5:1 contrast whatever is behind the window.
- b956ddf: List the open Draft's Send, Attach File…, Add Cc and Bcc and Discard Draft
  commands in the Mac Command Palette, under a Draft section named for its subject.
  A New Message window's palette no longer lists the disabled Selected Message
  commands.
- f65981f: When Microsoft history finishes listing the folders Move to does not list, the folders it found join the download in the same step, so the download progress no longer briefly shows complete before them.
- fcec6f4: Add a link to selected unlinked Draft text with the Link Editor on Mac, iPad and iPhone, and name an invalid link destination after Return or on leaving the Link field.
- 13d15bf: Offer Rewrite, Translate and Suggest reply from one Writing tools menu in the iPhone and iPad composer.
- 9456102: Store a Mac composer's Draft only when the person chooses Save or sends it, as in
  Mail. Editing no longer saves or shows a save status. Closing an unchanged Draft
  closes at once and an empty one is removed; otherwise the window asks whether to
  save the message as a draft, and Don’t Save deletes it. Opening another Draft,
  New Message, received mail on compact layouts, Command-W, the window's close button
  and Quit ask the same question first.
  An open composer keeps its attachment and image bytes when another window deletes
  its Draft.
- 8355a0d: iPhone and iPad Settings › Mail Profiles choose a Profile's Color and Icon from
  system pull-down menus after its name, and list each Profile with its styled
  monogram. The Primary Profile shows Graphite and First Letter. Shared menu
  items accept a `symbolColor`, which iPhone and iPad menus draw as the symbol's
  color.
- dbc72c6: Show a Draft's stored alignment, fonts and colors in the Mac composer, adapting
  low-contrast colors for Dark on screen only. Preserve italic when a stored font
  is unavailable.
- bc6c49e: Leave an IMAP connection out of All Mail, with a notice, until its server marks one Junk and one Trash folder, so All Mail no longer lists its Spam and Trash.
- e0a141c: Store an IMAP connection's chosen Spam and Trash folders through Product Sync and use them where its server marks none, so All Mail, Spam, Trash, their quick actions and search follow the choice.
- c8b8223: The iPhone and iPad reader shows a single Gmail meeting invitation's card and sends Accept, Maybe or Decline to the organizer, with Check Again, Respond Again… in a system alert, and Sign In….
- 611e189: On iPhone and iPad, an IMAP connection left out of All Mail because its server marks no Spam or Trash folder offers Choose Folders… in its notice, a sheet for choosing those folders by name. A ready IMAP Inbox state now reports the Spam and Trash folders its server marks itself as `marked`. A chosen folder no longer takes a role the server marks on several folders, so none of those folders loses it. Move to Inbox is offered from every folder the server marks as Spam or Trash, even when it marks several.
- 461ba87: On the Mac, an IMAP connection left out of All Mail because its server marks no Spam or Trash folder offers Choose Folders… in its notice, an AppKit sheet for choosing those folders by name with the same rules as iPhone and iPad. `@private-email/mail-core/mailboxes` now exports the shared folder choice model (`folderChoice`, `startingPicks`, `ambiguousFolders`) that both clients render. When the server marks only one of the two folders, the Mac and iPad sheets are titled "Choose a Spam Folder" or "Choose a Trash Folder", as the frames show; iPhone keeps "Spam Folder" or "Trash Folder".
- a90be5c: A Gmail invitation that moved the meeting after you answered it shows an Updated badge, the earlier time and your earlier answer on Mac, iPhone and iPad, and asks you to respond to the new time.
- da46f67: On iPhone and iPad, Settings › Email Accounts lists each IMAP connection whose server leaves Spam or Trash unmarked under Spam and Trash Folders, warning that it is not in All Mail until both are chosen and naming the chosen folders afterwards; Choose Folders… or Change… opens the same folder sheet as the All Mail notice. `@private-email/mail-core/mailboxes` now exports `folderSummary` for that row.
- 5bbb2bd: On Mac, iPhone and iPad, a Gmail invitation response whose mailbox is removed from Unwired while it sends shows Not sent with the removed address and no response buttons, and is never sent from another mailbox.
- d93343d: On Mac, iPhone and iPad, a Gmail invitation update that names one meeting of a weekly series but also carries the series' rule says Unwired can’t tell which meeting it is and offers no response, instead of saying it can’t read the invitation.
- 90be0d8: Read tables in Draft HTML into a Semantic Message Document as rows of cells with merged cells, reporting table formatting it cannot hold yet, and write them to outgoing HTML.
- a19492a: Write Semantic Message Document tables in the outgoing plain-text alternative, one line per row with a tab between cells.
- d33a594: The Registration store's `chooseFolders` resolves whether the IMAP connection now holds the
  chosen Spam and Trash folders, so the iPhone, iPad and Mac folder sheets no longer check it
  themselves.
- 86b7197: Invitation responses word their own subject and text: `respond` and `respondAgain`
  take the person's translation instead of a prepared copy. `invitationResponding`
  gives an invitation card its Responding status and whether an offline device or a
  refused sign-in blocks responding, in place of `invitationBlockedBy`.
- 26f2a78: Synchronize each Mailbox Connection's order within its Mail Profile and its display Color through Product Sync, and list connections in that order.
- b8c880b: Suggest recent correspondents of the Draft's Mail Profile above the Mac composer's To, Cc and Bcc fields, accepted with the arrow keys, Return, Tab or a click.
- e480f20: Synchronize each Mail Profile's Default Sending Identity through Product Sync and mark it on the connection it names.
- d66cef4: Start New Message from the Mail Profile's Default Sending Identity, even when it cannot send on this device, instead of the first usable mailbox.
- dbfbe42: Add `@private-email/mail-core/mail-templates`: a Mail Template's name, subject
  and body, refused when blank-named or holding an Inline Image, and applying one
  to a Draft as one edit that keeps authored text and subject. Add
  `insertDocument` to insert formatted blocks after a selection.
- 6776b70: Keep a Draft's signature apart from its authored body and send it between the body and the quoted correspondence.
- 37d4273: Paint every sender text decoration in the reader, including inside links, in the app's text color at the automatic thickness, so a colored or thick line cannot hide part of a link's label.
- 832ac86: Stop sender styles from pulling reader text under an inline image or onto a button fill: negative
  margins and text indents become zero, and text wraps inside its box instead of overflowing it
  (#2029).
- 322acf8: Synchronize each Sending Identity's signature through Product Sync with the registration store's `chooseSignature`, and give it to the connection in the snapshot.
- e6af4e1: Composers journal unsaved edits to a recovery record (#2039, part of #1989).

  - The iPhone, iPad and Mac composers keep their unsaved version in the composer recovery record two seconds after an edit and when the app returns to the foreground, retrying a record locked storage refused. Save Draft, Save, Send, Delete Draft, Don’t Save, Discard and a Close that removes or leaves the Draft remove it. Nothing is offered at launch yet.
  - mail-core `journal` writes nothing for a Draft the current Product Account's session never listed, and `forget` takes the closing editor so a record stays for another editor still open on that Draft.

- 90ce1f1: Add Settings › Signatures to the Mac app: give each Sending Identity a formatted signature, stored and synchronized through Product Sync, or clear it. A signature chosen during foreground verification is stored once verification finishes.
- 0cae86c: Keep an opened message's `List-Id`, `List-Unsubscribe` and `List-Unsubscribe-Post` headers for Gmail, Microsoft Graph and IMAP, and add `unsubscribeOf`, which finds its RFC 8058 one-click or `mailto:` unsubscribe offer (#2060, part of #654).
- 970b373: Add `requestUnsubscribe`, which sends a one-click offer's RFC 8058 request once through the isolated native request path and reports it sent, failed or uncertain (#2077, part of #654).
- 54084ba: Show IMAP meeting invitations that need no response on Mac, iPhone and iPad: a cancelled meeting, an invitation for another address, a series update that names no one meeting and an invitation Unwired can't read (#2109, part of #1279). An invitation the IMAP mailbox could answer still shows no card.
- 836327e: Screen IMAP Inbox arrivals beyond the read window for Blocked Senders (#2122, part of #655). When more new mail arrives between synchronizations than the window holds, the older arrivals' envelopes are read in UID pages of at most one window before the checkpoint advances and a Blocked Sender's message among them moves to Trash; only the newest window is still cached and notified. The IMAP Inbox's `arrived` callback receives those arrivals as a second `earlier` list.
- 91362c1: Report a Send as admitted when storage holds it, even if removing the last mailbox closed the Drafts meanwhile, and refuse an Outbox message as Not sent when its mailbox was removed and added again since Send, instead of sending it from the new connection.
- 5b9a677: Keep reader text inside sender boxes, so it cannot overflow under an inline image or onto a button
  fill: fixed heights become minimums outside tables, maximum heights are removed, lines holding text are
  at least as tall as their font, and boxes of sender width bound the widths inside them (#2204).
- 50c416a: Keep reader text inside boxes of sender width when margins, borders, paddings, text indents or letter
  spacing inside them would push it out: offsets that would leave less than one glyph become zero, and
  widths inside the box leave room for the offsets they keep (#2209).
- b013505: Keep reader text inside boxes of sender width when a table or a glyph wider than the box would push
  it out: tables share the box between their columns, words longer than a line of the box may break
  anywhere, and text shrinks to the box down to the readable minimum, which a narrower box widens to
  hold (#2213).
- 40a45a6: Mac, iPad and iPhone explain a Mail Profile change that did not complete: a move or removal that fails because the device is offline says so, and any other failure asks the person to check the Profile, its name or its mailboxes before trying again, instead of only "could not … Try again" (#2238, part of #2006).
- 834fea8: Mac, iPad and iPhone use one name per action: Delete instead of Move to Trash or Delete Message, Move to… instead of Move Message, Move to Spam instead of Report Spam, and Try Again instead of Try again, Retry, Retry change, Retry deletion, Search mail servers again or Try saving assistance choice again; VoiceOver names retry buttons “Try Again to …”. All Mail's note says Spam instead of Junk, a disabled Command Palette command asks to select a Thread instead of a conversation, and the Sign In heading reads "Sign in to Unwired Mail" (#2257, part of #2083).
- f1e4c88: Mac, iPad and iPhone offer the provider's star only from the Command Palette, as Star and Remove star: the Mac reader toolbar, the iPad and iPhone More menu and Reply sheet, the row and reader context menus and VoiceOver's row actions no longer show it, and rows no longer carry a flag or say "Flagged". The folder chooser names a virtual `\Flagged` folder's role Starred (#2265, part of #2084).
- ea2f7e2: Type @ in an otherwise empty Mac composer body to open Recipient Suggestions
  under it. Choosing a person adds them to To and replaces the query with a
  greeting, an empty paragraph and the caret, as one undoable edit. Suggestions
  come from recent mail of the Draft's Mail Profile and Apple Contacts the app can
  already read, without asking for Contacts access.
- 5de33f2: iPad: Sign in with Apple has 6.9pt corners like the button beside it, the setup sheet 25.3pt corners, and the Profile Switcher a 28pt monogram.
- bd5e9c4: Mac, iPad and iPhone explain a Google or Apple sign-in link that did not finish: offline, the message says the device is offline and to choose Link … Sign-In again once it's online; any other failure says linking didn't finish and names the same button, instead of "could not be linked … Try again". Neither claims the Unwired account is unchanged, since a link can commit while its reply is lost (#2293, part of #2006).
- cd7b3d5: Mac, iPad and iPhone explain a new-device approval that didn’t finish: after **Approve Device** fails, the card now says approving the new device didn’t finish and to choose Approve Device to try again, and after **Decline** fails it says declining didn’t finish and to choose Decline, instead of "The device could not be approved. Try again." for both. `EnrollmentFailure` gains `decline-failed` (#2297, part of #2006).
- 2a0d6e7: Mac, iPad and iPhone explain a Trusted Device removal step that didn’t finish: Trusted Devices now says preparing the removal, removing the device or cancelling the removal didn’t finish, and names **Remove…**, **Remove {name}** or **Cancel** to try again, instead of "The device could not be removed. Try again." for all three. `RevocationFailure` gains `prepare-failed` and `cancel-failed`, and `revocationNotice()` takes the failure instead of a boolean (#2299, part of #2006).
- b62b0fd: The Mac offers each unsaved message the previous run kept (#2329, part of #1989).

  - Once the Drafts open after a relaunch, an Inbox window asks **Recover unsaved message?** for each composer recovery record the previous run left. **Restore** opens the composer on the recovered version, which Close then asks to save; **Discard** removes the record unless another composer has the Draft open, and keeps the stored Draft as it was. Records this run writes are never offered.
  - `@private-email/mail-core/drafts` exports `sameContent`, so a client can tell whether a composer recovery record changed since it was read.
  - `recovered()` leaves out every Draft the store journaled or forgot this run, so it returns only what an earlier run left, whatever order storage takes the calls in.

- 2905769: Type @ in an otherwise empty iPhone or iPad composer body to open Recipient
  Suggestions under it. A tap, or a hardware keyboard's Up and Down Arrow then
  Return or Tab, chooses a person: they join To and the query becomes a greeting,
  an empty paragraph and the caret, as one undoable edit. Suggestions come from
  recent mail of the Draft's Mail Profile and Apple Contacts the app can already
  read, without asking for Contacts access.
- 264cc20: A composer recovery record keeps the stored version its edits started from (#2332, part of #1989).

  - `journal(draft, origin)` stores `origin` as the base of the unsaved version, and `recovered()` returns `{ version, base }` records; a record written before this change returns its version alone.
  - The iPhone, iPad and Mac composers journal the version they last stored, leaving it out while that save is pending or failed.
  - On the Mac, **Restore** saves against that version, so a Draft another composer saved before the app ended keeps its version and the restored edits become a conflicting copy. A record without one saves against the Draft as listed, as before.

- ba91f57: Keep a Draft's composer recovery record while a conflicting copy its editor
  moved to is stored neither as a Draft nor as its own record, so another composer
  closing the original cannot remove the only copy of those edits.
- 3584987: Composer recovery keeps the previous run's records as read when the account's storage opens, so a later lock no longer hides them for the rest of the run, and closing a Draft before its record is offered no longer removes the record (#2334, part of #1989).
- ee99e36: Limit message link actions to 200 in rich, plain and fallback readers while
  preserving later text. Normalize repeated breaks, preformatted newlines and
  empty linked spacers so hidden suffixes cannot mask the visible link label.
  Remove unresolved sender CSS functions to bound large spacing around inspected
  link suffixes. Preserve ordinary RGB/HSL borders while bounding widths adjacent
  to their color functions.

  Preserve IPv6 host brackets and balanced URL-path delimiters when detecting
  plain-text links, while keeping surrounding sentence punctuation outside the link.

  Compare redirect hosts using normalized host keys so equivalent spellings do not
  produce a false cross-site caution. Offer rich-message link actions only for
  anchors with retained visible content, preserving the action limit for visible links.

  Recognize bare punycode domains in displayed link text so a different destination
  still produces a mismatch caution.

- ee99e36: Refuse Gmail messages nested more than 32 MIME levels deep or with more than
  10,000 parts instead of exhausting the stack while reading them. Inspect a
  link's painted text apart from admitted image descriptions, so an image's
  alt text cannot mask a mismatched address. Render a message's replacement
  presentation after an earlier rich view failed.
- ee99e36: Resolve CSS comments before image visibility checks while preserving strings, escapes and token boundaries, so hidden inline images are not downloaded and visible images remain available.
- ee99e36: Resolve repeated message styles by importance and supported value validity so
  hidden inline images are not fetched and valid visible overrides retain mail.
- ee99e36: Preserve message text when MIME headers contain charset decoys, and prevent
  inline-image downloads from hidden CSS escapes or internally spaced Content-IDs.
- b45a92b: Show unsaved Draft changes and a Save Drafts retry action in the Inbox when saving fails or private storage is locked. On iPhone, selecting the current Draft reveals its composer again. Compact native Back can still hide an unsaved composer; its transition protection remains required before release.

  Return no new Draft identifier when the Product Account changes before creation finishes.

- b45a92b: Keep each composer bound to its own conflicting Draft through continued typing,
  Undo, Redo, storage recovery and Discard. Preserve the newer stored version's
  identity, and group subject typing by words at the caret.
- b45a92b: Preserve To, Cc and Bcc roles in Draft list text and accessibility labels on iPhone, iPad and Mac, so a Bcc-only Draft no longer appears addressed To someone.
- b45a92b: Preserve another storage writer's completed Draft edit when a stale editor discards its earlier version.
- dfc1f46: Keep malformed inline-image preview replies unavailable instead of reporting a
  healthy Draft asset without image bytes. Native-only attachment verification
  continues to accept its empty success reply.
- dfc1f46: Refuse translations of Draft selections containing inline images with guidance to
  select text alone, preserving image references while translating surrounding text.
  Expose Mac summary and translation explanations as accessible native text.
- 1ccb9af: Keep Draft Discard and divergent edits safe across interrupted publication and updates,
  concurrent local stores and relaunch. Log failed automatic synchronization passes
  and distinguish deleted-record conflicts from transport failures.
  Automatic app lifecycle requests use the shared `syncInBackground` action;
  explicit `sync` callers continue to receive unexpected rejections.
  Mac windows share one Draft lifecycle subscription so each app transition starts
  one synchronization pass for their shared store.
- 0668ad3: Bound reader translation input while traversing paragraphs and spans, so opening a long message does not join its whole body. Keep an existing translation when only text beyond its captured prefix changes.
- ce247aa: Retry cache-only mailbox authorization before queued delivery after an offline launch, so reconnecting does not require switching apps or waiting for the Inbox poll. Keep a message waiting if verification rejects or leaves its mailbox cache-only, before claiming or handing it off and without blocking later Outbox entries. Defer unknown-message Sent checks after the same failed preparation without reporting a lookup that never happened, and allow a later check without resubmission.
- 5a4d34c: Recover queued Gmail and Graph sends after a native mailbox session renewal without requiring Inbox navigation.
- e3660b6: Add the Testing-only assistance-qualification build, which runs a versioned synthetic corpus through Apple's on-device model and Translation at launch and records its evidence. Production and every other build never run it.
- 77d3937: Treat a link the backend refuses, because the identity belongs to another
  Product Account or the sign-in is too old, as an expected outcome instead of
  logging it as an error. Encode the Inbox seed with its schema before sending it
  to native storage.

  Flush saved Private Inbox files and their directory to the drive with
  `F_FULLFSYNC`, falling back to `fsync` where the file system does not support
  it, before a change is reported as saved. Load the Mac Inbox once for all open
  windows, at launch and on each activation, instead of once per window.

  Stop compiling the test-only synthetic Keychain credential into both apps, and
  export the unencrypted mock Inbox storage only from mail-core's testing modules.

- 4ff7648: Run the registration flow in TypeScript over a minimal native vault. Restoring,
  signing in, switching to and linking sign-ins, verifying and adding Gmail
  mailboxes, and the order of sign-out and deletion now run as Effect programs in
  `@private-email/mail-core`, which decode every native result and Convex reply.
  Native code keeps the saved registration, provider sign-ins, the credential-issuing
  connect and the credentials every other Convex call carries; no device credential,
  provider token or Google subject crosses the bridge. iPhone, iPad and Mac behave as before.
- 452fec1: Run Product Sync initialization and mailbox descriptor synchronization in
  TypeScript. Deciding when to create and publish the account keys, reading every
  page of descriptors, compare-and-set writes, removals and their tombstones, and the
  Product Sync status shown on each device now run as Effect programs in
  `@private-email/mail-core`. Native code keeps every key: it creates and stores the
  key ring and Recovery Key before anything is published, and seals and opens each
  record. iPhone, iPad and Mac behave as before.
- ddb3700: Run device enrollment, Recovery Key recovery, key rotation adoption and Device
  Revocation coordination in TypeScript. Requesting and collecting approvals,
  approving and declining other devices, unlocking with the Recovery Key, adopting a
  removal's key epoch, and preparing, activating, settling and cancelling a removal
  now run as Effect programs in `@private-email/mail-core`. Native code keeps every
  key operation behind purpose-named steps that store keys, codes and proposals
  before anything is sent, and a Draft write refused for an earlier key epoch now
  adopts the newer epoch through the shared flow. iPhone, iPad and Mac behave as
  before.
- a7a53a6: Read Gmail sender names and addresses from positional captures, so Hermes builds show the display name even when a match carries no named groups.
- 01ed01c: Bound sender-controlled MIME metadata before any header is parsed: header count,
  total header text, header name and value length, Content-ID length and Gmail's
  MIME type. An explicit open of a message over a budget reports its body as
  failed, and prefetch keeps it on demand without pausing later prefetches. Find
  comment delimiters in one pass, so an unterminated quoted string no longer costs
  time quadratic in the header's length.
- e35b687: Keep typing, formatting and selection responsive in a single very long Draft paragraph by
  editing its runs of text instead of one object per character (#784).
- b4a3aae: Open Drafts with Inline Images and Attachments in the registration-draft-editor Tiptap evaluation editor, now laid out as the approved compose design: the current composer's header, sending mailbox, Subject, To, Cc and Bcc and Send around the page's body. iPhone formats from a floating Liquid Glass pill and a Format panel that replaces the keyboard, iPad and Mac keep the format bar, and Writing tools gather Rewrite, Translate and Suggest reply. Nothing is saved until Save Draft (Save on Mac) or Send; Close offers Delete Draft and Save Draft on iPhone and iPad, and the Mac asks whether to save. Images placed inline through the system pickers (and, on iPhone and iPad, Paste Image or a paste into the page) keep their Draft Asset identity through typing, moving, deletion, Undo, Redo, saving and reopening; a row's context menu turns an Inline Image into an Attachment or an image Attachment into an Inline Image as one undoable edit. The page receives only native thumbnails of verified bytes and refuses pasted or dropped files. Production and other scenarios retain the current composer.

  The draft-editor message API replaces `decodeUpdate` with `decodeMessage`, which also decodes the page's `paste` request; `update` messages carry the Draft's Attachments, the page accepts `add`, `remove`, `convert`, `previews`, `focus` and `editable` commands, and `knownAssets` keeps a reported body to the assets the host gave the page. `supported` is removed. Close, Save and Send wait for a read-only page acknowledgement so queued body edits are included; import settlement keeps the saved baseline current, and navigation resumes after Save or Delete.

  The Mac save question keeps background composer controls inactive and hidden from assistive technology, with keyboard focus retained in its choices until Save, Don’t Save or Cancel.

  Save and Send feedback, errors and assistance reviews scroll with the evaluation composer's content so they do not take space permanently from the body in a short window or above the keyboard.

  iPhone floating menus receive taps when they extend over the composer header in landscape.

  Queued toolbar and file actions leave the acknowledged page unchanged while Save or Send finishes, keeping the shown document consistent with the version being stored.

  Evaluation panels finish their closing animation while their controls become inactive immediately. Pending deletion follows the editor's conflicting copy after its window closes. Previously shown inline thumbnails are cleared when native revalidation finds the bytes unavailable.

  On Mac, closing a window with Command-W, its close button or Quit while the evaluation editor is open asks the same save question first instead of losing unsaved edits. Quit continues after each editor allows closing; Cancel or a failed finish keeps the app running.

- e34e9d2: Add the categorization-spike page to the iPhone and iPad build of that Mock Mail Session scenario, which runs the frozen DeBERTa candidates through Core ML on bundled samples. The Mac page now shares its session with it. Production and every other build keep the empty reader.
- 36780c7: Decode message bodies in legacy single-byte charsets, including Czech
  `windows-1250` and `iso-8859-2`, on iPhone, iPad and Mac instead of showing
  garbled UTF-8 text.
- d25bf63: Read inline message styles with the CSS Syntax tokenizer and parser from @csstools, so declarations split as WebKit splits them around curly blocks, bad URLs and stray closing brackets. A declaration nested more than 512 levels deep is removed before parsing instead of failing message preparation; other declarations still apply.
- 1225b7c: Make the native vault the only seam into Registration: `createRegistration` now
  takes the native vault and builds the registration flow itself, and the
  Promise-shaped native registration interface is removed. The registration Mock
  Mail Session scenarios become presets of the synthetic vault in
  `@private-email/mail-core/testing/registration-scenarios`, replacing the separate
  `testing/registration-session` fake, so tests run the real registration flow and
  Product Sync.
- 72a884f: Assemble each host's mail-core stores in `@private-email/mail-core/host`:
  `createHost` builds Registration, mailboxes, Drafts, the Outbox, wakes,
  freshness and remote content settings over a lazily looked-up native module, and
  owns Gmail request cancellation and the device-removed hooks both hosts wrote
  twice. Each host looks up `UnwiredRegistration` in one place and restores
  Registration and remote content settings once at app start instead of from every
  Registration gate mount; push wakes still start on every launch, including
  headless ones.
- 5e9492b: Keep Outbox status and unknown-delivery recovery in the mail-core Outbox store.
  Hosts read entries through `outbox.subscribe` and `outbox.getSnapshot`, whose
  entries carry the Check Again state (`idle`, `checking` or `unconfirmed`), and
  word them with `outboxCopy(t, entry, provider)`. Every Mac window now shows the
  same Check Again progress and answer; the Edit warning stays local to its window.
  A pending check no longer publishes its answer once the message leaves the Outbox,
  is sent again or belongs to another Product Account.
- 8b23735: Give the Registration gate one view model: `registrationScreen(t, state, choice)`
  in `@private-email/mail-core/registration` returns the gate's destination, copy,
  actions with their labels, the Product Account's identity and Sign-In Providers,
  Mailbox Connections and private sync state. It also normalizes the Inbox choice.
  Each host window stores the returned choice, so a choice invalidated by sign-out,
  another Product Account or new setup is forgotten and cannot return with an
  earlier snapshot. The individual copy and action helpers are now private to
  mail-core. Mail-core modules import the registration snapshot model from
  `registration-snapshot.ts` instead of the store.
- 648cce3: Native registration operations no longer reject with `busy` while another one
  is running. They queue behind the native operation gate, so a Registration
  created after a JavaScript reload waits for the previous runtime's pending
  operation instead of failing. Registration rejections carry only their code.
  `busy` is removed from the registration rejection codes and the native
  diagnostics allowlist.
- 2bd7060: A reader whose inline images waited for the shared display budget now shows them as soon
  as any Gmail or IMAP reader frees it, without reopening: closing a Gmail reader admits a
  waiting IMAP window, closing an IMAP window admits a waiting Gmail reader, and a Gmail
  reader of another message takes the budget a closing Gmail reader held. Readers that were
  not held back keep their presentation. Removing a Gmail message from the cached views or
  refreshing it to a smaller presentation or hiding Remote Message Content also returns its
  display budget to waiting inline images.
- b3e892d: Redesign message reading on Mac, iPad and iPhone to match the design (#902).

  - **Toolbar:** the reader's organizing and response actions are SF Symbol buttons in Liquid Glass groups. The Mac keeps a fixed toolbar above the reading pane: Archive, Move to Trash and Labels or Folders, then Reply, Reply All and Forward, then the remaining actions. iPad places Archive, Labels or Folders, the response actions and More in a fixed toolbar above the reading pane. iPhone floats Archive, Labels or Folders, Reply and More over the bottom of the reader beside a circular New Message button. Reply opens a glass-backed modal sheet offering Reply, Reply All and Forward. More lists the remaining actions in a panel.
  - **Reading pane:** the subject uses Reading Subject, Mac shows the sender and address on one line with the received time trailing, and the body stays at Reading Body. iPhone adds a header with a glass Back pill carrying the mailbox's cached unread count and the truncated subject, an "N Messages" row in the Thread view, and neutral monogram initials beside each message's sender. Thread messages use the same header.
  - **Saved mail:** replies remain available while provider checks are pending or offline. The organizing explanation appears as a quiet notice in scrollable reader content without covering the message or clipping it in the toolbar.
  - **Attachments and links:** received attachments are quiet-fill chips with a document symbol, name, size and actions. Link confirmations are centered modal glass alerts with a link or warning-shield symbol, the title "This link may not be what it seems" for suspicious links, and stacked Cancel, Copy link and Proceed choices. Mac uses a supported window-level overlay that dims the list and reading pane together, hides background accessibility, and retains the selected mailbox and message ownership checks.

- 8741a65: On iPhone, Folders in the reader opens a glass Move to… sheet for IMAP and Microsoft mail (#904). The sheet names the connection's provider and address, narrows its folders with a search field, and lists one row per folder. The message's current folder is checked and cannot be chosen again. Choosing a folder moves the message and closes the sheet. Gmail keeps its Labels panel, and iPad and Mac keep their folder panels.
- ac2c3e7: Add native context menus on Mac, iPad and iPhone (#905): long-press on iPhone and
  iPad, pointer secondary click on iPad, and right-click or Control-click on the Mac.

  - **Message rows:** Archive, Flag or Unflag, Mark as Read or Unread, and Delete,
    as the row's provider offers them, with Delete last on every platform.
  - **Open message:** the reader's header lists Reply, Reply All and Forward (side by
    side on iPhone and iPad), its read state and flag, Move Message with the reader's
    destinations, and Delete Message. The sender offers Copy Address.
  - **Links and attachments:** the reader's link list offers Open Link, through the
    usual confirmation, and Copy Link; a downloaded attachment offers Quick Look and
    Share….

- 583a0f9: Redesign Settings on the Mac, iPhone and iPad (#906). With a connected Inbox, the
  account page is now Settings: Account & Devices, Email Accounts, Language and
  Privacy & Data, in the design's grouped rows with section titles, footers, push
  buttons and a Mail Assistance switch. The Mac and iPad show a glass sidebar of
  destinations beside the selected one; iPhone lists them and pushes one at a time
  with a way back, opening on Account & Devices while setup waits there. Per-mailbox
  remote content choices now sit with the device policy in Privacy & Data, which
  also states that Known Tracking Pixels stay blocked. Only settings the clients
  support appear; the welcome flow keeps its layout. Removing another Trusted
  Device starts with a confirmation dialog and retains the required
  replacement Recovery Key confirmation afterward.
- a59ebbb: Drafts and Mail Assistance follow the Mail Profile that owns their connection. A Draft's
  Rewrite, Suggest reply and Translate use that Profile's consent, and a request is retired
  whenever the connection moves to another Profile. Settings offers one Mail Assistance
  switch per Profile; with only the Default Profile it is unchanged. Each window lists only
  its own Profile's Drafts and Outbox. Moving a connection keeps its Drafts, the queued
  message and its delivery claim.
- f7962f2: Approve the `registration-enrollment` Mock Mail Session from the synthetic TypeScript trusted device, which seals CryptoKit-compatible HPKE with pure JavaScript cryptography bundled only into Mock Mail Session builds. The Swift synthetic registration provider and backend are removed.
- 417d4f8: Keep wide HTML email readable on iPhone and iPad. Desktop-width tables and blocked
  remote image placeholders now narrow to the reader column instead of clipping text
  at its right edge, and content that still needs more room, such as unwrappable
  text, scrolls sideways inside the message. `decodeMessageContentHeight` is replaced
  by `decodeMessageContentSize`, which also returns the measured width.
- 5b0f682: Rich email bodies now follow the app's Light or Dark appearance on iPhone, iPad
  and Mac instead of showing a white canvas in Dark mode. The reader uses the
  shared content background, primary text and link colors, restyles an open
  message when the appearance changes, and still removes sender colors (#977).
- a0e94a2: Keep a list started with `- ` in the iPhone and iPad composer, and continue it on Return, when typing faster than the composer redraws.

  Keep word-sized Undo steps while native text is ahead of the display, and expose that typing classification with the semantic edit.

  Replace selected list markers only when they are included in the field's selection, whether or not its display has caught up.

- 1c6c663: Stop the composer's save status from blinking while you type. Successful saving
  on iPhone, iPad and Mac no longer shows **Saving…** or **Saved on this device**;
  the composer only says when an edit is not saved, because saving failed or
  private storage is locked, and keeps its existing recovery.
- b45a92b: Build Draft row previews from a bounded excerpt at the start of the body, avoiding
  full-body strings when the Inbox opens or a body edit refreshes its row.
- b45a92b: Bound Draft row metadata, composer titles and From previews before displaying or
  announcing them, identify shortened metadata in accessible names, and decide
  whether a Draft is empty without joining its whole body. Full authored content
  stays available for editing and saving.
- b45a92b: Keep the later edit time when concurrent storage writers save identical Draft
  content, preserving its position in the newest-first Draft list after reopening.
- dfc1f46: Show bounded Draft image thumbnails while keeping verified files without a decodable preview available.
- b45a92b: Keep typing responsive in long Drafts by rebuilding only the changed blocks, and
  refuse a Draft save whose encrypted file would exceed the 100 MB limit.
- b45a92b: Preserve same-account late Draft edits as conflict copies after deletion, keep
  edits accepted during a failed discard, and allow navigation to retry after an
  unexpected composer save failure.

  Leave unchanged editor content alone when another writer saves a newer Draft,
  without creating a stale conflict copy. Expose the shared composer navigation
  coordinator for both hosts.

- d4bc7ee: Fix Google and Apple sign-in linking rejecting fresh identities when Convex omits the reserved JWT issue-time claim. Validate freshness from the gateway-authenticated bearer token in HTTP actions, retain internal ownership transactions, and explain that the current provider is verified before the provider being linked. Rebuild the native hosts with the matching backend deployment.

  Load local host configuration for Mac native builds, use the active Ruby gem executables, and generate automatically signed Apple Development projects. Preserve Google SDK diagnostics in the private native log.

- a426f0a: Add installation-local, opt-in error reporting with safe exception details and bounded breadcrumbs, consent revocation, and verified remote deletion. Native crash collection remains disabled pending platform qualification.
- 262ac82: Keep registration and the mailbox usable when this device's Product Sync keys
  cannot be read. Restore, sign-in and Gmail authorization now report Product Sync
  as unavailable instead of failing and recording a mailbox failure, keep the
  unreadable keys unchanged, and log Product Sync errors by domain and code only.
- 30b173c: Keep body admission ordered with Gmail action commits so late downloads cannot restore cached bodies of messages removed during reconciliation.
- b45a92b: Start a New Message Draft only from a mailbox that can still send for the current
  Product Account once the open composer has finished saving.
- 982d813: Keep Mac Outbox delivery running independently of windows and pause new iPhone and iPad handoffs outside the foreground, preserving durable claims, Undo Send deadlines and uncertain outcomes.
- b45a92b: Discard the editor's own Draft after earlier autosaves finish, including when a
  conflict moves it to another copy. Keep repeated Undo and Redo commands advancing
  one step each before the composer redraws. The Draft store's discard action also
  accepts a target resolver for editors whose identity can change while saving.
- b45a92b: Keep another editor's completed Draft when a stale composer discards, while
  discarding the composer's own version even if a late text event arrives during
  saving. Preserve destinations chosen during slow New Message creation, retain
  the new Draft if its row is selected, and remove only abandoned empty Drafts,
  including at the next successful save when storage was locked.
- b45a92b: Recover a stale Draft discard after another storage writer saves, preserving
  completed content when an empty composer closes and settling its saving status.
  Apply body edits and typing marks at the latest caret even before the composer
  redraws. Hide the Drafts heading alongside its rows during received-mail search.
- 9612f48: Moves the Convex backend, the shared mail core and the iPhone, iPad and Mac apps from the Effect 4.0.0-rc.118 release candidate to the stable Effect 4.0.0 release. No user-visible behavior changes.
- b45a92b: Release a closed composer from the Draft store, so a window closed while saving
  fails no longer stays in memory or follows later conflict copies; its unsaved
  edits are still saved.
  A pending Close or Discard keeps following its own version until it finishes,
  including when its window closes during a conflicting save.
- e135c7c: Reload an already-open IMAP Inbox after its password is entered again, including
  when it is still current, without restarting the app. Registration subscribers
  receive the repaired connection ID only on a successful IMAP connection, so
  unrelated registration changes do not retry other refused mailboxes.
- 685494c: Share registration action and sign-in offer rules between the mobile and macOS hosts while preserving their existing behavior.
- a1bc55d: Show a locked state instead of onboarding when the app launches while the device
  is locked, and restore the saved account once the app becomes active after
  unlock. Restore also verifies unlocked accounts on every activation, preserving
  setup feedback when the restored status is unchanged. Only unavailable protected
  data is reported as locked; a missing Inbox
  key or another Keychain failure is reported as unavailable, since unlocking
  cannot recover it.
- e201a9a: Expose the mock registration relay adapter and synthetic Effect layers for packaged test journeys. Provider tokens and device credentials stay native, and synthetic backend changes become visible only after persistence succeeds.
- 611c8d3: Add isolated deterministic Mock Mail Session providers and native runners for the open, mark-read and encrypted relaunch journey. Keep scenario selection and cleanup outside the apps and exclude test providers from ordinary bundles.
- Updated dependencies [edac772]
- Updated dependencies [07d8147]
- Updated dependencies [3184c0f]
- Updated dependencies [b5bd44a]
- Updated dependencies [0c7e666]
- Updated dependencies [b9f0c48]
- Updated dependencies [a1c0ccb]
- Updated dependencies [ee887ce]
- Updated dependencies [4b9a4b8]
- Updated dependencies [98b2991]
- Updated dependencies [64aac67]
- Updated dependencies [860369c]
- Updated dependencies [4b314a8]
- Updated dependencies [f2d35d2]
- Updated dependencies [6bb7771]
- Updated dependencies [a35a049]
- Updated dependencies [2fba864]
- Updated dependencies [5e27303]
- Updated dependencies [dee8006]
- Updated dependencies [d65b96e]
- Updated dependencies [b7fc9a4]
- Updated dependencies [e122954]
- Updated dependencies [1c52450]
- Updated dependencies [3a6a227]
- Updated dependencies [85bbda1]
- Updated dependencies [a787e87]
- Updated dependencies [1a7cb66]
- Updated dependencies [52a62f7]
- Updated dependencies [6a2e442]
- Updated dependencies [fe54ada]
- Updated dependencies [b956ddf]
- Updated dependencies [d0de90a]
- Updated dependencies [e29e359]
- Updated dependencies [2cdecde]
- Updated dependencies [d952552]
- Updated dependencies [bc6c49e]
- Updated dependencies [ed443c8]
- Updated dependencies [b7fa145]
- Updated dependencies [611e189]
- Updated dependencies [6bc653c]
- Updated dependencies [461ba87]
- Updated dependencies [d2ce522]
- Updated dependencies [c9acd6e]
- Updated dependencies [2d0af86]
- Updated dependencies [123f78c]
- Updated dependencies [da46f67]
- Updated dependencies [8dd21c4]
- Updated dependencies [5bd4eef]
- Updated dependencies [90ce1f1]
- Updated dependencies [4fce0f5]
- Updated dependencies [ea1498c]
- Updated dependencies [11edb4c]
- Updated dependencies [9ac5048]
- Updated dependencies [f93ec59]
- Updated dependencies [e8772e0]
- Updated dependencies [63559b4]
- Updated dependencies [03229b6]
- Updated dependencies [af0289b]
- Updated dependencies [b625cbd]
- Updated dependencies [ed4f8c1]
- Updated dependencies [20ba841]
- Updated dependencies [9de3fc7]
- Updated dependencies [dfd883c]
- Updated dependencies [ad88bc7]
- Updated dependencies [6e13ab3]
- Updated dependencies [6e8cfb3]
- Updated dependencies [2599daf]
- Updated dependencies [49c2c3a]
- Updated dependencies [40a45a6]
- Updated dependencies [e407c5a]
- Updated dependencies [49553ad]
- Updated dependencies [1de6c21]
- Updated dependencies [e71fdfb]
- Updated dependencies [834fea8]
- Updated dependencies [ced407b]
- Updated dependencies [31685f4]
- Updated dependencies [fb1f986]
- Updated dependencies [f1e4c88]
- Updated dependencies [35cd0c5]
- Updated dependencies [ea2f7e2]
- Updated dependencies [a3f7570]
- Updated dependencies [0e752cc]
- Updated dependencies [ee5b308]
- Updated dependencies [685f0d7]
- Updated dependencies [bd5e9c4]
- Updated dependencies [c478fa5]
- Updated dependencies [cd7b3d5]
- Updated dependencies [2a0d6e7]
- Updated dependencies [9301b0a]
- Updated dependencies [4956d41]
- Updated dependencies [7d63e3d]
- Updated dependencies [ed25cbe]
- Updated dependencies [4ea2360]
- Updated dependencies [8e78f00]
- Updated dependencies [77c6958]
- Updated dependencies [dcf3dc0]
- Updated dependencies [d80cbe8]
- Updated dependencies [585ad82]
- Updated dependencies [d2af682]
- Updated dependencies [0cb8504]
- Updated dependencies [b62b0fd]
- Updated dependencies [7243117]
- Updated dependencies [6d508f9]
- Updated dependencies [f6bf0cb]
- Updated dependencies [1ccb9af]
- Updated dependencies [1ccb9af]
- Updated dependencies [506964e]
- Updated dependencies [8e745d8]
- Updated dependencies [0c85d0a]
- Updated dependencies [c70cb72]
- Updated dependencies [e135c7c]
- Updated dependencies [02bb862]
- Updated dependencies [ebcb577]
- Updated dependencies [a182684]
- Updated dependencies [e9230a2]
- Updated dependencies [e2db13e]
- Updated dependencies [043d25c]
- Updated dependencies [0548a1a]
- Updated dependencies [6ee2629]
- Updated dependencies [3f028f0]
- Updated dependencies [d802688]
- Updated dependencies [02178a0]
- Updated dependencies [b4a3aae]
- Updated dependencies [fab7a42]
- Updated dependencies [1438300]
- Updated dependencies [172b3cc]
- Updated dependencies [b3e892d]
- Updated dependencies [8741a65]
- Updated dependencies [ac2c3e7]
- Updated dependencies [583a0f9]
- Updated dependencies [1276608]
- Updated dependencies [cb69e6d]
- Updated dependencies [d6d8ffa]
- Updated dependencies [80b3de7]
- Updated dependencies [a59ebbb]
- Updated dependencies [3d62e75]
- Updated dependencies [43b0b57]
- Updated dependencies [76fd227]
- Updated dependencies [8d15586]
- Updated dependencies [da83d19]
- Updated dependencies [59aec8b]
- Updated dependencies [18ae953]
- Updated dependencies [754cb3d]
- Updated dependencies [4838390]
- Updated dependencies [a426f0a]
- Updated dependencies [80be581]
- Updated dependencies [88bbcdc]
- Updated dependencies [7c38123]
- Updated dependencies [ffb5ae2]
- Updated dependencies [23c0080]
- Updated dependencies [2fed635]
- Updated dependencies [cd85233]
- Updated dependencies [7048de3]
- Updated dependencies [cb7297b]
- Updated dependencies [a8dd542]
- Updated dependencies [3d8b483]
- Updated dependencies [6f28fe0]
  - @private-email/localization@0.1.0
  - @private-email/contracts@0.1.0
