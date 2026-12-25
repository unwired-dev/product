# Messages and delivery: behavior notes

Setup, coding rules, validation and observable requirements remain in this file.
Architecture notes live in the separate [architecture companion](../architecture/product/messages-and-delivery.md).

[Vocabulary](../domain/messages-and-delivery.md) · [Domain index](../../GLOSSARY.md)

The replacement keeps queued delivery on its originating device under
[ADR 0062](../adr/outbox.md#adr-0062-keep-queued-delivery-on-its-originating-device),
except Scheduled Send, which follows the [owner decisions](#owner-decisions-for-scheduled-send-6-nov-2026)
and [ADR 0076](../adr/outbox.md#adr-0076-deliver-scheduled-sends-from-any-trusted-device-or-the-provider).

These observable requirements were separated from the former monolithic glossary
and its implementation notes.
“v1” and “first release” in these notes refer to their original feature scope.
They do not establish replacement launch requirements or proof that a feature is
implemented.

## Read receipts

- **Read Receipt** preferences distinguish responding to incoming requests from requesting receipts for outgoing messages
- Incoming **Read Receipt** requests default to asking the user every time and are never acknowledged silently
- Outgoing **Read Receipt** requests are off by default

## Conditional Outbox navigation

- **Outbox** is a conditional unified item rather than a permanent mailbox
- Its place is a sidebar row after Sent, not the Inbox column (owner decision of 13 November 2026, [#2101](https://github.com/unwired-dev/product/issues/2101))

## Prototype composer presentation

The [2026-11-11 usability decisions](power-user-launch.md#confirmed-usability-decisions-from-2026-11-11) add crash recovery for unsaved composer edits.
[ADR 0077](../adr/0077-remove-friction-that-privacy-does-not-require.md) records them, and the crash recovery shipped
([#1989](https://github.com/unwired-dev/product/issues/1989)).

- On regular-width layouts, composing starts as a nonmodal overlay: bottom-anchored in the detail column on the Mac and for a reply or forward on iPad, and a card centred on the window for a new message on iPad; expanding that composer takes over the entire app surface while preserving the same editor and Draft state; on the Mac, expanding instead saves the Draft and moves it into its own New Message window, closing the overlay with no way back
- While that composer is not expanded, the sidebar and Thread list remain interactive, the part of the detail column under the composer does not (on the Mac, the reader's toolbar and uncovered content above it stay interactive), and changing Thread selection updates the reader behind the composer without dismissing or resetting its Draft; closing reveals the latest selection
- On the Mac the regular-width composer is docked edge to edge at the bottom of the reading pane and uses 70 percent of available height clamped from 420 through 720 points. On iPad a reply or forward docks edge to edge across the reading column's lower two thirds, and a new message is a card at most 874 points wide, 30 points below the status bar and 36 points above the bottom edge or docked keyboard. It has only overlay and full-app states (on the Mac, overlay and New Message window), not freeform drag resizing
- On compact layouts, composing is presented as the system sheet over the screen it was started from rather than pushed into the navigation stack (owner decision of 13 November 2026, [#2113](https://github.com/unwired-dev/product/issues/2113)); dismissing the sheet is Close and asks the same question
- Composer expansion is transient to the open editor and never changes how a later Draft opens; the legacy synchronized partial-or-full opening preference is ignored after migration.
- On iPhone and iPad, selecting a product-authored **Draft** enters that same editor directly, with no read-only reader state. On the Mac one click shows the Draft in the reader, with its last edit, and a double-click, Return or a click on its text enters the editor (owner decision of 19 December 2026, [#4382](https://github.com/unwired-dev/product/issues/4382)). The maintained Mac client still enters the editor on one click
- Each mail window has one active composer. On iPhone and iPad its `x` closes an unchanged Draft at once and removes an empty one; otherwise **Delete Draft** and **Save Draft** grow out of it, and the composer closes only once the chosen save or deletion succeeds. Discard remains an explicit destructive overflow action, except in the Swift iPad composer, where it is a button in the format bar of a card or an expanded composer and in the header of a docked reply, which has no `x` ([#4608](https://github.com/unwired-dev/product/issues/4608))
- On the Mac, as in Mail, a Draft is stored only when the person chooses Save or sends it ([#991](https://github.com/unwired-dev/product/issues/991)). Closing an unchanged Draft closes at once and an empty one is removed; otherwise the window asks “Do you want to save this message as a draft?” with Save, Don’t Save and Cancel, where Don’t Save deletes the Draft. Opening another Draft, New Message, received mail on compact layouts, Command-W, the window's close button and Quit ask the same question first
- While a composer is open, its unsaved edits are kept in an encrypted recovery record on this device, never in Drafts, at the provider or in Product Sync. Storing, sending or discarding the message removes the record, and so does closing an empty or unchanged one, except while the Draft guide's retention rules keep it, as while another composer still has the Draft open. After the app ends with a record present, a later launch asks **Recover unsaved message?** with **Restore** and **Discard** once private storage is open, in the Mail Profile that owns the Draft and its sender, and Drafts still follow the explicit save above (the [Draft guide](../drafts.md#storage-and-isolation) owns the details)
- Starting another message, selecting another product-authored Draft or received mail, or leaving through the Command Palette first asks the same question on iPhone and iPad and follows the person's answer on the Mac; the same editor then switches to the requested Draft, and a refused save keeps the current Draft open and visible inline
- The expand or collapse control remains directly visible in both regular-width states and is absent on compact iPhone, where the sheet has no second state, and in the Mac New Message window
- The **Formatting Toolbar Preference** synchronizes globally and hides only the formatting toolbar; Markdown, keyboard, context-menu, document, and delivery formatting remain available

## Provider submission and Draft lifetime

The Draft storage and Private Sync rules in this section describe the current
product-owned Draft implementation. The [2026-10-24 launch requirements](power-user-launch.md#confirmed-scope-additions-from-2026-10-24)
replace Draft content and asset transport throughout these notes with canonical
provider-hosted Drafts and an encrypted local offline copy. Existing Drafts must
survive automatic, verified migration. The launch specification also owns
conflict recovery, lossless editing, and the provider Draft's transition into
and back out of the Outbox. Current implementation is documented in the
[Draft guide](../drafts.md).

- After SMTP accepts a message for a **Standards-Based Mailbox Connection**, the client appends a verified copy to its mapped Sent role; if that append cannot be confirmed, it retries or reconciles only the sent-copy operation, visibly marks the copy as pending, and never resends the delivered message

- An ambiguous post-content SMTP outcome is never retried automatically and requires explicit user reconciliation
- The **Outbox** appears only while it contains a scheduled, pending, retrying, failed, or needs-attention outgoing message
- Composer edits are stored to an encrypted **Draft** only on Save Draft (iPhone and iPad), Save (Mac) or Send; if the **Outgoing Content Store** cannot admit them, the composer stays open with its edits and blocks sending and closing until the edit is saved or the person chooses **Delete Draft**, which storage can also refuse
- The Apple Share Extension binds explicit shared content to the device-local **Startup Profile** and its Default Sending Identity, authenticates before revealing a locked Profile, and opens the normal composer without a direct-send path or backend-readable copy.
- Sending removes a **Draft** only after the outgoing message is durably admitted to the **Outbox**, which retains its complete content and assets until the attempt becomes terminal or is cancelled.
- **Draft Assets** synchronize through **Private Sync**. Send remains unavailable until every required asset is complete and valid on the sending device.
- The current implementation keeps product-authored Drafts separate from provider-hosted Draft mailboxes: provider Draft messages remain read-only and are not imported, mirrored, or retired by Private Sync Draft operations. The launch requirements above supersede that read-only boundary.
- Discarding a **Draft** or durably admitting it to the **Outbox** preserves the sent or discarded state across devices. A conflicting offline edit becomes a user-visible conflicted Draft copy whose assets remain retained until it is resolved or discarded.

## Historical cross-device scheduling

The superseded takeover rules and mechanism are in the
[Scheduled Send archive](https://github.com/unwired-dev/product/blob/420990da93c9261fb480783835b9135941f4dffc/docs/archive/scheduled-send.md#historical-cross-device-scheduling).
The replacement keeps other queued delivery on its originating device under the
[current Outbox contract](../outbox.md); Scheduled Send follows the [owner decisions](#owner-decisions-for-scheduled-send-6-nov-2026).

## Future Scheduled Send and Send Reminder requirements

These agreed future requirements do not establish that scheduling is
implemented, and another device delivers only as the [owner decisions](#owner-decisions-for-scheduled-send-6-nov-2026) allow. Use the
[launch scope](power-user-launch.md) and owning issues for delivery order.

- A **Scheduled Send** is a synchronized Outbox commitment, while a **Send Reminder** remains attached to a Draft and never authorizes delivery
- A Send Reminder synchronizes end-to-end encrypted; its Draft remains the content authority, and only the current reminder can be opened, cleared or rescheduled.
- The latest active notification-authorized Trusted Device to reconcile a Send Reminder owns its local notification. A later owner fences the prior owner, while offline reminders remain visibly pending and denied or suppressed reminders remain available as overdue Drafts
- Send Reminder interruption is governed by the existing default-on **Return-to-Attention** preference together with device interruption controls, Quiet State, Profile Lock, OS notification authorization, and device-local lock-screen content policy
- Scheduled Send is available for every send-capable new-message, reply, reply-all, and forward composer and every send-capable **Mailbox Connection**; delivery uses the provider's schedule only where the [owner decisions](#owner-decisions-for-scheduled-send-6-nov-2026) allow
- A Scheduled Send is admitted only after its complete payload synchronizes end-to-end encrypted and its Draft is durably retired; admission fails closed while offline or uncertain and leaves the message as a Draft

- Scheduled Send delivery is best-effort at or after its absolute selected instant; it never promises exact background execution, and an item more than 24 hours late requires user attention instead of sending automatically
- Opening a Scheduled Send for editing, rescheduling, cancellation, mode conversion and delivery cannot create duplicate delivery commitments.
- Cancelling a Scheduled Send restores an editable Draft, while cancelling a Send Reminder removes only the reminder; explicit mode conversion keeps exactly one synchronized state active
- Scheduled Send never silently changes its selected Mailbox Connection, and **Send Now** remains subject to the **Undo Send Window**
- Removing a Mailbox Connection everywhere warns the user, lists its Scheduled Sends and requires confirmation before cancelling them. Cancellation restores editable Drafts without silently choosing another sending connection.
- Deleting the Product Account warns the user, lists every Scheduled Send and Send Reminder and requires confirmation to cancel them as part of deleting the account and its data.

### Owner decisions for Scheduled Send (6 Nov 2026)

On 6 Nov 2026 the owner approved the
[#659 Scheduled messages frames](https://github.com/unwired-dev/product/issues/659#issuecomment-6692821318)
and made the decisions below. They replace the originating-device rule above for
Scheduled Send. [ADR 0076](../adr/outbox.md#adr-0076-deliver-scheduled-sends-from-any-trusted-device-or-the-provider) records the matching architecture
decision.

- Scheduled messages have their own Scheduled sidebar item, placed above Drafts at the bottom. It shows only while something is scheduled, with a count. A warning badge appears only when an item needs attention.
- Opening a scheduled message makes it editable straight away, with autosave. Its banner offers Reschedule and Cancel Schedule. Cancelling turns the message back into a Draft.
- A message that is open at its send time waits until it is closed. Its banner says "Sends when you close this message" and offers Send Now.
- A message less than 24 hours late sends automatically. One more than 24 hours late needs attention, and the Inbox capsule offers to review it.
- Any of the user's devices can edit and send a Scheduled Send. When the provider's API supports scheduled delivery, such as Outlook or JMAP, the provider schedules the message. Otherwise the first available device claims it through sync and sends it.
- Opening a message the provider has scheduled pauses the provider's schedule until the message is closed. If the provider can't be reached when the message is closed, the banner says "Not scheduled with Outlook yet" and the user's devices send it.
- When a send outcome can't be confirmed, the banner says "Sending status unknown" and offers Check Sent and Send Now. The app never sends a message twice.

## Authored content and delivery attempts

The [provider-hosted Draft launch requirements](power-user-launch.md#confirmed-scope-additions-from-2026-10-24)
supersede the formatting exclusions below wherever they would prevent lossless
editing of provider-hosted Drafts. The confirmed target preserves content and
visible formatting without requiring byte-identical HTML or MIME encoding; the
rules below do not establish that this target is implemented.

- The **Outgoing Content Store** has a non-evicting 100 MB device-wide limit shared by Drafts, Send Reminders, Scheduled Sends, and their documents and assets
- Markdown syntax acts as an input shortcut over the **Semantic Message Document** rather than becoming the stored or sent message format
- Typing `# `, `## `, `### `, `- `, `1. `, `> `, or triple backticks at the start of a body block immediately removes the marker and applies the matching heading, list, quote, or code-block semantics without an intermediate style; one Undo restores the literal marker and pasted Markdown remains unchanged unless explicitly converted
- The authored body uses native spelling, autocorrection, and predictive-text behavior
- Typing `/` in the authored body opens the **Slash Command Menu**; its generative entries remain explicit **Compose Assistance** actions and never appear or run automatically while typing
- The v1 **Slash Command Menu** offers Text, Heading 1, Heading 2, Heading 3, Bulleted List, Numbered List, Quote, and Code Block, then the Insert commands Attach File…, Insert Image…, and Insert Template…, followed by the context-eligible Writing tools in the format bar's groups: Generate a Draft…, Rewrite, and Suggest Reply; Proofread and Break into Paragraphs; Translate to…; Expand Text and Shorten Text; Make More Friendly and Make More Neutral
- Heading 4, To-do List, Toggle List, Page, and Callout remain outside the v1 menu because they are not part of the interoperable **Semantic Message Document**
- The **Slash Command Menu** opens only when `/` is the first non-whitespace character in a body block; subsequent text filters commands, Up Arrow and Down Arrow move selection, Return or Tab applies it and removes the slash query, and Escape or deleting `/` closes the menu
- On regular-width layouts, the **Slash Command Menu** is a 320-point caret-anchored menu that flips above the caret when necessary; on iPhone it clamps to the composer width and keyboard-safe area rather than becoming a sheet
- The menu may scroll internally, follows system appearance, highlights one active command, and preserves body-editor focus
- Formatting controls and context actions edit the same **Semantic Message Document**
- A **Mail Template** uses that same semantic vocabulary, never includes recipients, attachments, Inline Images, signatures, or dynamic placeholders in v1, and never sends automatically
- Creating a Draft from a Mail Template retains the Profile's default authorized **Sending Identity**; inserting one leaves an authored subject unchanged
- Outgoing delivery derives interoperable HTML and plain-text alternatives from the **Semantic Message Document**
- The v1 **Semantic Message Document** supports paragraphs, headings one through three, bold, italic, underline, strikethrough, bulleted and numbered lists nested up to three levels, blockquotes, inline code, code blocks, links, undo, and redo
- The **Semantic Message Document** may contain **Inline Images** at authored cursor positions
- Font families, arbitrary font sizes, text and background colors, alignment, and tables are outside the v1 formatting vocabulary
- Rich-message delivery is verified against current Apple Mail on iOS and macOS, Gmail web and mobile, and Outlook web and desktop, while every message includes a standards-compatible plain-text alternative
- Pointer right-click, touch long-press, and keyboard context-menu access expose the same current-block choices: paragraph, headings one through three, bulleted list, numbered list, blockquote, and code block; inline styles remain selection-based
- Pasting or dropping image data into the message body creates an **Inline Image**, while choosing an image through the attachment picker creates an **Attachment**; an explicit context action converts either representation to the other
- Before **Outbox** admission, the client computes final transfer-encoded MIME size and enforces a known limit from the selected sending **Mailbox Connection**; an unknown provider limit permits attempted delivery with a visible estimate, while excess size requires removal or local image compression
- During provider delivery, outgoing **Attachments** and **Inline Images** travel from the trusted device to the **Mail Provider** without passing through the product backend; their encrypted Draft Assets synchronize through **Private Sync** before handoff
- The **Undo Send Window** defaults to 10 seconds and may be disabled or set to 20 or 30 seconds
- **Send Now** in the composer's Send menu (a long press on Send on iPhone and iPad, a right click on the Mac) sends one message without its **Undo Send Window**, after the same checks as Send; it says "No Undo" and never changes the default for Send. While a file is still being added, it is unavailable and names that file
- Cancelling during the **Undo Send Window** prevents provider handoff; the product never describes this as recalling a message already accepted by a provider
- Transiently failed **Outgoing Delivery Attempts** retry automatically with bounded exponential backoff
- Permanently failed **Outgoing Delivery Attempts** stop until the user resolves authentication, policy, recipient, or message problems
- Pending and failed Outbox messages remain editable and cancellable until an **Outgoing Delivery Attempt** has been handed to its provider; an in-flight attempt must first reach a terminal state
- Editing an eligible Outbox message creates a new **Outgoing Delivery Attempt** rather than mutating an attempt already in flight

## Thread identity and reader behavior

The [2026-11-11 usability decisions](power-user-launch.md#confirmed-usability-decisions-from-2026-11-11) mark a message read when it is opened and group conversations in the
message list by default. [ADR 0077](../adr/0077-remove-friction-that-privacy-does-not-require.md) records them; the notes here describe the current
behavior until each issue ships.

- A **Thread** groups related messages without being the categorization target
- A **Thread** never spans multiple **Mailbox Connections**, including when shown in a **Unified Mailbox**
- A **Thread** uses a reliable provider conversation identity when available, otherwise RFC message and reply identifiers
- Subject similarity alone never combines messages into a **Thread**, and messages without reliable linkage remain separate
- Selecting a **Thread** opens its conversation rather than only its latest message
- A **Thread** lists the messages of the side it was opened from, as the message list does: opened outside Spam and Trash it leaves out its messages in Spam and Trash; opened from Spam or Trash it lists only its messages in that folder, the opened message included
- The conversation reader orders messages newest to oldest and expands every message on Mac and iPad, with the newest message at the top; on iPhone, long Threads may collapse older messages behind a trailing "N earlier messages" capsule as the approved iOS Thread frames show. Bodies intersecting the visible viewport have priority over every off-screen body, with immediate reprioritization when scrolling changes visibility
- The reader uses one flat detail-column scroll with subject and Thread summary first, then compact sender-and-date headers, disclosed recipient details, message bodies, and thin message separators rather than stacked cards
- Thread-level actions remain in one fixed reader toolbar instead of repeating controls on every expanded message
- After visible bodies finish, off-screen bodies load automatically in distance-from-viewport order until the Thread is ready; **Remote Message Content** begins only within the visible viewport or a one-viewport prefetch margin
- An explicit message open resolves every visible, sanitized CID reference for received **Inline Images** within the per-message limits and shared presentation budget, without viewport admission; this applies to #605 under the [ADR 0029 amendment](../adr/0029-sanitize-html-before-webkit-rendering.md#amendment--2026-10-06), while Remote Message Content remains governed by [#763](https://github.com/unwired-dev/product/issues/763)
- As bodies and images resolve, the reader preserves the topmost visible message and its text offset; content resolving above the viewport cannot move what is being read, a visible body reveals once beneath its anchored header without a cross-fade, and images reserve sanitized dimensions when available
- Reply, Reply All, Forward, and the reader header's multi-select Category control target the newest message; Archive, Delete, Move, Spam, **Pin**, **Muted Thread**, and read-state actions target the entire **Thread**

## Sending identities and recipient entry

- Replies and forwards preserve the authorized **Sending Identity** that received the source message
- If the receiving **Sending Identity** is unavailable on the current device, Send remains blocked until the user authorizes it or explicitly chooses another active-Profile identity
- A new message defaults to the Profile's **Default Sending Identity** and always exposes its From address
- To, Cc, and Bcc show **Recipient Suggestions** beneath the active field from recent local correspondence and permissioned Apple Contacts; pointer, touch, Up Arrow, Down Arrow, Return, and Tab can select or accept a suggestion, which creates one validated recipient token without duplicates
- On the Mac, a Recent suggestion's context menu in To, Cc and Bcc offers **Don’t Suggest This Address**, which hides it from that Mail Profile's Recent suggestions, also under a body @, on every Trusted Device until a message to it is sent, and **Copy Address**; Contacts suggestions cannot be hidden and Mail and Contacts are not changed ([Drafts](../drafts.md#composing))
- On the Mac, iPhone and iPad, typing @ in the authored body shows **Recipient Suggestions** under the @ from the same sources without asking for Contacts access; in an otherwise empty body, choosing a person not on the Draft adds them to To and replaces the query with a greeting in the app language, an empty paragraph and the caret, as one undoable edit; in written text the choice replaces only the query with the person's name; people already in To, Cc or Bcc are listed with their role and never added twice ([Body Recipient Shortcut](../drafts.md#composing))
- To remains visible, while a trailing “Cc/Bcc” control reveals both optional fields; once either has a recipient, both remain visible for that Draft across autosave, reopen, Private Sync, and adaptive-layout changes, and Reply All reveals populated fields automatically. The Swift iPhone and iPad composer always shows To and Cc, and offers Bcc at the end of the Cc row while Cc is edited, and always for VoiceOver ([#4608](https://github.com/unwired-dev/product/issues/4608))
- For manual entry, comma, semicolon, Return, Tab, or leaving a recipient field asks the mail parser to create a removable name-and-address token; invalid text remains editable with an inline explanation and blocks Send
- On the Mac, iPhone and iPad, Send is unavailable while the Draft cannot be sent as it is, and the reason shows before anything is pressed: beside To, Cc or Bcc for a missing recipient or incomplete address, and in the composer banner for the sender, the Sent folder or files ([Sending](../outbox.md#sending)); a docked iPad reply asks **Add a recipient to send.** on one line above its Send instead of beside To, and on iPhone and iPad a mailbox that needs sign-in again offers **Sign In…** in a banner under From while the other reasons stay in the composer banners
- A duplicate address across To, Cc, and Bcc is not added and reports “Already added” beside the active field
- Manual valid addresses remain available, and recipient addresses and suggestion queries never pass through the product backend
- Non-secret **Sending Identity** definitions, verification state, and the **Default Sending Identity** synchronize end-to-end encrypted; provider credentials and manual verification codes remain device-local
- Existing primary addresses migrate as provider-confirmed identities, and the legacy **Default Sending Connection** selects the initial default without changing behavior
- The product never silently substitutes a different sending identity
- Unauthorized or receive-only **Mailbox Connections** remain visible but cannot be selected for sending
