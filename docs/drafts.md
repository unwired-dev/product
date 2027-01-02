# Drafts

Setup, coding rules, validation and observable requirements remain in this file.

[#611](https://github.com/unwired-dev/product/issues/611) adds product-authored
**Drafts** to the connected Gmail Inbox on iPhone, iPad and Mac. A Draft is an
unsent message kept encrypted on this device until it is discarded or
[sent through the Outbox](outbox.md); nothing is written to Gmail's Drafts
mailbox. [#614](https://github.com/unwired-dev/product/issues/614)
[synchronizes Drafts](#continuing-on-another-device) between the Product Account's
Trusted Devices through Private Sync.

This guide describes the current implementation. The
[confirmed launch requirements](product/power-user-launch.md#confirmed-scope-additions-from-2026-10-24)
replace its provider read-only boundary and Private Sync Draft content transport
with editable provider-hosted Drafts, an encrypted offline copy, automatic verified
migration and lossless editing. Those requirements remain unimplemented; the
formatting and synchronization limits below do not satisfy the launch target.

## Provider-hosted Draft launch plan

The [launch specification](product/power-user-launch.md#confirmed-scope-additions-from-2026-10-24)
owns the confirmed target behavior. The provider will hold the canonical Draft,
including Drafts started in another compatible mail client; Unwired will retain
encrypted local content for offline editing and pending uploads. The provider
receives that content before Send, while the product backend remains unable to
read it. Existing product-owned Drafts must survive automatic verified migration.

The approved delivery slices are published:

- Lossless production editing: [rich formatting #1267](https://github.com/unwired-dev/product/issues/1267)
  and [tables #1268](https://github.com/unwired-dev/product/issues/1268).
- Online provider Drafts: [Gmail #1269](https://github.com/unwired-dev/product/issues/1269),
  [Microsoft #1270](https://github.com/unwired-dev/product/issues/1270), and
  [IMAP #1271](https://github.com/unwired-dev/product/issues/1271).
- Offline edits, known conflicts and recovery after external sending or deletion:
  [Gmail #1272](https://github.com/unwired-dev/product/issues/1272),
  [Microsoft #1273](https://github.com/unwired-dev/product/issues/1273), and
  [IMAP #1274](https://github.com/unwired-dev/product/issues/1274).
- Provider Draft retirement and restoration through Outbox and Undo:
  [#1275](https://github.com/unwired-dev/product/issues/1275).
- Automatic verified migration and retirement of the superseded Private Sync
  Draft-content transport: [#1276](https://github.com/unwired-dev/product/issues/1276).
- Real-provider and packaged-client qualification:
  [#1282](https://github.com/unwired-dev/product/issues/1282), within the existing
  expanded launch gate [#855](https://github.com/unwired-dev/product/issues/855).

GitHub owns completion and native blocking relationships. Publishing these
tickets does not establish implementation or qualification. The rest of this
guide describes the current local Drafts, restricted formatting, Private Sync
transport and known native exit gaps.

## Composing

- On Swift iPhone and iPad, **Settings → Email Accounts → Default Sending Connection**
  sets the active Mail Profile's default to a verified connection's primary address.
  Settings saves the encrypted setting only if the previous choice, mailbox and
  Profile assignment still match. A newer choice on another device takes
  precedence even when that mailbox is unavailable locally. Open Drafts keep
  their From address and unsaved edits. Selecting an alias in **From** affects
  only that Draft.
- **New Message**, at the trailing edge of the Inbox's floating bar, starts a Draft from the
  mailbox the Inbox shows. Under **All Inboxes** it starts from the window Profile's
  **Default Sending Identity**, or its first usable mailbox when the Profile has none. A
  default that cannot send on this device still starts the Draft, whose From pop-up
  explains why Send is blocked, rather than another identity standing in. It opens the composer in
  the detail column: the system sheet over the mail it was started from on iPhone and in a compact iPad window (Slide
  Over, a narrow Split View or a narrow window), and a bottom-anchored overlay
  over the reader in a Mac window, docked across the reader's full width at its bottom edge, at
  70% of the window's height (420 to 720pt). On regular-width iPad a new message opens as a card
  centred on the window (at most 874pt wide, 30pt below the status bar and 36pt above the bottom
  edge or docked keyboard). The Swift card header shows Close, the title,
  Commands, From and **Send** in that order. A reply or
  forward docks across the reading column's lower two thirds (at most 720pt), titled **Reply**,
  **Reply All** or **Forward**, with Expand and Discard in its header and From and
  **Send** beneath its fields. A docked iPad software keyboard raises either above
  it. On iPad, **Expand** takes the composer over the whole window with the same
  Draft and **Collapse** returns it; a Writing tools text tool expands it the same
  way ([Draft rewrites](draft-assistance.md#behavior)). On the Mac, the overlay
  stays beneath the window's [command bar](command-palette.md#entry-points), and
  **Expand**, which the Swift overlay calls **Open in Window**, saves the Draft, then
  moves it into its own **New Message** window and closes the overlay. A failed save keeps the Draft in the overlay. The New Message window's toolbar row, beside
  the window controls, holds its title, its own command bar, From, the Compose
  actions overflow with Discard, and Send; it has no composer Close or bottom
  row. Closing the window asks **Save this Draft?**
  ([#1671](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=1185-54138)):
  **Save Draft** and **Discard Draft** close the window and bring forward the
  Inbox window it was expanded from, or another Inbox window of its Mail
  Profile when that one closed or switched Profile; Save Draft reopens the
  Draft in that window's overlay, and in a new Inbox window when none shows the
  Profile. When that overlay already holds another Draft, Save Draft first asks;
  **Save Other Draft and Return** saves that Draft to Drafts and brings this one
  in, and Cancel leaves both where they are. **Cancel** keeps the window open.
  The [Draft editor page](draft-editor-evaluation.md) composer does the same
  ([#3899](https://github.com/unwired-dev/product/issues/3899)).
  Quitting, and closing a New Message window a notification opened, ask as an
  Inbox window's composer does. Several New Message windows can be open, and AppKit
  does not restore them. A New Message window closes if its Product Account is
  replaced or its Inbox becomes unavailable. The Inbox column stays
  interactive beside the overlay. On the Mac, so does the reader's toolbar and
  the rest of the reader above it; its Reply, Reply All and Forward first close
  the open Draft as New Message does. Selecting
  another message updates that reader without closing the Draft; Close reveals
  the latest selection. Expanding, collapsing and changing the mobile layout
  retain the same editor and Undo history; the Mac's New Message window starts a
  new editor and Undo history. An iPad composer stays where it opened until it
  closes: when the window widens, a sheet stays the compact sheet without
  **Expand**, and when it narrows, a card covers the window. The next composer
  opens as the window's width then calls for. Each window has one composer.
  On iPhone and iPad, where the body comes before Subject, To and Cc, a Draft the
  composer opens takes keyboard focus in its body once, so a reply is typed at once
  ([#3748](https://github.com/unwired-dev/product/issues/3748)), and the
  [Draft editor page](draft-editor-evaluation.md) composer focuses its page body
  once the page is ready ([#3871](https://github.com/unwired-dev/product/issues/3871)). On iPhone, focusing
  To, Cc or Bcc scrolls only as far as it must to show the field's entry above the
  keyboard, then its reason as space allows.
  On the Mac, a Draft the composer opens takes keyboard focus once: **To** while it
  has no recipient, as a New Message or Forward does, and otherwise the body, as a
  Reply or a saved Draft with a recipient does
  ([#3734](https://github.com/unwired-dev/product/issues/3734)); the Mac's
  [Draft editor page](draft-editor-evaluation.md) composer does the same, focusing its
  page body once the page is ready ([#3878](https://github.com/unwired-dev/product/issues/3878)).
  The floating search and New Message bar hides while composing except behind
  the [regular iPad card](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3137-797).
  There the dimmed sidebar and Thread list stay usable, and New Message
  remains disabled while the window has a Draft open. On Mac,
  **Search Mail** reveals it without closing the Draft; New Message remains
  available through the Command Palette and asks before switching the
  editor.
  While starting that Draft is pending, **New Message** is disabled; repeated
  presses create one Draft. If its mailbox stops being able to send, or the Product
  Account changes, while the open composer is saving, no Draft starts. Refused navigation leaves it available to try again.
  When starting the Draft fails unexpectedly, for example because a Draft subscriber
  throws, New Message stays available and no blank Draft stays behind.
  Content added while its first save was pending is kept.
  A destination chosen while creation waits stays selected. An abandoned empty
  Draft disappears from the list immediately; when storage refuses saving, the
  next successful save makes its removal durable. Selecting the new Draft's row
  or another editor adding content keeps it available.
- **Drafts** are not listed in the Inbox. **Drafts**, with the number of the Mail
  Profile's Drafts, opens the Drafts screen, which lists them alone, newest edit
  first under the list's date headings, and restores on relaunch like any other
  view. On iPhone it is the last row of Mailboxes
  ([#3957](https://github.com/unwired-dev/product/issues/3957)). On iPad
  ([#3975](https://github.com/unwired-dev/product/issues/3975)) and the Mac
  ([#3966](https://github.com/unwired-dev/product/issues/3966)) it sits at the
  bottom of the sidebar above **Settings**, and the list's subtitle counts the
  Drafts. On iPhone and iPad, choosing **Drafts** ends a search, and on iPad the Drafts
  screen offers no **Filter**. A Draft chosen there opens in the composer: beside the list on the maintained Mac client,
  and as a Draft opens elsewhere on iPhone and iPad. The Swift Mac client shows it
  [in the reader first](#drafts-in-the-swift-mac-client). Each row there is
  drawn as a message row: recipients and time, subject, excerpt, then the **From**
  line, and a conflicting copy adds its **DRAFT · CONFLICT** label below. The
  one-line excerpt comes from the start of the body when its plain-text form is nonempty.
  Block breaks become spaces, including empty blocks; whitespace is preserved.
  The subject, recipient summary, From address and body excerpt show bounded
  prefixes; a long body or recipient list does not need to be read in full to
  show its row. A prefix may end before the row's right edge, depending on
  the characters and available width. The accessible row name says **Preview
  shortened** when metadata is cut. Recipient names (or addresses when
  unnamed) are grouped under **To**,
  **Cc** and **Bcc**, separated by `·`; empty groups are omitted and an empty
  recipient list says **No recipients**. On the Drafts screen a Draft
  addressed To alone shows its names without **To**, as a message row names its
  sender. The accessible row name keeps those same
  roles within the preview; later recipients or groups may fall beyond its end.
  Bcc names appear in the sender's Draft list, including a Bcc-only Draft, within
  that same bound. The composer retains the full subject and recipients for
  editing; its title and From control label also use bounded previews and announce
  shortening. Mac From menu items use full addresses; iPhone and iPad choices
  retain bounded previews. Sender/subject search lists received mail alone; clearing the search
  restores the Draft rows. Selecting one opens it directly for editing, except in the [Swift Mac client](#drafts-in-the-swift-mac-client).
- The composer shows the body first, then attachments, then the **Subject**,
  **To**, **Cc** and **Bcc** fields with right-aligned labels. Except in the Mac
  New Message window described above, its header holds
  Close, the title and a Compose actions menu with Discard, and the format bar (text style, bold, italic,
  underline, strikethrough, inline code, lists, Undo, Redo, Translate, Rewrite
  and the file and image controls; on iPhone, iPad and Mac a Writing tools menu
  holds Rewrite, Translate and Suggest Reply) sits under the header on Mac and iPad.
  On iPhone, a floating Liquid Glass pill offers Format and Add files, with a
  separate Writing tools button. Format dismisses the keyboard and shows the
  formatting controls in its place. Focusing the body closes the Format panel;
  Close Format closes it and resumes typing. Add files opens the system menu for
  Attach File, Attach Photo, Insert Image and Paste Image. The controls are
  unavailable while sending. In the iPad format bar, Text style stays at the leading
  edge while the remaining controls scroll horizontally at their full touch size.
  A bar narrower than 522pt, such as the 442pt Portrait reader's, shows Bold, Italic,
  Bulleted List, Writing tools when available, and Attach File, and ends each crowded section with an
  overflow menu: **More Formatting** (Underline, Strikethrough, Inline code), **More
  Lists and Links** (Numbered List, Outdent, Indent, Add Link or Edit Link, whose Link Editor popover
  opens from the menu, then Undo and Redo) and **More Files and Templates** (Attach
  Photo, Insert Image, Paste Image and the Templates menu).
  In the Mac overlay, **From** and **Send** share the bottom row; in its New
  Message window they share the toolbar row above the format bar;
  on iPhone and iPad, **From** sits under the header and **Send** in it. A Mac format bar
  too narrow for its controls, such as a 360pt overlay's, continues on a second line.
  These platform control rows stay fixed. Save status, errors and confirmations
  scroll with the body, assets and fields in one outer scroll view; stacked
  feedback can scroll away in a short overlay or above the keyboard. The Swift iPad
  composer keeps its files and fields at the bottom instead, as described below.
- **From** is a pop-up that always shows the sending mailbox and lists every
  mailbox in the Draft's
  [Mail Profile](private-inbox-storage.md#mail-profiles) that can send; a Draft never
  moves to another Profile's mailbox. A mailbox waiting for Gmail authorization cannot be chosen. If the Draft's mailbox
  needs authorization again, is removed from the account, or changes its address, the Draft keeps it and
  explains why it cannot send; another mailbox is used only after the person chooses
  it. When its address changes, choose that mailbox again in From to use the current
  address. Nothing substitutes a sender silently.
- **To**, and **Cc** and **Bcc** after the **Cc/Bcc** control at the end of the
  To row, accept `Name <address>`,
  `"Last, First" <address>` or a bare address. A comma, semicolon, Return or leaving
  the field turns finished entries into removable recipients. Text that is not a
  valid address stays in the field with **Enter a valid email address.** Once the
  field is left, it says instead that the text is not a complete address, and a
  Draft with no recipient says **Add a recipient to send.** under To; Send stays
  unavailable until then, and VoiceOver reads the reason with Send ([#2350](https://github.com/unwired-dev/product/issues/2350),
  [#2396](https://github.com/unwired-dev/product/issues/2396)). A docked iPad reply says it on one line above its Send
  instead. On iPhone and iPad, a sending mailbox that needs sign-in again shows
  the Authorization Needed banner under From with **Sign In…** (at the
  accessibility text sizes it scrolls with the Draft, and a docked reply's From
  leaves Send for a row of its own beneath the header, as the iPad card's does
  ([#2882](https://github.com/unwired-dev/product/issues/2882)); in the Swift composer a
  docked reply's From stays beside Send, below the fields), and the other
  reasons the Outbox finds before Send show among the composer's notices. An address
  already in To, Cc or Bcc is not added again and shows **Already added**. Once Cc
  or Bcc is shown or holds a recipient or text, both stay shown for that Draft.
  Text still being typed in a recipient field is saved with the Draft, so an
  interruption or relaunch restores it in that field.
- The Swift iPhone and iPad composer
  ([#4608](https://github.com/unwired-dev/product/issues/4608)) titles a new message **New
  Message**, not by its subject, and always shows To and Cc. **Bcc** appears at the end of
  the Cc row while Cc is edited, and always for VoiceOver. A recipient is a filled token
  with the name, or the address when there is none. Tapping it removes the recipient, which
  VoiceOver says in its hint. On a hardware keyboard, Delete in an empty field chooses the
  last recipient, and Delete again removes it. On a regular-width iPad the files and fields
  stay at the bottom while the body scrolls, and scroll on their own when a docked keyboard
  leaves little height. iPhone's **Compose actions** menu beside Send holds Discard; on iPad,
  the format bar of a card or an expanded composer holds Expand or Collapse and Discard. A photo
  is listed at once, as **Photo** with its file extension until the library has read it, and can be removed meanwhile;
  one that cannot be read stays listed as not added. An iPad format bar too narrow for its
  controls continues on a second line. Add files and the iPad bar offer Attach File, Attach
  Photo and the templates (**Insert Template…** in Add files, **Templates** in the bar), but no inline images yet
  ([#4635](https://github.com/unwired-dev/product/issues/4635)).
- On the Mac, typing in To, Cc or Bcc opens **Recipient Suggestions** above the
  field: up to three recent correspondents whose address, name or a word of the
  name starts with the unfinished entry, newest first. They come only from the
  mail held on this device for the Draft's Mail Profile, and leave out that
  Profile's own addresses and anyone already in the Draft. Up and Down Arrow move
  the highlight; Return, Tab or a click adds the suggestion as one named
  recipient. Escape dismisses them until the entry changes. On iPhone and iPad
  the same suggestions open above the field; Return adds the first, a tap adds
  any, and leaving the field hides them. On every host, a **Contacts** section
  follows with up to three Apple Contacts addresses matched the same way, each
  address once across both sections. On the Mac the panel holds three rows in
  all, so that it fits above To, and keeps one for a matching contact; Up and
  Down Arrow move through both sections. The first entry in a recipient field
  asks for Contacts access; until it is granted (denied, restricted or not yet
  decided) only recent correspondents are suggested, and limited access on
  iPhone and iPad suggests only the contacts shared with the app. Contacts are read on the device into
  memory and are never saved with the Draft, synchronized or sent anywhere.
  Hardware keyboard Up, Down and Tab on iPad are a later slice.
- On the Mac, Control-clicking or right-clicking a **Recent** suggestion in To,
  Cc or Bcc that is not already on the Draft opens a menu with **Don’t Suggest
  This Address** and **Copy Address**; VoiceOver offers both as the row's
  actions. On iPhone and iPad, touching and holding such a suggestion opens the
  system context menu with the same two items, which VoiceOver opens with a
  double-tap and hold
  ([#3774](https://github.com/unwired-dev/product/issues/3774)), and a tap still
  adds the person. Don’t Suggest This Address leaves the address out of that Mail
  Profile's Recent suggestions, in recipient fields and under a body @, on every
  Trusted Device; the field keeps its text and focus.
  Contacts suggestions cannot be hidden, and Mail and Contacts are not changed:
  the address can still be typed, and Contacts may still suggest it. Once Send
  (or Send Now, or a reply typed into a notification) admits a Draft to the
  Outbox with the address in To, Cc or Bcc, it is suggested again, also when
  that send is then undone. A hide the device holds is undone at once, also
  offline; once it pulls the Profile's latest choices, a hide it had yet to
  receive is undone too, while a hide made after the send stands. The hidden
  addresses are
  compose preferences of the Profile (ADR 0019's
  `mail-workflow-preferences:compose`), kept encrypted on the device and
  synchronized through Private Sync. Body @ rows offer no menu, and Settings ›
  Composing does not list hidden addresses yet
  ([#1733](https://github.com/unwired-dev/product/issues/1733)).
- On the Mac, Control-clicking or right-clicking a recipient token in To, Cc or
  Bcc of an editable Draft opens a menu with **Remove “kestrel.studio”
  Recipients…**, naming the domain of that token's address; the token takes the
  accent fill while its menu is open, and VoiceOver offers the item as the
  token's action. It asks in a sheet first, listing every address on the
  Draft at that domain (compared without case) with its field, in To, Cc and Bcc
  order. **Remove 3** is the default button and takes exactly those addresses
  out of every field as one edit, which one Undo restores; Cancel and Escape
  change nothing. Remove Internal and Remove External, which need a Mail
  Profile's internal domains, Cut, Copy and Paste of tokens, and iPhone and iPad
  are later slices
  ([#1734](https://github.com/unwired-dev/product/issues/1734)).
- The **Body Recipient Shortcut** adds a person from the body: typing
  @ at a paragraph start or after whitespace in the authored body, also in
  written text, opens Recipient Suggestions under the @. Whitespace, the
  signature and quoted history leave the body empty; text or an Inline Image
  does not. An @ inside an
  address, a word or code opens nothing. A bare @ lists up to four recent
  correspondents of the Draft's Mail Profile; typed text filters them as To does
  and adds Apple Contacts the app can already read, so the body never asks for
  Contacts access. People already in To, Cc or Bcc are listed too,
  after recent correspondents, with their role (To, Cc or Bcc) at the row's
  trailing edge, which VoiceOver reads as “in To”. Typed text without a match shows **No Matches**, and when
  Contacts can't be read a note says only recent mail is shown. On the Mac, Up and
  Down Arrow move the highlight and Return, Tab or a click chooses; on iPhone and
  iPad, a tap chooses, a hardware keyboard's Up and Down Arrow move the highlight,
  and a typed Return or Tab chooses the highlighted row instead of breaking the
  line. Choosing a person not on
  the Draft adds them to To and replaces only the query with “Hi <given name>,”
  (the given name Apple Contacts records, else the display name, else “Hi,”), an
  empty paragraph and the caret, as one edit that one Undo reverts. In written
  text the query becomes the given name, else the display name, else the
  address, and an earlier greeting is never rewritten. Choosing a person already
  on the Draft inserts the same text and keeps their role without adding them
  again; VoiceOver hears “Inserted <text>”. A space,
  Escape on the Mac, a caret move or leaving the body closes the suggestions and
  keeps the typed text. On the Mac, native code
  reads Apple Contacts and supplies the frame of the @, which the composer uses
  to place the menu. On iPhone and iPad, Expo Contacts reads them, and a
  transparent copy of the body up to the query's line holds the menu under it,
  while a native view around the body takes the arrow keys ahead of its caret;
  the iPhone menu spans the sheet and leads each row with a monogram, and the
  iPad menu starts under the @, kept inside the editor. It is drawn
  by the app rather than as a system menu, which would close as typing continues
  to filter it. `@private-email/mail-core` owns the query, matching, the
  suggestions with each present person's role, the greeting's name and the
  combined body and To edit.
- The body edits a **Semantic Message Document**: paragraphs, headings one to
  three, bulleted and numbered lists, quotes and code blocks, with bold, italic,
  underline, strikethrough and inline code. The format bar applies marks to
  the selection, or to the next typed text at the caret, and its **Text style**
  menu (Body, Heading 1 to 3, Quote, Code Block) and list buttons set the block
  kind of every selected block. Moving the caret ends marks toggled for typing, including
  when text is entered before the composer redraws. Typing `# `, `## `, `### `, `- `, `* `, `1. ` or `> `, or
  three backticks, at the start of a paragraph applies that block kind and removes
  the marker; one **Undo** restores the literal marker. Return continues a list,
  quote or code block, and deleting into a list marker turns the item into a
  paragraph. Deleting or replacing whole lines up to the start of a block keeps
  that block's kind, alignment and level ([#2869](https://github.com/unwired-dev/product/issues/2869)).
  List markers are shown, never stored. Lists nest three levels deep:
  **Outdent** and **Indent** follow the list buttons, in the Format panel on
  iPhone and on the format bar on iPad and Mac, and a hardware keyboard's Tab
  and Shift-Tab do the same whenever the selection holds a list item, also in a
  selection that starts in a quote or paragraph. On Mac, **Format › Increase Indent**
  (Command-]) and **Decrease Indent** (Command-[) do too, while the body has
  focus. They move every selected list item one level and
  leave other blocks alone; each is one Undo step, and each switches off when a
  selected item is already at the first or the third level. A nested item shows
  its marker one indent further in, numbered items count per level, and sent
  mail nests the item's list inside the item before it. Return continues an item
  at its level; an item that becomes a paragraph stops nesting. On Mac, Command-B, Command-I and
  Command-U format the selection. In body paragraphs, the selection and the text
  typed after them show the marks in the next frame; lists, lines that start like a
  list marker, headings, quotes, code and the format bar show them when the composer
  redraws. On focusing a composer, and after Undo, Redo, a format bar control,
  another shortcut, or a deletion or line break with no mark toggled at the caret,
  typed text and formatted selections also wait for the redraw until a character
  typed since has been redrawn.
- **Undo** and **Redo** step through the composer's edits, a word of typing at a
  time; with a hardware keyboard, Command-Z and Shift-Command-Z do the same in
  the body, and in the signature.
  Each activation moves one step, including repeated commands before the
  composer redraws.
- With a hardware keyboard on iPhone and iPad, Command-Return from any of the
  composer's fields presses **Send**, as a tap does: it sends through the same
  checks, or, while Send waits, shows what it waits for, and it does nothing while
  the Draft is saving or Close's question is open. It never types a line break
  ([#3758](https://github.com/unwired-dev/product/issues/3758)). The
  [Draft editor page](draft-editor-evaluation.md) composer does the same
  ([#3807](https://github.com/unwired-dev/product/issues/3807)).

The document keeps links on its text. A link destination must be an `http`,
`https`, `mailto` or `tel` address; a Draft holding any other destination is
not saved or synchronized. Text typed inside a link joins it, text typed at either
end of it does not, and formatting, block kinds, inline images, replacements and
Undo keep it. Sent mail links the text and, in the plain-text alternative, follows
it with the destination in angle brackets unless the text is the destination.
The composer underlines linked text. With the caret in a link or a selection
inside one, the format bar's **Edit Link** control opens the Link Editor, a
popover on Mac and iPad and an **Edit Link** sheet on iPhone, with the link's
text and destination. Resizing an iPad window between compact and regular layouts
keeps the open Link Editor and its entered text and destination in the new
presentation. **Apply** replaces both and is available only while the
text is not empty, contains no line break or inline-image placeholder, and the
destination is one a Draft may keep; after Return, or on leaving the Link field,
an entered destination it cannot keep is named as invalid and announced to
VoiceOver. **Remove Link**
keeps the text without the link, and closing the editor changes nothing. Each
change is one Undo step. With unlinked text selected inside one block, without a
line break or inline image, the control is **Add Link** instead: the same editor,
titled **Add Link** on iPhone and without **Remove Link**, opens with the
selection as its text and an empty, focused Link field, and **Apply** links the
text as one Undo step. While a Mac Link Editor has focus, the body draws the text it
links as an inactive selection. The control is unavailable otherwise, including for a
caret away from a link or a selection that is partly linked. The Tiptap
evaluation editor's Link control behaves the same way.

On iPad and iPhone, typing `/` as the first non-whitespace character of a body
block outside a code block opens the **Slash Command Menu** under the caret's
line: a glass menu of **Basic Blocks** (Text, Heading 1 to 3, Bulleted List,
Numbered List, Quote, Code Block) and, after a separator, **Insert** (Attach
File…, Insert Image…), then, with Mail Assistance on, the format bar's
Writing tools that apply in their untitled groups: Generate a Draft…, Suggest
Reply in a Draft that admits one, and the text tools from Rewrite to Make More
Neutral while the body has text besides the query, with **Translate to…** in its
own group before Expand Text while that text also fits the
[translation limit](message-translation.md), counted without the query. Each row but Suggest Reply
is led by its icon;
the menu is 320pt wide and scrolls
inside the room above the keyboard and the format pill, or over the line when
more room is there. VoiceOver hears **Slash commands** as it opens. Typing after
the `/` filters the rows by their title or a word of it, hiding a section with
no match; the first match shows highlighted, and a result with none closes the
menu and leaves the typed text.
Moving the caret, leaving the body or deleting the `/` closes it too. A tap, or
Return or Tab, which then type nothing, sets the caret's block to the chosen
kind and removes the slash query as one Undo step; a block already of that kind
keeps it. Choosing Attach File… or Insert Image… removes the slash query as
its own Undo step and opens the same picker as the format bar's Attach File
or Insert Image; as from the format bar, an inline image goes at the caret,
which the removal leaves where the `/` was. Choosing a writing tool removes the
slash query the same way and then runs as the format bar's item does: Generate a
Draft… opens its prompt, a text tool rewrites the whole authored body, and
Translate to… opens the Draft translation panel on it. With an iPad hardware
keyboard, Up and Down Arrow move the highlight through every section, the menu
scrolls to keep it in view, and Escape or Command-period closes the menu.
Insert Template… is a later slice
([#2117](https://github.com/unwired-dev/product/issues/2117)).

On the Mac, the same `/` opens the menu
([#2789](https://github.com/unwired-dev/product/issues/2789)): a 320pt glass menu
under the `/`'s line, or over it when more room is there, at most 420pt high, that
scrolls inside the composer's room while the body keeps focus. After **Basic
Blocks** it lists the same **Insert** rows and, under the marker **Assistance · On
device**, the same Writing tools in their groups, each section after a separator
([#2791](https://github.com/unwired-dev/product/issues/2791)). Each row but Suggest
Reply is led by its icon, and a Basic Block ends with its Markdown marker (`#`,
`##`, `###`, `-`, `1.`, `>`, three backticks); the first match shows highlighted. Typing filters the rows as on iPad and iPhone, and
a result with none closes the menu and leaves the typed text. Up and Down Arrow
move the highlight, Return, Tab or a click sets the caret's block as the Text
style pop-up does and removes the slash query as one Undo step. An Insert row or
Writing tool removes the query as its own Undo step, then opens the format bar's
open panel or runs as its Writing tools item does: an inline image goes where the
`/` was, wherever the selection moves before the panel closes, and is left out if
the body's text changes first; a text tool rewrites the whole authored body, and
**Translate to…** opens the format bar's languages below its Writing tools button and
translates that body into the one chosen
([#2999](https://github.com/unwired-dev/product/issues/2999)). Escape,
deleting the `/`, moving the caret or leaving the body closes the menu. VoiceOver
hears **Slash commands** as it opens and each highlighted row, a Basic Block with
its marker.
The Mac Draft editor page opens the same menu
([#3010](https://github.com/unwired-dev/product/issues/3010)).

Each block can also be centered, right-aligned or justified; a block without an
alignment is start-aligned, and a Draft holding any other alignment is not saved
or synchronized. A line break keeps the alignment of the block it splits, joining
two blocks keeps the first block's, removing whole lines before a block keeps
that block's, and typing, formatting, block kinds, inline
images, replacements and Undo keep it. Sent mail aligns headings, paragraphs, list
items and quotes; code lines share one `<pre>` and are sent without their alignment.
Every composer shows a Draft's alignment. No composer sets one, and no Draft
holds one until Drafts from other mail clients open
([#1267](https://github.com/unwired-dev/product/issues/1267)).

Text can also carry a color and a background color, each stored as lowercase
`#rrggbb`; text without a color shows in the default text color, text without a
background on none, and a Draft holding any other value is not saved or
synchronized. Typed and replacing text takes the color and background of the text
before it, or at the start of a block the text after it, and line breaks, joined
blocks, formatting, block kinds, inline images, link edits and Undo keep each.
Sent mail colors the text and its background, links included, with inline `color`
and `background-color` styles; plain text is unchanged. No composer sets either,
and no Draft holds one until Drafts from other mail clients open
([#1267](https://github.com/unwired-dev/product/issues/1267)).

Text can also carry a font family and a font size. The family is a CSS family
list, such as `"Helvetica Neue", Arial, sans-serif`: names separated by a comma
and a space, each bare or in double quotes. The size is a positive number of CSS
pixels. Text without them shows in the default font, and a Draft holding any
other value is not saved or synchronized. Typing, replacing and editing keep them
as they keep color, and text in another family or size stays separate. Sent mail
sets them with inline `font-family` and `font-size` styles in `px`, links
included; plain text is unchanged. No composer sets fonts, and no Draft holds one
until Drafts from other mail clients open
([#1267](https://github.com/unwired-dev/product/issues/1267)).

Every composer shows stored colors and fonts, the Mac composer since
[#1639](https://github.com/unwired-dev/product/issues/1639) and the iPhone and
iPad composer since [#1646](https://github.com/unwired-dev/product/issues/1646).
Light shows colors as stored. Dark changes only what is on
screen: near-black text (relative luminance below 0.02) shows in `text/primary`,
including inside quotes, and a color below 4.5:1 against the content surface
`#1E1E1E` lightens
toward white a tenth at a time until it reaches 4.5:1, so `#c00000` shows as
`#d96666`. Text on a background keeps that background and, without a color of its
own, shows in the Light text color. The first family of the list shows when it is
installed, a generic `serif`, `sans-serif` or `monospace` shows the matching
system font, and any other missing family shows the system font, all at the
stored size. The Draft, its Undo steps and sent mail keep the stored values.

Shared code reads a Draft body written as HTML, by Gmail, Apple Mail, Outlook or
outgoing mail, into a Semantic Message Document
([#1567](https://github.com/unwired-dev/product/issues/1567)). Nothing calls it
yet; opening provider Drafts
([#1269](https://github.com/unwired-dev/product/issues/1269) and later) will. It lays out text as a browser does, collapsing spaces
and treating each `<br>` as a line break, and reads block kinds, marks, links,
alignment, `#rrggbb`, `#rgb` and opaque `rgb()`/`rgba()` colors, families and
sizes in `px`, `pt`, keywords or absolute `<font size="1">` through `<font size="7">`,
whether set on a block or on text. Body `text` colors are preserved. A body `link` color or a color set on an
anchor is reported when used by a link: outgoing HTML cannot preserve that
anchor's underline color. Colors set on text inside a link are preserved. Legacy HTML color attributes accept hex colors; functional CSS colors
in those attributes are reported because HTML reads them differently. CSS weights
`normal`/`400` and `bold`/`700` become the corresponding
mark; other weights, oblique fonts and resets of a heading's intrinsic weight
or size that the document cannot hold are reported rather than approximated.
Decoration and background overrides replace the element's own values while
retaining ancestor decorations and visible backgrounds; `!important` wins
across their shorthand and longhand declarations.
Elements keep the presentation outgoing mail gives them: a link takes its default
color rather than the color around it and stays underlined, inline code and code
blocks take their monospace font unless they set their own, and a heading
takes its own size rather than one relative to the size around it. A link that
removes its underline and a heading inside text with a size but without a size
of its own are reported. Explicitly inherited link colors are reported, as are inline-code and code-block fonts
when their surrounding default cannot be preserved. Fonts set on
code text override the code element's monospace default when sent. A text-color
change inside an ancestor underline or strike is reported when outgoing marks
would also change the line's color. Alignment set on an inline element is
reported unless it matches the alignment around it, because blocks inside the
element would inherit it.
It ignores the head, style sheets, comments, wrapper classes, identifiers,
language and namespace attributes, left-to-right or automatic `dir`, HTML-hidden
content without a display override, spacing (margins, padding, line height),
Outlook `mso-` properties and visible quote borders. A quote border with zero
width, a transparent color, an omitted line style in a shorthand or an unvetted
function is reported rather than turning an indentation into a quote.
Browser-dependent active/visited
link attributes are ignored. Nonbreaking and other noncollapsing spaces stay.
Anything else, such as an image, headings four to six, a nested list
or quote, a color name, a relative size, a block background (including an inherited one), a popover, list
markers with colors or fonts (including bold and italic), custom or reversed
list numbering, adjacent ordered lists that restart numbering without a
separating document block, a multiline list item, right-to-left text or a CSS-wide keyword
other than `inherit` (`initial`, `unset`, `revert`), makes it report the
element, attribute or CSS property instead of a document, so the Draft is never
silently changed. Escaped CSS and declarations beyond the CSS parser's nesting
budget report the `style` attribute. Other declarations the style parser cannot
vet, including quoted values left open at the end of the attribute, report their
property unless it is ignored above. An unvetted display override on hidden
content is reported rather than discarding potentially visible text. An empty
paragraph shows nothing and adds no line; a blank line is `<p><br></p>`. Outgoing HTML reads back to the same
document, apart from the spaces HTML collapses, a trailing empty code line and
code alignment, which is not sent.

The same reader keeps a table as rows of cells
([#1878](https://github.com/unwired-dev/product/issues/1878), a first slice of
[#1268](https://github.com/unwired-dev/product/issues/1268)). Each cell holds its
own blocks and may span several columns or rows; a header cell stays a header
cell, its text bold and centered, and an empty cell reads as one empty paragraph. Widths, heights, cell
padding and spacing, `border="0"`, collapsed borders and borders that do not show
are ignored. Visible borders, backgrounds, vertical alignment, table alignment
(including auto margins), captions, footers, column groups, a header after body
rows, a merged cell that crosses row groups, nested tables, images in cells, empty
tables and rows, and tables inside lists, quotes, headings, inline formatting,
text color, links or alignment are reported, because the document cannot hold them yet or standards
and quirks mode show them differently. Outgoing HTML writes tables as plain rows
and cells, header cells as `th` that show their blocks' own formatting, and reads
back to the same document. The plain-text alternative
([#1886](https://github.com/unwired-dev/product/issues/1886)) writes each row on
its own line with a tab between cells, as a browser copies a table's text; a cell
with several blocks keeps them on separate lines, an empty cell writes nothing and
a merged cell writes its text once. The table sits on its own lines, and
numbered lists restart around it as around any other block.

Drafts store tables between their blocks
([#2857](https://github.com/unwired-dev/product/issues/2857)), with header cells,
merged cells and the formatting in cells, through encrypted save and reopen; a
table cell holds no Inline Image. The production composers do not show tables yet:
they edit the Draft's text without its tables, and each table stays between the
unchanged blocks around it, or after the edit that replaced them, so no edit
removes one. The composers on the
[Tiptap page](draft-editor-evaluation.md#formatting-and-history) open, edit and
save them since [#3268](https://github.com/unwired-dev/product/issues/3268).
Editing tables in the production composers follows in later #1268 slices, as the
[table-editing plan](architecture/draft-table-editing.md) orders them.

A Draft can carry a signature
([#2024](https://github.com/unwired-dev/product/issues/2024)): a Semantic Message
Document kept apart from the authored body and the quoted correspondence, so
Compose Assistance never reads it. It holds no Inline Image; a stored Draft whose
signature has one is refused. Outgoing HTML and plain text place it after the
authored body and before the quoted correspondence, written apart from the body,
so a list or quote ending the body never continues into the signature. A Draft holding only a
signature is still empty. Draft storage and Product Sync keep it with the Draft.
Each Sending Identity's signature synchronizes through Private Sync
([#2037](https://github.com/unwired-dev/product/issues/2037); see
[Private Inbox storage](private-inbox-storage.md)). On the Mac, iPhone and iPad,
Settings › Signatures lists each Sending Identity with its signature's first line,
or None, and edits the chosen one with bold, italic, underline and links
([#2056](https://github.com/unwired-dev/product/issues/2056),
[#2059](https://github.com/unwired-dev/product/issues/2059)). Leaving the editor,
or a format or link change, stores the signature; empty text or Delete clears it.
An edit that does not commit shows the stored signature again and says so. In the
Swift clients, **Retry** then saves that edit over the signature shown. If another
Trusted Device changed it since, the newer signature is shown first. Account
verification that starts while a signature is typed leaves the editor focused and
taking keys; the signature is stored when the editor is left
([#3562](https://github.com/unwired-dev/product/issues/3562)).

mail-core keeps the rules for the From identity's signature in a Draft
([#3307](https://github.com/unwired-dev/product/issues/3307)); the Mac
composers on the Mac ([#3366](https://github.com/unwired-dev/product/issues/3366))
and on iPhone and iPad ([#3422](https://github.com/unwired-dev/product/issues/3422))
use them. A
Draft records whether its signature is unedited, was edited in it, or was kept
with Keep Edited Signature; storage and Product Sync keep that. A Draft without
the record, such as one saved by a client predating it, counts as edited, so
its signature is never replaced without asking. Editing the
signature marks it edited, and deleting all its text removes it, which is an
edit too. An edit a signature cannot hold, such as an Inline Image, is refused. Changing From to another sender swaps an unedited signature for the
new identity's, or removes it when that identity has none, without asking. An edited signature
stays; the change then offers Replace Signature, or Remove Signature when the
identity has none. It offers neither once the person kept the signature, while
the identity's signature cannot be read, or when the identity's signature is
the edited one. A new Draft, Replace and Remove count as unedited.
A signature changed in Settings reaches only new Drafts and later From changes.
A connection whose signature this device cannot read is marked
`signatureUnreadable` rather than shown as having none. A Draft created or
switched to that identity with an unedited signature records `signaturePending`.
Try Again clears the marker once it reads the signature or confirms there is
none. A confirmed absence clears the marker for that sender across Undo and
Redo without adding an edit. The Swift composer also retries the lookup on
reopen. It leaves earlier unsigned Drafts without the marker unchanged, since
they may predate the first signature.

On the Mac, iPhone and iPad a New Message, reply or forward starts with its From identity's
signature; a reply typed into a notification has none. The composer shows the
signature as its own text after the body and above the quoted text, under
"Signature for {address}", or "Edited signature" once it is edited in the
Draft. A From change and its signature swap are one Undo step. When a From
change leaves an edited signature, a banner offers Replace Signature or Remove
Signature, and Keep Edited Signature; it closes once answered and is not raised
by later signature edits. When the From identity's signature cannot be read and
the Draft has none, a warning with Try Again stands where the signature would
be, unless Keep Edited Signature kept the Draft without one; Try Again adds the
signature once it reads, and Send stays available. With a hardware keyboard,
Down Arrow from the body's last line moves into the signature; on Mac and iPad,
Tab outside a list does too, and Shift-Tab moves back. A signature holds no Inline Image, so Insert Image is
unavailable while it has the caret. The
[Draft editor page](draft-editor-evaluation.md) composer starts its Drafts with the
signature too and shows it after the page body, with the same banner and warning
(iPhone and iPad [#3902](https://github.com/unwired-dev/product/issues/3902), Mac
[#3916](https://github.com/unwired-dev/product/issues/3916)).

A [Mail Template](domain/messages-and-delivery.md) has a name, a subject and a
body ([#2022](https://github.com/unwired-dev/product/issues/2022), a first slice
of [#850](https://github.com/unwired-dev/product/issues/850)). A blank name or a
body with an Inline Image is refused; a template holds no attachments or
signatures. A template may also propose To, Cc and Bcc recipients
([#3788](https://github.com/unwired-dev/product/issues/3788), a first slice of
[#1715](https://github.com/unwired-dev/product/issues/1715)); one whose address is
not sendable is refused. Applying the template reports each proposed address once,
in To, Cc and Bcc order, with the field it adds to, or with the Draft field that
already holds it (compared without case), which skips it; only the new ones
follow the Draft's own recipients in their fields. The composers do not apply
recipients yet: the review that shows them before they land is a later slice of
#1715. Applying one to a Draft is one edit that one Undo
reverts. Its body goes after the selection, which stays, with the caret after the
template. On an empty paragraph, the template's blocks replace it. Elsewhere a
one-paragraph template joins the line at the caret, and other templates split the
line around their blocks; a caret inside a list marker belongs to that item.
Marks and links stay as the template has them, and the blocks it adds keep their
kinds and alignment. The template's
subject fills only a Draft without one. A new Draft from a template is the same
on an empty Draft.

A template writes a variable as its name in braces, such as `{First Name}`
([#3724](https://github.com/unwired-dev/product/issues/3724), a first slice of
[#1714](https://github.com/unwired-dev/product/issues/1714)). Applying it fills the
built-in variables the Draft answers, in the subject it gives and in the body:
`{First Name}` and `{Full Name}` from the name of the Draft's first To recipient
(First Name is its first word, or for "Family, Given" the first word after the
comma), `{Profile Email}` from the From address and `{Today’s Date}` with today's
date in the app's language, written in full. A filled value is plain text with
the formatting of the variable it replaces, and is never read as another
variable. A variable with no value, such as First Name with no named To
recipient, stays as written, and so do `{My Name}`, which has no source yet,
variables people add themselves and a name in doubled braces, such as
`{{First Name}}`.

Each Mail Profile's templates are stored on this device
([#2035](https://github.com/unwired-dev/product/issues/2035)): `save` adds a
template to a Profile or replaces its template with the same id in place, `remove`
removes one, and `templates` lists only that Profile's. Given the version an edit
started from, `save` replaces only a stored template still holding that name,
subject, body and recipients, so the edit never overwrites, or brings back, a newer version. Saving needs no network or
Product Sign-In. A template the rules above refuse is never stored, and a template
another Profile owns is never replaced or removed. Each call acts for the Product
Account signed in when it was made. A write storage refuses, as while locked,
after another account signed in or from a revision another write moved on,
changes nothing and resolves `false`; a listing storage cannot read resolves
`undefined`.

Templates synchronize with the account's other Trusted Devices through Private Sync
([#2043](https://github.com/unwired-dev/product/issues/2043)), one sealed record per
template as the [Private Sync guide](private-product-sync.md) describes. The local
document stays what `templates` reads: each template keeps the record it was made
from, and one that differs from it is pending until its write commits, which
`templates` reports. Each saved change, and each mailbox screen opening or the app
becoming active or going to the background, runs `synchronize`: it adopts other
devices' templates, edits and removals for templates without a pending change, then
writes each pending change by compare-and-set from its record. When another device
changed the same template first, its version keeps the id and this device's edit
stays as a conflict copy, a new template marked `conflict` that publishes like any
other. An edit wins over a removal on either side. A record that does not open
here, names another template or is older than the one already read changes
nothing, and a write whose reply was lost is recognized when it is read back by
the random write identifier sealed in its record. Like
Draft synchronization, a pass that finds this device removed reports it, and one
refused for an older key epoch adopts the newer epoch and passes again. `save`
refuses a template identifier longer than 200 characters, and conflict copies stay
within that limit; a template stored earlier with a longer identifier stays pending
on this device. Every write carries a version above any earlier write of the same
template that may still land, and each such write is remembered until a newer record
is known, so an edit that lands late is never taken for another device's.

The Mac composer's format bar ends with the Templates pull-down
([#2045](https://github.com/unwired-dev/product/issues/2045)). Under its Insert
Template heading it lists the Draft's Mail Profile's templates, never another
Profile's, each with its subject or "No subject · body only". Choosing one applies
it by the rules above. New Template from This Message… asks for a name in a sheet
and saves the Draft's subject and body, without recipients or files, as a new
template of the Draft's Profile; the Draft does not change. A blank name, a body
with an Inline Image or a table, or a write storage refuses saves nothing, and a sheet says
why. The composer reads the templates when it opens and after it saves one. A read
that fails keeps the Profile's last list; when there is none, as while storage is
locked, the menu's heading says Templates unavailable and Try Again reads them again
([#2048](https://github.com/unwired-dev/product/issues/2048)), so the Profile never
looks as if it had no templates. The menu ends with Manage Templates…, which opens
Settings at Templates beside the composer; the Draft stays open and unchanged
([#3987](https://github.com/unwired-dev/product/issues/3987)).

On iPhone the Add files menu ends with Insert Template…, and on iPad the format
bar ends with the Templates button
([#2047](https://github.com/unwired-dev/product/issues/2047)). Either opens a menu
of the Draft's Mail Profile's templates, never another Profile's, each with
"Subject: …" or "No subject · body only", then New Template from This Message…
and Manage Templates…. Choosing a template applies it by the rules above. New Template from This
Message… asks for a name in the system text prompt and saves the Draft's subject
and body, without recipients or files, as a new template of the Draft's Profile;
the Draft does not change. A blank name, a body with an Inline Image or a table, or a
write storage refuses saves nothing, and an alert says why. The composer reads the
templates when it opens and after it saves one. As on Mac, a read that fails keeps
the Profile's last list; when there is none, the menu says Templates unavailable
in the system menu's section title, on iPad in place of its Insert Template title
and on iPhone at the top of the Insert Template… submenu, and Try Again reads them again
([#3474](https://github.com/unwired-dev/product/issues/3474)). Manage Templates… opens
Settings at Templates. In a regular iPad window Settings covers the composer, which keeps
its Draft as it is beneath it; the iPhone and compact iPad sheet first leaves the composer
as a command chosen in its Command Palette does, asking about a changed Draft, and Cancel
opens nothing ([#3996](https://github.com/unwired-dev/product/issues/3996)).

On Mac, Settings › Templates, after Signatures, edits the templates
([#3739](https://github.com/unwired-dev/product/issues/3739), a slice of
[#1714](https://github.com/unwired-dev/product/issues/1714)). It shows one group
per Mail Profile, titled Templates while there is only the Primary Profile, and
opens the first template. The editor changes the subject and the formatted body;
Insert Variable writes First Name, Full Name, My Name, Profile Email or Today’s
Date at the body's caret or over its selection, and Add Link links the selection.
Save Template stores the changes. New Template, in each Profile's group, asks for a
name in a sheet and opens an empty template of that Profile once it is stored.
Choosing another template, New Template, another Settings page, closing Settings
or quitting the Mac app with unsaved changes asks whether to save them. Cancel
keeps the editor open. The pane reads the
templates again after `synchronize` when it opens and when the app becomes active.
Another device's version replaces an unchanged template; with changes, the editor
keeps them and Save Template stores them only over the version they were made
from, so a first save after another device changed or removed the template is
refused and says so, and the next one stores them. A Profile whose templates
cannot be read says Templates unavailable with Try Again, never No templates, and
signing in to another Product Account discards the editor. The frame's "Used N
times" detail is not shown: templates do not count their uses.

On iPhone and iPad, Settings › Templates, after Signatures under Composing, does
the same ([#3790](https://github.com/unwired-dev/product/issues/3790)). Below the
Profiles' lists, iPhone draws the Subject and body, then Insert Variable, Add Link
and New Template rows and the Save Template button; iPad draws the hint and one
row of New Template, Add Link, Insert Variable and Save Template buttons. New
Template asks for the name in the system text prompt, and choosing another
template or New Template with unsaved changes asks Save, Don’t Save or Cancel in
a system alert. Leaving the destination stores the changes, as the signature
editor does. An alert reports a refused save even if it started before leaving
the page. The changes open with the template again until sign-out. Saving keeps the template's own To, Cc
and Bcc, which Settings does not edit. Signing out discards the kept changes and
any save still waiting, and the destination left open stores, says and opens
nothing more; nothing is stored once another Product Account signed in.

The [Tiptap evaluation editor](draft-editor-evaluation.md) is an opt-in test build
of the body editor for comparison with this composer; it does not change it.

### Drafts in the Swift Mac client

The Swift Mac client lists Drafts that need attention first: those with an overdue
reminder or a problem the sidebar badge counts. A Draft with a Send Reminder shows
**Reminder overdue** with the time here, or **Reminder** with the time and city of its
own time zone, in place of the excerpt. The list moves a Draft to **Needs attention**
at the moment its reminder is due. While notifications are off and a Draft has a
reminder, **Notifications are off** offers **Open Settings**.

One click, or the arrow keys, shows a Draft in the reader with its last edit. A
double-click, Return or a click on its text opens the composer (owner decision of
19 December 2026, [#4382](https://github.com/unwired-dev/product/issues/4382)). The
message commands in the toolbar stay dimmed. **Select** in the header picks several Drafts
to delete at once, as the [architecture guide](architecture/swift-client-architecture.md)
describes.

A Draft from a verified alias sends like any other. Once the alias is no longer verified,
the Draft needs attention and its composer blocks **Send** until the person chooses another
address in **From**
([#4395](https://github.com/unwired-dev/product/issues/4395)).

## Saving

On Mac ([#1609](https://github.com/unwired-dev/product/issues/1609)), the composer
saves as Mail does:

- **Editing** leaves the stored Draft unchanged and shows no save status. The Draft is stored only when
  the person chooses **Save** on **Close** or sends it.
- **Close** closes an unchanged Draft at once, even while another window's save is
  failing, and removes an empty one without asking. A refused **Send** stores the shown
  version, so Close then asks only if storing it failed. Otherwise the window's alert sheet asks **Do you want to save this message
  as a draft?** with **Save**, **Don’t Save** and **Cancel**. AppKit keeps keyboard
  focus and VoiceOver in the sheet, and Escape chooses **Cancel**. **Don’t Save**
  deletes the Draft, as the sheet says; **Cancel** keeps editing. A sheet whose
  composer goes away closes without an answer.
- **Save** first turns any address still being typed into a recipient; an invalid
  address keeps the composer open. Editing pauses while saving. When storage refuses,
  the composer stays open with **Try Again**, and its edits still ask on the next
  **Close**.
- **Leaving.** Opening another Draft, **New Message**, received mail on compact
  layouts, Command-W, the window's close button and **Quit** ask the same question first;
  they continue once the Draft is saved, deleted, sent or unchanged. A **Send** made
  while the question waits, as from the sheet about files that were not added, closes
  the question and answers it: a sent Draft lets them go on, and a refused Send keeps
  the composer open.
- **Durability.** Only **Save** or **Send** stores edits in the Draft; reopening
  after the app ends shows the stored version. The composer also keeps its unsaved
  edits in a [composer recovery record](#storage-and-isolation), which its closing removes.
  **Expand** stores the shown version before moving it into its own window. A change
  of Product Account closes the composer without storing its edits. An open composer
  keeps its attachment and image bytes while its Draft is deleted in another window, so
  its **Save** stores a usable copy.

On iPhone and iPad editing leaves the stored Draft unchanged and no save status is shown, as in
Mail: the Draft is stored only on **Save Draft** or **Send**. **Close** removes an
empty Draft and closes an unchanged one at once; otherwise **Delete Draft** and
**Save Draft** open over **Close** and grow out of it (a docked Swift reply has no **Close**, so they
open from its title), and a tap outside them keeps editing; VoiceOver
keeps to the question, and offers the area outside it as **Keep Editing**.
**Save Draft** first turns any address still being typed into a recipient; text that
is not a valid address keeps the composer open until it is corrected or removed. It
then closes once the Draft is stored; when that fails the composer stays open with
**Try Again**, and its edits still ask on the next **Close**. An `unwired-mail://`
link opened while the composer is open asks the same question first and opens only
once the composer closes. A Draft deleted or
changed elsewhere while open keeps this composer's version, and **Save Draft** stores
it as a conflicting copy.

On both, the conflict, discard and removal rules below apply to the stored version.
An editor whose content is unchanged creates no conflict copy when another editor
has saved newer content.

Conflicting edits from separate Mac windows or storage writers are preserved as
separate Drafts labelled **DRAFT · CONFLICT**. Independent Drafts survive a
concurrent save. The newer stored version keeps its identity; the stale editor
follows its own conflicting copy, including its Undo and Redo history. Further
edits, Close and Discard affect that editor's version. An edit racing a deletion
survives as a conflicting copy while the deleted identity stays removed. Review a
conflicting copy and discard it explicitly when it is no longer needed.
This also applies to authored edits arriving after an empty Draft was closed;
an empty late edit creates no copy. A completed explicit discard suppresses
later events from the editor that discarded it.

On iPhone and in a compact iPad window the composer is the system page sheet over the Inbox or
reader it was started from, so their system **Back** and edge swipe cannot leave it. Swiping the
sheet down is **Close**: the system holds the sheet up while the composer decides, so an unchanged
Draft closes, an empty one is removed, and changed content asks **Delete Draft** or **Save Draft**
with the sheet still open (#2610, #2645). The sheet is React Native's page sheet, whose size, corners and motion are the system's;
on iPhone the app turns on its system grabber, which the frames draw and that component leaves out.
The body fills the sheet between From and the keyboard, or the bottom of the sheet without one, with
attachments at its bottom; Subject, To, and Cc and Bcc follow below the fold, reached by scrolling
while the header and From stay fixed ([#2119](https://github.com/unwired-dev/product/issues/2119)).
In a reply the space after the quoted text grows instead. **Send** while it waits for a recipient
scrolls to the fields and focuses To, or the field whose text it refuses, with its reason.
Closing a Draft with no recipients, subject,
body content or attachments discards it only if no other window has completed its content. **Discard**
asks before deleting a Draft from this device.
If another window or storage writer edited the same Draft since it was opened, a stale
Discard preserves that writer's completed version in the Drafts list.
Switching to another Draft, starting **New Message**, selecting received mail, or choosing
another destination from the Command Palette asks the same question first, and leaves once the Draft is saved, deleted or
unchanged. **Account** follows the separate
[Settings navigation contract](gmail-inbox.md#settings).
A failed discard keeps the Draft visible and can
be retried. A concurrent save from another storage writer is recovered once;
closing an empty stale composer preserves that writer's completed Draft and
finishes saved. Edits accepted while discard was pending stay available for saving and
reopening. When a pending save moved the editor to a conflict copy, edits accepted
while a failed discard waited save into that same copy without an extra conflict
Draft. An unexpected failure while leaving keeps the composer open and allows
another attempt. Drafts and received mail share the Inbox column's scroll surface.
If saving failed or private storage became locked, the Inbox also says that Draft
changes are not saved and offers **Save Drafts**. Until saving succeeds, unsaved
changes survive in memory. A process termination keeps only the version last
written to the composer recovery record, which a later launch offers; edits still
awaiting a successful write, as while storage is locked, are lost.
Account removal removes the record. On iPhone and iPad only **Save Draft** or **Send** stores edits in the Draft;
reopening after the app ends shows the stored version, and the composer keeps its
unsaved edits in a composer recovery record, as on the Mac. On iPhone, selecting the current Draft again requests its composer without trying to
leave it, so unfinished recipient text remains available to correct.
After an interruption or relaunch the Drafts list shows every saved Draft, and
opening one restores its sending mailbox, recipients, subject and formatted body
without sending it.

## Files and images

[#612](https://github.com/unwired-dev/product/issues/612) adds files and inline
images to Drafts. Each host offers its own system affordances rather than identical
controls:

- **iPhone and iPad:** **Attach File** (the Files picker), **Attach Photo** (the
  Photos picker), **Insert Image** (a photo placed inline at the caret) and
  **Paste Image** (images on the pasteboard, placed inline). The pickers copy the
  chosen files into a protected temporary folder. A copy is removed once its file
  is added or removed, with an abandoned picker result, or at the next launch; a
  file that wasn't added keeps its copy for **Try Again**.
- **Mac:** **Attach Files…** and **Insert Image…** open the system open panel.
  Files dropped anywhere on the composer are attached. Pasting an image into the
  body places it inline at the caret; pasting a file attaches it, and text pastes
  as usual. The app reads only files the person chose or dropped.
- **Received attachments:** a Downloaded Attachment in the reader offers **Attach
  to New Message**. It starts a Draft from the reader's mailbox when that mailbox
  can send, otherwise from that Mail Profile's sender for New Message, and copies the downloaded bytes
  through that mailbox's current generation. The Draft keeps only its copy of the
  bytes: no mailbox, generation, file name or Gmail authorization of the source.

Native Apple code accepts plain file imports only from picker-owned copies, or
on Mac from files outside the app's container that the system permits it to read.
A Downloaded Attachment must use the received-attachment source and its current
Mailbox Connection authorization; naming its plaintext path as a plain file is
refused.

An inline image is part of the formatted body, so typing around it, deleting it,
**Undo** and **Redo** keep its place and reference. The composer lists
**Attachments** and **Inline images** under the body with their name, size and a
**Remove** action; an inline image shows its picture.

An inline image may have a display size: **Small**, **Medium** or **Large**, a
width of 320, 640 or 1024 CSS pixels, or **Original** without one. The width is
stored with the image's place in the body, so formatting, typing, line breaks,
**Undo**, cut and paste and saving keep it, and outgoing HTML gives the image
that `width`, its height following the aspect ratio. Only the shown size
changes: the Draft keeps and sends the original file. A client that predates
the width drops it when it rewrites a synced Draft, as it does alignment and
colors, and the image shows at its original size. The editor page's `resize`
command sets or clears the width of every use of one image as one undoable edit.

On iPhone and iPad, touching and holding an inline image's row opens its menu:
**Small**, **Medium** and **Large** with their widths, **Original** with the
image's own width and height in pixels, such as **4032 × 2688**, a checkmark at
the image's current size, and **Remove Image**. VoiceOver offers the sizes as
actions on the row. The body is plain text and draws no image, so the menu opens
from the row that shows the picture, where the approved
[iOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T/?node-id=1243-2) and
[iPadOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T/?node-id=1243-1553)
frames lift the image from the body. A size applies to every use of the image in
the body as one edit that one **Undo** reverts; choosing the current size changes
nothing. An image only in quoted correspondence offers no sizes.

On the Mac, Control-clicking an inline image's row opens its menu with an
**Image Size** submenu: **Small · 320 px**, **Medium · 640 px**, **Large · 1024 px**
and **Original** with the image's own width, such as **Original · 4032 px**, with a
checkmark at the current size, then **Remove Image**.
VoiceOver offers the same sizes as actions on the row, and a size works as on
iPhone and iPad. The approved
[macOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T/?node-id=1243-3794)
frame opens the menu from the image in the body; the body draws no image, so it
opens from the row. The image's own size is read on the device with the row's
thumbnail, after the image's orientation, so a turned photo reads portrait; until
it is read, or when the image does not state it, **Original** shows no size.
VoiceOver speaks Original's width and height on both. The
size caption and drawing the image in the body with corner handles come in later
[#1735](https://github.com/unwired-dev/product/issues/1735) slices.

An added file is **importing** until its bytes are stored. While it imports, its
row says **Importing…** and offers **Cancel**, and once native code reports how much
of a file it has read, **Importing… 64%** with a progress bar under it, which
VoiceOver reads with the row (Mac [#2992](https://github.com/unwired-dev/product/issues/2992),
iPhone and iPad [#2795](https://github.com/unwired-dev/product/issues/2795)): the registration
module reads a picked, dropped or received file in 1 MiB chunks and sends
`draftImportProgress` (`{ id, fraction }`) at each whole percent; pasted image
bytes report none. A file whose import was cancelled,
interrupted by quitting or relaunch, could not be read or saved, is too large or,
for a received attachment, couldn’t be downloaded stays listed as **Not added**
with the reason. The row names the reason ("Couldn’t be downloaded"), or says
**Wasn’t added** when the reason is unknown, and offers **Try Again** (Mac
[#2991](https://github.com/unwired-dev/product/issues/2991), iPhone and iPad
[#2795](https://github.com/unwired-dev/product/issues/2795)): a failed import keeps
its source on the device while it can be retried, and Try Again
(`retryImport`, listed by `getRetries`) reads the same file, pasted image or
Downloaded Attachment again without a picker. On the Mac, a picked or dropped file is read
again at its original location, so a file replaced there meanwhile is the one Try Again adds;
on iPhone and iPad, Try Again reads the protected copy the picker made. Each received attachment's file stays on the
device while it can be retried; Try Again downloads a forwarded one again, from its
mailbox's current Inbox, when it wasn't downloaded or went missing, and only while the
message lists it alone in its place: another file, or several alike in name, type and
size, is not added. Nor is a received file whose mailbox moved into another Mail Profile,
even while its file was being read. Cancel arriving once an import failed leaves Try Again in place. Every
composer keeps a picked, pasted or received copy (`keep`). A picked or pasted copy is deleted
once the file is added or removed, when its Draft is discarded or sent, when a composer that never
saved it closes, on sign-out and at launch. A received file is not deleted then: the Draft releases
its hold on the Downloaded Attachment, which the reader may still keep. A file too large for Drafts
is not retried. Only complete files can be sent: `unsendableAssets` in
`@private-email/mail-core/drafts` lists everything else, which [Send](outbox.md) refuses.
While a file is still being added, Send stays unavailable; the reason
above the body names the file ("“plan.pdf” is still importing. Wait for it, or remove
it, to send."), and VoiceOver reads it as Send's help. Once only files that
were **Not added** stand in the way, Send stays available and first asks **Send
without 2 attachments?**, naming each file left out and why ("tour.mov is too
large and keys.pkpass wasn’t added.") and how many other files will be sent: on
iPhone and iPad in an alert, for Send and Send Now
([#2466](https://github.com/unwired-dev/product/issues/2466)), and Command-Return in the
Draft editor page ([#3849](https://github.com/unwired-dev/product/issues/3849)), and on the Mac in a
sheet on the composer's window, for Send from the toolbar, the Send menu and the Command
Palette and for Send Now ([#2598](https://github.com/unwired-dev/product/issues/2598)),
in the Draft editor page too ([#3806](https://github.com/unwired-dev/product/issues/3806)).
**Send Without Them** removes those files, as one edit in the current composer and
one edit per file in the Draft editor page, and
sends the rest as the chosen action would; **Keep Editing** leaves the Draft as it
was. When the Draft's files change while the question is open, Send leaves the
Draft open to ask again. `leftOutQuestion` in `@private-email/mail-core/drafts`
words the question for both clients.
When the composer opens, it checks every complete file's bytes against their
recorded digest; the bytes stay in native code, and an inline image returns only
a thumbnail at most 256 pixels on its longest side to show. Verified bytes that
cannot be decoded as an image stay listed without a picture. Bytes that no longer verify show as **Damaged on
this device**; bytes the device lost show as **No longer on this device**. A check
refused while private storage is locked says so and offers **Try Again**; it also
runs again when the app returns to the foreground. **Attach to New Message** is offered only when a sending mailbox is available
and Draft storage is open. If opening Draft storage fails or it is locked, the
reader says so and offers **Try Again**; downloaded files can still be opened or
shared. An unexpected failure to start the new message is reported in the reader
and the next attempt clears that notice. A refused composer exit or a later
navigation choice does not report an attachment failure. Once storage is open,
**Attach to New Message** opens its Draft even when storage refuses the save, so the composer shows the unsaved
state instead of leaving another hidden Draft behind. One file
may be up to 25 MiB, and all Drafts and their files share the **Outgoing Content
Store**'s 100 MB on this device; a file over either limit is refused rather than
evicting anything. One pick, paste or drop adds at most 20 files; the rest of a
larger selection is not added. A picked or pasted file over 25 MiB is listed as too large
without an app-owned staging copy; the system may first create a temporary representation.
A file whose import fails is deleted at once, even
if native code had already stored its bytes.

Editing in the composer while an import finishes neither loses the edit nor
creates a conflicting copy. An import still running when its Draft is closed
completes into the stored Draft. Closing an attachment-only Draft preserves its files.
Deleting an importing inline image and then choosing **Undo** after import finishes
restores its verified bytes. An edit racing **Discard** keeps the conflict copy's
files as well as its body. A picker result arriving after the composer closes or
the Product Account changes is discarded. Repeated **Attach to New Message**
presses start one operation; navigation chosen while its save or the file's download
waits stays selected. The file is downloaded again, when needed, only after the open
composer is left.

## Continuing on another device

A Draft and its files continue on every Trusted Device of the Product Account.
Another device lists the Draft once it synchronizes, after its own Gmail
authorization lets it show the Inbox; the Draft keeps its identifier, sending
mailbox, recipients, subject, formatted body, and any reply or forward details
with their quoted text. Synchronizing gives no device
delivery ownership; [Send](outbox.md) claims a Draft by that same identifier.

- **When:** opening Drafts, two seconds after edits pause, and when the app becomes
  active or moves to the background. Without a Product Sign-In session (an Apple
  device after relaunch) or Private Sync keys, or while offline, Drafts stay as
  they are on this device and the next synchronization catches up. The Swift clients
  also synchronize every five minutes while open and on **Try Again** for a mailbox.
  Mac counts another app becoming active as moving to the background. Drafts on this
  device show at once, and those from other devices join the open list as they arrive.
  A failed first publication also keeps the saved Draft available for retry after
  relaunch. Discard during that publication remains discarded even if its reply
  is lost; a Draft discarded while its first files upload is not published.
- **Conflicts:** a Draft changed on one device only takes that device's version.
  When two devices edit the same Draft before synchronizing, the version that
  reached Private Sync first keeps the Draft's identity, and the other device's
  edit becomes a **DRAFT · CONFLICT** copy on every device; an editor showing that
  edit follows its copy. An edit racing another device's **Discard** survives the
  same way while the discarded Draft stays removed. Review a copy and discard it
  when it is no longer needed. Nothing picks a winner silently.
  Repeated conflicts remain synchronizable. When deeply nested copies with identical
  content cannot be distinguished after another device preserves them, the open editor
  does not automatically follow a copy; select the retained conflict copy from Drafts
  before continuing or discarding it.
- **Files:** a complete file uploads before the Draft that names it. Another device
  downloads it when the composer first checks it, verified against its size and
  SHA-256 digest. Until then, or when part of it is missing or does not open, the
  file shows **Not downloaded from your other devices yet** with **Try Again**, and
  it is checked again when the app becomes active. A file still importing, cancelled
  or failed on the device that added it stays incomplete everywhere and is never
  sent. Downloaded bytes count towards the Outgoing Content Store's 100 MB.
  Complete files are published only after their uploaded chunks can be verified.

Native Apple code owns encryption and key custody; the TypeScript Draft store owns
merging. JavaScript never handles encryption keys. Draft records, deletion
tombstones and verified assets are bound to the Product Account and their
identities and versions. Unreadable or older records are refused, and interrupted
publication is retried without treating complete local files as uploaded.

Uploaded encrypted files remain in Private Sync until Product Account deletion,
even after Discard removes the Draft and its unreferenced local files. This keeps
files recoverable for conflicting edits made on an offline device. Cloud storage
can therefore grow with discarded files; individual cloud-file cleanup is deferred
until it can preserve offline copies and concurrent publication safely.

## Replies and forwards

[#613](https://github.com/unwired-dev/product/issues/613) adds **Reply**,
**Reply All** and **Forward** to the Gmail reader on iPhone, iPad and Mac, and
[#1023](https://github.com/unwired-dev/product/issues/1023) to the
[IMAP reader](imap-mailboxes.md#reading). They
are offered only while the reader's own mailbox can send: a response never starts
from another mailbox. On iPhone and iPad, the controls stay visible but unavailable
while the message's body, headers or Drafts load. On Mac, they appear once those
are ready. If the body or Drafts cannot open, iPhone keeps **More** instead of
**Reply**, so Thread actions remain reachable. Each
opens the new Draft in the existing composer. Nothing is sent; editing, Close,
reopening, **Undo** and **Discard** work as for any Draft.

- **Sender.** The Draft sends from the Mailbox Connection that received the message.
  Choosing another sender in **From** is explicit; the reply then keeps its
  In-Reply-To and References headers but not the receiving mailbox's Gmail thread.
  Choosing the receiving mailbox again joins that thread again.
  The thread stays scoped to the receiving mailbox if another editor chooses a
  sender while the response's first save is pending.
- **Recipients.** **Reply** goes to Reply-To, or else to From. A message this mailbox
  sent is answered to its original To recipients. A different address in the
  same Mail Profile can still receive a plain Reply. **Reply All** adds the original
  To recipients in To and keeps Cc in Cc, which the composer shows. Reply All leaves
  out all known addresses of the sending Mail Profile, unless the message was
  sent to the active sender alone. An excluded address can be added manually. Each address appears
  once, compared without case, and a group keeps its members without its display
  name. Folded headers, comments and quoted group names retain their valid addresses.
  Entries that are not a valid address are left out, so a malformed header
  can leave a field empty for the person to fill.
- **Subject and threading.** A reply's subject starts with `Re:` and a forward's
  with `Fwd:`, unless it already does. A reply records the Gmail thread (IMAP has
  none), the message's Message-ID as In-Reply-To, and up to 20 distinct References
  ending with that Message-ID. Longer chains keep the first ID, which identifies
  the [IMAP Thread](imap-mailboxes.md#synchronization), and the 19 most recent IDs.
  Replies skip malformed message IDs. When References is missing or has no
  valid IDs, a single valid ID in In-Reply-To supplies the earlier identifier.
  Identifiers inside comments are ignored. A forward records only the message it
  forwards.
- **Quoted correspondence.** The Draft keeps the answered message's text apart from
  the authored body as read-only quoted text. **Show Quoted Text** reveals it beneath the body.
  A reply quotes the readable text after an `On … wrote:` line. In the HTML alternative,
  **Reply** and **Reply All** put that line and the quoted text in a `gmail_quote`
  container so the [Thread reader](catch-up.md#thread-view) can collapse them together.
  The sender’s own quotations and signature stay outside. A forward starts with
  a forwarded-message header naming From, Date, Subject, To and Cc. The text comes from
  the plain alternative or the sanitized HTML's readable text. Rich quote formatting,
  links and editing the correspondence are deferred.
- **Forwarded files.** **Forward** opens its Draft at once, as Reply does
  ([#3119](https://github.com/unwired-dev/product/issues/3119)), and attaches every listed
  attachment as a Draft Asset. One already downloaded is added at once; the Draft store
  downloads each other one from the original message before adding it, starting once the Draft
  is saved, since native mailbox requests and Draft saves wait in one queue. The message stays
  read until those downloads settle, also once its reader closed. While a file downloads its row
  shows **Importing…** with **Cancel**, and Send waits for it; a relaunch meanwhile leaves it
  **Not added**, as for any interrupted import. Once Gmail or Microsoft reports how much of the
  file arrived, the row reads **Downloading 1.9 of 3.1 MB**, the bytes received of the listed
  size, with a progress bar under it, which VoiceOver reads with the row
  ([#3181](https://github.com/unwired-dev/product/issues/3181)). Native code reports only the
  bytes received for the request that asked, at most every 100 ms; IMAP downloads report none
  yet. A Downloaded
  Attachment saved before its mailbox's generation changed, as after each Mac
  activation, is downloaded again. A forward also
  copies the message's resolved Inline Images into its quoted text. They import like other
  files and appear under **Inline images**. Their positions and repeated occurrences
  are kept; repeated occurrences use the same copied bytes. An attachment too large to download, or one
  that could not be downloaded, is listed as **Not added** and is never sent; on the Mac its row
  says it is too large for Drafts, or **Couldn’t be downloaded** with **Try Again**.
  Attachments that share a filename are each forwarded with their own bytes and type. A
  forward reopened from storage, for example after relaunch, keeps its attachments,
  Inline Images and **Not added** files. Replies carry no attachments. While the
  attachment list of a message is unknown, for example because its invitation did not
  load, **Forward** creates no Draft and the reader says that the response could not start.

Preparation belongs to the initiating reader, Product Account and navigation.
Closing that reader or switching it to another mailbox, changing accounts, the
receiving mailbox losing its authorization or choosing another destination before the response
Draft is created prevents it. Once a forward's Draft exists its files belong to it: a file whose
download fails, as when the mailbox lost its authorization meanwhile, is **Not added** with
**Try Again**. Queued
presses start only one response.
If another editor completes the new Draft while its first save is pending, that
editor's content is preserved and response preparation stops.

- **Thank and Reply.** [#1676](https://github.com/unwired-dev/product/issues/1676)
  answers an introduction by thanking the person who made it and moving them to
  Bcc. `introductionOf` in `@private-email/mail-core/introductions` decides
  which received messages are introductions, from the subject and headers alone
  ([#3803](https://github.com/unwired-dev/product/issues/3803)). After any leading
  `Re:`, the subject must say **Intro**, **Introduction** or **Introducing**, or
  read like "Mara, meet Lena", where the word before "meet" names a recipient.
  It must name exactly one other person by their whole first name ("Lena" is
  not "Lena-Marie"), compared without case or accents; a person without a display name
  is named by the first word of their address. When that person is a recipient
  and the sender is not named, the sender made the introduction and the named
  person is the one introduced. When the sender is the one named, the sender is
  the one introduced, and each other recipient may have made it; the person
  then chooses who. Nothing is offered for a forward, mailing-list mail, a
  Reply-To that sends the reply elsewhere, mail sent from one of the Mail
  Profile's own addresses or not addressed to one, or when two people share
  the named first name. Introductions said only in the body are missed.
  `thankAndReply` plans the change on the reply Draft: the introducer moves to
  Bcc and the introduced person to To, each once, and every other recipient keeps
  its field and place. The line "Thanks, Ondřej (moving you to Bcc)." becomes
  the body's first paragraph, using the template First Name rule, or "Thanks
  (moving you to Bcc)." without a display name. There is no plan once the Draft
  no longer holds both people. The plan's `apply` makes the change on the Draft
  as it is when the person applies it, keeping anything typed during the
  review, and gives nothing when the moves or line reviewed would differ by then.
  On the Mac ([#3897](https://github.com/unwired-dev/product/issues/3897)), the
  reader's ⋯ menu lists **Thank Ondřej and Reply to Lena** first for an
  introduction with one possible introducer. With several
  ([#4002](https://github.com/unwired-dev/product/issues/4002)) it lists
  **Thank and Reply to Lena**, which first asks **Who made this introduction?**
  in a sheet with one button per possible introducer and **Not Now**; Not Now,
  which Escape also answers, opens a plain Reply All without the review, and
  the sheet closes without opening anything once the reader leaves the message.
  Thank and Reply opens
  the Reply All Draft with **Review these changes** below the quoted message:
  each move, the line it adds, **Keep Recipients** and **Apply Changes**. Only
  the composer that first opens the Draft shows the review, and nothing changes
  until Apply Changes. Apply is one step of the composer's history, so the
  **Recipients changed** toast's **Undo**, or one Command-Z in the body, where
  Apply Changes returns focus, restores the Draft; the toast closes at the next
  change. A change that no longer holds
  only closes the review. The Mac Draft editor page composer shows the same
  review ([#3948](https://github.com/unwired-dev/product/issues/3948); see the
  [evaluation](draft-editor-evaluation.md)). On iPad
  ([#3999](https://github.com/unwired-dev/product/issues/3999)), the reader's ⋯
  menu lists the same item first, in its own section with **Moves Ondřej to
  Bcc** beneath it, and the Reply All Draft opens with the review floating over
  the body above the address fields. Apply Changes is one step of the
  composer's history, and the **Recipients changed** toast's **Undo** restores
  the Draft while it is still the one Apply Changes made. Choosing who made an
  introduction on iPad, the thank-you line setting, iPhone
  ([#4000](https://github.com/unwired-dev/product/issues/4000)) and the iPad
  Draft editor page come in later slices.

`startResponse` in `@private-email/mail-core/responses` performs these steps for
both hosts; `withSender` in `@private-email/mail-core/drafts` changes a Draft's
sender, and `threadOf` gives the Gmail thread a reply joins from its current sender.

## Storage and isolation

Drafts are stored in the [private Inbox storage](private-inbox-storage.md#draft-storage)
as one encrypted document for the signed-in Product Account. Another Product
Account on the device never reads them: signing out, deleting the account or this
device's removal purges them, and a different account starts with none. Storage
needs no Gmail access, so Drafts open offline. Locked storage shows **Drafts are
locked** with **Try Again**. An open composer stops showing its Draft as soon as
another Product Account opens; unlocking storage never brings that version back,
and the composer says **This Draft is not available.** unless the new account has
the Draft. Logs carry no Draft content.

Native Apple code owns [that storage](private-inbox-storage.md#draft-storage):
encryption and its key, the Product Account owner and revision checks, the
**Outgoing Content Store**'s 100 MB limit and the purge. The TypeScript Draft store in `@private-email/mail-core/drafts`
owns ordered saving, rebasing onto a newer revision and conflicting copies; it
never handles key material.

A Draft's files and inline images are stored as separate [Draft Assets](private-inbox-storage.md#draft-storage).
The Draft document records each one's name, type, state, and once complete its
size and SHA-256 digest; the bytes never enter the document. Bytes are stored
before any Draft names them as complete, and a Draft that no longer uses an asset
gives it up only after the document without it is stored. While the app runs, an
asset that a still-listed Draft has used stays stored so **Undo** can restore it;
discarding the Draft removes it, and after a relaunch the first save removes any
asset no Draft uses. If removing unused bytes fails after the document is stored,
the save still succeeds and a later save retries that cleanup.

**Composer recovery records** ([ADR 0077](adr/0077-remove-friction-that-privacy-does-not-require.md),
decision 2) keep an open composer's unsaved Draft on this device apart from the
Drafts: `journal` writes one, `forget` removes it, also while storage is locked,
and `recovered` lists the records the account's previous run left, as the store
read them as the account's storage opened and listed the Drafts
([#2334](https://github.com/unwired-dev/product/issues/2334)); a Product Account
change discards that read. A read that storage refused, as while locked, resolves
`undefined` instead of an empty list, and the next `recovered` reads again. While
its Draft is listed, a record the previous run left stays through `forget` until
`take` marks its offer answered. A record holds the unsaved
version and the stored version its edits started from, which a composer leaves out
while its save is pending or failed, as storage may still hold the version before
it ([#2332](https://github.com/unwired-dev/product/issues/2332)). A record that storage
refuses, as while locked, stays in memory and is written with the next
record. When an editor moves to a conflicting copy that storage holds neither
as a Draft nor as its own record, `forget` keeps the original Draft's record,
which may hold the copy's edits, until a later `journal` or `forget` finds
storage holding either ([#2333](https://github.com/unwired-dev/product/issues/2333)). Writing a record never changes what **Drafts** lists or synchronizes, and
a save keeps the files and images a record names. Records count toward the
Outgoing Content Store's 100 MB, so a record refused for space also waits in
memory, and a nearly full store refuses a save or attachment sooner while records
are kept ([#2054](https://github.com/unwired-dev/product/issues/2054)). `journal` writes nothing for a
Draft this account's session never listed, so an editor opened before a Product
Account change cannot write under the new account.

The composers on iPhone, iPad and Mac share one recovery journal per open composer
(`@private-email/mail-core/recovery-journal`,
[#2492](https://github.com/unwired-dev/product/issues/2492)); each client reports its
own edits, foreground returns and closes to it. They journal their unsaved version two seconds
after an edit, so continuous typing is recorded every two seconds, and again when
the app returns to the foreground, which writes a record that locked storage
refused. A version undone back to the stored one removes its record; a removal
that storage refuses is tried again with the next write, as when the app returns
to the foreground, and never takes a record written after it
([#2381](https://github.com/unwired-dev/product/issues/2381)). Closing the
composer removes it: **Save Draft**, **Save**, **Send**, **Delete Draft**,
**Don’t Save**, **Discard**, and a **Close** that removes an empty Draft or leaves
an unchanged one; on the Mac, Quit after **Save** or **Don’t Save** waits for that removal attempt. A composer that goes
without closing, as when its window is torn down, cancels its pending write and
leaves other windows' writes alone. While another composer has the same Draft open, the record stays
until that composer closes too. A record the previous run left and the person has
not answered yet stays through a close that keeps its Draft listed. Both composers
write the same record, so it holds the version journaled last. A version the
store declines, as one that chooses a sending mailbox which has since moved into a
different Mail Profile than the stored Draft’s mailbox, is not stored: the composer
asks `declines` before `update`, so Save, Save Draft and a refused Send keep it
open with **This Draft could not be saved, so it stays open.** and the record stays
([#2373](https://github.com/unwired-dev/product/issues/2373)).

On the Mac, once the Drafts open after a relaunch, an Inbox window asks **Recover
unsaved message?** for each record the previous run left whose Draft and recovered
sender belong to the window's Mail Profile, one alert at a time across windows,
saying only **Your unsaved changes were kept on this device.**
([#2329](https://github.com/unwired-dev/product/issues/2329)). A window with
nothing to offer looks again when a mailbox joins, leaves or moves between Mail
Profiles, which can make a record its own; other mailbox updates leave an open alert as it is
([#2373](https://github.com/unwired-dev/product/issues/2373)). **Restore**, the
default that Return and Escape choose, opens the composer on the recovered version,
so **Close** asks to save it and **Save** stores it, or keeps it as a conflicting
copy when the Draft changed since the version the edits started from, as when
another composer saved it before the app ended. A record without that version,
as one written before #2332, saves against the Draft as listed when the alert
appeared; either way the record goes
once the composer holds no unsaved version. **Discard** removes the record, unless
another composer has the Draft open, and leaves the stored Draft as it was. The next
record waits until the restored composer closes. Records this run writes are never
offered: `recovered()` leaves out every Draft the store journaled, forgot or took
this run, whatever order storage takes those calls in. While storage is locked the
alerts wait for it to open, and a read that storage refused is read again once the
app is active again. A record whose Draft is no longer listed, that changed since it
was read, whose alert closed without an answer, or whose removal failed, stays for
the next launch. The Mac
TypeScript client (`useRecoveryOffer` in `apps/macos/src/composer.tsx`) chooses each
record and rechecks it before acting; AppKit presents the alert as a sheet on the
Inbox window through `UnwiredAlert`. The
[Mac composer recovery journey](native-journeys.md#mac-composer-recovery-journey)
force-quits a New Message and checks Restore and Discard after the relaunch.

iPhone and iPad offer the same records the same way in a system alert, with
**Restore** as its preferred action and **Discard** as its destructive one,
while the mail shell shows no composer
([#2379](https://github.com/unwired-dev/product/issues/2379)). Only records
whose Draft and recovered sender belong to the shown Mail Profile are offered,
so switching Profile offers that Profile's records. Restore opens the composer
over the Inbox, and the next record waits until it closes. An answer given after
the shell moved on, as when a notification opened a composer meanwhile, changes
nothing, and the record is asked about again once no composer is open. No alert
appears while a new Draft is being created, as when **New Message** waits for
storage, or when one was created while the records were read, before its
composer opens: the record is offered once that composer closes, and one whose
creation opens no composer waits for the next offer, at the latest the next
launch ([#2381](https://github.com/unwired-dev/product/issues/2381)). The
TypeScript client (`useRecoveryOffer` in `apps/mobile/src/composer.tsx`) chooses
each record and rechecks it before acting; UIKit presents the alert through React
Native's `Alert`.

A Draft's **Send Reminder** is stored on this device
([#2074](https://github.com/unwired-dev/product/issues/2074), a first slice of
[#658](https://github.com/unwired-dev/product/issues/658)) in
`@private-email/mail-core/send-reminders`. It names the Draft, the Mail Profile
that owns it, the instant it is due in milliseconds since the epoch and the time
zone it was set in, and nothing of the Draft's content; it never authorizes
delivery. `remind` sets a Draft's one reminder, replacing the one it has, `cancel`
removes it, and `reminders` lists only one Profile's. An instant that is not a
whole number of milliseconds or a time zone the platform does not know is never
stored, and another Profile's reminder for the same Draft is never replaced or
removed. Setting and cancelling need no network or Product Sign-In; like Mail
Templates, a write storage refuses, also when the reminders would not fit in the
Outgoing Content Store they share with the Drafts, changes nothing and resolves
`false`, and a listing storage cannot read resolves `undefined`.

Reminders synchronize between the Product Account's Trusted Devices
([#2830](https://github.com/unwired-dev/product/issues/2830)) as one sealed
Private Sync record per Profile and Draft that holds the reminder and none of the Draft's content
(see [Private Product Sync](private-product-sync.md)). Setting, changing or removing a
reminder offline applies at once and is published by compare-and-set at the next
`synchronize`, which the Mac and iPhone/iPad mailbox screens run when they open and
when the app becomes active or goes to the background. Another device then shows the
reminder with the same instant and time zone. A removal wins over a change made
concurrently on another device, so a stale write never restores a removed reminder;
of two concurrent changes the one written first wins, and both devices end with it.
Sending or discarding a Draft whose reminder has not reached this device yet publishes
a removal of it, so the reminder is removed whenever it arrives. Each Profile's reminder for a Draft is its own record, so another
Profile's reminder is never replaced or removed.

On the Mac ([#2123](https://github.com/unwired-dev/product/issues/2123)) a right
click on Send opens the Send menu, whose **Remind Me to Send…** opens the
reminder menu from Send with the times every platform offers
([#3001](https://github.com/unwired-dev/product/issues/3001)), in the device's time
zone (`reminderTimes`): **This Evening** at 18:00 while that is still ahead,
**Tomorrow Morning** at 8:00, **This Weekend** on Saturday at 9:00 from Sunday to
Thursday, and **Next Week** on the first Monday after tomorrow at 8:00. Choosing
one saves the Draft as Save does, keeps the composer open and stores the
reminder for the Draft's Mail Profile; a failed save or write is reported and
stores nothing. The composer shows a stored reminder in a banner ("Reminder for
tomorrow, 08:00 (Prague)") with **Change** and **Remove Reminder**. Its note
says a device will remind and nothing is sent; once the reminder's time has
passed it reads "This reminder is due. Nothing has been sent."
([#3935](https://github.com/unwired-dev/product/issues/3935)). Sending,
discarding or closing an empty Draft from the composer removes the reminder of
the Draft it sent or removed, whichever window set it; a conflicting copy sent
from a stale window leaves the original's reminder alone, and so does a stale
window's Discard or empty Close that keeps newer content another window saved
under the same Draft. A reminder stays with its Draft: a conflicting copy the
editor moves to shows none of the original's, and an edit kept as a copy while
Send or Discard removes the original leaves the original's reminder removed.

The Mac reminder menu, from Send or from **Change**, ends its times with **Choose
Date and Time…** ([#2980](https://github.com/unwired-dev/product/issues/2980)).
It opens a popover below the same anchor, as the approved
[#2831](https://github.com/unwired-dev/product/issues/2831) frames draw it, or
above Send in the Inbox window's composer, whose Send sits at the window's bottom:
**Remind Me to Send**, AppKit's calendar, **Time** with AppKit's time field and
stepper, the zone line ("Times in Central European Standard Time (Prague)"), then
**Cancel** and **Set Reminder**. It starts at the stored reminder, otherwise
tomorrow at Tomorrow Morning's 8:00, in the Mac's current time zone; a time a
daylight-saving change skips moves forward by the skipped hour. The calendar dims
days before today. A time that has passed shows "That time has passed. Choose a
later time.", which VoiceOver announces and reads as the time field's hint, and
dims **Set Reminder**, which checks the time again when pressed. **Set Reminder**,
or Return while it is available, stores the instant and the Mac's time zone as
the reminder times do and closes the popover; **Cancel**, Escape or a click
outside keeps the earlier reminder. The `testSendReminderChooseDateAndTime`
journey covers it on the Mac host.

On iPhone and iPad ([#2136](https://github.com/unwired-dev/product/issues/2136))
a long press on Send opens its menu, whose **Remind Me to Send…** ("Keep it as a
draft and remind me") offers the same times as the Mac and ends with **Choose
Date and Time…** ([#2979](https://github.com/unwired-dev/product/issues/2979)). It shows the
system's calendar and time in the same sheet or popover, with Back to the times,
starting at the Draft's reminder or else at Tomorrow Morning. Days before today
can't be chosen; a time that has passed reads "That time has passed. Choose a
later time." and leaves **Set Reminder** dimmed, which checks the time again when
pressed, or on Return, and stores the instant with the device's time zone. They appear
as a sheet on iPhone, where a row sets the reminder, and as a popover from Send
on iPad, where Tomorrow Morning starts selected and **Set Reminder** sets the
selected choice. Their last line names the zone in full and its city, such as
"Times in Central European Standard Time (Prague)". A tap on Send
still sends. Choosing a time, the banner, **Change**, **Remove Reminder** and the
removal on Send, Discard or an empty Close behave as on the Mac, in the iPhone
composer, the iPad card and the docked reply.
The `registration-apple` native journey
([#2144](https://github.com/unwired-dev/product/issues/2144)) opens the Send menu,
sets Tomorrow Morning and checks the banner on iPhone and iPad; its results are in
the [platform qualification](qualification/expo-react-native-client.md).

The iPhone and iPad Send menu also offers **Send Now** ("No Undo",
[#2457](https://github.com/unwired-dev/product/issues/2457)), above Remind Me to
Send…. It sends as Send does, through the same Outbox checks and refusals, but
admits the message with no Undo Send Window, so it is ready for delivery at once,
under the usual Outbox claim and retry rules, and offers no Undo. It asks for no confirmation, and plain Send keeps its window.
While Send can't send, Send Now is dimmed; while a file is still being added it
also names that file ("Waiting for terms.pdf to finish"). On the Mac
([#2594](https://github.com/unwired-dev/product/issues/2594)), Send's menu (a
right click on Send) offers Send Now after Send, subtitled "No Undo", and behaves
the same; while a file is still being added its dimmed row reads
"Send Now — waiting for terms.pdf".

Removing a reminder on Send, Discard or an empty Close reaches the other devices
when they synchronize. A composer already open shows a reminder another device set,
changed or removed as soon as this device synchronizes
([#2897](https://github.com/unwired-dev/product/issues/2897)). A reminder whose
removal storage refused after Send or Discard, or that the app stopped before
removing, is removed by the device that sent or discarded its Draft, and then on the
others when they synchronize ([#2899](https://github.com/unwired-dev/product/issues/2899)).

A due reminder posts a notification on the device that set its current value
([#2990](https://github.com/unwired-dev/product/issues/2990)), scheduled for its
due instant: storage records which reminders this device set (`notifies`), and a
device that takes a reminder from another device's Private Sync record schedules
none, so once the devices synchronize one Trusted Device notifies per revision. Of
two concurrent changes only the device whose write wins keeps its notification.
Reminders stored before this notify nowhere. Changing or removing a reminder, or
sending or discarding its Draft, replaces or withdraws the pending or delivered
notification at once on that device, and at its next synchronization for a change
made elsewhere; a device that stays offline can still post a reminder another
device changed or removed meanwhile. Its content and the device's Show Sender and
Subject level are described in
[New Mail Notifications](new-mail-notifications.md#send-reminder-notifications).
A tap opens the Draft in its Mail Profile and changes nothing
([#3036](https://github.com/unwired-dev/product/issues/3036)); New Mail
Notifications describes how.

## Verification

```sh
mise exec -- bun run --cwd packages/mail-core test
mise exec -- bun run --cwd apps/mobile test
mise exec -- bun run --cwd apps/macos test
mise exec -- zsh native/private-inbox/integration/test.zsh ios
```

The shared tests cover block and mark editing, Markdown markers and their Undo
step, word-at-a-time history, recipient parsing, invalid and duplicate addresses,
ordered autosave while a save is in flight, failure and retry, locked storage,
relaunch, a removed or unauthorized sending mailbox, and Product Account isolation,
including an edit started before an account change. They use
`@private-email/mail-core/testing/drafts`, which follows the native owner and
revision rules without encryption.

In local measurements, a keystroke in one long paragraph costs about the same as
in the same body split into paragraphs. A shared regression types, formats and
reads marks beside a 1,000,000-character run and checks that the untouched run is
reused rather than rebuilt from per-character objects. In local Node 24 measurements on an Apple-silicon Mac mini, typing
into the middle of that paragraph took about 0.25 ms per edit (previously about 100 ms, peaking above
300 ms), formatting and reading the selection's marks under 0.1 ms, and a
10,000,000-character paragraph about 3.4 ms, the same as split text. Undo history
still keeps each version of a changed block: three composers each holding 100
history entries of a 1,000,000-character paragraph retained about 290 MiB of
JavaScript heap above the starting heap after garbage collection (sampled peak
growth about 310 MiB, previously over 1.5 GiB). Peak samples were taken after each
edit, so they can miss transient allocations during an edit. These are Node
measurements, not Hermes or native evidence. Deferred before release: typing,
formatting, selection and Undo/Redo with long paragraphs in release Hermes builds
on iPhone, iPad and the Mac host, including several open composers, with device,
fixture and largest supported body recorded.
Also measure peak and retained memory across 100 independent history entries of
a changed long block with several composers and large admitted documents.

The mobile and Mac component journeys create a Draft, enter recipients, format and
undo, store it on **Save Draft** (iPhone and iPad) or **Save** (Mac), finish
or refuse unfinished recipient text on Close or Save Draft, reopen the
Draft after a remount, keep a Draft open while saving fails,
and choose another sender after its mailbox is removed; the Mac journey also uses
the keyboard shortcuts. The Mac journeys check the Close sheet's buttons, **Cancel**,
**Don’t Save** deleting a stored Draft, an unchanged or empty Draft closing without
asking, the sheet withdrawn when its composer unmounts, and window close reaching
the question. These are rendered component tests, not native E2E.
Feedback regressions also reject a New Message identifier after account
invalidation and recover failed or locked saves from the Inbox without a mounted
composer, then reopen the content through a fresh Draft store. The mobile journey
checks that selecting the current Draft dispatches its reveal action even with
invalid recipient text and a failed save; this does not prove native column
visibility.
Shared regressions preserve late authored edits and concurrent storage edits
after abandoning an empty New Message. Both host journeys keep a later destination
selected through locked creation and cleanup, then use **Save Drafts** and reopen
the store to verify that the abandoned blank Draft was not saved.
A shared regression rejects Draft creation through a subscriber that throws once
and one that keeps throwing, then reopens storage after the next save to verify
that no blank Draft was kept, including one already stored before every later
notification throws. It also preserves content added before a subscriber
rejects the first save, and checks that cleanup failures log no private content.

The hosted iOS 27 storage suite checks the Draft document with the real
filesystem, CryptoKit and Simulator Keychain: ciphertext without its plaintext,
reopening from another store instance, refusal for another account or a stale
revision, the 100 MB limit, preserved damaged ciphertext and removal by an account
purge, and refusal to replace a missing encryption key while a mailbox remains.
Shared regressions cover conflicting window edits, concurrent storage writers,
failed deletion, and edits within repeated text with different formatting. Component
journeys also cover Undo between subject and body, blocked switching and discard
failure recovery. Combined search/composer journeys cover hidden Draft rows,
search empty state and saved-body labels, refusal to select a result with invalid
recipients or unsaved edits, and durable recovery before switching to received mail.
Conflict journeys follow the selected copy through Undo, Redo, continued typing
before a render, and Discard. Cross-field callbacks and recipient completion
before a render preserve the latest authored fields through Close and relaunch.
Storage regressions cover copy-identifier collisions
between writers and rebinding after failed saving and Retry.
They also cover Discard queued behind an autosave that moves its editor to a
conflict copy, including failed deletion after a late edit, with exactly the other
writer's version and the edited copy retained after reopening storage. Component regressions exercise repeated Undo and Redo before a
render, including durable Close and reopen.
They also cover clean stale discard, empty-only recovery's final saving status,
deletion-target rebinding during recovery, and bounded retry failures. Batched
host events verify caret movement, typing-mark changes and Undo immediately
followed by text editing; these remain component integration evidence.
Host regressions also cover repeated New Message presses during a held save and
visible and accessible recipient roles in Bcc-only and mixed-role Draft rows,
including a visible From address alongside a non-empty body preview.
The shared preview regression preserves empty-block spacing and whitespace,
avoids splitting an emoji at the excerpt boundary, and verifies that later body
spans are not read after the bounded excerpt is complete.
Metadata regressions stop reading recipients once the row prefix is complete,
preserve short recipient-role summaries, and check both hosts' bounded row names,
From control labels and composer titles while full authored values remain saved.
The emptiness check stops at the first non-whitespace body span without joining
the body; whitespace-only content keeps the same Close behavior.
They also cover later destinations and selecting the new Draft's row while
creation is pending, preserving content added to an abandoned Draft, and a
successful Discard queued behind autosave with a late native text callback.
Mobile deletion regressions use the post-edit caret to preserve the remaining
character's marks with or without a key event; they do not qualify native keyboard,
dictation, autocorrection or IME behavior.

Asset coverage (#612): shared store tests insert, delete, round-trip and Undo an
inline image; store verified bytes through relaunch, Undo and Draft deletion;
keep cancelled, failed and interrupted imports unsendable while their stray bytes
are removed; refuse files over the limits; read damaged or missing bytes as
unavailable; copy a received attachment without its mailbox, for its Product
Account only; and keep a Draft's sender choices, sender changes and received
attachments within its Mail Profile, using a test-only second Profile. Both hosts' component journeys attach files and an inline image
through the pickers, cancel an import, edit while an import completes without a
conflict copy, show an interrupted import and the stored files after relaunch,
show damaged image bytes, remove and restore an inline image with **Undo**, and
attach a Downloaded Attachment from the reader. The Mac journey also pastes an
image and drops a file. These use the synthetic Draft storage and remain component
evidence. The hosted iOS 27 storage suite seals assets to their Product Account
and identifier, verifies their digest, rejects moved ciphertext and other
accounts, keeps an uncommitted import through a save that does not name it,
removes unused assets after a stored document, imports pasted data and a current
Downloaded Attachment, refuses an oversized file before reading it, and purges
assets with the account. Review regressions also cover attachment-only Close and
relaunch, deleting an importing image before settlement and restoring it with
**Undo**, a concurrent Discard that preserves a conflict copy's asset bytes, picker
results arriving after Close or account replacement, and navigation during a
received-attachment save. Native checks remove owned picker copies on rejected
imports and preserve similarly named directories containing user files.

Response coverage (#613): shared integration tests open a message through the real
Gmail Inbox and synthetic Gmail, then start responses with the real Draft store and
composer navigation. They check the receiving identity among two mailboxes, Reply
and Reply All recipients with duplicates, groups, the sender's own address and another
Mail Profile's address, threading
headers, quoted text apart from the body, and a save and reopen. They also check a
sender change, messages this mailbox sent, malformed headers, and forwarded text,
inline images and attachments read back byte for byte. Failed oversized and damaged
attachments, attachments sharing a filename, refusal for a mailbox awaiting
authorization or an unrelated sending mailbox, and reader closure, account
replacement, authorization loss, a mailbox switch or navigation during preparation are covered too, including a sender change by another editor during the first save.
Header regressions cover comments, quoted groups, reply ancestry
and oversized values; inline-image regressions preserve positions and repetitions.
Both hosts' component journeys ignore queued response presses and callbacks from
an old reader. They also open **Reply All** from the reader, show
and hide the quoted text, edit, **Undo** and **Redo**, and close without sending.
Private Sync regressions also continue replies and forwards on a second synthetic
device and through relaunch, retain threading and quoted correspondence, preserve
response-only and quoted-only divergent edits as copies, and automatically publish
quoted images after a held import finishes. Verified image bytes survive later
saves and relaunch. These checks use synthetic storage and backend boundaries.
Deferred before release: native reader-to-composer journeys on each platform, Mock
Mail Session native scenarios with response headers, real Gmail header decoding,
and VoiceOver qualification of the response controls and quoted-text disclosure.

Run `mise exec -- zsh native/private-inbox/integration/picker.zsh` on Mac for
the picker MIME regression. It compiles the actual bridge helpers alongside
the native owners and uses real files and ImageIO to verify extensionless PNGs,
declared-type precedence, renamed/moved copies, unknown files and URI-less
oversized results. It does not open a panel or qualify sandbox grants, iOS file
protection, encrypted import or the visible composer. Selected extensionless
images keep their image type even when filesystem metadata leaves it unknown;
the system panel's image-filter admission still requires native interaction
qualification.

Synchronization coverage (#614): shared two-device journeys in
`packages/mail-core/test/draft-sync.test.ts`,
`packages/mail-core/test/draft-sync-publication.test.ts` and
`packages/mail-core/test/draft-sync-continuation.test.ts` use `createSyntheticProductSync`
from `@private-email/mail-core/testing/drafts`, which follows Convex's
compare-and-set records and native code's account and identifier binding without
encryption. They continue a Draft with its files on a second device, keep an
importing file and a file with a missing chunk incomplete, preserve concurrent
edits as a conflict copy that the editor follows, keep an edit racing a deletion,
check both publication orders of that race, keep the exact edit and its editor's
target through continued editing, Discard and relaunch, and refuse to bind an
editor to a different authored conflict copy, including one edited locally
before an interrupted deletion finishes publishing. They also resume synchronization
after a subscriber defect rejects a pass, keep repeated copies within the identifier
bound, continue the editor after a deeply nested copy is shortened, retain
ambiguous identical copies for explicit selection and Discard,
reclaim downloaded local bytes when their Draft is removed, including downloads
that finish after Discard, preserve a late download still referenced after
re-entering the same account, recover an offline
conflict whose assets were never downloaded, retry interrupted
uploads before publishing complete references, retain deletion versions through
relaunch and reject replayed live records, resume after a lost reply and
relaunches without extra copies, refuse moved, replayed and foreign records, and
synchronize after edits pause or a successful **Save Drafts** retry. Shared registration/Draft journeys also close
account-owned Draft state when a lazy file download discovers device revocation
or Product Account deletion. The hosted iOS 27 storage suite adds
`DraftSyncTests`: real CryptoKit sealing with the synthetic Convex boundary, a
Draft record without its plaintext under an opaque identifier, a stale
compare-and-set, a moved record reported unreadable, another account's keys
reading nothing, a three-chunk file that downloads exactly and refuses swapped or
missing chunks, storing downloaded bytes for the signed-in account only and
reclaiming them in the same process after the stored Draft stops naming them, and
sealed deletion tombstones and revocation preflight purging local keys and data.

Shared regressions also cover a synchronized Draft discarded during a new file's
upload, and Discard or continued editing during a later record write whose reply
is lost or whose local confirmation cannot be saved. Relaunch keeps the intended
local outcome without extra copies, preserves a different device's competing edit,
and retains the confirmed replay floor while a write is unconfirmed. A failed
local intent save prevents publication and remains retryable. These scenarios use
the synthetic storage and Private Sync boundaries.
Separate stores sharing local storage also cover two held updates with a lost
reply, Discard, continued editing, a revert to confirmed content, a tombstone
winning the race, recovery after a pre-commit failure, and an earlier reply
arriving after another store confirmed a newer version.

Host component journeys in `apps/mobile/test/draft-sync.test.tsx` and
`apps/macos/test/draft-sync.test.tsx` exercise foreground and background AppState
events against real Draft stores with synthetic storage and Private Sync. They
verify that an unexpected subscriber failure is logged without its private
message, consumed by the automatic pass, and followed by successful synchronization.
The Mac journey also checks that multiple windows share one Draft pass per app
transition, closing one keeps refreshing the surviving window, and closing and
reopening the final window removes and reinstalls its lifecycle subscriptions.
These component tests do not qualify native lifecycle or live backend behavior.

Deferred before release: native iPhone, iPad and Mac journeys that compose, relaunch
and reopen a Draft; the system Photos and Files pickers, the Mac open panel,
pasteboard images, Mac drag and drop and Mac sandbox file grants with real files;
how the body shows an inline image's place in its text on each platform; VoiceOver, hardware-keyboard and Dynamic Type qualification of
the composer (including Draft row role labels and middle-dot separators at
different VoiceOver punctuation settings); and physical-device lock behavior.
Synchronization still needs packaged two-device journeys on iPhone, iPad and Mac
and protected real Convex qualification: two signed Trusted Devices continuing a
Draft with files, conflicting edits, a deletion race, an Apple relaunch without a
session, and the Convex dashboard showing only opaque `draft.` and `draft-asset.`
records. The packaged Mock Mail Sessions' synthetic backend supports the records
but no journey drives a second device yet.

The iPhone native journey fails a Draft's save, then shows the composer keeping its
edits open through the reader's hidden **Back** and a slow and a fast edge swipe,
until **Try Again** saves and closes it.

Mac window close, Command-W and **Quit** ask each open composer to finish before
closing its window. Unfinished recipients and pending, failed or locked saves
keep the window open; a refusal also cancels Quit. After a successful save, explicit
discard or a Send admitted meanwhile, Quit continues through the remaining guarded windows. Closing
the last window keeps the application running; Quit stops it. Forced account or
device invalidation still removes private editor state.

Native release qualification remains required for iPhone Back with unfinished
recipients and locked saves, and on Mac for failed/locked saves, multiple guarded
windows, last-window close and Quit with no windows, alongside successful retry.
[#778](https://github.com/unwired-dev/product/issues/778) tracks that remaining
native exit qualification. Component tests do not satisfy those native checks.
