# Command Palette

Setup, coding rules, validation and observable requirements remain in this file.

[#891](https://github.com/unwired-dev/product/issues/891) adds the confirmed
**Command Palette** to the maintained Mac, iPhone and iPad clients: a place to
find and run actions, including navigation to app destinations, without leaving
the current screen. Email content search stays in the Inbox search field; mail
results never appear in the palette. The vocabulary lives in the
[organization glossary](domain/organization.md).

## Commands

- **Contextual commands** act on the open message, the one the reader shows.
  The reader offers the same handlers its buttons use: Reply, Reply All and
  Forward where a response can start; Mark as Read or Unread, Star, Archive,
  Delete and Move to Spam as the provider allows; and **Move to…**, which
  lists the connection's folders or labels and, where both providers support
  it, the folders of the Profile's other Mailbox Connections
  ([#4352](https://github.com/unwired-dev/product/issues/4352)). **Pin** or **Unpin**
  pins the open message's Thread, as the reader's toolbar or menu does
  ([#2280](https://github.com/unwired-dev/product/issues/2280),
  [#2343](https://github.com/unwired-dev/product/issues/2343)); it is product
  state, offered whatever the provider allows. On the Mac, **Zoom In**, **Zoom
  Out** and **Actual Size** zoom the open message alone while the reader shows
  formatted mail, as View's items do
  ([#2808](https://github.com/unwired-dev/product/issues/2808)). In the Mac
  [Light](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=111-27859)
  and [Dark](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=112-29563)
  palettes, those three commands follow Pin or Unpin (⇧L) and show ⌘+, ⌘− and
  ⌘0 in that order ([#3754](https://github.com/unwired-dev/product/issues/3754)). The preview
  Inbox's reader offers its Mark as Read or Unread. The palette never chooses a
  message on its own.
- **Draft commands** act on the open Draft, under a Draft section named for its
  subject. On the Mac, the composer, the Draft editor page's included
  ([#3413](https://github.com/unwired-dev/product/issues/3413)), offers the
  handlers its controls use: Send,
  Attach File…, Add Cc and Bcc until Cc and Bcc are shown, and Discard Draft,
  which asks first as the toolbar's Discard does. Each is listed while its control
  can act, and none while Save or Send is pending. A New Message window lists only
  its Draft commands, with no Selected Message section; an Inbox window lists them
  above the open message's commands. Command-Return runs Send
  ([#3440](https://github.com/unwired-dev/product/issues/3440)).
- **App commands:** New Message (while a mailbox can send; on iPhone and iPad,
  search must also be closed, unless iPhone's reader covers it with its own New
  Message) and Search Mail,
  which opens search and focuses the
  Inbox search field. On iPhone and iPad, where a reader or
  composer can cover the Inbox, Search Mail first leaves the open reader or
  composer through the same checks as closing them. Search Mail and Go To Inbox
  also bring the message list forward where Mailboxes covers it. On the Mac,
  Search Mail reveals the Inbox window's floating search bar while keeping its
  overlay Draft open. Expand moves that Draft into a separate New Message
  window, which has no Inbox search field or Collapse action. While iPhone's
  reader covers the Inbox with its own New Message, the palette's New Message
  starts from that button's sender; elsewhere, such as over an unavailable
  message, it starts from the mailbox the Inbox shows, or the Profile's Default
  Sending Identity
  ([#3840](https://github.com/unwired-dev/product/issues/3840)).
- **Go To:** Inbox, which leaves the reader or composer through the same
  checks as closing them; Pins and each Unified Mailbox, as their Favorites
  rows show them, even while Favorites hides them
  ([#3705](https://github.com/unwired-dev/product/issues/3705)); and Account,
  which opens Settings while a Product Account is signed in. The palette stays available in Settings and on the
  account page, where Inbox returns to the connected Inbox; in the Mac's
  Settings window it brings an Inbox window forward.
- Reply, Forward, Archive and Move to… stay listed and disabled with a reason
  (Select a Thread, or Not available for this message) when nothing can
  run them. While the reader is already starting a reply or forward, Reply,
  Reply All and Forward stay listed and disabled with Already opening a
  draft, as its buttons are. On the Mac, Zoom In, Zoom Out and Actual Size stay listed
  and disabled the same way at 300%, 50% and 100%, while formatted mail is open. The provider's star is offered only here, as **Star** and
  **Remove Star**: no toolbar, menu, row action or row marker shows it
  ([#2084](https://github.com/unwired-dev/product/issues/2084)). The palette lists only
  supported commands: **Snooze…** and, for a snoozed Thread, **Unsnooze** are in the
  Swift clients ([#851](https://github.com/unwired-dev/product/issues/851));
  thread-wide and bulk actions arrive with their owning work, such as
  [keyboard and bulk actions #849](https://github.com/unwired-dev/product/issues/849).
- The [Thread view](catch-up.md#thread-view) opens the palette from its fixed
  subject header, but offers no message actions of its own, so its contextual
  commands stay disabled with Not available for this message. Catch Up's
  Thread actions ([#807](https://github.com/unwired-dev/product/issues/807))
  register them when they define whole-Thread targets.

## Finding and running

- With an empty query, Draft and contextual commands appear first, then App, then Go To,
  each in a fixed order. Typing narrows them: every typed word must start a word
  of the command's name or one of its common synonyms, fuzzily (`arch` finds
  Archive, `mv` finds Move to…, `folder` finds Move to…). Accents are ignored.
  Nothing is personalized by usage. In the Swift Mac client, an Inbox window with an
  open Draft lists only Archive, Mark as Read or Unread and All Inboxes below the Draft
  commands until something is typed, as the
  [frame](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=111-28586) shows;
  typing searches every command. Attach File… shows ⇧⌘A there.
- The targets are fixed when the palette opens. Before a command runs, the
  palette checks that the same message still offers it; one whose message left
  the reader meanwhile shows No longer available instead of acting on another.
- Move to… opens its folder or label picker inside the palette; typing narrows
  it, Back or Escape returns to the command list, and nothing moves
  until a destination is chosen. On the Mac, V opens the palette straight at
  this picker for the open message, only while the reader offers Move to…
  ([#3446](https://github.com/unwired-dev/product/issues/3446)). On iPad a
  hardware keyboard's V does the same, with the reader beside the list or
  shown alone, where the palette opens as Command-K opens it
  ([#3824](https://github.com/unwired-dev/product/issues/3824)). In the Swift
  iPad client, V leaves typing to the focused text field, composer or palette.
  It opens no picker when no destination is available
  ([#4457](https://github.com/unwired-dev/product/issues/4457)).
- A move into another connection copies the message's original bytes there and
  then moves the source to its Trash, as the
  [provider ADR](adr/providers.md#amendment--2026-12-18-move-to-another-providers-mailbox-connection)
  describes. Its Undo returns the source and moves only that copy to the
  destination's Trash. The engine offers it from Gmail, Microsoft and IMAP
  messages into IMAP folders such as iCloud's, Gmail's Inbox and labels, and
  the Inbox and folders of a Microsoft work or school account whose
  administrator granted the import
  ([#4392](https://github.com/unwired-dev/product/issues/4392)). Rows show
  each folder or label by name. The Swift Mac picker lists these folders below
  the message's own, under each connection's heading, in every view of the
  Profile ([#4390](https://github.com/unwired-dev/product/issues/4390)). A
  refused move shows Couldn't update Inbox. A stopped change has its own
  [Inbox notice](https://github.com/unwired-dev/product/issues/4451) with
  Retry and Discard. Retry checks an unconfirmed IMAP move before proceeding.
  Discard of a move between mailboxes brings the message back and leaves
  any destination copy in place. The Swift iPhone
  and iPad picker lists the same sections
  ([#4391](https://github.com/unwired-dev/product/issues/4391)). On iPhone it
  follows the
  [iPhone frame](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=114-7330):
  its field reads Choose a mailbox and the open Inbox reads Current mailbox. On
  iPad it is the Mac picker, as the
  [Mac frame](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=111-28232)
  draws it, with Choose a folder, Current folder and the Mac's sizes, except
  that its rows are 44pt tall for touch (owner decision, 2026-12-19). While
  it is open, its wider field covers the list's Refresh button, which hides.
  A refused or stopped move shows the same Couldn't update Inbox line there.
- Commands use the same confirmations, Undo and error reporting as the buttons
  they stand for: an archive from the palette shows the reader's notice and Undo.
- Running a command closes the palette. Cancel, a tap or click outside, or
  Escape closes it too and hands focus back to the control that had it. On
  iPhone and iPad, a hardware keyboard's Escape or Command-period does this
  ([#3726](https://github.com/unwired-dev/product/issues/3726)), and its Up
  and Down Arrow move the highlight through the commands or choices that can
  run, scrolling it into view, as on the Mac: Return runs the highlighted row,
  and a new query, the picker or Back highlights the first again
  ([#3755](https://github.com/unwired-dev/product/issues/3755)). On the
  Mac, AppKit keeps the window's focused control, so focus returns to an Inbox
  row or a button as well as a text field, and to the command input when it was
  focused. Each opening starts with an empty query.
- Opening fades the palette in over 200 ms while its panel arrives 8pt from
  above, beneath the Mac bar's input or at the top of the iPhone and iPad
  screen. Closing reverses it over 150 ms; the palette takes no input from the
  moment it closes, and reopening it while it fades starts afresh. Reduce
  Motion keeps only the fade. Moving between the command list and a picker is
  instant.

## Entry points

- **Mac:** a command input stays visible in a bar at the top of each window,
  the Settings window and account page included.
  The Calendar page has no input, as its approved frames show; the menu and Command-K open the
  palette there.
  Clicking the input, or choosing View › Commands… (Command-K), opens the palette
  beneath it without shifting the window's layout, with the query focused. Up and
  Down select a command and scroll it into view, Return runs it, Escape closes the palette or leaves the
  picker; the footer names these keys. The bar shows the Command-K shortcut.
  A command with a working shortcut shows it at the end of its row while it can run, which
  VoiceOver reads after its name: Send (⌘ Return), Reply (R), Reply All (⇧R),
  Forward (F), Archive (E), Delete (⌫), Move to… (V), Pin and Unpin (⇧L), the
  zoom commands (⌘+, ⌘−, ⌘0), New Message (⌘N) and Search Mail (⌘F). A command
  that cannot run shows its reason there instead
  ([#3754](https://github.com/unwired-dev/product/issues/3754)).
  While a link confirmation sheet is open, answer it before opening the palette in
  that window; command entry in other windows remains available.
- **iPhone:** a downward swipe that starts on a screen header (the Inbox title in
  the navigation bar,
  the Mailboxes title, the reader's subject line, or the
  Account or Calendar page's title,
  which stay put while the content scrolls) opens the palette; swipes that start in the content scroll
  it as usual. The composer is a system sheet whose downward swipe asks to close it, so it offers no
  palette swipe, as the app's other sheets do not
  ([#2610](https://github.com/unwired-dev/product/issues/2610)); a hardware
  keyboard's Command-K opens the sheet's palette. There is no visible entry button. Settings pages pushed over the list
  show the system navigation bar's title, which takes no swipe; their Back returns to
  the list's title. A one-time hint at the top of the
  Inbox list, scrolling with the messages so that larger text never leaves them
  without room, says Swipe down on the header for commands on the quiet fill
  of the approved frames, which VoiceOver reads as one element before its
  Dismiss button, and goes away once
  dismissed or after the palette first opens; the choice is kept in the
  device's preferences. Each header's title also exposes an Open Command
  Palette accessibility action for VoiceOver and other assistive controls; while
  search replaces the Inbox heading, the search field carries it instead and
  accepts the downward swipe, including iPhone's native toolbar search field. Both entries remain available if private storage
  locks while search is open. A
  reader or Thread that is loading, cannot open its storage or has
  no message to show keeps the same swipe and action, on its title or
  its loading indicator, since it still covers the Inbox.
- **iPad:** the command input stays visible in the Inbox heading, the reader's
  header, the composer's top bar and the Account page's title row, and at the
  top of a reader, Thread or composer that is loading, cannot open its storage
  or has no message or Draft to show, so one is on screen in every size class
  (a composer sheet's loading or failed state shows none). The regular-width Calendar page has
  none either, as its approved frames show: a downward swipe on its month, that title's Open
  Command Palette accessibility action and Command-K open the palette there. A docked reply in the Swift client has
  none of its own, as its frames show; the Inbox heading keeps its input. The
  [regular-width composer card](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3137-794)
  places Commands between New Message and From, with Close first and Send
  last. The 200 × 32.2pt input shows the command symbol and Commands without
  a ⌘K key cap. Focusing it adds the focus ring and esc key cap in place.
  The 460pt palette opens 8pt below the input, aligned to its leading edge,
  without moving the format bar or fields. In a compact window
  ([#2133](https://github.com/unwired-dev/product/issues/2133)) a reader or
  Thread shown alone puts it in the navigation bar after the
  system Back with the mailbox's unread count, and the subject keeps its own
  row; it ends in the ⌘K key cap. Its palette attaches to the top of the window, as on iPhone, since UIKit
  moves the bar's input out of the layout React measures, and starts beneath
  the bar's row, where iPadOS draws the window's controls. The composer there is the system sheet
  ([#2645](https://github.com/unwired-dev/product/issues/2645)). Its
  downward swipe leaves the composer, as Close does, asking Save Draft or
  Delete Draft when the Draft has changes. That question, however leaving
  asks it, closes the sheet's palette first. Its header offers no palette swipe; the input ends the From row as
  the command symbol and the ⌘K key cap, a 44pt target labelled Open Command Palette, which
  opens the palette attached to the sheet's top, as on iPhone, even over a
  window palette left open beneath the sheet. The sheet covers the window its
  commands act on, such as Account, so a command chosen there first leaves the
  composer, as the swipe does, and runs once the composer has closed, unless
  another destination was chosen meanwhile, such as the same Draft opened
  again from its notification. The
  sheet sliding away still shows the closed composer, which no longer asks
  about leaving. Elsewhere, tapping the input or
  the header swipe opens the palette. Command-K from a hardware keyboard opens
  it as tapping the input does, with or without a field focused: beneath the
  input shown last, attached to the top from the navigation bar's input or with
  none, and while a composer sheet shows, the sheet's palette
  ([#3484](https://github.com/unwired-dev/product/issues/3484)). A native key
  view around each window and each sheet's content takes the key, and with no
  field focused the window's root view controller hands it to them, so a
  popover keeps its own Escape; a page with a palette of its own,
  such as Settings over the Inbox, takes Command-K from the Inbox's, whichever
  view has focus. An iPad
  input its column hides measures no width, so the palette then attaches to the
  top. Only the compact window's navigation-bar and From-row inputs show the ⌘K
  key cap, as the approved frames draw it
  ([#2670](https://github.com/unwired-dev/product/issues/2670)); the
  regular-width inputs in Expo show the symbol and Commands alone.
  The [Swift mobile host](architecture/swift-client-architecture.md#iphone-and-ipad-interactions)
  follows the [wide iPad frame](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T/Unwired-Mail?node-id=113-32785)
  with a ⌘K key cap in the Inbox heading and results beneath the active input.
- On iPhone and iPad the palette is a panel attached to the top of the screen
  with the input focused, the software keyboard shown when needed, and the
  commands beneath; any command can be tapped without typing. Commands the
  keyboard covers scroll up above it, down to the last one.
- The [Tiptap evaluation editor](draft-editor-evaluation.md), only in
  `registration-draft-editor` Mock Mail Session builds, adds no entry of its
  own; entries outside it, such as the Mac window's command bar, still open
  the palette. Production and TestFlight builds open Drafts in the current
  composer, with the entries above. The adoption decision
  ([ADR 0080](adr/0080-edit-the-draft-body-in-the-tiptap-page.md)) replaces that
  composer through [#2865](https://github.com/unwired-dev/product/issues/2865),
  which carries them over.

## Validate

Component tests cover opening from each entry, including the Thread reader,
the fixed order, fuzzy narrowing, running Archive and Move to… on the open
message with Undo, the disabled reasons, Search Mail leaving the reader and
bringing the list forward from Mailboxes, New Message following the floating
bar's button, the Account entry and the way back to the Inbox from Settings, Command-K
opening the Mac palette only while its window shows the bar, an open palette leaving with its
screen when registration replaces it, Back, Escape and the Mac's outside click,
the Mac Draft commands in an Inbox window and a New Message window,
a target that disappears after opening, and a closing palette that takes no
input while it fades and reopens empty.
From the root:

```sh
mise exec -- bun run --cwd packages/mail-core vitest run test/commands.test.ts
mise exec -- bun run --cwd apps/mobile test -- test/inbox.test.tsx test/thread.test.tsx test/profile-routing.test.tsx test/composer.test.tsx test/ipad-reader.test.tsx
mise exec -- bun run --cwd apps/macos test -- test/windows.test.tsx test/registration.test.tsx test/composer.test.tsx
```

The Command-K menu item, the saved hint preference and the header swipe are
native and need a built host: the [Mac host](macos-client.md) and the
[Expo app](expo-client.md). The swipe's arbitration with the scrolling content
beneath each header, and the accessibility actions, remain to be qualified on
iPhone and iPad; on the Mac, so do clicks on the open panel's rows, which must
reach them above the outside-click layer.
The [Expo native journey](expo-client.md#validate) opens the palette over a
reader with larger text and the software keyboard shown, scrolls its last
command above the keyboard and runs it. The
[iPhone and iPad keyboard journey](native-journeys.md#iphone-and-ipad-keyboard-and-accessibility-journey)
narrows the list with a hardware keyboard and runs the command with Return,
also one the arrow keys highlight;
Command-period, standing in for Escape, leaves Move to… and then closes the
palette, also over iPhone's composer sheet
([#3726](https://github.com/unwired-dev/product/issues/3726)). Keyboard changes
while it is open and accessibility text sizes remain to be qualified on iPhone
and iPad; on iPad the query field keeps its 36pt height, so the **esc** key cap
stops growing at 1.85x to stay inside it
([#3200](https://github.com/unwired-dev/product/issues/3200)).
The entry and exit motion, its Reduce Motion fade and the keyboard handoff while
the palette fades out need native evidence on each host; physical-device feel
stays with [#626](https://github.com/unwired-dev/product/issues/626).
