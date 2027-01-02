# Native Mac client and mock Inbox

Setup, coding rules, validation and observable requirements remain in this file.
Architecture notes live in the separate [architecture companion](architecture/macos-client.md).

`apps/macos` implements [#593](https://github.com/unwired-dev/product/issues/593)
with AppKit windows and React Native macOS views. It reads the same synthetic
mailbox as Expo through `@private-email/mail-core`, with
[native encrypted read-state persistence](private-inbox-storage.md). Production
registration now creates a Convex Product Account. Production mailboxes use [Gmail synchronization](gmail-inbox.md), the
[Microsoft Inbox](microsoft-mail.md) or
[IMAP synchronization](imap-mailboxes.md#synchronization) through the native adapter;
Gmail, Microsoft and IMAP connections send.

Production launches offer [Apple](apple-registration.md) or [Google](google-registration.md)
registration; the first mailbox is chosen separately: Gmail, [Microsoft mail](microsoft-mail.md) when configured for this build, or an IMAP login. Either sign-in can later be [linked](linked-sign-in.md)
as the other sign-in method. A new account [initializes Private Sync](private-product-sync.md):
the device that wins initialization presents the Recovery Key. Another device of
that account shows a code and [waits for a Trusted Device to approve it](private-product-sync.md#approving-a-new-device), or [unlocks with the Recovery Key](private-product-sync.md#recovering-with-the-recovery-key). Settings › Account & Devices [lists every Trusted Device](private-product-sync.md#listing-trusted-devices): its kind's symbol and name, **This Mac** with **Current Device** for the Mac in hand, and when each other device was last active, or added until it reports. A row opens its device's detail, which shows the name, kind, when it was added and when it was last active, and offers **Remove** for another device; **Back** or Command-[ returns to the row. Configure the native client IDs and Convex deployment when generating the host.
Select an explicit Mock Mail Session to run the synthetic Inbox journeys.

## Window behavior

The `macos` catalog pins React Native macOS 0.83.1, React Native 0.83.10 and React
19.2.0 in the root workspace and lockfile. React Native Testing Library 14 uses
`test-renderer` 1.2.0, the line that matches React 19.2. Keep React and native imports out of
`mail-core`. Mac views and native adapters live in `apps/macos`.

Load the approved `fast-text-encoding@1.0.6` polyfill in the entry point before
Effect. Mac Hermes lacks `TextEncoder` and `TextDecoder`; the polyfill supplies
UTF-8 encoding only, not a general message-charset decoder.

The production bundle verification rejects the mobile renderer, Expo, React DOM and
backend code, checks the shared fixture against disk, and verifies native
autolinking. The host autolinks `@react-native-clipboard/clipboard` for Copy Link
and `react-native-webview`, patched for the isolated message reader. Keep Expo
Clipboard in the mobile host; the Mac bundle excludes Expo packages.
The Mac Podfile declares only the `GoogleSignIn` pod. The generated project links
Sentry, SwiftMail and swift-log at the revisions [Private Inbox pins](imap-mailboxes.md#engine-and-dependencies).
Update the [Mac verifier](../apps/macos/scripts/verify-native.ts) for new native
modules or pods. The [shared Swift package check](../scripts/private-inbox-pins.test.mjs)
in `bun run test:tooling` checks those three revisions and the SwiftPM-only GoogleSignIn exact version
against the Private Inbox lockfile. Update its list for new Swift packages.
The generated project currently also compiles `native/design`, the first-party
SF Symbol and Liquid Glass views shared with the iPhone/iPad host, the Mac-only
`UnwiredMenu` and `UnwiredAlert` presenters, `UnwiredAppleIDButton`,
`UnwiredPushButton`, `UnwiredPopUpButton`, `UnwiredSplitButton`, `UnwiredPopover`, `UnwiredDatePicker` and `UnwiredSidebar`. Pop-up controls are AppKit `NSPopUpButton`s through
`UnwiredPopUpButton`. Settings rows, the IMAP security field and the composer's From
and Text style show their current choice and open their menu over it, with the choice
checked. The reader's Folders and More and the composer's actions and Writing tools are
pull-down buttons that show their SF Symbol and drop their menu below. AppKit draws,
focuses and opens each one, and owns keyboard navigation, Escape and click-outside
dismissal. VoiceOver reads a pop-up button with its label and current choice, or a
menu button with its label.
Writing tools retain their localized selection/body descriptions for accessibility.
React Native macOS 0.83.0 has no pop-up button; remove the adapter when it offers one
with checked, disabled and destructive items. The reader's **Translate** is a split
button through `UnwiredSplitButton`: an AppKit `NSSegmentedControl` whose first segment
translates and whose arrow segment opens the language menu on the first click and can
name the chosen language, which AppKit's `NSComboButton` cannot. VoiceOver reads both
segments as buttons in a group named for the control's title. Remove it when React Native macOS offers a split button. Other menus, such as the Profile
Switcher's, open from their own control through `UnwiredMenu` and drop
below it. React Native macOS 0.83.0's `ActionSheetIOS` menu cannot show checked or
destructive items. Remove the presenter when the host provides an anchored menu with
those states. Follow
[native component selection](agents/native-components.md): prefer provided
React Native macOS/AppKit controls and presenters over custom equivalents, and
retain a minimal native adapter only for a documented host API gap. Expo UI
availability on mobile does not establish Mac compatibility.
`UnwiredAlert` asks the evaluation editor's save question, the reader's link
confirmation and the Settings confirmations that remove a Mail Profile, a Trusted
Device or uploaded error reports in an `NSAlert` sheet on the asking view's own
window and withdraws it by request when its asker goes away. A removal keeps Cancel
as the default button that Return and Escape answer and marks its action
destructive. In general, the presenter can name the button Escape answers, mark
one destructive, replace the app icon with an SF Symbol and show a long selectable
passage, such as a link destination, in a bounded scrolling view: `NSAlert`'s own
text grows the sheet past the screen.
React Native macOS 0.83.0's `Alert` asks over the key window, ignores its `cancel`
and `destructive` button styles and cannot withdraw a question. Remove the presenter
when the host's alert can target a window, mark a destructive button and be
dismissed.
Choose Folders… in an IMAP connection's All Mail notice, or Choose Folders… or
Change… under Settings › Email Accounts › Spam and Trash Folders, opens its Spam and
Trash choice in an AppKit sheet on that Inbox or Settings window: the host gives the sheet its own React
surface (`UnwiredFolderChoice`), sizes it to that content and ends it on Cancel
(Escape), a successful Save (Return), once the connection no longer needs the
choice, or when its parent window closes, including before the sheet appears.
Block Domain… in a reader's sender menu opens its 400pt sheet on the Inbox window the
same way, with its own React surface (`UnwiredBlockDomain`); it ends on Cancel
(Escape) or once the domain is blocked
([#2817](https://github.com/unwired-dev/product/issues/2817)).
React Native macOS 0.83.0's `Modal` is iOS-only, so React content cannot be
presented as a window sheet; remove the host sheet when `Modal` presents one on macOS.
Sign In's **Sign in with Apple** is AppKit's `ASAuthorizationAppleIDButton` through
`UnwiredAppleIDButton`: black in Light, white in Dark, and turned off while a
sign-in runs. The system draws and localizes its title and exposes it to VoiceOver;
activation starts the existing Apple registration. The Mac button of
`@invertase/react-native-apple-authentication` 2.5.1 has no enabled state and fixes
its style per view, and the package adds a second Apple authorization module.
Remove the adapter when React Native macOS or a maintained package offers the
system button with an enabled state and both styles.
Push buttons are AppKit `NSButton`s through `UnwiredPushButton`. AppKit draws
their bezel and its pressed, focused and disabled states, and VoiceOver reads them
as native buttons with a press action. A view's main action, such as Send, takes the
graphite `accent/fill` bezel tint with a semibold title. Welcome's Continue takes the
cinnabar `brand/seal` tint. The others keep the standard bezel, and Destructive also
draws its title in `status/destructive`. In Dark, an `accent/ink` ring replaces the
system focus ring. The folder-choice sheet's Save takes Return as its key equivalent.
No Send button does, so Return never sends an open Draft, and no Writing tools result
button does, so Return adds a new line to the Draft body (#1900). React Native macOS
0.83.0's `Button` is a `TouchableOpacity`. Remove the adapter when React Native macOS
offers an `NSButton`.
The Podfile check requires the mise-managed Ruby and accepts only literal pod names.

Each window has three columns: a floating Liquid Glass Mailboxes sidebar
(the window's [Profile Switcher](private-inbox-storage.md#mail-profiles),
**All Inboxes**, each Mailbox Connection with its Inbox and IMAP folders, then
**Drafts** and **Settings** at its bottom), the message list and the reader, as in the Figma Inbox frames. The
Inbox and Settings windows hide their title and draw a transparent title bar over
full-size content, so the window controls sit on the sidebar's glass. The title
stays for the Window menu and accessibility. Windows never merge into tabs: the app
opts out of macOS window tabbing, so the View and Window menus carry no tab commands. The reader's toolbar row holds the Command input at its
leading end beside the reader's glass groups; a reader too narrow for its label
keeps only the input's symbol. In narrow readers, action groups wrap below the
first row and stay clear of both the Command input and message content.
One floating bar spans the list and reader: its
400pt search field is centered on the window and **New Message** sits at the
trailing edge. Settings and account pages put the Command input at the trailing
end of the window controls' row. Favorites and each Mailbox Connection's section collapse and expand from their header's trailing chevron, per window. The Favorites header's menu offers **Edit Favorites…** and Collapse Favorites; Edit mode, also in the Command Palette, shows each row's checkmark and drag handle until **Done**. Activating a row, with a click, Space, Return or VoiceOver, shows or hides it, and VoiceOver reads it as shown or hidden; Move Up and Move Down, or Command-Option-Up and Down, reorder it. The Profile keeps its shown rows and their order in its synchronized Inbox preferences ([#2593](https://github.com/unwired-dev/product/issues/2593)). Headers expose their expanded or collapsed state to accessibility. A connection with a problem, including one waiting for authorization, shows a warning triangle between its name and the chevron, expanded or collapsed, and VoiceOver reads the problem with the header ([#2235](https://github.com/unwired-dev/product/issues/2235)). Its Inbox row keeps its unread count; a folder whose read failed keeps its own warning in place of its count, and a connection waiting for authorization keeps its Inbox row and that row's action in view. The sidebar is an AppKit split-view sidebar through
`UnwiredSidebar`, which shows its React content in a sidebar item of the window's
`NSSplitViewController`, beside the Inbox. The **Show Sidebar** / **Hide Sidebar**
button, at the trailing end of the sidebar's window-controls row or, while the
sidebar is hidden, beside the window controls above the list title, asks AppKit
to collapse or expand it, with the split
view's animation; with Reduce Motion on, it collapses or expands at once. A window
at most 900pt wide starts without it. Resizing a window to 900pt or narrower hides it,
and widening that window again brings it back; the button's label follows each
change. Expanding the sidebar in a narrower window widens the window. The
account and registration pages show no sidebar. React Native macOS 0.83.0 has no
split view; remove the adapter when it offers one.

The Inbox's [Sync Status Capsule](gmail-inbox.md#sync-status-capsule) opens its
per-connection details in an AppKit `NSPopover` through `UnwiredPopover`, which
shows its React content in the popover above the capsule's top edge, without an
arrow. AppKit has no property for that: the adapter shows the popover against the
whole bounds of a one-point edge view, then shifts those bounds a point, which
keeps the popover in place without the arrow.
AppKit presents and animates it, and closes it on a click elsewhere or Escape.
React Native macOS 0.83.0 has no popover; remove the adapter when it offers one.
The details' 3pt progress bars are React views in `accentFill`: React Native macOS
has no determinate progress view, and `NSProgressIndicator` draws in the system
accent color instead.

The Profile Switcher keeps its monogram trigger. It uses `accent/selection-subtle`
while pressed or while its menu is open.
In Light, AppKit draws its system focus ring. In Dark, `MenuButton`
(`apps/macos/src/design.tsx`) turns that ring off and draws an `accent/ink`
outline instead. Native focus captures remain deferred
alongside the keyboard-navigation work in
[#849](https://github.com/unwired-dev/product/issues/849).

Each window owns its selected message. Opening another starts with no selection.
Opening an unread message marks it read once the reader can change it. Explicit read/unread actions persist and
update all windows without changing their selections.
When this Mac holds other messages of the opened Gmail or Microsoft message's Thread
(the same `threadId` in the Inbox, open views and search results of its connection), the
reader shows the whole Thread in one flat scroll, newest first, as the approved
[Mac Thread](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=15-1047) frames
draw it ([#3322](https://github.com/unwired-dev/product/issues/3322)). The opened message
keeps the reader's header, whose mailbox line also counts the Thread's messages; every
other message has a compact sender-and-date header above its body, with a separator
between messages. The toolbar, Commands, Message Zoom and marking read still act on the opened
message; the others draw at the stored Message zoom.
Its body loads first, then the others by distance from it, and while bodies above it lay
out, or a newer message arrives, the reader keeps in place whatever it shows. A Thread of one
shows the single message. An IMAP message shows its Thread once this Mac saved another message
of it in the connection's folders, Sent included, read from the saved mail without asking the
server and again as the Inbox changes; one opened outside Spam and Trash leaves out the Thread's
messages there, and one opened from Spam or Trash lists only that folder's
([#3768](https://github.com/unwired-dev/product/issues/3768)). An IMAP message of no Thread, a
Draft, or one whose saved mail cannot be read shows alone.
A window's one composer overlays the reader as described in
[composing](drafts.md#composing); opening a Draft keeps the selected message
behind it, whose toolbar stays usable above the overlay, selecting another
message updates that reader without closing the Draft, and Expand saves the Draft and moves it into its own New Message window,
closing the overlay. The New Message window's toolbar row holds its title,
Command Input, From, Compose actions and Send beside the window controls.
AppKit owns the window controls; React Native lays out the title and application
controls. The window is at least 640pt wide, so the row keeps all of
them; the title and From truncate first. AppKit does not restore New Message
windows; closing one asks its composer first, whose Save Draft returns the Draft
to an Inbox window ([composing](drafts.md#composing)), and quitting asks as an
Inbox window does.

The approved File menu ([Light](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3157-741),
[Dark](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3157-1332))
shows Print enabled for an open message. The Window menu
([Light](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3157-1907),
[Dark](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3157-2505))
shows two numbered Inboxes with a check beside the key Inbox.
The [Swift client](architecture/swift-client-architecture.md#mac-windows-and-commands)
uses these same references.

| Command                                | Behavior                                             |
| -------------------------------------- | ---------------------------------------------------- |
| File > New Message, Command-N          | Start a Draft in an Inbox window                     |
| File > New Window, Option-Command-N    | Open an independent Inbox                            |
| File > Close Window, Command-W         | Close the focused window                             |
| File > Print…, Command-P               | Print the Inbox's open message                       |
| Window > Show Inbox, Shift-Command-0   | Focus the first Inbox, or create one if none remain  |
| Window > Next Window, Command-backtick | Cycle through Inbox windows                          |
| Window > Inbox number                  | Focus that window                                    |
| Dock/Finder reopen                     | Focus an existing Inbox or create one                |
| Unwired Mail > Quit, Command-Q         | End the process                                      |
| Edit > Undo, Command-Z                 | Undo the Inbox's last move, such as Archive or Spam  |
| Edit > Cut, Copy, Paste, Select All    | Edit the focused text field or text view             |
| Edit > Select All, Command-A           | Outside text, select every message in the list       |
| Help > Keyboard Shortcuts              | List the Inbox's working shortcuts in a sheet        |
| Shift-click                            | While selecting, select the rows from the last click |
| Shift-Down, Shift-Up                   | Select the message row below or above the last one   |
| Escape                                 | While selecting, end selecting as Done does          |
| E                                      | Archive the open message or the selection            |
| Delete                                 | Delete the open message or the selection             |
| Shift-L                                | Pin or unpin the open or selected messages' Threads  |
| Command-F                              | Focus the Inbox's search field                       |
| Command-1                              | Show All Inboxes in the Inbox                        |
| Command-Return                         | Send the window's open Draft                         |
| R, Shift-R, F                          | Reply, Reply All or Forward to the open message      |
| View > Next Message, J                 | Open the message below the selected one              |
| View > Previous Message, K             | Open the message above the selected one              |
| V                                      | Choose a folder to move the open message to          |

When the system keeps windows at quit (System Settings, Desktop & Dock, with
"Close windows when quitting an application" turned off) or after the app ends
unexpectedly, AppKit restores each Inbox window with its frame and Mail Profile.
Otherwise a launch opens one new window in the Startup Profile. The Settings
window is never restored.

A restored window also shows its own chosen view again (a Unified Mailbox, a
mailbox's Inbox, an IMAP or Microsoft folder, a Gmail view, the Outbox or Drafts) and
its selected message ([#3369](https://github.com/unwired-dev/product/issues/3369)).
AppKit saves only a random place token with the window. Under that token the
window keeps its place in `window-places.enc`, which native code seals for the
signed-in Product Account like its sent unsubscribe requests and removes with an
account purge. Removing a mailbox clears it from every place; the window keeps its
Profile. Folder names and message identifiers therefore never reach
AppKit's saved state. The file holds the 32 windows that saved a place last and is
never synchronized. The place belongs to the Mail Profile the window keeps: a window
that shows another Profile meanwhile, such as the Startup Profile while the
restored one is not listed, starts at All Inboxes with nothing selected and leaves
the saved place for when its Profile returns. Another Product Account, a locked
device or an unreadable place reads as none.

Restoring reads only mail this device holds. A restored IMAP folder is read
again once its mailbox opens, as choosing it in the sidebar does. A removed
mailbox or folder falls back as it does during a session. A restored message
stays selected only if the list, once it has read this device's mail, still has
it; otherwise nothing is selected. A message chosen in a folder and still open
after the window returned to another view restores as Message unavailable.

Native journeys launch with `-ApplePersistenceIgnoreState YES`, so each starts
from one new window. Restoring a window's Profile and place across a real relaunch
is not yet verified natively and remains a release check.

Closing the final window keeps the application and its runtime alive, and Gmail
synchronization continues without a window, as
[Freshness across app lifecycles](gmail-inbox.md#freshness-across-app-lifecycles)
describes. Explicit Quit stops application work; there is no separate helper.
Queued delivery is a later slice.

The View menu's Commands… item (Command-K) opens the key window's
[Command Palette](command-palette.md). File › New Message (Command-N) starts a
Draft in the key Inbox window exactly as its New Message button does, and does
nothing while that button is unavailable. Chosen in Settings or a New Message
window, it first brings an Inbox window forward as Show Inbox does; with no
Inbox window it opens one, which starts the Draft once its New Message is
available. While a sheet is open on either window, answer it first.
E, Delete and Shift-L archive, delete, or pin and unpin the key Inbox window's
open message, as its reader toolbar's Archive, Delete and Pin buttons do, and
do nothing while the toolbar offers no such button; Edit › Undo (Command-Z)
undoes Archive and Delete as their Undo notice does. They carry no Command, so
they work only in an Inbox window with no open sheet and no focused text field,
text view or web view (a formatted message body or the Draft editor page),
which keep the keys for typing. Their Edit menu items are hidden, as the
approved menu frames draw none; the Keyboard Shortcuts sheet lists them
([#3444](https://github.com/unwired-dev/product/issues/3444)), and the row and
header context menus show them beside their items
([#3986](https://github.com/unwired-dev/product/issues/3986)). While the window
is selecting, each presses the selection pane's matching Archive, Delete or Pin
(Unpin) instead, while that button is offered; with nothing selected they do
nothing ([#3746](https://github.com/unwired-dev/product/issues/3746)).
The app registers `mailto:`. Opening a `mailto:` link opens a new Inbox window
of the Startup Profile, whose New Message starts a Draft from the
[Default Sending Identity](domain/messages-and-delivery.md) holding the link's To, Cc, Bcc,
Subject and Body; other fields, such as `from`, are ignored, and nothing is
sent ([#1943](https://github.com/unwired-dev/product/issues/1943)). The link
waits in that window's memory until New Message is available; if the Product
Account it arrived for signs out first, or another Profile is chosen in that
window, it is dropped.

Command-1 shows All Inboxes in the key Inbox window, as its sidebar row does,
even when Favorites is collapsed. Command-F focuses the key Inbox window's search field, as the Command
Palette's Search Mail command does: a Draft that hides the field reveals it
first, and it does nothing until the Inbox can search. Both work only in an
Inbox window with no open sheet. Their Edit and View menu items are hidden, as
the approved menu frames draw neither; the Keyboard Shortcuts sheet lists
them ([#3437](https://github.com/unwired-dev/product/issues/3437)).
Command-Return sends the key window's open Draft, in an Inbox window's composer
or a New Message window, as its Send button does: the same checks run first, and
it does nothing while that Send is unavailable or no Draft is open. It works from
any of the composer's fields, and from the Draft editor page's body
([#3880](https://github.com/unwired-dev/product/issues/3880)), and is unavailable while a sheet is open on the
window. Its File menu item is hidden, as the approved menu frames draw none; the
Keyboard Shortcuts sheet lists it
([#3440](https://github.com/unwired-dev/product/issues/3440)).
R, Shift-R and F start a Reply, Reply All or Forward to the key Inbox window's
open message exactly as its reader toolbar buttons do, and do nothing while the
reader offers none ([#3442](https://github.com/unwired-dev/product/issues/3442)).
Their File menu items are hidden, as the approved menu frames draw none. They are
unavailable outside Inbox windows, while a sheet is open and while a text field,
text view or web view has focus, so the keys still type there.
View › Next Message (J) and Previous Message (K) open the message row below or
above the key Inbox window's selected one, as clicking that row does, and scroll
it into view; Drafts and Outbox rows are skipped, and with no selection Next
Message opens the first message. They carry no modifier, so they are available
only in an Inbox window with no open sheet and no focused text field, text view
or web view (a formatted message body or the Draft editor page), which keep J
and K for typing
([#3436](https://github.com/unwired-dev/product/issues/3436)).
Shift-Down and Shift-Up (Extend Selection) select the message row below or
above the one last clicked or extended to, which Shift-click then extends from,
and scroll it into view; Drafts and Outbox rows are skipped, and a row already
selected stays selected, so they only add rows. Outside selecting they start
selecting, closing the reader as Select does, with the open message and the
row below or above it (the open message alone at the list's end), or with the
first or last message row when the list shows no open message. Escape ends
selecting as Done does; the window reports when it is selecting, and Escape is
taken only then, so sheets, popovers, the Command Palette and text fields keep
it. AppKit sends no menu item Escape as a key equivalent, so the app takes it
from its key events rather than from a menu item. Both are available only in an
Inbox window with no open sheet and no focused text field, text view or web
view. Extend Selection's View menu items are hidden, as the approved menu frames
draw none; the Keyboard Shortcuts sheet lists Shift-Down
([#3576](https://github.com/unwired-dev/product/issues/3576)).
V opens the key Inbox window's Command Palette at its Move to… folder choice
for the open message, exactly as the palette's Move to… command does, and does
nothing while the reader offers no Move to…
([#3446](https://github.com/unwired-dev/product/issues/3446)). Its View menu item
is hidden, as the approved menu frames draw none. It is unavailable outside Inbox
windows, while a sheet is open and while a text field, text view or web view has
focus, so the key still types there.
Down and Up in the Inbox search field, without a modifier, open the next and previous
message row exactly as J and K do, across the saved and server results the search
lists, and the field keeps focus and its text; Shift, Option, Command and Control
arrows still move the caret
([#3745](https://github.com/unwired-dev/product/issues/3745)).
Help › Keyboard Shortcuts opens the approved Keyboard Shortcuts sheet on the key
Inbox window, as an AppKit sheet that Done or Escape ends; it is offered only in
an Inbox window with no open sheet. It lists only shortcuts that work: the
frames' Open Thread (Return) and Snooze (S) rows wait for their behavior
([#3694](https://github.com/unwired-dev/product/issues/3694)). Its Writing Tools
(/) row is the composer's Slash Command Menu: `/` typed first in a body block
outside code opens it, and it lists the Writing tools that apply while Mail
Assistance is on ([#3750](https://github.com/unwired-dev/product/issues/3750)).
Format › Increase Indent (Command-]) and Decrease Indent (Command-[) nest the
focused composer body's or Draft editor page's selected list items, as its
Indent and Outdent buttons do; each is available only while those buttons are.
File › Print… (Command-P) prints the key Inbox window's open message, as More's Print… does.
Native menus use AppKit accessibility. Message buttons expose labels and selected
state, support keyboard focus, and show a focus border. React Native macOS 0.83.0 does
not expose plain nonselectable `Text` to accessibility: wrap it in an accessible view carrying
its label, or make it selectable so it becomes a native text view. Recycling a selectable
text view turns its selection off but keeps its old props, so a reused view never turned
it back on and stayed out of the accessibility tree. The renderer patch below compares with
the installed text view instead (#1902); remove that hunk once React Native macOS does.
`patches/react-native-macos@0.83.1.patch` gives every `Pressable` AppKit's press
action (VoiceOver's VO-Space), which sends the accessibility click that runs its
`onPress`. React Native macOS 0.83.1 still lacks it on Fabric views; delete that
hunk once an upgrade provides it. Since 0.83.1, React Native macOS itself maps
`accessibilityState` `disabled` and `selected` onto the accessibility element, so
the patch no longer does. A multiline `TextInput` is an AppKit
text view, which has no enabled attribute, so XCTest reports the composer body as
not enabled, as it does for any AppKit text view. Full VoiceOver and
hardware-keyboard qualification remain separate release checks.

React Native macOS 0.83.0 preserves italic when a Draft's stored font is not
installed, so the renderer patch no longer changes fonts. Fabric's missing-family
fallback uses its standard system-font helper at the stored size and weight,
including the italic trait. The focused AppKit font check does not replace
packaged composer qualification.

The patch also makes a secure `TextInput` answer as an `NSSecureTextField`. On
macOS 27 the secure field editor otherwise throws as the field takes focus and
never reports typed text, so the IMAP form's password never reaches JavaScript
(#1924). Remove this hunk once a React Native macOS release includes
microsoft/react-native-macos#3141. The Mac IMAP Spam and Trash folder journey
types into the password field.

It also places a multiline `TextInput`'s text view at the top of its clip view.
The text view sizes itself to one line of the default font before the clip view
takes it as a flipped document, which left every multiline input's text 14pt
above its top, cutting off the composer signature's first line (#3366). Remove
this hunk once React Native macOS does the same. The same file's hunk gives the
text view the input's `accessibilityLabel`, which React Native sets on the
wrapper around it, so VoiceOver names the field it focuses, as for the composer
signature (#3366). Fabric measures a `TextInput` by the text in its shadow state, which
can be older than the text JavaScript sets, so Undo of a From change left the
restored two-line signature one line tall (#3366). The patch makes the text view
report its own text after it applies text from JavaScript, or clears its text
for JavaScript, which queues one more layout that measures what it shows, such as
a Settings signature editor that another device emptied. A multiline `TextInput` also
insets its text by the smaller of its top and bottom padding, on both sides.

Edit › Undo (Command-Z) does what the key Inbox window's Undo toast does after
Archive, Trash, Move to Spam, Not Spam or Move ([#2188](https://github.com/unwired-dev/product/issues/2188)),
and does nothing while the window offers no Undo. It is unavailable in Settings
and New Message windows, while a sheet is open and while a text field or text
view has focus, so the key reaches the field: the native undo stack goes stale
when JavaScript sets a field's text. Text fields have no Undo or Redo, and the
Edit menu no Redo. The composer body keeps its own Command-Z and
Shift-Command-Z history.

Link confirmations are AppKit alert sheets, which own their keyboard focus,
Return and Escape, VoiceOver and the return of focus to the window.

The [keyboard and accessibility journey](native-journeys.md#mac-keyboard-and-accessibility-journey)
covers what the keyboard reaches today: Command Palette commands, Search Mail,
editing, window commands and Settings. Tab only cycles the focused text field.
J opens a message, R answers it, and Command-Return sends: a Draft the composer
opens takes keyboard focus, **To** until it has a recipient and otherwise the
body ([#3734](https://github.com/unwired-dev/product/issues/3734)).
[#849](https://github.com/unwired-dev/product/issues/849) owns the rest of the
keyboard navigation of the list, reader and composer. VoiceOver behavior remains an
accessibility qualification gap.

## Build and run

Use the [mise Node/Bun toolchain](../README.md#local-development), Xcode 27, and
Ruby with CocoaPods and the `xcodeproj` gem. Keep the Ruby gem executables and
Bun on `PATH` for Xcode build phases. `native:build` adds the active Ruby's gem
executable directory to `PATH`, so installed CocoaPods remains available after
a Ruby upgrade. `RUBY` selects the test runner's Ruby.

```sh
mise exec -- bun install --frozen-lockfile
cd apps/macos
mise exec -- bun run native:build
open ../../artifacts/macos-inbox/DerivedData/Build/Products/Release/UnwiredMail.app
```

`native:build` acquires the shared per-user native build lock outside CI,
regenerates the ignored Xcode project and installs Pods using the committed
`Podfile.lock` whenever native inputs change (reusing the existing workspace on
JS-only rebuilds unless `UNWIRED_FORCE_REGENERATE=1` is set), and builds arm64
with isolated DerivedData.
The Mac Podfile loads `scripts/cocoapods-paths.rb` to avoid CocoaPods' intermittent
`pathname contains null byte` failure when creating groups for symlinked pods
([upstream #12798](https://github.com/CocoaPods/CocoaPods/issues/12798)). The
regression check uses real CocoaPods/Xcodeproj objects and injects the reported filesystem
failure; run `mise exec -- ruby apps/macos/scripts/cocoapods-paths.test.rb` from
the repository root. The Mac CI job also runs it against CocoaPods 1.17.0.
Remove the workaround once the upstream fix has been verified with this symlinked layout.

Local builds default to ad-hoc signing and
disable hardened runtime because ad-hoc dynamic frameworks have no Team ID. The
generated project retains hardened runtime for distribution signing.
Google and Apple sign-in, and persistence, require the
[Keychain signing setup](private-inbox-storage.md#native-wiring-and-signing).
Google's SDK reports `com.google.GIDSignIn` code `-2` when it cannot store
credentials in Keychain; ad-hoc builds report unavailable storage. Signed builds
run in the App Sandbox with outgoing network access and Contacts access (for
[Recipient Suggestions](drafts.md#composing)), so their store lives
in `~/Library/Containers/dev.unwired.mail`. Ad-hoc builds also run in the sandbox
with the same access, but omit profile-required Apple sign-in, Keychain and
APNs entitlements; their registration for remote notifications fails, so they keep
the five-minute interval. Signed builds request the `com.apple.developer.aps-environment` entitlement
for [push wake routes](gmail-inbox.md#push-wake-routes), so their profile needs the
Push Notifications capability. Debug connects to Metro as a network client. The bundle ID is `dev.unwired.mail`, shared with the
iPhone/iPad host, and the version comes from `apps/macos/package.json`. Both
hosts build their icon from `native/app-icon/UnwiredMail.icon`. All
configurations target macOS 27. Release verifies the Metro bundle, then
compiles it with the hermes-engine `hermesc` and embeds that Hermes bytecode.
The composed source map stays with the archive build, not inside the app.
Debug still loads from Metro. Distribution signing and App Store archives
remain unqualified.

For development, run `mise exec -- bun run dev` from `apps/macos` to start Metro.
In another terminal in the same directory, build Debug. `native:build` loads the
root `.env.local` if it exists; exported shell variables take precedence:

```sh
mise exec -- bun run native:build Debug
open ../../artifacts/macos-inbox/DerivedData/Build/Products/Debug/UnwiredMail.app
```

From the repository root, `mise exec -- bun run macos` starts Metro, builds Debug and
opens the app in one run; `mise exec -- bun run dev:macos` starts only Metro.

For real sign-in, set `UNWIRED_SIGNING_IDENTITY="Apple Development"` and
`UNWIRED_DEVELOPMENT_TEAM="<your team ID>"` in that local file, alongside the
[Google and Convex host configuration](google-registration.md#configure-the-hosts).
Install a matching Mac development profile first. Generated development-signed
projects use automatic signing; `native:build` uses installed profiles and does not create
developer-portal resources. Automatic signing only selects Xcode-managed profiles.
For a profile created in the developer portal, also set `UNWIRED_MAC_PROFILE`
to its file path; the generated project then signs manually with that installed
profile. TestFlight ignores this local profile option and keeps automatic
provisioning. Debug uses Metro. Quit and reopen the app after a
native rebuild. Regenerate the native project and reinstall Pods after changing
native setup or dependencies.

## Verification

Run relevant [shared validation commands](../README.md#validation) once from the
root, then the Mac-specific checks:

```sh
mise exec -- bun run --cwd apps/macos check-types
mise exec -- bun run --cwd apps/macos test
mise exec -- bun run --cwd apps/macos build
mise exec -- bun run --cwd apps/macos verify:bundle
```

The [Mac CI workflow](../.github/workflows/macos.yml) runs the production
bundle/autolinking check; the root Fallow audit covers the Mac sources. The root TypeScript job runs repository lint and format, plus Mac types and
component tests. Native desktop automation currently runs locally.

Three component integration scenarios exercise independent selections, closing one
view while another remains, selecting mail after every view unmounts, and shared
read state while each window keeps its selection. They
run the real shared mock service with React Native's test renderer. They do not
prove AppKit lifecycle behavior.

The native mailbox journey uses the [isolated Mock Mail Session runner](mock-mail-sessions.md#native-mac-entry-point).
Build with `UNWIRED_MOCK_SCENARIO=open-read-relaunch` in the optimized,
packaged `Testing` configuration. The runner copies the app into a random bundle
identity; Mac Data Protection Keychain requires a development signing identity
and a profile covering `dev.unwired.mock.*`, selected using
`UNWIRED_SIGNING_IDENTITY` and `UNWIRED_MOCK_PROFILE`. Keep the identity as the
generic `Apple Development`; the automatically signed build rejects a full
certificate name. It signs an external cleanup
helper for the same isolated Keychain group. The ordinary app and its
store are preserved. Without that profile, record native execution as deferred;
component, bundle and runner contracts remain available.

The runner selects one XCTest journey: the mailbox lifecycle journey by default,
or the journey named after the app path, such as the
[language journey](localization.md#verify), the
[performance journey](native-journeys.md#mac-performance-journey) or the
[keyboard and accessibility journey](native-journeys.md#mac-keyboard-and-accessibility-journey). The lifecycle journey opens two windows, selects different messages, focuses a
window through its menu, closes both, checks continued application work, reopens
through Launch Services, reads another message, and chooses the native Quit menu.
Command-Q is checked separately through direct native UI automation because
XCTest key injection after reopening is unreliable on the qualification host.
The journey checks one process
and session throughout. It requires a logged-in macOS 27 desktop with XCTest UI
automation permission. If XCTest reports `Timed out while enabling automation mode`,
run `automationmodetool` to inspect the host's status. When enabling Automation Mode
requires administrator authentication, the host owner must complete that setup
before rerunning the journey; record the blocked run as deferred native evidence.
The runner uses its own probe project and result directory
and rejects zero-test success. It runs one journey per user at a time: a second
runner waits for the first runner's lock and logs how long it waited. XCTest terminates its launched app on failure.
The XCTest driver explicitly signs without App Sandbox so its app launch arguments
and environment reach the isolated session on macOS 27.2. The app under test
keeps its sandbox and isolated Keychain group. The generated signing contract runs
in CI and locally with `mise exec -- ruby apps/macos/native-tests/create-project.test.rb`.

Only `Testing` compiles the synthetic application-scoped work timer and JSONL
probe. The runner creates `lifecycle.jsonl` beside the disposable app, and the test supplies `UNWIRED_LIFECYCLE_PATH`;
the application never creates a test-control server or accepts reset commands.
Lifecycle records contain event names, process/session identity, window
counts and tick counts. With that path, the probe also records each primary mouse
press and release, key press with the display's maximum-refresh interval, focused
non-field-editor text edit, that text view's first draw after each edit with a recent
display frame start and the frame interval, and observed main-queue delays of 100 ms
or longer, with their uptime and duration where applicable, for the
[performance journey](native-journeys.md#mac-performance-journey). After each commit
of a Link control, the next mount of its window also records its uptime and whether the
control is available, for the [selection-change journey](native-journeys.md#mac-selection-change-journey). In
text-edit records it includes the text and its per-UTF-16-unit bold, italic and
underline marks; the journey uses synthetic composer content. In
`registration-draft-editor` `Testing` builds the host also injects a probe into the Draft
editor page that sends the same text-edit and text-drawn records for the page's
body, marked `"source": "page"`, for the
[typing response journey](native-journeys.md#mac-typing-response-journey); other
builds inject nothing. In
registration Mock Mail Sessions, the synthetic relay also appends the uptime of
each provider body request, with no URL or message content. Release compiles out the probe and timer. Ordinary local
OS logs contain lifecycle names and window counts, never message content.

The lifecycle JSONL is an XCTest attachment, and the runner moves it to its evidence directory.
Results live in `artifacts/macos-inbox/journey.*`. Capture visual evidence
separately through native UI automation; XCTest window screenshots fail on the
qualification host’s multi-display setup. Preserve native,
component and bundle evidence as distinct claims in the
[qualification record](qualification/expo-react-native-client.md). Real Gmail,
delivery, accessibility and distribution still require their own checks.
[Private storage](private-inbox-storage.md) has separate real integration checks. No legacy coverage is retired by this slice.

## Interface language

Settings' **Language** row and the end of the sign-in page offer System Default and a saved
English override in a native pop-up, which also titles the native menus and windows. See
[interface translations](localization.md) for catalogs, adding languages, native
menu behavior, and language verification.

## Appearance

Settings' **Appearance** page ([#2153](https://github.com/unwired-dev/product/issues/2153),
a first slice of [#1727](https://github.com/unwired-dev/product/issues/1727))
offers Light, Dark and System. Light and Dark set the application's appearance,
so every window and its native chrome switch at once; System, the default,
follows macOS again. Increase Contrast and Reduce Transparency apply in every
choice. The choice is a Device-Local Preference kept in this Mac's user defaults
(`UnwiredAppearance`), and the app delegate applies it before the first window
opens.

Its **Message list** group ([#2222](https://github.com/unwired-dev/product/issues/2222))
has a **Preview lines** pop-up: None, 1 line (the default), 2 lines or 3 lines.
Preview length is a synchronized Mail Workflow Preference
([ADR 0019](adr/product-sync.md#adr-0019-sync-mail-workflow-preferences-not-device-state)) kept in each Mail Profile's
Inbox preferences record beside iPhone and iPad's List density. The Settings
window has no Mail Profile, so a choice applies to every Profile, and a Profile
without a choice of its own follows the default Profile's. Inbox rows also
follow macOS's sidebar icon size (System Settings › Appearance), read from
`NSTableViewDefaultSizeMode` at launch: as AppKit's sidebar rows do, a row is
4pt shorter at Small and 4pt taller at Large than at Medium. A choice storage
refuses shows that it was not saved, with **Try Again**, and so does a sheet for a
refused change in Edit Favorites.

## Reading

Settings' **Reading** page ([#2678](https://github.com/unwired-dev/product/issues/2678),
a slice of [#1728](https://github.com/unwired-dev/product/issues/1728)), in its own
Mail group, zooms received formatted mail on this Mac. **Text Size** reads Follows
macOS: app text and plain-text messages are unaffected. **Message zoom** is a native
pop-up of Safari's page zoom levels from 50% to 300%, 100% by default. The reader
applies the zoom to the mounted sanitized document as the app's own CSS `zoom`
(the patched WebView's `messageZoom`, set by the isolated client-world measurement),
so the stored message and Drafts never change, and an open reader follows a change
in place, keeping its selection and
([#2684](https://github.com/unwired-dev/product/issues/2684)) the text at the top of the
reader where it is, as a refit does on [iPhone and iPad](expo-client.md#reading), also across
the 20,000-point cap in either direction. A larger zoom makes a document taller,
so more messages pass the reader's 20,000-point cap and scroll inside the view;
WebKit reports that scroll, so remote images there still load as they come near
([Gmail inbox](gmail-inbox.md#links-and-blocked-remote-content)). The zoom is a
Device-Local Preference in this Mac's user defaults (`UnwiredMessageZoom`), never
synced. **Fit wide messages to the screen**
([#2803](https://github.com/unwired-dev/product/issues/2803)), a switch under
Message zoom, on by default, shrinks a received formatted message wider than the
reader to its width at every Message zoom; off, it scrolls sideways. It marks the
document as iPhone and iPad do ([Expo client](expo-client.md#reading)), and the
same isolated client-world measurement scales the body with an app-owned
`transform` and reports the shrunk height, so plain-text messages, the stored
message and Drafts never change. Changing it reopens an open message's document
in place. The switch is a Device-Local Preference in `UnwiredFitWideMessages`,
never synced.

**More › Message Zoom…** zooms the open message alone
([#2808](https://github.com/unwired-dev/product/issues/2808)). It is dimmed, not hidden,
while the reader shows plain text. Its panel names the level, says it resets when the
message closes, and offers Zoom In, Zoom Out, Actual Size and **Use … for All Messages**,
which keeps that level as Message zoom. View › Zoom In (Command-+), Zoom Out
(Command-−) and Actual Size (Command-0) do the same in the focused window, one
Message zoom level at a time, also while the panel is open. For plain text, View
keeps them listed and dimmed, and the Command Palette leaves them out. The message's own zoom lives in the reader, so opening
another message drops it. Show Inbox moved to Shift-Command-0 for Actual Size.

**More › Print…**, the first item in its own group, and **File › Print…** (Command-P)
print the open message ([#3449](https://github.com/unwired-dev/product/issues/3449)). Both
are dimmed until its body has loaded; File's item also while a sheet is open on the window
and in other windows. The system print panel opens as a sheet on the window, and a second
Print… while it is open starts nothing. The page carries the subject, the sender's name and
address and the full date, then the body as the reader shows it: formatted mail as its
sanitized document, with only the remote images the reader has already loaded, and plain text as
text. An offscreen WebKit view lays the page out with no page JavaScript, no stored data and
no navigation; the page's own policy loads nothing, and the print settings add no header or
footer. A page that cannot be laid out is explained in a sheet.

**More › Export as PDF…**, after Print… in the same group, saves that page as a PDF
([#3530](https://github.com/unwired-dev/product/issues/3530)). It is dimmed exactly when
More's Print… is. The system save panel opens as a sheet on the window, named after the
subject; **Save** lays the page out as Print… does and writes it there, paginated for the
person's paper, and **Cancel** writes nothing. While either panel is open, neither item
starts another. A PDF that cannot be written is explained in a sheet. Printing other messages
of a Thread and Share are later slices of
[#854](https://github.com/unwired-dev/product/issues/854).

## Settings

Settings is one 900×720 AppKit window. The app menu's **Settings…** (Command-,),
each Inbox window's **Account** button, its Command Palette's Account command and
IMAP password repairs open it, or bring the open one forward on the destination
they name. Inbox windows keep their Drafts, mailboxes and selected messages
beside it. The window has its own Command Palette bar, whose Inbox command
brings an Inbox window forward, and it closes itself when no Inbox can open,
such as after sign-out or while storage is locked. Command-, is always enabled,
so while signed out, and in preview builds without a Product Account, the
window opens and closes again at once.

Settings › **Accounts**, after Profiles in the sidebar's Accounts group, lists each Mail
Profile's Mailbox Connections in their order under the Profile's name
([#3802](https://github.com/unwired-dev/product/issues/3802)). Each row shows the
connection's provider and address with its display Color as a dot, and a pop-up names the
Color in words: **No color**, Blue, Indigo, Purple, Teal or Green. As the frames draw it, a hairline runs above each row of a Profile's card but its last, so a card of one row has none. VoiceOver reads the
connection, its address and its Color. A choice saves through Private Sync, and the
connection's unread dots in the message list take the Color; without one they keep the
accent. A pressed or selected row draws its dot in the press or selection shade, like the
rest of the row. A save that fails keeps the last Color and says so in a toast, such as "Couldn’t save
Teal. Gmail stays Blue.", whose **Try Again** saves the choice again.

A connection moves within its Profile's card
([#3891](https://github.com/unwired-dev/product/issues/3891)): dragged by its name and
address, it follows the pointer and lands where it is let go; focused, Command-Option-Up and
Down move it one place, and VoiceOver offers Move Up and Move Down. **Use Standard Order**,
below the cards, returns every Profile's connections to the order they were added. An order
saves through Private Sync, and rows hold still until it settles. One that fails keeps the
previous order and says "The accounts couldn’t be reordered" in a toast whose **Try Again**
saves it again.

Settings › Notifications keeps this Mac's choices in its **On this Mac** group:
**Dock badge**, and **New mail sound** with **Default**, the Mac's alert sounds and
**None**; then each Mail Profile's **Badge and sound** switch. None of them synchronize;
see [New Mail Notifications](new-mail-notifications.md#settings).

Settings' Mail Assistance switch follows the Mac's system accent. Its graphite
tint from the design remains a native-host deviation for design capture and
qualification.
