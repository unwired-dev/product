# Native journeys

These entries describe what each native E2E journey exercises.

## Mac performance journey

On the Mac, the `testWarmCachePerformance` journey measures the
[performance budgets](agents/native-validation.md#performance-qualification)
except Mail View switching, which remains deferred. It measures typing, formatting
shortcut and format bar feedback from the input to the text-storage update and
the display frame that draws it, as described below. Build the `Testing`
configuration, which
is Release-optimized with packaged JavaScript plus the test-only probes, with
`UNWIRED_MOCK_SCENARIO=registration-performance`, then run it with the
[Mac runner](mock-mail-sessions.md#native-mac-entry-point):

```sh
UNWIRED_MOCK_SCENARIO=registration-performance \
mise exec -- bun run --cwd apps/macos native:build Testing
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testWarmCachePerformance
```

The journey signs in with Apple and connects the synthetic Microsoft and Gmail
mailboxes, 126 and 128 Inbox Threads. It opens five messages of each once so
their bodies are cached, then measures 10 relaunches until the unified Inbox
lists, 21 switches between both Inboxes and All Inboxes, 10 body openings per
mailbox and 10 openings each of an empty composer and a saved Draft. Each
composer sample ends with the composer's Close in the same process, which also
covers the close-and-reopen crash fixed in
[#1174](https://github.com/unwired-dev/product/issues/1174). In a new message it then
types 20 characters into the body, turns bold on at the caret with Command-B and
types 11 bold characters, then selects the last word and presses Command-B, B,
I, I, U, U twice, so each mark toggles on that word and back. It then clicks the
format bar's Bold, Bold, Italic, Italic, Underline and Underline buttons twice
over on the same word. Finally it presses Right to collapse the selection, then
Command-B, and types 4 characters that must be unmarked while the word stays bold.
The synthetic relay
records each provider body request in the probe evidence; the journey fails if a
cached-body sample requested one, or if priming recorded none.

A click sample runs from the mouse release, recorded by the app on the same
uptime clock, until an accessibility query finds the rendered result. A launch
sample runs from the launch request. Click and launch samples include XCUITest's event
completion and queries, about 35–45 ms each, so it is an upper bound: a sample
within budget passes, but an overrun only shows that the budget is not proven.
The app records main-queue probe delays of 100 ms or longer; the report names
stalls overlapping sample windows and in the whole session. Missing or malformed
probe evidence, including a click sample without its mouse events, fails the journey.

A key sample runs from the key press the app records to the first edit of the
focused body's text storage that shows exactly the expected text and the bold,
italic and underline marks of each of its characters. Each sample needs its own
edit, after the previous sample's, and a draw after it that no later edit
replaced, so a later key press cannot hide a late or missing result. A format bar sample runs the same way from the mouse
release the app records. Both times come from the app, so these samples exclude
XCUITest. It compares that duration to `1000 / maximumFramesPerSecond`
of the key window's display, the interval at the display's maximum supported refresh
rate. The edit notification fires before layout managers receive the change, so a
key or format bar group's `withinBudget` result describes only the text-storage update.

Next-rendered-frame feedback comes from the body's first draw after that edit. The
body's latest edit before that draw must still show the expected text and marks;
a result that a later input replaced before any draw fails the journey. A
display link records display frame starts on the same clock. The journey places
the end of that draw in the frame that started last before it, counting frames from any recorded
start at the link's frame interval, and reports `framesLate`: the frames that
started after the input and before that one. `nextRenderedFrame` holds when the
group's p95 is 0. This is a group percentile criterion; individual late samples
remain in `framesLate`. `drawnMs` runs from the input to the end of the draw.
Keep the journey window on one display, refreshing at a constant interval while
the journey types. The probe ends at draw completion; it does not observe
window-server compositing or display presentation. The probe's synchronous
key-event logging also adds work before the edit. A key press, button release
or expected edit missing from the evidence fails the journey.
The probe samples every 10 ms after its launch setup. No recorded delay means no
observed stall; it does not prove the absolute stall cap for every main-thread
task or for startup before the probe begins.

The journey writes one `PERFORMANCE` JSON line per interaction to
`xcodebuild.log` and the same lines as an XCTest attachment. Each line has the
samples, p50, p95, maximum, budget and stalls. The final line has the
query overhead, the synthetic press duration and every session stall. It
measures neither Mail View switching, keyboard or accessibility journeys, nor the
iPhone and iPad references.

## Mac typing response journey

The `testTypingResponse` journey compares typing and formatting feedback in both
Mac composers ([#2962](https://github.com/unwired-dev/product/issues/2962)). It runs
the current composer in a `registration-performance` `Testing` build, signed in as
the [performance journey](#mac-performance-journey) is, and the Draft editor page
in a `registration-draft-editor` `Testing` build:

```sh
for scenario in registration-performance registration-draft-editor; do
  UNWIRED_MOCK_SCENARIO=$scenario \
  mise exec -- bun run --cwd apps/macos native:build Testing
  mise exec -- bun run --cwd apps/macos test:native \
    "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
    testTypingResponse
done
```

In a new message it takes the performance journey's typing and formatting steps
and measures them the same way, with the same `PERFORMANCE` lines: each key press
or format bar release the app records, to the first body edit that shows the
expected text and marks, and to the first draw after it, placed in its display
frame. For the page, `apps/macos/src/page-typing-probe.ts` supplies the edit and
the draw. A `MutationObserver` notes each change of the editor's text and marks
when ProseMirror has changed the DOM. The next animation frame then notes its start,
and a task queued from that frame notes the end of its rendering update, which
stands for the draw. The page times them with `performance.timeOrigin` and
`performance.now()`, milliseconds since 1970 in WebKit's process, and sends them
once that frame has rendered. The app converts them to its uptime clock when it
writes them. A page sample therefore includes WebKit's event delivery from the
app, ProseMirror's edit and WebKit's style, layout and paint. It leaves out
WebKit's layer commit to the app and the window server's composite, as the current
composer's text view draw leaves out compositing. The two clocks agree only to the
resolution of WebKit's timer, 1 ms, and the app converts every note with one
offset, so notes the page timed alike keep their order. Both builds launch with
the system's inline predictions off, which otherwise delayed three of the page's
key presses by about 5 s ([#2966](https://github.com/unwired-dev/product/issues/2966)).
The lines are an XCTest attachment named for the composer.

## Mac composer opening journey

The `testComposerOpening` journey compares how long both Mac composers take to
open a body ([#2955](https://github.com/unwired-dev/product/issues/2955)). It runs
the current composer in a `registration-performance` `Testing` build, signed in as
the [performance journey](#mac-performance-journey) is, and the Draft editor page
in a `registration-draft-editor` `Testing` build, with the signed
[Mac runner](mock-mail-sessions.md#native-mac-entry-point). Both builds use one app
path, so the loop stops at the first failure:

```sh
(for scenario in registration-performance registration-draft-editor; do
  UNWIRED_MOCK_SCENARIO=$scenario \
  mise exec -- bun run --cwd apps/macos native:build Testing || exit
  mise exec -- bun run --cwd apps/macos test:native \
    "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
    testComposerOpening || exit
done)
```

It opens a new message 10 times, then saves a Draft whose body holds one
paragraph and opens it 10 times, closing the composer after each sample. A sample
runs from the mouse release the app records until an accessibility query finds
the body and the format bar's **Undo**, which the page shows once it is ready; for
the Draft, the body must also show its paragraph. Like the performance journey's
click samples, these include XCUITest's event completion and queries, so they are
upper bounds. They are compared with the
[performance budgets](agents/native-validation.md#performance-qualification) for
an empty composer (300 ms) and a warm composer (200 ms).

The journey writes one `PERFORMANCE` JSON line per interaction, with the
composer, to `xcodebuild.log` and as an XCTest attachment, in the performance
journey's format.

## Mac selection-change journey

The `testSelectionChangeLatency` journey compares selection changes in both Mac
composers ([#2951](https://github.com/unwired-dev/product/issues/2951)). It runs the
current composer in a `registration-performance` `Testing` build, signed in as
the [performance journey](#mac-performance-journey) is, and the Draft editor page
in a `registration-draft-editor` `Testing` build:

```sh
for scenario in registration-performance registration-draft-editor; do
  UNWIRED_MOCK_SCENARIO=$scenario \
  mise exec -- bun run --cwd apps/macos native:build Testing
  mise exec -- bun run --cwd apps/macos test:native \
    "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
    testSelectionChangeLatency
done
```

In a new message it pastes one generated paragraph into the body, then replaces it
with 1,000 paragraphs, about 67,000 characters. At the end of each body it makes
20 selection changes: Shift-Left selects the last character and Right collapses
the selection at the end again, 10 times each. It waits until **Add Link** is
available for each selected character and unavailable at each caret. A sample
runs from the key press the app records to the end of Fabric's mount of the
format bar's first commit afterwards that shows the new selection, before the
journey saw it. The Link control arms a record in each commit, which also
computes the Writing tools' state, and the app writes it when Fabric has mounted
that window's next update. Both ends come from the app's clock, so the samples
exclude XCUITest. They include WebKit, the page bridge, React's commit and
Fabric's mount, but not the display frame that draws the result. A sample without
its record fails the journey.

The journey writes one `PERFORMANCE` JSON line per body to `xcodebuild.log` and
as an XCTest attachment, with the composer, the samples, p50, p95, maximum,
main-queue stalls of 100 ms or longer during the samples, and the display's frame
interval.

## Mac composer memory journey

The `testComposerMemory` journey compares the memory both composers hold
([#2957](https://github.com/unwired-dev/product/issues/2957)): the current composer
in the `registration-performance` `Testing` build, after the same sign-in as the
[performance journey](#mac-performance-journey), and the
[Draft editor page](draft-editor-evaluation.md) in the `registration-draft-editor`
`Testing` build. Build each and run the same command on it:

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testComposerMemory
```

It reads memory in three states: the Inbox with no composer; that window's New
Message with one generated paragraph of 50,007 characters pasted into its body;
and four Inbox windows, each with such a New Message. A composer counts once its
body shows the whole paragraph. Each state is read three times, a second apart.
A reading is the physical footprint (`ri_phys_footprint`, which `footprint`
reports as `phys_footprint`) of the app and of every process macOS holds it
responsible for, such as its WebKit content, networking and GPU processes and
system helpers. The journey fails when the app is not running, a process cannot be
read, or, for the page, no WebKit content process is among them. It writes one
`PERFORMANCE` JSON line per state to `xcodebuild.log`, and the same states as a
JSON array in an XCTest attachment, with each reading's processes, its total,
the state's median total and that median's increase over the first state. No
memory budget exists, so it records the readings and judges none. The builds'
mailboxes differ, so only the one-composer increases compare across builds; the
four-composer increase is the whole session's growth, including three more Inbox
windows that list each build's own mailboxes. The pasted paragraph replaces the pasteboard
for the run, which gets its earlier contents back unless something else wrote it
since.

## Mac launch and first composer journey

The `testLaunchAndFirstComposer` journey times what a launch costs each Mac
composer ([#2965](https://github.com/unwired-dev/product/issues/2965)). It runs in
the same two builds and sign-ins as the
[composer opening journey](#mac-composer-opening-journey); run it with that loop,
naming `testLaunchAndFirstComposer` instead.

Ten times, it quits and launches the app, then opens a new message, the first
composer of that app, and closes it. A `launch-to-first-list` sample runs from the
launch request until an accessibility query finds the Inbox's first listed row
(and, in the performance build, the **All Inboxes** sidebar row), as in the
[performance journey](#mac-performance-journey). A `first-composer` sample runs
from the mouse release the app records until the body and the format bar's
**Undo** are shown; for the page, it includes starting its WebKit processes and
loading it. Both include XCUITest's queries, so they are upper bounds, compared
with the [performance budgets](agents/native-validation.md#performance-qualification)
for launch (1 second) and an empty composer (300 ms). The two builds' scenarios
list different mail, so their launches are not like for like; the first composers
open the same empty New Message. It writes `PERFORMANCE` lines in the same format.

## Mac keyboard and accessibility journey

The `testKeyboardAndAccessibility` journey uses the same `registration-performance`
`Testing` build and sign-in as the [performance journey](#mac-performance-journey);
the journey requires that scenario:

```sh
UNWIRED_MOCK_SCENARIO=registration-performance \
mise exec -- bun run --cwd apps/macos native:build Testing
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testKeyboardAndAccessibility
```

Pass `testKeyboardAndAccessibilityDark` instead to run it in Dark appearance.

By keyboard, it runs Search Mail from the Command Palette and types a query. It
then cuts and pastes that query through the Edit menu. It closes the palette with
Escape and checks that focus returns to the search field. It moves through the
palette's commands with Down and Up and runs Search Mail with Return, checking
focus returns to search and Settings stays closed. It then runs Account from the
palette, which opens Settings. In Privacy & Data it clicks the device's remote-content
pop-up, dismisses its AppKit menu with Escape, then chooses Never from it and checks that
the pop-up shows the choice. In Language it checks that the interface-language pop-up shows
English, which the journey's `-interfaceLanguage en` launch argument chooses. In Profiles it adds a **Travel** Profile, checks its Color and
Icon pop-ups show Graphite and First Letter, and chooses Blue and Airplane from their AppKit
menus. It then asks to remove the Mail Profile:
the AppKit sheet on Settings offers Cancel and Remove and closes with Escape and with
Return, its default Cancel, keeping the Mail Profile; Remove then removes it. It closes
Settings with Command-W. It then opens the Gmail
message **Garden plans for spring** with the pointer and clicks each link's keyboard control.
Each link's AppKit alert sheet shows its title and full destination. Command-K stays closed
behind the sheet, and Escape and Cancel close it. The flagged link's sheet closes with Escape
and with Return, its default Cancel. The journey never opens or copies a link. Afterwards
Command-K opens the palette again. It then searches for the
Microsoft message **Quarterly planning** and opens it. The reader's **Folders** AppKit
menu closes with Escape and with a click outside, then Down and Return choose
**Projects**, which moves the message and closes its reader. Before continuing, it
checks the moved-message notice and rejects refusal, unsaved, pending and unfinished
save/sync states. This is a synthetic completion proxy, not provider destination
readback. It runs Reply from the palette,
types into the reply and pastes into it. It then selects the reply and clicks
**Add Link** ([#1792](https://github.com/unwired-dev/product/issues/1792)): the
Link Editor popover opens with the selection as its Text, Link focused and empty,
Apply disabled and no Remove Link. Its audit completes with one exception, the
hint's false "Label duplicates role description" finding. The capture is
kept as an `Add Link` attachment. Review it for the body's selection drawn as inactive
([#1796](https://github.com/unwired-dev/product/issues/1796)); no assertion checks the highlight. An invalid destination shows its reason after Return,
Escape closes the popover keeping the text and selection, which reopening it
prefills again, and a valid destination applied from it reads **Edit Link**, which one Undo reverts, leaving Edit Link unavailable at the caret, and Redo restores.
Edit Link then offers Remove Link with the saved destination, and Escape closes
it. With the reply docked, it clicks the
reader toolbar above it ([#1211](https://github.com/unwired-dev/product/issues/1211)):
**Folders** opens its menu, which Escape closes, and the read toggle flips while the
reply keeps its text. After relaunch, it checks that the
saved Draft reopens with that text, and Edit Link with its saved destination.
With Mail Assistance turned on in Privacy & Data, **Rewrite the message body** from
Writing tools ([#1898](https://github.com/unwired-dev/product/issues/1898)) shows the
synthetic rewrite with the kept link note and **Replace Text** in the accent tint.
Return adds a new line to the focused body, which closes the result, and
Undo removes it; Replace Text on a new rewrite makes the body the rewrite, and one
Undo restores the reply. After " at 9:30" is typed, the
rewrite reports one differing detail with its row and **Use Rewrite with Changes**;
the count line is one text element between the rewrite and the row
([#1902](https://github.com/unwired-dev/product/issues/1902)),
and Keep Original closes it with the reply unchanged. Both states are audited and
kept as `Writing tools W1` and `Writing tools W2` attachments. Option-Command-N opens a second Inbox with no
selection; Command-backtick, Shift-Command-0 and Command-W then move between and close
windows while the first window keeps its Draft. Expand then moves that saved
Draft into a New Message window, removes the overlay and omits Expand there;
closing that window with Save Draft brings the Draft back into the Inbox
window's overlay.
In that window, Send sits level with the window controls, and clicking the
Command Palette input there opens the palette.
When the palette first opens in the Inbox, and again in that window, the
journey compares window captures taken before and after opening it across the
panel's first rows and fails if too few points change, so a palette that only
exists for assistive technology fails
([#1573](https://github.com/unwired-dev/product/issues/1573)). Each open-palette
capture is kept as a `Command Palette open` attachment.
Unfinished recipient text keeps that window open after Command-W and cancels
Quit. Clearing it permits Command-W and the Inbox retains the Draft. Reopening
that Draft and expanding again permits Quit from the new guarded window, stopping
the app. This checks the regular editor's recipient guard
and successful save/close; failed or locked native saves and multiple guarded
windows remain deferred. The reply's body takes keyboard focus as it opens, so
the journey types into it without a click; opening the message still uses the
pointer here, and the [composer focus journey](#mac-composer-focus-journey)
opens, answers and sends one from the keyboard. The journey never
sends. Cut and Copy use
the desktop pasteboard. The journey restores its earlier contents only if
nothing has written to it since the journey's last Cut or Copy.

It runs XCTest's accessibility audit on the Inbox, Command Palette, Settings,
Privacy & Data, Language, the flagged link's sheet over the HTML reader, reader,
composer and Link Editor, and prints each issue as an `ACCESSIBILITY` JSON line
in `xcodebuild.log`. `knownAccessibilityGap` names the owner of each issue the
audits still report. These are AppKit's text Touch Bar, email or web addresses
used as labels, Private Cloud's row while Mail Assistance is off (an inactive
control), and the false "Label
duplicates role description" finding on the Link Editor hint, Private Cloud's
explanation and the Writing tools privacy note, sentences containing "text".
The contrast audit also flags text whose drawn pixels pass and text that is not
in front ([#1550](https://github.com/unwired-dev/product/issues/1550)). So a
flagged text that is not hittable counts as covered, one beneath a
UserNotificationCenter alert, such as another process's "quit unexpectedly" alert,
counts as covered by a system alert, as XCTest's hit test ignores other apps' windows
([#3820](https://github.com/unwired-dev/product/issues/3820)), one in the front window
outside its open sheet counts as dimmed by the sheet, and one wholly in the last
72pt of the message list counts as faded by the scroll edge under the search bar; all
four are audited on the screens where they are in front. Any other flagged text fails unless its
own capture is drawn at 4.5:1. Pixels that stand out from the capture's most
common colour by 1.1:1 are ink, and ink within 2.5pt along a line forms a word.
Every word's strongest pixel must reach 4.5:1 against its own backdrop, the most
common colour within 1pt of it. A thin stroke that never reaches its ink at 1x so
counts with its neighbours, while weaker text sharing the element, or text over
a different backdrop, is its own words. Text fainter than 1.1:1 is not found,
and a backdrop patch within 2.5pt of other text joins its words; no Mac text
draws over such a patch. The
`knownGap` field records the class or the weakest word's ratio. Any other issue fails
the journey; remove a gap once its owner fixes it. The AppKit Touch Bar's unlocated
`Parent/Child mismatch` exception covers only the Command Palette, reader and
composer audits observed on the Mac host, while a text input has keyboard focus. Retain each run's xcresult captures
with its log when investigating that exception. The journey launches the app in Light
appearance whatever the desktop's; `testKeyboardAndAccessibilityDark` runs the same
journey in Dark. Increase Contrast is not audited. The audits do not replace VoiceOver,
Full Keyboard Access or the [iPhone and iPad journey](#iphone-and-ipad-keyboard-and-accessibility-journey).

## Mac Mail Profile isolation journey

The `testMailProfileIsolation` journey uses the same `registration-performance`
`Testing` build and sign-in as the [performance journey](#mac-performance-journey)
([#1901](https://github.com/unwired-dev/product/issues/1901)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testMailProfileIsolation
```

In Settings › Profiles it adds a **Work** Profile and moves the Microsoft
mailbox into it from the Primary Profile. A second window switches to Work through
its Profile Switcher. The journey tiles the two windows side by side, each on its
own half of the screen, and checks they do not overlap; it skips on a display
narrower than 1560 points, where two windows cannot fit. Each lists its own
mailbox and an `update` message but not the other mailbox or its `update` messages;
other messages are not checked. Search for `update 003` in each finds only its own mailbox's message.
A Draft saved from Work's window appears there and not in the Primary Profile's.
A message sent from Work's window waits in its **Outbox** as `Sending soon` during
the Undo Send Window: the Inbox column does not list it, Work's sidebar offers
**Outbox** after Sent and opening it lists the message, while the Primary
Profile's window shows no Outbox. Once delivery takes it, the row leaves and
Work's window lists its Inbox again
([#1909](https://github.com/unwired-dev/product/issues/1909),
[#2421](https://github.com/unwired-dev/product/issues/2421)).
Moving the mailbox back restores its messages and the Draft to the Primary Profile
window. Each window's capture is kept as an attachment. Links are not covered.

`testMailProfileWithoutMailboxes` adds Work the same way and switches the only
window to it while it owns no mailbox
([#1538](https://github.com/unwired-dev/product/issues/1538)). The heading reads
`All Inboxes. No mailboxes`, the list shows **No Mailboxes** with its message and
no mailbox is listed. The window's capture is kept as an attachment and the
accessibility audit runs on it. **Manage Profiles…** opens Settings ›
Profiles. It sets Light; `testMailProfileWithoutMailboxesDark` runs it in Dark.

`testDockBadge` uses the same build and sign-in
([#2605](https://github.com/unwired-dev/product/issues/2605)). It chooses
**Unread in Inbox** from Settings › Notifications' **Dock badge** pop-up, requires that
exactly one Unwired Mail request appears after it, allows that notification request from its banner's **Options** menu with the keyboard, since that
menu is not in the accessibility tree, and waits for **Allowed**. It then chooses **Glass** from **New mail sound** and finds
the Primary Profile's **Badge and sound** switch
([#2811](https://github.com/unwired-dev/product/issues/2811)). The Settings capture is
kept as an attachment. It chooses Light in Settings › Appearance first;
`testDockBadgeDark` chooses Dark. The runner
cannot read a Dock tile's badge, so check the count from the shell during the run: the
Dock's `AXStatusLabel` on the run's `Mock` tile reads the scenario's unread Inbox count, 2.

`testBlockSender` uses the same build and sign-in
([#2141](https://github.com/unwired-dev/product/issues/2141)). It opens Gmail
update 001 and chooses **Block Sender…** from its sender's menu; the sheet asks
`Block sender001@example.invalid?` and **Block Sender** confirms it. Settings ›
Blocked Senders then lists the address as `0 since`, and selecting it and choosing
− leaves **No Blocked Senders**. The sheet and both Settings states are kept as
attachments. It sets Light; `testBlockSenderDark` runs it in Dark.

`testBlockDomain` uses the same build and sign-in
([#2817](https://github.com/unwired-dev/product/issues/2817)). From the same
sender's menu it chooses **Block Domain…**; Escape closes the sheet, and reopened it offers
`Block example.invalid`, which blocks the domain with its subdomains. After a
relaunch, Settings › Blocked Senders lists `example.invalid` as `With subdomains`, and selecting
it and choosing − leaves **No Blocked Senders**. A screen capture of the open
menu, the sheet and the listed Settings are kept as attachments. It sets Light; `testBlockDomainDark` runs it in
Dark.

`testMarkAsRead` uses the same build and sign-in
([#2829](https://github.com/unwired-dev/product/issues/2829)). It adds a Work
Profile in Settings › Profiles, then Settings › Reading shows a **Mark as Read**
pop-up for each Profile, **Immediately** for Primary Profile. It chooses
**After 2 seconds** for Work, and Escape closes Primary Profile's open menu without
changing it. Settings and a screen capture of the open menu are kept as
attachments. It sets Light; `testMarkAsReadDark` runs it in Dark.

`testSendNow` uses the same build and sign-in
([#2594](https://github.com/unwired-dev/product/issues/2594)). It writes a New
Message to `jordan@example.invalid`, opens Send's menu with a right click and
chooses **Send Now**. Within 8 seconds of the click, before a plain Send's
10-second Undo Send Window would end, the composer closes and the sidebar's
**Outbox** leaves. The menu and the window after Send Now are kept as attachments. It sets
Light; `testSendNowDark` runs it in Dark. The dimmed state while a file is still
being added is covered by Jest.

`testSendReminderChooseDateAndTime` uses the same build and sign-in
([#2980](https://github.com/unwired-dev/product/issues/2980)). It writes a New
Message's subject, opens Send's menu with a right click and chooses **Remind Me to
Send… › Choose Date and Time…**, after checking that the menu lists **Tomorrow
Morning**, **Next Week**, and **This Weekend** from Sunday to Thursday
([#3001](https://github.com/unwired-dev/product/issues/3001)). The popover opens
above Send with the time field at 08:00, and Escape closes it. **Expand** moves the Draft to its own window,
where the popover opens below the toolbar's Send and inside the window, and
Return sets the reminder, which the banner shows for tomorrow. The banner's
**Change › Choose Date and Time…**
opens it again at the stored time; choosing today in the calendar and an earlier
hour shows "That time has passed. Choose a later time." and dims **Set
Reminder**, and Escape closes it, keeping the reminder. Both popovers are kept as
attachments. It sets Light; `testSendReminderChooseDateAndTimeDark` runs it in
Dark. Choosing a day and a later time, Cancel and the check when Set Reminder is
pressed are covered by Jest.

`testPinThread` uses the same build and sign-in
([#2280](https://github.com/unwired-dev/product/issues/2280)). It opens Gmail
update 001 and chooses **Pin** in the reader's toolbar; the row then reads
`… Pinned` with its marker and the toolbar offers **Unpin**. After a relaunch the
row is still pinned, and **Unpin** removes both. The pinned window is kept as an
attachment. It sets Light; `testPinThreadDark`
runs it in Dark.

`testNewLabelPopover` uses the same build and sign-in
([#2459](https://github.com/unwired-dev/product/issues/2459)). It opens Gmail
update 001, resizes the window to 1,278 pt and then to 902 pt, where the toolbar
wraps, and at each width chooses **More › Labels › New Label…** and types
`Travel/Spain`. **Labels** stays inside the window at both widths. Each window
with the typed name is kept as an attachment, which shows no placeholder under
the name. It sets Light; `testNewLabelPopoverDark` runs it in Dark.

`testReaderMoveToSpam` uses the same build and sign-in
([#2814](https://github.com/unwired-dev/product/issues/2814)) and sizes the window to the
frames' 1280×800. It opens a Gmail message, whose
toolbar shows no Spam or Move to Inbox button, and chooses **Move to Spam** from More: the row leaves the
Inbox, the reader closes, and the toast above the search bar, not the list, says so with **Undo**,
which brings the row back. It moves it again, opens Spam and chooses **Not Spam**: **Undo** in the
toast returns the row to Spam, and **Not Spam** again returns it to All Inboxes. The open menus and
the toasts are kept as attachments. It sets Light; `testReaderMoveToSpamDark` runs it in Dark.

`testMessageZoom` uses the same build and sign-in
([#2808](https://github.com/unwired-dev/product/issues/2808)) and sizes the
window to the frames' 1280×800. In plain-text Gmail
update 001, **More › Message Zoom…** and View's zoom items are dimmed. In
formatted Gmail update 002, Command-= and Command-+ twice make it read 150%; its
panel then reads `Message zoom · 150%`. With the panel open, Command-+ makes it
175%, Command-− 150% and Command-0 100%; the panel's **Zoom In** makes it 115%
and **Actual Size** 100% again, which More then shows. The More menu, the panel
and the View menu are kept as attachments.
It sets Light; `testMessageZoomDark` runs it in Dark.

`testMessagePrint` uses the same build and sign-in
([#3449](https://github.com/unwired-dev/product/issues/3449)). With no message open,
**File › Print…** is dimmed. In formatted Gmail update 002, **More › Print…** opens the
system print panel as a sheet on the Inbox window; the panel looks for printers, so the
journey declines the system's local network prompt. While the panel is open File's
Print… is dimmed; **Cancel** closes it, and Command-P opens it again. The More menu and
both panels, whose preview shows the reader's header above the body, are kept as
attachments. The journey does not print. It sets Light; `testMessagePrintDark` runs it
in Dark.

`testMessageExportPDF` uses the same build and sign-in
([#3530](https://github.com/unwired-dev/product/issues/3530)). In formatted Gmail update
002, **More › Export as PDF…** opens the system save panel as a sheet on the Inbox window,
named after the subject. The journey goes to a folder of the runner's own and saves; the
PDF there must hold the subject. The More menu, the save panel and the PDF's first page are
kept as attachments. It sets Light; `testMessageExportPDFDark` runs it in Dark.

`testThreadReader` needs a `registration-thread` build
([#3322](https://github.com/unwired-dev/product/issues/3322)). It connects the
synthetic Google mailbox and sizes the window to the frames' 1280×800. Opening
Crew 6 shows the Thread newest first; the capture shows its mailbox line
counting six messages, and a second capture scrolls to Crew 5's compact header.
Opening Crew 3 shows its header in view below Crew 4's, and it stays in place
when the journey releases Crew 4's held body above it. All three readers are
kept as attachments. It sets Light; `testThreadReaderDark` runs it in Dark.

`testImapThreadReader`, on the same build
([#3768](https://github.com/unwired-dev/product/issues/3768)), also connects the
synthetic IMAP server in Settings › Email Accounts. Opening Lisbon weekend in its
Inbox shows the Thread from the saved mail: the Sent reply above the opened
message, both with their bodies, and the capture shows the mailbox line counting
two messages. It sets Light; `testImapThreadReaderDark` runs it in Dark.

On iPhone and iPad, the default Gmail registration journey
([#2166](https://github.com/unwired-dev/product/issues/2166)) long-presses the
open message's sender, chooses **Block Sender…**, and confirms
`Block rowan@example.invalid?` in the system alert. Settings › Blocked Senders
then lists the address as `0 since`. The journey then chooses **Block Domain…**
from the same menu ([#2816](https://github.com/unwired-dev/product/issues/2816)),
whose sheet `Block example.invalid` offers the domain with its subdomains, and
blocks it. Its two choices are system buttons
([#3155](https://github.com/unwired-dev/product/issues/3155)): the chosen one is
selected, a downward swipe released early from **example.invalid only** leaves the
choice, and a tap on it changes the rule to `Blocks @example.invalid only` before
the journey chooses the subdomains again. Settings › Blocked Senders lists the domain, **With subdomains**,
above the address; **Edit** switches to **Done** and back, and a swipe's
**Delete** on each leaves **No Blocked Senders**. Closing Settings returns to
the open message on iPad; iPhone reopens it from the Inbox. iPad opens Settings
through the Command Palette, as it does again after the relaunch
([#989](https://github.com/unwired-dev/product/issues/989)). Relaunched at the
largest accessibility text size
([#3301](https://github.com/unwired-dev/product/issues/3301)), and on iPad in
portrait and landscape, the sheet keeps its title, **Cancel** and **Block** in the
window and scrolls the sender, both choices, the rule and the footer into view
above **Cancel**; **Cancel** closes it, and **Block** in the last orientation
blocks the domain. After **Block Sender…** blocks the address again, Settings ›
Blocked Senders keeps the domain, its choices and the address in the window, a
swipe's **Delete** unblocks each in the last orientation, and the journey
relaunches at the default size. The first relaunch follows the reader's opening by
seconds, so on iPhone it may show the restored reader, from which the journey goes Back
to the Inbox ([#3407](https://github.com/unwired-dev/product/issues/3407)). The tap that
closes an open menu goes to the link in the rendered body on iPad, and on iPhone
to the dimmed top half above the Labels sheet
([#2781](https://github.com/unwired-dev/product/issues/2781)). The
alert, the sender menu, the Block Domain sheet, the list and its edit mode are
kept as attachments.

In the same message, each link below the body is a system button read as a link
([#3161](https://github.com/unwired-dev/product/issues/3161)): a tap asks in the
system alert, a long press on **garden plan** opens its menu (**Open Link** and
**Copy Link**) without following the link, and the menu's **Open Link** asks for
the same confirmation, which the journey cancels. The link list and its menu are
kept as attachments.

Back in that message, the journey chooses **Pin**
([#2343](https://github.com/unwired-dev/product/issues/2343)): from the
toolbar's last group on iPad and from the Reply sheet on iPhone; the reader then
offers **Unpin**. After a relaunch, which on iPhone first shows the restored reader and goes Back
([#3407](https://github.com/unwired-dev/product/issues/3407)), the row reads `… Pinned`, and **Unpin** in the
reopened reader removes the Pin. The pinned reader and the relaunched Inbox are
kept as attachments.

Before archiving that message, the journey chooses **Move to Spam**
([#2662](https://github.com/unwired-dev/product/issues/2662)): from More on iPad,
where it follows the read state, and from the Reply sheet on iPhone. The row
leaves the Inbox, **Undo** brings it back, and the journey reopens it to archive
and undo again. The menu or sheet listing **Move to Spam** is kept as an attachment,
and so is the archive's outcome with **Undo** in the glass toast above the search
bar ([#3141](https://github.com/unwired-dev/product/issues/3141)).

After its relaunch, that journey ends in Settings › Appearance
([#2210](https://github.com/unwired-dev/product/issues/2210)). Each choice row is a
system button, and the journey reads the chosen one by its selected trait
([#3154](https://github.com/unwired-dev/product/issues/3154)). System and
Comfortable are checked, and both footers show. Under System, the Inbox and
then Settings follow the device's appearance as the journey switches it. Light, with the device Dark,
then Dark, with the device Light, turn Settings and the Inbox light, then dark.
With Compact chosen, the Welcome row wraps its subject on iPad; on iPhone it fits
one line in both densities. After a relaunch the Inbox opens dark, and the row keeps
its height; iPad Portrait opens with Mailboxes hidden, so the journey shows them again
before it measures the row ([#989](https://github.com/unwired-dev/product/issues/989)). Settings still checks Dark and Compact. Choosing System and
Comfortable then returns the Inbox to the device's appearance and the row to its
Comfortable height. Each state is kept as an attachment.

`testAppearance` uses the same build and sign-in
([#2153](https://github.com/unwired-dev/product/issues/2153)). Settings ›
Appearance lists Light, Dark and System above its footer. Choosing Dark, then
Light, turns the corner of both the Settings and the Inbox window dark, then
light. After Dark is chosen again and the app relaunches, the Inbox window opens
dark, and the journey chooses System at the end. Both Settings states and the
relaunched Inbox are kept as attachments.

Before the relaunch it also checks the Message list group
([#2222](https://github.com/unwired-dev/product/issues/2222)): Preview lines
reads 1 line above its footer, and choosing 3 lines makes the Gmail update 001
row taller, which the relaunched Inbox and Settings keep. None makes the row
shorter than with one line, and 1 line restores its height before System is
chosen.

## Mac IMAP Spam and Trash folder journey

The `testImapSpamAndTrashFolders` journey and its `Dark` variant use the same
`registration-performance` `Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#1923](https://github.com/unwired-dev/product/issues/1923)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testImapSpamAndTrashFolders
```

Settings › Email Accounts first types an address at a
[catalogued provider](imap-mailboxes.md#catalogued-providers) into Other IMAP Account:
its servers are filled in and the found note shows, and clearing the address empties
them again ([#2176](https://github.com/unwired-dev/product/issues/2176)). It then connects the
[synthetic IMAP server](mock-mail-sessions.md), which marks no Spam or Trash folder,
and lists it under Spam and Trash Folders as not chosen. All Mail shows the
[not-included notice](imap-mailboxes.md) and leaves out its Inbox message. Choose
Folders… opens the sheet with nothing chosen and Save disabled; Escape cancels it. Choosing
Bulk Mail and Deleted Messages and pressing Return saves them. All Mail then lists the
Inbox message but not Spam's or Trash's. Settings names both folders, and Change…
opens them pre-filled; Escape keeps them. Both sheets pass an accessibility audit, and so do
the All Mail notice and Email Accounts behind them, audited without a sheet in front. Each
step's capture is kept as an attachment. VoiceOver speech is not covered.

## Mac mailbox row label journey

The `testSettingsMailboxRowLabels` journey uses the same `registration-performance`
`Testing` build and sign-in as the [performance journey](#mac-performance-journey)
([#2621](https://github.com/unwired-dev/product/issues/2621)). It connects two IMAP
mailboxes in Settings › Email Accounts and checks, in row order, that each row's Enter the
Password…, Remove… and Choose Folders… buttons name that row's own address to
accessibility, then checks again after a relaunch. VoiceOver speech is not covered.

## Mac sidebar connection problem journey

The `testSidebarConnectionProblem` journey and its `Dark` variant use the same
`registration-performance` `Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#2235](https://github.com/unwired-dev/product/issues/2235)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testSidebarConnectionProblem
```

Settings › Email Accounts connects the synthetic IMAP server with the password
`unreachable`, which it accepts at Connect and then cannot be reached with. The
connection's sidebar header then names the problem with its title and shows the
warning triangle; the connection was never listed, so its section has no folder rows.
The sidebar passes an accessibility audit. Clicking the header collapses the section
and the header still names the problem; clicking it again expands it. The expanded
and collapsed sidebars are kept as attachments. The Inbox row's unread count is
covered by the Mac Jest tests. VoiceOver speech is not covered.

## Mac Gmail pause journey

The `testGmailPaused` journey and its `Dark` variant run on a `Testing` build of
`registration-sync-status-paused`, in which Gmail returns HTTP 429 during history
backfill with the fixed retry time 2 July 2099, 12:20 UTC
([#2738](https://github.com/unwired-dev/product/issues/2738)). Run them on a Mac
whose time zone is off UTC at that instant, as Europe/Prague is:

```sh
UNWIRED_MOCK_SCENARIO=registration-sync-status-paused \
mise exec -- bun run --cwd apps/macos native:build Testing
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testGmailPaused
```

The journey signs in with Google and confirms the Recovery Key. The first history
page stays listed, and the sidebar's warning reads **Gmail paused, until** the retry
instant formatted in English for the Mac's time zone. Clicking it opens Sync Status
beside the sidebar, whose **Try Again** is unavailable beside **Available at** the
same time, above the footer naming this Mac. Escape closes it. The sidebar and the popover each pass an
accessibility audit and are kept as attachments. The capsule shown with a hidden
sidebar is covered by the Mac Jest tests.

## Mac Unsubscribe journey

The `testUnsubscribe` journey and its `Dark` variant run on a `Testing` build of
`registration-unsubscribe`, whose synthetic Gmail Inbox lists three
[one-click newsletters](mock-mail-sessions.md)
([#2988](https://github.com/unwired-dev/product/issues/2988)):

```sh
UNWIRED_MOCK_SCENARIO=registration-unsubscribe \
mise exec -- bun run --cwd apps/macos native:build Testing
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testUnsubscribe
```

The journey signs in with Google, confirms the Recovery Key and sizes the window to the
frames' 1280×800. It opens each newsletter, checks that the banner counts its one message
in this Inbox in the last 30 days, waits for **Unsubscribe…** to be enabled, clicks it,
confirms in the popover and waits for the outcome
([#2967](https://github.com/unwired-dev/product/issues/2967)): sent for Trail Notes,
failed for Market Weekly and uncertain for City Bulletin. It captures the banner, the
confirmation and each outcome, named with the appearance, for the
[design judge](agents/design-judge.md).

## Mac Edit Favorites journey

The `testEditFavorites` journey and its `Dark` variant use the same
`registration-performance` `Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#2593](https://github.com/unwired-dev/product/issues/2593)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testEditFavorites
```

Edit Favorites… in the Favorites header's context menu shows the editable list with
**Done**, which passes an accessibility audit. Clicking Spam hides it, and dragging
Trash's handle two rows up moves it above Spam and All Mail. After Done the sidebar
lists All Inboxes, Sent, Archive, Trash and All Mail, and after Quit and a relaunch
it lists them again. Edit mode, the edited list and the relaunched sidebar are kept as
attachments. The Move Up and Move Down actions and Command-Option-Up and Down are
covered by the Mac Jest tests, and the Private Sync merge by the mail-core tests.
Space and Return, VoiceOver speech and keyboard focus after a move are not covered.

## Mac Trusted Devices journey

The `testTrustedDevices` journey and its `Dark` variant run on a
`registration-revocation` or a `registration-enrollment` `Testing` build
([#2800](https://github.com/unwired-dev/product/issues/2800)):

```sh
UNWIRED_MOCK_SCENARIO=registration-revocation \
mise exec -- bun run --cwd apps/macos native:build Testing
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testTrustedDevices
```

With `registration-revocation` it signs in with Google, connects the other Google
mailbox, confirms the Recovery Key and opens Settings, which shows Account & Devices.
There the rows list the Mac in hand, read as one element
**Mac, This device, Current Device, This Mac**, and the synthetic iPad, which has not
reported its kind, read as **iPad, Added …**, under the
footer the approved frames draw. With `registration-enrollment` the synthetic iPad
approves this Mac instead, and its row, with the iPad's symbol, reads
**iPad, iPad, Last active …** from the activity report the fixture holds. No row's
title, second line or **Current Device** is read as an element of its own. The Mac in
hand's row opens its detail, which offers no Remove. Command-[ returns to the row, and
Down Arrow and Space open the iPad's detail
([#2805](https://github.com/unwired-dev/product/issues/2805)). Its **Remove iPad** asks
in a sheet, which **Cancel** closes, and **Back** returns to the list. With
`registration-revocation` it then removes the iPad: the detail shows the new Recovery
Key, refuses four other characters and, with the last four, returns to Account &
Devices without the iPad. Each state is kept as an attachment named with the appearance. The Mac Jest
tests cover the rows' labels for a device that reported its activity today or earlier,
and each detail's fields.

## Mac Recovery Key actions journey

The `testRecoveryKeyActions` journey and its `Dark` variant run on a
`registration-revocation` `Testing` build
([#2807](https://github.com/unwired-dev/product/issues/2807)). After Google sign-in
the Save your Recovery Key step shows **Copy** and **Print…** under the key. Copy puts
exactly the key on the pasteboard, marked concealed, and the line beneath says so.
Print… opens the system print panel as a sheet, where Cancel closes it; the panel
looks for printers, so the journey declines the system's local network prompt.
**Confirm Recovery Key** without the last four characters then still refuses, with the
key shown. The window after Copy, the print panel and the window after it are kept
as attachments named with the appearance. The pasteboard's earlier contents are restored
afterwards. The journey does not print, wait out the two minutes, or check that
another device cannot paste the key.

## Mac composer recovery journey

The `testComposerRecoveryAfterForceQuit` journey uses the same
`registration-performance` `Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#2406](https://github.com/unwired-dev/product/issues/2406)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testComposerRecoveryAfterForceQuit
```

A New Message gets a recipient, a subject, body text and a pasted file
attachment. Five seconds later, past the composer's 2-second journal delay and
without a save, the journey ends the app with `SIGKILL` and relaunches it. The
Inbox asks **Recover unsaved message?** with only **Your unsaved changes were
kept on this device.**, **Restore** and **Discard**. Restore opens the composer
with the same recipient, subject, body and attachment. A second force quit
offers the record again, Discard removes it, and a third launch offers nothing.
The offer and the restored composer are kept as attachments. The
[iPhone and iPad journey](#iphone-and-ipad-composer-recovery-journey) checks the
same there. Neither covers the record's removal on sign-out, account removal or a
Product Account change, which [#1989](https://github.com/unwired-dev/product/issues/1989)
still needs.

The `testDraftEditorRecoveryAfterForceQuit` journey checks the same for the Draft
editor page ([#2933](https://github.com/unwired-dev/product/issues/2933)) in the
`registration-draft-editor` `Testing` build that the
[Draft editor evaluation](draft-editor-evaluation.md) describes:

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testDraftEditorRecoveryAfterForceQuit
```

After signing in, a New Message gets a subject and body text typed into the page.
Five seconds later the journey force quits and relaunches the app, and **Restore**
reopens the page with the same subject and body. A second force quit offers the
record again, Discard removes it, and a third launch offers nothing. The restored
page is kept as an attachment.

## Mac Draft editor Inline Image journey

The `testDraftEditorInlineImage` journey runs the Draft editor page's Inline
Image steps in the same `registration-draft-editor` `Testing` build
([#2948](https://github.com/unwired-dev/product/issues/2948)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testDraftEditorInlineImage
```

After signing in, a New Message gets two words with the caret between them, then
**Insert Image…** chooses a PNG the journey wrote beside the mock copy, through
the system open panel's Go to Folder. The page shows the image between the words
with its native thumbnail. The row's **Image Size** submenu shows it at **Small**,
320 points wide, then at **Large**, fitted to the body, each with the picture's
aspect ratio, and **Original** returns it to its thumbnail size
([#3469](https://github.com/unwired-dev/product/issues/3469)). **Attach Instead**
and **Show Inline** from the row's context menu convert it, two **Undo** and two **Redo** step through both
conversions, and after **Save**, a relaunch and reopening the image is still
between the words with its thumbnail. The inserted image, the image at **Small**
and **Large**, the context menu, the Attachment and the reopened Draft are kept as
attachments.

## Mac Draft editor file drop journey

The `testDraftEditorFileDrop` journey uses the same build
([#2950](https://github.com/unwired-dev/product/issues/2950)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testDraftEditorFileDrop
```

After signing in, a New Message gets body text. The journey writes `drop-note.txt`
to a new folder in the test runner's temporary folder, shows it in Finder, moves
Finder's window below the page and drags the file's row onto the body. The file
becomes an Attachment whose bytes verify, and the body keeps its text and no image.
It then drags `subject-note.txt` onto **Subject**, outside the page: that file becomes
an Attachment too, `drop-note.txt` stays listed once, and Subject and the body are
unchanged ([#3890](https://github.com/unwired-dev/product/issues/3890)).
After **Save**, a relaunch and reopening the Draft, both Attachments are still listed.
The dropped and reopened page are kept as attachments; the journey closes its Finder
window and removes the folder.

## Mac Draft editor Send menu journey

The `testDraftEditorSendReminder` journey uses the same build
([#3424](https://github.com/unwired-dev/product/issues/3424)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testDraftEditorSendReminder
```

After signing in, a New Message gets a Subject. A right click on **Send** opens the
Send menu with **Send Now**, and **Remind Me to Send…** › **Tomorrow Morning**
saves the Draft and keeps the page open with the reminder's banner; **Remove
Reminder** removes it. The menus, the banner and the page after the removal are
kept as attachments. It sets Light; `testDraftEditorSendReminderDark` runs it in
Dark.

## Mac Draft editor New Message return journey

The `testDraftEditorNewMessageReturn` journey uses the same build
([#3899](https://github.com/unwired-dev/product/issues/3899)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testDraftEditorNewMessageReturn
```

After signing in, a New Message gets a Subject and body text, and **Expand** moves
it into its New Message window. Command-W there asks **Save this Draft?**, and
**Cancel** keeps the window. With another Draft typed in the Inbox window, **Save
Draft** asks there to save that Draft first; **Cancel** leaves both Drafts in place
and typing goes back to the New Message window's body. **Save Other Draft and
Return** then closes the New Message window, and its Draft, page body included,
opens in the Inbox window, and the other Draft reopens with its body. The
question sheets and the returned Draft are kept as attachments. It sets Light;
`testDraftEditorNewMessageReturnDark` runs it in Dark.

## Mac Draft editor opening focus journey

The `testDraftEditorOpeningFocus` journey uses the same build
([#3878](https://github.com/unwired-dev/product/issues/3878)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testDraftEditorOpeningFocus
```

After signing in, New Message opens with **To** focused. It is addressed, given a
subject and saved; reopened with its recipient, the Draft has its page body focused
once the page is ready, so text typed with no click lands there. Forward then opens
with **To** focused. The scenario's synthetic messages have no `From` in their full
format, so a reply there has no recipient and focuses **To**; the saved Draft stands
in for an addressed reply. The New Message with **To** focused and the typed
reopened Draft are kept as attachments.

## Mac Slash Command Menu journey

The `testSlashCommandMenu` journey and its `Dark` variant use the same
`registration-performance` `Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#2789](https://github.com/unwired-dev/product/issues/2789)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testSlashCommandMenu
```

A New Message body gets `Hi`, a new line and `/`, which opens the Basic Blocks
under it. Typing `he` leaves the three headings; Down Arrow and Return set
Heading 2, which the **Text style** pop-up shows, and remove the query. After
typing, two Command-Z take back the typing and then restore `/he` as a
paragraph. The open and filtered menus are kept as attachments.

The journey first turns Mail Assistance on in Privacy & Data, so the menu also
lists Insert and the Writing tools
([#2791](https://github.com/unwired-dev/product/issues/2791)). On a new last line
nine Down Arrow presses reach **Insert Image…**, a tenth **Generate a Draft…**, and
typing `im` filters to Insert Image…. On another new line eighteen reach **Make
More Neutral**, typing `sho` filters to **Shorten Text**, and Return removes the
query and runs it on the body through the build's synthetic model, whose review
panel opens. Once that panel closes, one **Undo** restores `/sho`. On a last new line
fourteen Down Arrow presses reach **Translate to…**
([#2999](https://github.com/unwired-dev/product/issues/2999)), `tra` filters to it, and
Return removes the query and opens the languages. Escape there leaves the body as it
is; chosen again, German translates the whole body, which the result replaces until
one **Undo**. The captures
"Slash Command Menu Insert", "… Insert and Writing tools", "… Insert filtered", "…
Writing tools", "… Writing tools filtered", "Shorten Text from the Slash Command
Menu", "Translate to… in the Slash Command Menu", "Translate to… filtered",
"Languages from Translate to…" and "Translation from Translate to…" are named with
the appearance. Jest covers Translate to… with an empty and an over-limit body, and Attach File… and Insert Image…
with their open panel.

`testDraftEditorSlashCommandMenu` and its `Dark` variant run the same menu in the
Draft editor page ([#3010](https://github.com/unwired-dev/product/issues/3010)) on
the `registration-draft-editor` `Testing` build that the
[Draft editor evaluation](draft-editor-evaluation.md#run-the-evaluation) describes.
After signing in, a New Message body gets `Hi`, a new line and `/`, which opens
the Basic Blocks under the `/` and right of it. Typing `he` leaves the three
headings; Down Arrow and Return set Heading 2, which the **Text style** pop-up
shows, and remove the query. After typing, two Command-Z take back the typing and
then restore `/he` as a paragraph without opening the menu. A `/` on the next line
opens it again, Escape closes it, and typing on keeps it closed. With Mail
Assistance on, `/sho` on another line filters to **Shorten Text**, and Return
removes the query and opens the synthetic model's review panel. After that panel,
`/tra` and Return open the languages, and the German translation replaces the whole
body ([#2999](https://github.com/unwired-dev/product/issues/2999)). The captures
"Draft editor page Slash Command Menu", "… filtered", "Heading 2 from the Draft
editor page Slash Command Menu", "… Writing tools filtered", "Shorten Text from
the Draft editor page Slash Command Menu" and "Translation from the Draft editor page
Slash Command Menu" are named with the appearance.

## Mac list indent journey

The `testListIndent` journey and its `Dark` variant use the same
`registration-performance` `Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#2597](https://github.com/unwired-dev/product/issues/2597)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testListIndent
```

A New Message body gets a two-item bulleted list with the caret in the second
item. The format bar's **Outdent** is off and **Indent** on. Command-] nests the
item one level and **Format › Increase Indent** a second; at the third level
Indent and Increase Indent are off and Decrease Indent on. One Command-Z takes
back one level, then Shift-Tab, Tab and Command-[ move the item out, in and out.
The captures "List Indent" and "List Indent third level" are named with the
appearance. Indenting several selected items and sent HTML are covered by the
mail-core tests.

`testDraftEditorListIndent` and its `Dark` variant check the same in the Draft editor
page ([#3261](https://github.com/unwired-dev/product/issues/3261)) on the
`registration-draft-editor` `Testing` build that the
[Draft editor evaluation](draft-editor-evaluation.md#run-the-evaluation) describes.
**Outdent** and **Indent** are off in a paragraph, and the item's text moves in with its
level. The captures "Draft editor page List Indent" and "Draft editor page List Indent
third level" are named with the appearance. Several selected items, table cells and the
Slash Command Menu's Tab are covered by the page tests.

## Mac Archive, Delete and Pin keys journey

The `testArchiveDeleteAndPinKeys` journey uses the same `registration-performance`
`Testing` build and sign-in as the [performance journey](#mac-performance-journey)
([#3444](https://github.com/unwired-dev/product/issues/3444)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testArchiveDeleteAndPinKeys
```

With Gmail update 001 open, Shift-L turns the reader's Pin into Unpin and back,
and E archives it: its Archived notice shows and its row leaves the list. Delete
moves the opened Gmail update 002 to Trash the same way. With Gmail update 003
open and the search field focused, typing ee and Delete leaves e in the field and
the message open. Other windows and actions the reader does not offer are covered
by Jest.

## Mac bulk selection journey

The `testBulkSelection` and `testBulkSelectionDark` journeys use the same `registration-performance`
`Testing` build and sign-in as the [performance journey](#mac-performance-journey)
([#3527](https://github.com/unwired-dev/product/issues/3527)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testBulkSelection
```

In All Inboxes, Select starts selecting. A click selects Gmail update 001 and
Shift-click on Gmail update 002 selects the three rows from one to the other,
Outlook update 001 between them. Command-A selects every listed message, so
Select All leaves the subtitle, and Done ends selecting. Selecting the same
three again and choosing the toolbar's Archive asks both mailboxes for their
parts: Archived 3 Messages shows, the rows leave the list, and Command-Z returns
all three. With the same three selected again, Shift-L pins their Threads and ends
selecting, and pressed on them again unpins them; E archives them and Delete moves
them to Trash, each with its one toast that Command-Z undoes
([#3746](https://github.com/unwired-dev/product/issues/3746)). The captures "Bulk Selection", with three selected, and "Bulk Undo"
are taken in the frames' 1280×800 window and named with the appearance. The Mac
window suite covers the toast's Undo button, the count and Undo another window
shows, a mailbox leaving the Profile withdrawing that Undo, and Pin and Unpin
keeping selected the Threads storage refuses. The mail-core bulk selection suite
covers Mark as Read and a change a connection cannot make. No journey covers
them.

## Mac Keyboard Shortcuts journey

The `testKeyboardShortcuts` and `testKeyboardShortcutsDark` journeys use the same
`registration-performance` `Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#3694](https://github.com/unwired-dev/product/issues/3694)):

```sh
status=0
for journey in testKeyboardShortcuts testKeyboardShortcutsDark; do
  mise exec -- bun run --cwd apps/macos test:native \
    "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
    "$journey" || status=1
done
test "$status" -eq 0
```

At the frames' 1280×800 size, the open Help menu is captured as "Help menu" and
the sheet it opens as "Keyboard Shortcuts", each with the appearance. While it is open, Help offers the item
disabled. Escape closes it, and so does Done after it opens again.

## Mac All Inboxes and Search shortcuts journey

The `testAllInboxesAndSearchShortcuts` journey uses the same
`registration-performance` `Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#3437](https://github.com/unwired-dev/product/issues/3437)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testAllInboxesAndSearchShortcuts
```

After Sent is chosen in the sidebar, Command-1 selects All Inboxes again.
Command-F gives the search field keyboard focus, and `jk` typed next lands in
it. The View menu shows no All Inboxes item.

## Mac Send shortcut journey

The `testSendShortcut` journey uses the same `registration-performance`
`Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#3440](https://github.com/unwired-dev/product/issues/3440)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testSendShortcut
```

In a New Message with a subject but no recipient, Send is unavailable and
Command-Return leaves the Draft open; the File menu shows no Send item. Once
`jordan@example.invalid` is added, Command-Return with Subject focused closes the
composer, and the sidebar's **Outbox** holds the message for its Undo Send Window.

The `testDraftEditorSendKey` journey checks the same key in the Draft editor
page's body, in a `registration-draft-editor` `Testing` build
([#3880](https://github.com/unwired-dev/product/issues/3880)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testDraftEditorSendKey
```

After signing in, a New Message gets `petra@example.invalid` and a Subject. In
the focused page body, Return starts a second paragraph, and Command-Return then
closes the page; the sidebar's **Outbox** holds the message for its Undo Send
Window.

## Mac Don’t Suggest This Address journey

The `testDontSuggestAddress` journey uses the same `registration-performance`
`Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#3732](https://github.com/unwired-dev/product/issues/3732)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testDontSuggestAddress
```

In a New Message, typing `jo` in To suggests Jordan Lee from recent mail.
Control-clicking that row opens a menu with **Don’t Suggest This Address** and
**Copy Address**, which it attaches as a screen capture. Choosing Don’t Suggest
This Address removes the row while To keeps `jo` and its focus: typing `r`
continues the entry. `testDontSuggestAddressDark` runs it in Dark.

## Mac Remove domain recipients journey

The `testRemoveDomainRecipients` journey uses the same
`registration-performance` `Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#3779](https://github.com/unwired-dev/product/issues/3779)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testRemoveDomainRecipients
```

A New Message gets `petra@example.invalid` in To and two `kestrel.studio`
addresses in Cc. Control-clicking the first Cc token opens a menu with
**Remove “kestrel.studio” Recipients…**, attached as a screen capture; choosing
it opens the review sheet, attached as a window capture. **Remove 2** takes
both Cc tokens away and leaves Petra in To, and Undo brings them back.
`testRemoveDomainRecipientsDark` runs it in Dark.

## Mac response shortcuts journey

The `testResponseShortcuts` journey uses the same
`registration-performance` `Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#3442](https://github.com/unwired-dev/product/issues/3442)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testResponseShortcuts
```

With a message open, R opens a Reply whose Subject starts with "Re: ". Then
R, Shift-R and F pressed one by one in the search field type `rRf` there and
start no other response.

## Mac open row menu journey

The `testOpenRowMenu` journey uses the same
`registration-performance` `Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#3984](https://github.com/unwired-dev/product/issues/3984)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testOpenRowMenu
```

With a message open, Control-clicking its row shows Reply, Reply All, Forward,
Archive, Move to…, Pin and Delete, captured as "Open row menu" for the design
judge against the Context — Row frames. Choosing Reply All opens a Reply whose
Subject starts with "Re: ". `testOpenRowMenuDark` runs it in Dark.

## Mac composer focus journey

The `testComposerOpeningFocus` journey uses the same
`registration-performance` `Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#3734](https://github.com/unwired-dev/product/issues/3734)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testComposerOpeningFocus
```

New Message gives **To** keyboard focus. J, R, typing and Command-Return then
answer the first message without the pointer, sending the reply to the
**Outbox**. F gives the Forward's **To** focus, and a Reply from the Command
Palette focuses its body; after Close and Save, the reopened Draft focuses its
body again.

## Mac Next Message journey

The `testNextAndPreviousMessage` journey uses the same `registration-performance`
`Testing` build and sign-in as the [performance journey](#mac-performance-journey)
([#3436](https://github.com/unwired-dev/product/issues/3436)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testNextAndPreviousMessage
```

With no selection, View's **Next Message** and **Previous Message** are available, K
selects nothing and J selects one message row. J selects another, K the first again,
and the menu's Next Message the second. Twelve more presses of J each leave the selected
row above the floating search bar. After a click into the Inbox search field,
typing j and k enters "jk" there and both items are unavailable. With "update"
typed there, Down opens a result and Down again the next, Up returns to the first,
and the field keeps its text and caret: the next character lands after it
([#3745](https://github.com/unwired-dev/product/issues/3745)). The list's ends
and events for another window are covered by Jest.

## Mac Extend Selection journey

The `testExtendAndClearSelection` journey uses the same `registration-performance`
`Testing` build and sign-in as the [performance journey](#mac-performance-journey)
([#3576](https://github.com/unwired-dev/product/issues/3576)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testExtendAndClearSelection
```

J twice opens the second message row. Shift-Down then starts selecting with it
and the row below ("2 Messages Selected", Done in the title row). Shift-Up
extends from that lower row, so the open message adds nothing, and a second
Shift-Up adds the first row ("3 Messages Selected"). With the Command Palette
open (Command-K), Escape closes the palette and selecting goes on; Escape then
ends selecting, so Select returns. In the search field, once "003" narrows the list to its results
with Select, Shift-Down leaves the field's text and starts no selection. The list's
ends, the first or last row without an open message, repeated keys and the
window's report of selecting are covered by Jest.

## Mac Move to… shortcut journey

The `testMoveShortcut` journey uses the same `registration-performance`
`Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#3446](https://github.com/unwired-dev/product/issues/3446)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testMoveShortcut
```

With a message open, V opens the Command Palette at "Choose a folder" with
keyboard focus and the Travel folder row drawn in its virtualized list
([#3687](https://github.com/unwired-dev/product/issues/3687)); Escape goes back to "Type a command" and a second Escape closes
it. Then v pressed in the search field types `v` there and opens no folder choice.

## Mac composer signature journey

The `testComposerSignature` journey and its `Dark` variant use the same
`registration-performance` `Testing` build and sign-in as the
[performance journey](#mac-performance-journey)
([#3366](https://github.com/unwired-dev/product/issues/3366)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testComposerSignature
```

Settings › Signatures gives the Microsoft mailbox a two-line signature, which a New
Message starts with under "Signature for casey@example.invalid". The journey expands
the Draft into its New Message window, which the #850 frames draw, finds each
signature by its text and checks that the text view carries its VoiceOver label,
"Signature for …" and, once edited, "Edited signature". Changing From to
the Gmail mailbox, which has none, removes it, and one Command-Z restores From and
the signature. Once the Gmail mailbox has a signature too, changing From swaps it
in, and Command-Z restores the two-line signature at its first frame. Tab, or Down Arrow from the body's last line, moves from the body into the
signature, and Shift-Tab returns. After the signature is edited, changing From
keeps it under "Edited signature" and offers **Replace Signature** and **Keep Edited Signature**; Keep closes the
banner. Last, Settings › Signatures saves a four-line Microsoft mailbox signature,
taller than its editor's minimum height; after Settings reopens, **Delete** empties
the editor, which shrinks back to that height. The captures "S1 Signature inserted", "S2 From changed, signature swapped",
"S3 Edited signature kept" and "S4 Identity without signature" are named with the
appearance, after the #850 frames. The unreadable signature (S5) has no mock
session, so Jest covers it.

## Mac template settings journey

The `testTemplateSettings` journey and its `Dark` variant use the same
`registration-performance` `Testing` build and sign-in as the
[performance journey](#mac-performance-journey), without its Gmail mailbox
([#3739](https://github.com/unwired-dev/product/issues/3739)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testTemplateSettings
```

Settings › Templates first says No templates. New Template names Lease follow-up,
Pilot follow-up and Out of office in its sheet, and each opens once stored. The
journey writes the Pilot follow-up of the #1714 M1 frame into its subject and body
and ends the body with My Name from Insert Variable. Choosing Signatures then asks
whether to save the changes, and Cancel stays. After Save Template, choosing another
template leaves without asking, and the Pilot follow-up opens again with its saved
subject. A further change then meets Quit, which asks too; Don't Save closes Settings
and the app quits. The captures "No templates", "New Template", "M1 Insert Variable", "Save
changes question" and "M1 Templates" are named with the appearance.

## Mac Manage Templates journey

The `testManageTemplates` journey and its `Dark` variant use the same
`registration-performance` `Testing` build and sign-in as the
[performance journey](#mac-performance-journey), without its Gmail mailbox
([#3987](https://github.com/unwired-dev/product/issues/3987)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testManageTemplates
```

A New Message saves the frames' three templates through New Template from This
Message…: Lease confirmation and Out of office with their subjects, and Shipping
address with none. The Templates menu then lists them above New Template from This
Message… and Manage Templates…, captured as "Templates menu" for the design judge
against the Templates menu frames. Manage Templates… opens Settings at Templates
with Lease confirmation open, and the Draft stays open.

## Mac connection colors journey

The `testConnectionColors` journey and its `Dark` variant use the same
`registration-performance` `Testing` build and setup as the
[performance journey](#mac-performance-journey)
([#3802](https://github.com/unwired-dev/product/issues/3802)):

```sh
mise exec -- bun run --cwd apps/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testConnectionColors
```

It first captures Settings › Accounts with both mailboxes in the Primary Profile, one
card of two rows. It drags the Microsoft row, added first, onto the Gmail row's place, so
Microsoft moves below it there and in the Inbox sidebar, and captures "M1 Accounts, reordered". **Use
Standard Order**, which the synthetic Convex refuses once, keeps that order and shows the
toast "The accounts couldn’t be reordered", captured as "M2 Order, save failed"; **Try
Again** returns Microsoft above Gmail
([#3891](https://github.com/unwired-dev/product/issues/3891)). It then creates a Work Profile and moves the Microsoft mailbox there,
so Settings › Accounts lists both Profiles, each account without a color. It chooses Blue for the
Gmail mailbox from its pop-up's AppKit menu, then Teal, which the session's synthetic
Convex refuses once: the row stays Blue and the M2 toast says "Couldn’t save Teal. Gmail
stays Blue." **Try Again** saves Teal. The journey then closes Settings over the Inbox,
whose Gmail unread dots are Teal. The captures "M1 Accounts, one Profile", "M1 Accounts", "M1 Color menu", "M2 Color,
save failed" and "Teal unread dots" are named with the appearance.

## Mac Draft editor page journey

In the `registration-draft-editor` `Testing` build, `testIndependentWindowsCloseReopenAndQuit`
runs the [Draft editor evaluation](draft-editor-evaluation.md) journey instead;
that guide has the build and run commands. Its last part
([#2938](https://github.com/unwired-dev/product/issues/2938)) relaunches the app,
opens the saved Draft in two windows and appends different text in each. The first
window saves. The second window's close button asks; **Cancel** keeps the window
and its text, and **Save** closes it and keeps its version as a conflicting copy.
After a relaunch, each Draft holds the saved body and only its own window's text.

## iPhone and iPad Unsubscribe journey

The Expo native journey for a `registration-unsubscribe` Release build connects the
synthetic Gmail mailbox ([#2985](https://github.com/unwired-dev/product/issues/2985)).
Build it as in [Mock Mail Sessions](mock-mail-sessions.md) with
`UNWIRED_MOCK_SCENARIO=registration-unsubscribe` and run it once per appearance
(`UNWIRED_APPEARANCE=light`, then `dark`), as the
[IMAP folder journey](#iphone-and-ipad-imap-spam-and-trash-folder-journey) does.
It first adds the synthetic Microsoft mailbox in Settings › Email Accounts, opens
Field Notes' newsletter, checks that its banner counts its one message the same way
([#3581](https://github.com/unwired-dev/product/issues/3581)) and captures it.
It then opens each Gmail newsletter, checks that the banner counts its one message in this Inbox
in the last 30 days ([#3555](https://github.com/unwired-dev/product/issues/3555)),
presses the banner's **Unsubscribe…**, confirms in the
system alert and waits for the outcome: sent for Trail Notes, failed for Market
Weekly and uncertain for City Bulletin. On iPad it runs in landscape, as the frames
are drawn. It captures the banner, the confirmation and each outcome, named with
the appearance, for the [design judge](agents/design-judge.md).

## iPhone and iPad IMAP Spam and Trash folder journey

The Expo native journey for a `registration-imap-folders` Release build signs in
with Apple, connects the Gmail mailbox and confirms the Recovery Key
([#1928](https://github.com/unwired-dev/product/issues/1928)). Build it as in
[Mock Mail Sessions](mock-mail-sessions.md) with
`UNWIRED_MOCK_SCENARIO=registration-imap-folders` and run it once per appearance:

```sh
UNWIRED_APPEARANCE=light mise exec -- bun run --cwd apps/mobile test:native \
  "$PWD/artifacts/mock-mail/DerivedData/Build/Products/Release-iphonesimulator/UnwiredMail.app"
```

Run it again with `UNWIRED_APPEARANCE=dark`. Without a device type the runner runs iPhone 18 Pro
and then iPad Pro 11-inch (M5); pass one, such as
`com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5-12GB`, after the app to run a single
device.

It then checks the steps of the [Mac journey](#mac-imap-spam-and-trash-folder-journey)
on iPhone and iPad, including the catalogued provider's filled-in servers and found note
([#2189](https://github.com/unwired-dev/product/issues/2189)) and the SMTP **Security** pop-up, whose system
menu changes it to **STARTTLS** and back ([#3162](https://github.com/unwired-dev/product/issues/3162)). The focused
**Email address** and **Password** fields stay above the software keyboard, and **Connect** is
scrolled above it and tapped while the keyboard is open
([#3090](https://github.com/unwired-dev/product/issues/3090)). It differs from the Mac journey as follows. Settings names the connection's folders
as the iPhone row's value and as the iPad row's summary beside its button. Close
dismisses the sheet and Save saves it; the iPhone row opens the sheet from Settings,
the iPad row's Change… button does. Each step's capture is named with the
appearance, for comparison with the approved frames; they include onboarding's and
IMAP setup's provider lists, whose rows are system buttons
([#3139](https://github.com/unwired-dev/product/issues/3139)). VoiceOver speech is not covered.
On iPhone, the new connection's Enter the Password… and Remove… are full-width rows
below its address, and Email Accounts passes an accessibility audit
([#1929](https://github.com/unwired-dev/product/issues/1929)).

Once the connection joins All Mail, its message's **Folders** lists the connection's folders
([#2902](https://github.com/unwired-dev/product/issues/2902)), with its own Inbox selected and
unavailable: in the system popover on iPad, which one tap outside and Command-period, UIKit's
Escape, each close, and in the system Move sheet on iPhone, which **Close** and a downward swipe
each close. Before the first close the picker turns to Landscape and back to Portrait, and after
each turn it is still shown with its folders, and on iPhone **Close**, in reach
([#2931](https://github.com/unwired-dev/product/issues/2931)). On iPhone the sheet then opens
again, and "bulk" is typed into its search at the sheet's foot: the other folders, the selected
Inbox among them, leave the list, and the search field and **Move to Bulk Mail** stay above the
software keyboard ([#2943](https://github.com/unwired-dev/product/issues/2943)).
**Move to Bulk Mail** then requests the move: the reader closes and the list reports
**Moved: “Welcome to IMAP”.** at once, before the server answers. The synthetic server discards
moves, so what the server keeps is left to the mail-core IMAP organize tests. The captures
"Folders popover" or "Move sheet", the same in Landscape, on iPhone "Move sheet search", and "Moved
to Spam" are named with the appearance.

On iPhone it then opens Morgan Lee's **Conference recording**, which is larger than a
message read allows ([#2942](https://github.com/unwired-dev/product/issues/2942)). The
reader says **This message is too large to open on this device.**, so it offers no Reply
sheet and keeps **More**, which opens the system menu
([#2158](https://github.com/unwired-dev/product/issues/2158)): Pin, Mark as Unread, Move to
Spam and Move to…, then Delete. A tap beside the menu closes it without a change; **Mark as
Unread** then makes the menu offer **Mark as Read**. The captures "More menu" and "More menu
after Mark as Unread" are named with the appearance.

Settings › Signatures then lists the IMAP Sending Identity with None
([#2059](https://github.com/unwired-dev/product/issues/2059)). Its row is a system button
that carries the selected trait once chosen
([#3165](https://github.com/unwired-dev/product/issues/3165)). Its signature is typed,
made bold and stored when the editor is left; the row shows its first line, Delete
clears it, and the list passes an accessibility audit.

Finally it connects a second IMAP account whose password the synthetic server then
refuses ([#2243](https://github.com/unwired-dev/product/issues/2243)). On iPad the
connection's sidebar header names the problem, its Inbox row does not, and the All
Inboxes subtitle ends in **IMAP needs sign-in**; on iPhone the header names it too, the
Inbox row does not, and a banner above the folders offers **Enter the Password…**
([#2099](https://github.com/unwired-dev/product/issues/2099)). Each is captured with the
appearance. On iPhone a short drag that starts on the banner's system button and comes to rest
fires nothing, and a tap opens Email Accounts; relaunched at the largest text size, the button
stays within the window and is captured again
([#3147](https://github.com/unwired-dev/product/issues/3147)).

## iPhone and iPad template settings journey

`testTemplateSettings` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testTemplateSettings`
([#3790](https://github.com/unwired-dev/product/issues/3790)). It connects the synthetic Gmail
mailbox and opens Settings › Templates, which first says No templates; iPad shows Settings in
landscape, as its P1 frame does. New Template names Lease follow-up, Pilot follow-up and Out of
Office in a system alert, and each opens once stored. The journey writes the Pilot follow-up of the
#1714 I1 and P1 frames into its subject and body and ends the body with My Name from Insert
Variable. After Save Template, choosing another template leaves without asking, and the Pilot
follow-up opens again with its saved subject. The captures "No templates", "New Template",
"I1 Insert Variable" and "I1 Templates" (iPad: "P1 …") are named with the appearance. iPad then
relaunches at the largest text size in portrait: Add Link starts its row with New Template and stays
inside the editor, captured as "P1 Templates at the largest text size".

## iPhone and iPad connection order journey

`testConnectionOrder` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testConnectionOrder`
([#3864](https://github.com/unwired-dev/product/issues/3864)). It connects the synthetic Gmail
mailbox, adds Microsoft 365 from Email Accounts and opens Settings › Accounts, which lists Gmail
before Microsoft; iPad shows Settings in landscape, as its P1 frame does. Edit shows each row's
reorder handle, and dragging Microsoft's handle above Gmail's moves it first. After Done, Use
Standard Order returns Gmail to the top. The captures "I1 Connections" and "I3 Editing" (iPad:
"P1 Connections" and "P3 Editing order") are named with the appearance. The accessibility audit
accepts its Dynamic Type finding only for Use Standard Order, a SwiftUI button the audit cannot
measure, and on iPhone for the footer, which it at times reports as only partly growing: the
journey relaunches at the largest text size, scrolls to the button, checks that it is hittable and
that it and the footer are more than 1.5 times their default height, and captures "Accounts at the
largest text size".

## iPhone and iPad connection colors journey

`testConnectionColors` runs on a `registration-performance` Release build with
`UNWIRED_JOURNEY=testConnectionColors`
([#3997](https://github.com/unwired-dev/product/issues/3997)). It signs in with Apple, connects
Microsoft, adds the synthetic Gmail mailbox and confirms the Recovery Key, then opens Settings ›
Accounts, in landscape on iPad. Gmail's row reads "Gmail, other@example.invalid, No color" and
opens its Color page, where No color is selected, and audits it. Blue saves; Teal, the second Color save, which
the synthetic Convex refuses once, keeps Blue selected and shows "Couldn’t save Teal. Gmail stays Blue.", which VoiceOver reads
with the address, "Couldn’t save Teal. other@example.invalid stays Blue.", captured as "I2 Color, save failed" (iPad: "P2 …") before the page's accessibility audit.
**Try Again** saves Teal, and back on Accounts the row names it, captured as "I1 Accounts,
colored" (iPad: "P1 …"). Settings' way back to the Inbox then shows Gmail's unread dots in Teal,
captured as "Inbox, Gmail colored Teal". It then relaunches at the largest text size and opens the
Color page again for a third audit, before scrolling, and its header and footer must each be at
least half as tall again, captured as "Color at the largest text size". The relaunch starts the
synthetic Convex again, so Blue saves and Purple is refused, and the toast's **Try Again** must be
half as wide again as at the default size. The audit reports iPhone's footer as only partly
growing; on iPad, with the toast showing, any of the page's header, Color names, footer and **Try
Again**, several in one run or none, which the size checks above cover; and the iPad Light toast's glass **Try Again** as failing contrast though its
drawn label measures 10.2:1. All are known gaps. Captures are named with the appearance.

## iPhone and iPad New Label journey

`testNewLabel` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testNewLabel`. It connects the synthetic Gmail mailbox, opens a message and
opens **New Label…** from its labels: from the Reply sheet's **Labels** on iPhone, from the
toolbar's **Labels** on iPad ([#2441](https://github.com/unwired-dev/product/issues/2441)). Each
label there is a system button ([#3195](https://github.com/unwired-dev/product/issues/3195)):
**Travel** is not selected, a tap applies it and makes it selected, captured as "Labels with Travel
applied", and the next tap removes it. It then opens **New Label…** and captures **Labels** empty, with **Apply** unavailable, and again with `Travel/Spain` typed and its
**Create “Spain” inside “Travel”** row, each named with the appearance for comparison with the
approved frames, then closes it with **Cancel**. The name is typed on the software keyboard, whose
own delete and letter keys then edit it, and the name, **Cancel** and **Apply** stay in reach above
it ([#2891](https://github.com/unwired-dev/product/issues/2891)). On iPad the journey then rotates
to landscape, opens **New Label…** again and repeats the typing and reach checks, captured with
"in landscape" in their names, then returns to portrait
([#3578](https://github.com/unwired-dev/product/issues/3578)). Creating the label is covered by
Jest; the synthetic Gmail layer does not create labels.

## iPhone sheet swipes journey

`testSheetSwipes` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testSheetSwipes` on iPhone; iPad, whose presenters there are popovers, skips it
([#2898](https://github.com/unwired-dev/product/issues/2898)). It connects the synthetic Gmail
mailbox. In the Inbox it turns **Filter** on and opens **Filters**. A downward swipe released
early from **Unread**, a system button that reads as selected while checked
([#3194](https://github.com/unwired-dev/product/issues/3194)), keeps the sheet and leaves it
checked; a tap clears it. The journey then takes the same swipes from **Apply**, a system button
([#3127](https://github.com/unwired-dev/product/issues/3127)): the swipe released early neither
applies nor closes, the completed one discards, and a tap on **Apply** then applies the edit,
turning the filter off. It then opens a message. The Reply sheet, its **Labels** sheet and that sheet's
**New Label…** sheet each stay in place at a downward swipe held short and released at rest,
captured as "… after a swipe released early" with the appearance. A completed downward swipe
then closes each one, and the same control opens it again. **New Label** opens with the software
keyboard up: its first completed swipe lowers the keyboard and keeps the sheet, captured as
"New Label sheet after a swipe lowered the keyboard", and the next closes it. The Reply sheet's **Close** and the Labels sheet's **New Label…** row, SwiftUI buttons, get the same swipes, and the Reply sheet's **Move to Spam** row, too low on the screen for the completed swipe, and the Labels sheet's **Travel** label ([#3195](https://github.com/unwired-dev/product/issues/3195)), which stays unapplied, get the swipe released early; none fires at the early release ([#3077](https://github.com/unwired-dev/product/issues/3077), [#3074](https://github.com/unwired-dev/product/issues/3074)); a tap on **Close** then closes the Reply sheet. **Cancel** then
closes **New Label**. The Move sheet, opened from the Reply sheet's **Move to…**, takes the same
swipes from **Close** and **Back**, system buttons
([#3073](https://github.com/unwired-dev/product/issues/3073)), from its **Move to Travel** row, a
system button since [#3125](https://github.com/unwired-dev/product/issues/3125), and, on its
Accounts page, from **Cancel**; no swipe may press its button, so after **Cancel** the message is
still open and offers no **Undo**. A tap on **Move to Travel** then moves it and offers **Undo** ([#3125](https://github.com/unwired-dev/product/issues/3125)). UIKit's sheet owns
the drag, the return after an early release and the keyboard's lowering; the app owns the
presented state, which a completed swipe must clear, so a sheet that does not open again points to
the app.
`testComposerSheet` makes the same early swipe on a changed Draft, which keeps the sheet and its
Subject and asks nothing.

## iPad popover dismissal journey

`testPopoverDismissal` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testPopoverDismissal` on iPad; iPhone skips it
([#2879](https://github.com/unwired-dev/product/issues/2879)). It connects the synthetic Gmail
mailbox and opens the Inbox's Filters popover, then in a reader the toolbar's **Labels**
popover, **More**'s system menu and the **Labels** popover that **More › Move to…** opens.
Each is opened three times and, once settled, closed by a single tap low in the window (above
the popover for Filters) within 5 seconds. The two Labels popovers then close once more with
Command-period, which UIKit delivers as Escape; the Inbox journey checks Filters' Escape. More's
system menu closed at Command-period in only three of five runs, so its Escape waits for a
hardware keyboard ([#2873](https://github.com/unwired-dev/product/issues/2873)). The message stays open
and read. A capture of each, named with the appearance, is kept. Before the reader, the iPad turns
to Landscape and opens Filters beside the sidebar: the popover must be as tall as its rows and
end 13pt above the Filter control and hold its frame and Apply's 44pt one for a second, captured
as "Filters popover in Landscape"; clearing **Unread** and tapping **Apply** turns the filter off
([#3132](https://github.com/unwired-dev/product/issues/3132)).

## iPad Print journey

`testMessagePrint` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testMessagePrint` on iPad; iPhone skips it, since its frames have no Print…
([#3535](https://github.com/unwired-dev/product/issues/3535)). It connects the synthetic Gmail
mailbox, turns the iPad to landscape as the P1 frames draw it, opens a message, waits for its
body and chooses **More › Print…**, which must be enabled once the body has
loaded. The system print panel opens over the reader; closing it without printing shows no
failure alert. A capture of the More menu and of the panel is kept.

## iPad docked format bar journey

`testDockedFormatBar` runs on a `registration-declined` or `registration-draft-editor` Release
build with `UNWIRED_JOURNEY=testDockedFormatBar` on iPad; iPhone skips it
([#2892](https://github.com/unwired-dev/product/issues/2892)). It connects the synthetic Gmail
mailbox, replies to a message in portrait and chooses **Numbered List** in the 442pt docked
reply. The Text style title truncates, and the folded format bar's **More Files and Templates**
must stay hittable and whole within the format rail and the reply. The captures "Docked reply" and "Docked reply with Numbered
List" are named with the appearance.

## iPad Export as PDF journey

`testMessageExportPDF` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testMessageExportPDF` on iPad; iPhone skips it, since its frames have no
Export as PDF… ([#3553](https://github.com/unwired-dev/product/issues/3553)). It connects the
synthetic Gmail mailbox, turns the iPad to landscape, opens a message, waits for its body
and chooses **More › Export as PDF…**, which must be enabled and follow Print…. Save to Files
opens with the PDF named after the subject; saving it shows no failure alert, and the Files
app then lists the PDF. Captures of the More menu, Save to Files and Files are kept.

## iPad Thank and Reply journey

`testIPadThankAndReply` runs on a `registration-performance` Release build with
`UNWIRED_JOURNEY=testIPadThankAndReply` on iPad; iPhone skips it, since its Reply sheet has no
Thank and Reply yet ([#3999](https://github.com/unwired-dev/product/issues/3999)). It signs in
with Apple, connects the synthetic Microsoft and Gmail mailboxes, turns the iPad to landscape
and opens Ondřej Beneš's introduction of Lena Fischer. **More** must lead with **Thank Ondřej and
Reply to Lena** and **Moves Ondřej to Bcc** (P1). Choosing it opens the Reply All with **Review
these changes** while Ondřej is still in To (P2); **Apply Changes** moves him to Bcc and Lena to To
with the **Recipients changed** toast (P3), whose **Undo** puts Ondřej back in To and Lena in Cc.
The captures "P1 More with Thank and Reply", "P2 Review these changes" and "P3 Recipients
changed" are named with the appearance.

## iPhone and iPad presenter rotation journey

`testPresenterRotation` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testPresenterRotation` ([#2907](https://github.com/unwired-dev/product/issues/2907)).
It connects the synthetic Gmail mailbox and opens each presenter in Portrait, turns the device to
Landscape and back, and after each turn waits until the presenter's controls are in reach and its
frame has settled, then closes it with its own control. On iPhone: the Filters sheet, the link
confirmation alert, the Reply sheet, the Labels sheet and the New Label sheet. On iPad: the New
Message card, the link confirmation alert, the toolbar's Labels popover, New Label in its place and
the docked reply. iPad's **More** system menu closes at each turn, as the system closes a menu, and
opens again from **More** in Landscape. The link confirmation stays shown through both turns too
([#2909](https://github.com/unwired-dev/product/issues/2909)). The
iPad Filters popover (the `open-read-relaunch` journey) and the iPhone composer
(`testComposerSheet`) are covered elsewhere, and the Move picker by the
[IMAP folders journey](#iphone-and-ipad-imap-spam-and-trash-folder-journey). A capture of each
presenter in Portrait and in Landscape, named with the appearance, is kept.

## iPhone and iPad Send Now journey

`testSendNow` runs on a `registration-declined` Release build with `UNWIRED_JOURNEY=testSendNow`.
It connects the synthetic Gmail mailbox, writes a New Message to `maya@example.invalid`, and a
long press on Send opens the Send menu, whose **Send Now** must say "No Undo"
([#2457](https://github.com/unwired-dev/product/issues/2457)). Choosing it closes the composer
with no Outbox row "Sending soon" and no **Undo**. The captures "Send menu with Send Now" and
"After Send Now" are named with the appearance. The dimmed state while a file is still being
added is covered by Jest.

`testRowMenu` runs on iPhone and iPad on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testRowMenu` ([#3620](https://github.com/unwired-dev/product/issues/3620)). It
connects the synthetic Gmail mailbox and long-presses Rowan Hale's row three times for **Pin**
and three times for **Unpin**, alternating, then once for **Archive**. Each choice closes the
menu while the list redraws the row, or removes it for **Archive**, and the app must keep
running. The row's label shows "Pinned" after each **Pin** and drops it after each **Unpin**, and
**Undo** returns the archived row. The capture "Row menu Pin" is named with the appearance.

`testSelectMessages` runs on iPhone on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testSelectMessages`, once with `UNWIRED_APPEARANCE=light` and once with `dark`
([#3528](https://github.com/unwired-dev/product/issues/3528)); iPad skips it. It connects the
synthetic Gmail mailbox, opens the Inbox's **…** beside Back and chooses **Select Messages**:
**Select All**, "0 Selected" and **Done** take the bar, and the toolbar's Archive stays dimmed.
Tapping two rows selects them, "2 Selected", and Archive archives both with one toast,
"Archived 2 Messages", whose **Undo** returns them. The captures "Inbox More menu",
"Select Messages" and "Bulk Undo" are named with the appearance.

`testIPadSelectMessages` runs on iPad on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testIPadSelectMessages`, once with `UNWIRED_APPEARANCE=light` and once with
`dark` ([#3547](https://github.com/unwired-dev/product/issues/3547)); iPhone skips it. In
landscape it connects the synthetic Gmail mailbox and taps **Select** beside the Command Input:
**Done** and **Select All** take the list's heading, the reader's place shows the hint "Tap a row
to add or remove it", and its toolbar's Archive stays dimmed. Tapping two rows selects them
("2 Messages Selected"), and Archive archives both with one toast, "Archived 2 Messages", whose
**Undo** returns them. Selecting both again, the pane's **Pin**
([#3565](https://github.com/unwired-dev/product/issues/3565)) pins their Threads and ends selecting;
selected again, both pinned, the pane offers **Unpin**, which unpins them. Selecting once more
with one row tapped, a hardware keyboard's Command-A selects every message (**Deselect All**) and
Command-period, which the Simulator delivers as Escape, ends selecting
([#3861](https://github.com/unwired-dev/product/issues/3861)). Selecting again with one row
tapped, Shift-Down selects the row below it ("2 Messages Selected"); selecting once more with none
tapped, Shift-Up selects the last row and then the row above it
([#3877](https://github.com/unwired-dev/product/issues/3877)). Selecting both again, Shift-L pins
them as **Pin** does, and with one of them selected E archives it as **Archive** does, "Archived 1
Message" ([#3869](https://github.com/unwired-dev/product/issues/3869)); Delete is left to the
Inbox's Jest suite, as XCUITest's `typeKey` delivers no Delete on the iOS 27 Simulator. The
captures "iPad Inbox with Select", "iPad Bulk Selection", "iPad Bulk Undo", "iPad Bulk Selection
Unpin", "iPad Command-A Select All", "iPad Shift-Down Extend Selection" and "iPad Bulk Archive (E)"
are named with the appearance.

`testIPadNextPreviousMessage` runs on iPad on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testIPadNextPreviousMessage`
([#3742](https://github.com/unwired-dev/product/issues/3742)); iPhone skips it. In landscape it
connects the synthetic Gmail mailbox and presses hardware keys with no field focused: K opens
nothing, J opens the list's first message, J again the one below it and K the first again, each
row taking the selected trait. With the search field focused, j and k type into it. In the same
field, after "example" lists every Inbox message with the open one first, Down Arrow opens the
result below it and then the next, and Up Arrow the one above again, while the field keeps its focus
and text and a typed s lands after it ([#3858](https://github.com/unwired-dev/product/issues/3858)). The captures
"iPad Next Message (J)", "iPad Previous Message (K)", "iPad search typing j and k", "iPad search
Down Arrow" and "iPad search Up Arrow" are named with the appearance.

`testIPadResponseKeys` runs on iPad on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testIPadResponseKeys`
([#3764](https://github.com/unwired-dev/product/issues/3764)); iPhone skips it. In landscape it
connects the synthetic Gmail mailbox, opens Rowan Hale's message and presses hardware keys with no
field focused: R, Shift-R and F each open the composer with the reply's or forward's subject, which
Close then leaves. With the search field focused, r, R and f type into it and no composer opens.
The captures "iPad Reply (R)", "iPad Reply All (Shift-R)", "iPad Forward (F)" and "iPad search
typing r, R and f" are named with the appearance.

`testIPadOrganizeKeys` runs on iPad on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testIPadOrganizeKeys`
([#3822](https://github.com/unwired-dev/product/issues/3822)); iPhone skips it. In landscape it
connects the synthetic Gmail mailbox, opens Rowan Hale's message and presses hardware keys with no
field focused: Shift-L turns the toolbar's Pin into Unpin and back, and E archives the message,
which leaves the list. With the welcome message open and the search field focused, e, e and Shift-L
type "eeL" into it and the message stays open. Delete is left to the iPad reader's Jest suite:
XCUITest's `typeKey` delivers no Delete on the iOS 27 Simulator, not even into a focused field. The
captures "iPad Pin (Shift-L)", "iPad Archive (E)" and "iPad search typing e and L" are named with
the appearance.

`testIPadMoveKey` runs on iPad on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testIPadMoveKey`
([#3824](https://github.com/unwired-dev/product/issues/3824)); iPhone skips it. In landscape it
connects the synthetic Gmail mailbox and presses V with no field focused: with no message open it
opens nothing; with a message open it opens the Command Palette at Move to…'s choice ("Move 1
message", "Choose a folder"). Command-period leaves the choice, then closes the palette. With the
search field focused, v types into it. The captures "iPad Move to… (V)" and "iPad search typing v"
are named with the appearance.

`testIPadSearchAndAllInboxesKeys` runs on iPad on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testIPadSearchAndAllInboxesKeys`
([#3765](https://github.com/unwired-dev/product/issues/3765)); iPhone skips it. In landscape it
connects the synthetic Gmail mailbox and shows Sent from the sidebar. Command-1, with no field
focused, selects **All Inboxes** again. From Sent once more, Command-F focuses the search field,
and Command-1 with that field focused selects All Inboxes. The captures "iPad All Inboxes
(Command-1)" and "iPad Search (Command-F)" are named with the appearance.

`testIPhoneSearchAndAllInboxesKeys` runs on iPhone the same way, with
`UNWIRED_JOURNEY=testIPhoneSearchAndAllInboxesKeys`; iPad skips it. Both keys leave the New
Message sheet open. From a message's reader,
which covers the Inbox, Command-1 does nothing while the Command Palette is open over it and,
once the palette is cancelled, returns to the Inbox; from the reader again Command-F returns to it
with the toolbar's search field focused. The captures "iPhone All Inboxes (Command-1)" and
"iPhone Search (Command-F)" are named with the appearance.

`testNewMessageKey` runs on iPhone and iPad on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testNewMessageKey` ([#3827](https://github.com/unwired-dev/product/issues/3827)).
It connects the synthetic Gmail mailbox; once **New Message** is enabled, Command-N opens a
composer, which the journey closes and deletes; it opens a message and Command-N opens a composer
from the reader too. The captures "New Message (Command-N)" and "New Message from a reader
(Command-N)", prefixed with the device kind, are named with the appearance.

`testIPadUndoKey` runs on iPad on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testIPadUndoKey`
([#3852](https://github.com/unwired-dev/product/issues/3852)); iPhone skips it. In landscape it
connects the synthetic Gmail mailbox, opens Rowan Hale's message and archives it. Command-Z with
the search field focused leaves the message archived; after Close Search, Command-Z with no field
focused brings it back to the list, as the toast's Undo does. The capture "iPad Undo (Command-Z)"
is named with the appearance.

`testMailLink` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testMailLink` ([#3493](https://github.com/unwired-dev/product/issues/3493)).
It connects the synthetic Gmail mailbox, then opens a `mailto:` link with `XCUIApplication.open`
while the app runs: the composer opens holding its To, Cc and Subject, and not its `from`.
After Close saves that Draft, it terminates the app and opens another link, which launches
the app into its New Message. The captures "Mail link New Message" and "Mail link New Message
after a cold launch" are kept. Choosing the app in system defaults needs Apple's mail-client
entitlement and is not covered ([#1944](https://github.com/unwired-dev/product/issues/1944)).

`testEditFavorites` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testEditFavorites`, once with `UNWIRED_APPEARANCE=light` and once with `dark`
([#2611](https://github.com/unwired-dev/product/issues/2611)). It connects the synthetic Gmail
mailbox, shows Mailboxes and taps **Edit**, beside Account on iPhone and the sidebar toggle on iPad.
Tapping Spam hides it, and dragging Trash's handle two rows up moves it above Spam and All Mail.
Tapping the Gmail mailbox's header hides its folders and tapping it again shows them, tapping its
own Spam folder hides it, and dragging its Trash folder's handle moves it above its Inbox. After
**Done** Mailboxes lists All Inboxes, Sent, Archive, Trash and All Mail without the Spam folder and
with Trash above the Inbox, and after a relaunch it lists them again. Selecting the Trash folder,
which Mailboxes then shows selected, and hiding it in Edit selects All Inboxes. Edit mode, the edited list and the relaunched
Mailboxes are kept as attachments named with the appearance. Move Up and Move Down, moving a
connection between two, a drag that another device's reorder overtakes, a slow write that the
selection outlives past Done, a refused connection order, scrolling near the list's edge during a
drag but not while a handle is only held there, and All Inboxes and its search leaving out a hidden
connection are covered by Jest, and the Private Sync merge, a connection order another device
changed first, one dropped during foreground verification and the muted notifications by the
mail-core tests. VoiceOver speech is not covered.

`testListIndent` runs on a `registration-declined` Release build with `UNWIRED_JOURNEY=testListIndent`.
It connects the synthetic Gmail mailbox and, in a New Message body, types a bulleted list whose
items Tab nests three levels deep ([#2465](https://github.com/unwired-dev/product/issues/2465)).
At the third level Tab does nothing and Shift-Tab moves the item out one level. **Indent**,
iPhone's in the Format panel and iPad's on the format bar, is off there and **Outdent** on;
Outdent moves the item out and one **Undo** nests it again. On iPhone the Format panel ends 8pt
above the screen's bottom edge, with **Quote** and **Code Block** in full
([#3264](https://github.com/unwired-dev/product/issues/3264)). The capture "Nested list" is named with
the appearance; on iPad the journey also rotates to landscape for "Nested list landscape", as in the
approved frames, and back ([#2782](https://github.com/unwired-dev/product/issues/2782)). That capture
is of the screen, turned sideways: the app's own screenshot clips a landscape screen.

`testRecipientSuggestions` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testRecipientSuggestions` on iPhone and iPad. Its Recipient Suggestions rows are
system buttons ([#3282](https://github.com/unwired-dev/product/issues/3282)). In a New Message, `ro`
typed in To lists Rowan Hale. A short drag that starts on the row and is released early adds nobody
and keeps the composer where it was; a tap adds Rowan to To and keeps To focused with the keyboard
up. In the body, `Hi @ro` lists Rowan, now in To, and a tap writes `Hi Rowan Hale`. Rowan's token in
To is a system button too ([#3311](https://github.com/unwired-dev/product/issues/3311)), with a
target at least 44pt tall: a short drag that starts on it keeps Rowan,
and a tap removes Rowan; the journey then adds him again. The captures "Recipient Suggestions", "Recipient Suggestion added", "Body
Recipient Suggestions" and "Recipient token" are named with the appearance.

`testDontSuggestAddress` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testDontSuggestAddress` on iPhone and iPad
([#3774](https://github.com/unwired-dev/product/issues/3774)). In a New Message, `ro` typed in To
lists Rowan Hale from recent mail. Touching and holding the row opens the system context menu with
**Don’t Suggest This Address** and **Copy Address**; choosing the first removes the row, adds
nobody and leaves `ro` in To. The captures "Don’t Suggest This Address menu" and "Don’t Suggest
This Address hidden" are named with the appearance.

`testDraftEditorListIndent` runs on a `registration-draft-editor` Release build with
`UNWIRED_JOURNEY=testDraftEditorListIndent` and checks the Draft editor page
([#3261](https://github.com/unwired-dev/product/issues/3261)). After signing in, a New Message body
gets a one-item bulleted list. **Indent** nests it to the third level, where it turns off; **Undo**,
**Redo** and **Outdent** then move it one level each, until Outdent turns off at the first. On
iPhone the Format panel ends 8pt above the screen's bottom edge, as in `testListIndent`. The
captures "Draft editor page List Indent" and "Draft editor page List Indent third level" are named
with the appearance.

`testSlashMenu` runs on a `registration-declined` Release build with `UNWIRED_JOURNEY=testSlashMenu`.
It turns Mail Assistance on in Privacy & Data, then in a New Message body a `/` typed first in a block opens the Slash Command Menu's Basic Blocks
([#2656](https://github.com/unwired-dev/product/issues/2656)). Its rows are system buttons
([#3286](https://github.com/unwired-dev/product/issues/3286)): a short drag that starts on
**Heading 1** and is released early chooses nothing and keeps the composer where it was.
Command-period, the simulator's Escape, closes the menu and keeps the `/`. Typing `/he` on the next
line filters the rows to the headings with Heading 1 selected; Down selects Heading 2, and a tap on
it makes the block a Heading 2 without the typed text, leaving the body focused with the keyboard
up. One **Undo** restores `/he`. On a new last line, nine Down presses reach **Insert Image…** under
Insert ([#2668](https://github.com/unwired-dev/product/issues/2668)) with both Insert rows in view,
and typing `im` filters to it. On another new line, eighteen Down presses reach **Make More
Neutral**, the last Writing tools row ([#2687](https://github.com/unwired-dev/product/issues/2687)),
typing `sho` filters to **Shorten Text**, and Return runs it on the body through the build's
synthetic model, whose review panel opens. iPad's composer, which Shorten Text expanded, is collapsed first
([#2885](https://github.com/unwired-dev/product/issues/2885)). On a last new line, fourteen Down presses reach
**Translate to…** ([#3217](https://github.com/unwired-dev/product/issues/3217)), `tra` filters to it, and
Return opens the language picker, whose German translation replaces the body until one **Undo**.
The captures "Slash Command Menu", "Slash Command Menu
filtered", "Heading 2 from the Slash Command Menu", "Slash Command Menu Insert", "Slash Command Menu
Insert filtered", "Slash Command Menu Writing tools", "Slash Command Menu Writing tools filtered",
"Shorten Text from the Slash Command Menu", "Translate to… in the Slash Command Menu", "Translate
to… filtered", "Language picker from Translate to…" and "Translation from Translate to…" are named with the appearance. VoiceOver speech and the
other blocks are covered by Jest and the mail-core tests.

`testDraftEditorSlashMenu` runs the same menu in the Draft editor page
([#2952](https://github.com/unwired-dev/product/issues/2952)) on a
`registration-draft-editor` Release build with `UNWIRED_JOURNEY=testDraftEditorSlashMenu`.
After signing in and turning Mail Assistance on, a `/` typed on a New Message body's second line
opens the menu with its Basic Blocks. Typing `heading 2` filters it to **Heading 2**, selected,
and Return from the software keyboard makes the line a Heading 2 without the typed text. On the
next line, a tap on **Heading 2** after `/he` does the same and leaves the body focused with the
keyboard up ([#3286](https://github.com/unwired-dev/product/issues/3286)), and one **Undo** restores `/he`.
Typing `/sho` on a new line filters to **Shorten Text**, whose tap removes the query and opens the
synthetic model's review panel. The captures "Draft editor page Slash Command Menu", "… filtered",
"Heading 2 from the Draft editor page Slash Command Menu", "… Writing tools filtered" and "Shorten
Text from the Draft editor page Slash Command Menu" are named with the appearance. Escape, the
arrows, Tab and Attach File… are covered by Jest and the page tests.

## iPhone text styles journey

`testTextStyles` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testTextStyles`, once with `UNWIRED_APPEARANCE=light` and once with `dark`; iPad
skips it ([#2783](https://github.com/unwired-dev/product/issues/2783)). It connects the synthetic
Gmail mailbox and captures the screens #2088's iOS text styles cover: Settings, whose one-line
**Notifications** row is 52pt; Account & Devices; Notifications, whose Authorization row offers
the **Allow…** push button, its 44pt target, above the mailbox's switch; and New Message with a recipient and
a subject typed and the keyboard up, its Subject field a 44pt row. The captures
"Settings", "Account & Devices", "Notifications" and "New Message" are named with the appearance.

## iPhone composer sheet journey

`testComposerSheet` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testComposerSheet` on iPhone; a compact iPad window presents the same sheet
([#2645](https://github.com/unwired-dev/product/issues/2645)). It connects the synthetic Gmail mailbox and opens
New Message as the system page sheet over the Inbox, whose rows are out of reach while it is up
([#2610](https://github.com/unwired-dev/product/issues/2610)). The sheet turns to landscape and
back with the device. Swiping the untouched sheet down closes it. With a Subject typed, the same swipe asks **Save Draft** over **Close** while the sheet and its text
stay, and no Command Palette opens; a swipe released early from **Save Draft** presses nothing
([#3270](https://github.com/unwired-dev/product/issues/3270)); **Keep Editing**, outside the question, keeps the text, and
on the next swipe **Save Draft** closes it. In a third New Message the body fills the sheet: with
text typed in it, Subject starts below the keyboard
([#2119](https://github.com/unwired-dev/product/issues/2119)). **Send** with no recipient focuses
To and brings it, with **Add a recipient to send.**, into view above the keyboard; that Draft is
then deleted. In a fourth, scrolling past the body brings the fields into view; addressed to
`maya@example.invalid` with a Subject, the message keeps its fields above the keyboard, **Show Cc and Bcc** keeps the keyboard up
([#3269](https://github.com/unwired-dev/product/issues/3269)) and it sends,
and the Outbox then offers its **Undo**. The editor's bottom, not the keyboard element, marks the
fold: the keyboard's typing predictions sit above that element. The captures "Composer sheet", "Composer sheet asks before
closing", "Composer body fills the sheet", "Composer Send asks for a recipient" and "Composer sheet
with keyboard" are named with the appearance.

## iPhone and iPad Draft editor sheet journey

`testDraftEditorSheet` runs the same swipes on the Draft editor page's composer
([#2961](https://github.com/unwired-dev/product/issues/2961)), in the
`registration-draft-editor` Release build that the
[Draft editor evaluation](draft-editor-evaluation.md#run-the-evaluation) describes, with
`UNWIRED_JOURNEY=testDraftEditorSheet` on iPhone and iPad. After signing in, iPad drags the
app window's bottom-right resize grabber until the window is narrower than 600pt, where the composer
is the same sheet ([#3797](https://github.com/unwired-dev/product/issues/3797)). New Message
opens the page in the system sheet over the Inbox, whose rows are out of reach. Swiping the
untouched sheet down closes it. In a second New Message, with two paragraphs typed into the page,
the swipe asks in a system alert with **Delete Draft**, **Save Draft** and **Cancel** while the
sheet and its text stay; **Cancel** keeps both, and on the next swipe **Save Draft** closes the sheet. The Drafts screen then lists the Draft, which
reopens in the page with its text. On iPhone, **Send** without a recipient focuses To and keeps
it, with **Add a recipient to send.**, in view above the keyboard; on iPad **Send** stays
unavailable
([#3954](https://github.com/unwired-dev/product/issues/3954)). A swipe then closes the unchanged
Draft without asking. The captures "Draft editor sheet asks before closing", "Draft editor sheet
reopened", on iPhone "Draft editor Send asks for a recipient", and on iPad "Draft editor
sheet compact window", are named with the appearance; iPad's show the whole screen around the
narrowed window.

## iPad composer card journey

`testComposerCard` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testComposerCard` on iPad; iPhone skips it
([#2891](https://github.com/unwired-dev/product/issues/2891)). It connects the synthetic Gmail
mailbox and opens New Message as the card narrower than the regular-width window. Subject and then
the body are typed on the software keyboard's keys; the card ends above the keyboard with the field
being typed in view. **Expand** takes the same Draft over the whole window, and **Collapse** returns the card with the same Subject and body. **Close**
then asks, and **Delete Draft** closes it. The captures "Composer card above the keyboard",
"Composer card body above the keyboard", "Expanded composer keeps the Draft" and "Collapsed card
keeps the Draft" are named with the appearance.

## iPhone and iPad composer opening focus journey

`testComposerOpeningFocus` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testComposerOpeningFocus` on iPhone and iPad
([#3748](https://github.com/unwired-dev/product/issues/3748)). It connects the synthetic Gmail
mailbox and opens New Message, whose `Message body` takes keyboard focus with the keyboard up, and
closes the empty Draft. It then opens a message and starts a reply, from iPhone's Reply sheet:
the reply's body takes focus too, and hardware key presses type into it with no tap. **Save
Draft** closes it, and the reopened saved Draft keeps its text and takes focus in its body again.
The captures "New Message with its body focused" and "Reply with its body focused" are named with
the appearance.

`testDraftEditorOpeningFocus` runs the same journey in the Draft editor page
([#3871](https://github.com/unwired-dev/product/issues/3871)) on a
`registration-draft-editor` Release build with `UNWIRED_JOURNEY=testDraftEditorOpeningFocus`.
After signing in it opens New Message, whose page body takes keyboard focus once the page is
ready, on iPhone with the keyboard up, and types into it with hardware key presses and no tap.
**Save Draft** closes it, and the reopened saved Draft keeps its text and takes focus again. A
reply started from the reader, through iPhone's Reply sheet, takes focus and is typed into the
same way. The captures "Draft editor page New Message with its body focused", "Draft editor page
saved Draft with its body focused" and "Draft editor page Reply with its body focused" are named
with the appearance.

`testDraftEditorSignature` runs on a `registration-draft-editor` Release build with
`UNWIRED_JOURNEY=testDraftEditorSignature`
([#3902](https://github.com/unwired-dev/product/issues/3902)). After signing in it gives the
sending identity the signature "Pat Example" in Settings › Signatures, then opens New Message,
whose signature shows after the page body under "Signature for {address}". The page body is
typed into, and the caption sits 12pt below the body's last line on iPhone and 16pt on iPad, as
the approved S1 frames draw it, captured as "Draft editor page signature after the last line".
**Save Draft** closes it, and the reopened saved Draft keeps the signature. The
captures are named with the appearance.

## iPhone and iPad composer Command-Return journey

`testComposerCommandReturn` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testComposerCommandReturn` on iPhone and iPad
([#3758](https://github.com/unwired-dev/product/issues/3758)). It connects the synthetic Gmail
mailbox, opens New Message and types into the focused body with hardware key presses. Command-Return
without a recipient keeps the composer open and the body unchanged, with no line break typed; on
iPhone it focuses To and shows **Add a recipient to send.**, as a tap on Send does. With
`maya@example.invalid` typed into To and the body focused again, Command-Return closes the composer,
and the Outbox lists the message as sending soon. The captures "Command-Return without a recipient"
and "Outbox after Command-Return" are named with the appearance.

`testDraftEditorCommandReturn` runs the same journey in the Draft editor page
([#3807](https://github.com/unwired-dev/product/issues/3807)) on a
`registration-draft-editor` Release build with `UNWIRED_JOURNEY=testDraftEditorCommandReturn`.
After signing in it opens New Message and types `seats` into the focused page body with hardware
key presses. Command-Return without a recipient keeps the editor open with **Add a recipient
to send.** and the body unchanged. With `maya@example.invalid` typed into To and the body
focused again, Command-Return closes the editor, and the Outbox lists the message as sending soon.
The captures "Draft editor page Command-Return without a recipient" and "Outbox after Draft editor
page Command-Return" are named with the appearance.

## iPad expanded composer keyboard journey

`testExpandedComposerKeyboard` runs on a `registration-declined` Release build with
`UNWIRED_JOURNEY=testExpandedComposerKeyboard` on iPad; iPhone skips it
([#2885](https://github.com/unwired-dev/product/issues/2885)). It connects the synthetic Gmail
mailbox, opens New Message and presses **Expand**. In each of five rounds the software keyboard's
Hide Keyboard key hides the keyboard and a tap in the body raises it again, a pinch lands on the
keyboard, and the Link Editor opens for a selected word; with its Link field typed in, the
keyboard is hidden and raised again and pinched while the popover stays open, and then the popover
closes. After every step To, Subject and the `Message body` text view stay in the accessibility
tree, inside the window and at least 20 pt tall, with the body starting above a docked keyboard.
The capture "Expanded composer after keyboard transitions" is named with the appearance.

## iPhone and iPad Apple registration journey

The Expo native journey for a `registration-apple` Release build signs in with
Apple and connects the synthetic Microsoft and Gmail mailboxes; its steps are listed
under [Expo setup](expo-client.md#validate). Build it with
`UNWIRED_MOCK_SCENARIO=registration-apple` and, from the repository root, run it once
per appearance and device:

```sh
UNWIRED_APPEARANCE=light mise exec -- bun run --cwd apps/mobile test:native \
  "$PWD/artifacts/expo-bootstrap/DerivedData/Build/Products/Release-iphonesimulator/UnwiredMail.app" \
  com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro
```

Before the Work Profile's new message is sent, a long press on Send opens the Send
menu, **Remind Me to Send…** lists **Next Week**, and **This Weekend** from Sunday to Thursday,
([#3001](https://github.com/unwired-dev/product/issues/3001)) and sets **Tomorrow Morning** from the iPhone sheet or with
the iPad popover's **Set Reminder**, and the composer stays open with the Draft's
banner, **Change** and **Remove Reminder**
([#2144](https://github.com/unwired-dev/product/issues/2144)). Before that, a downward swipe on
the iPhone sheet released early from **Tomorrow Morning**, a system button, leaves the sheet in
place and sets no reminder ([#3135](https://github.com/unwired-dev/product/issues/3135)). In the iPad popover,
**Tomorrow Morning** is a selected system button ([#3157](https://github.com/unwired-dev/product/issues/3157)). The choices' last
line must name the device's time zone in full, such as "Times in Central European
Standard Time (Prague)" ([#2147](https://github.com/unwired-dev/product/issues/2147)). The captures are
named "Send menu", "Remind Me to Send sheet" or "popover" and "Draft with a Send
Reminder". On iPhone a downward swipe released early from **Change**, a system button in the
composer sheet, opens nothing ([#3202](https://github.com/unwired-dev/product/issues/3202)). **Change** then opens **Choose Date and Time…**, whose system calendar
starts at the stored reminder ("Choose Date and Time"); from 8:00, today's date
shows the passed-time message with **Set Reminder** dimmed ("Choose Date and
Time, time has passed"), and Return sets the day after tomorrow, which the
banner names ([#2979](https://github.com/unwired-dev/product/issues/2979)). On iPhone, with the
keyboard up in **Subject**, **Remove Reminder** then takes the banner away and leaves the keyboard up
([#3202](https://github.com/unwired-dev/product/issues/3202)). After its relaunch the
iPhone journey first finds the restored reader
([#3406](https://github.com/unwired-dev/product/issues/3406)) and goes Back to the list. When a
Draft's save fails, the composer scrolls back to its notice, whose **Try Again** saves and closes it
([#3295](https://github.com/unwired-dev/product/issues/3295)). The iPhone journey passed in Light on
7 December 2026.

## iPhone and iPad Gmail pause journey

In `registration-sync-status-paused`, Gmail returns HTTP 429 during history backfill
with the fixed retry time 2 July 2099, 12:20 UTC. Run on a simulator whose time
zone is off UTC at that instant, as Europe/London and Europe/Prague are. The journey signs in, checks that the Inbox remains
visible, and compares the capsule's time with the retry instant formatted for the
simulator's locale and time zone. It taps the toolbar capsule on iPhone and the
floating capsule in landscape on iPad. The Sync Status sheet or popover must show
the same local time and disable Try Again. The journey captures the capsule and
the open Sync Status details on each device.

## iPhone and iPad composer recovery journey

The Expo native journey for a `registration-thread` Release build checks that a
force quit keeps a New Message's unsaved edits
([#2408](https://github.com/unwired-dev/product/issues/2408), ADR 0077 decision 2).
Build it with `UNWIRED_MOCK_SCENARIO=registration-thread` as in the
[mobile entry point](mock-mail-sessions.md#mobile-entry-point), then run it once
per device:

```sh
mise exec -- bun run --cwd apps/mobile test:native \
  "$PWD/artifacts/mock-mail/DerivedData/Build/Products/Release-iphonesimulator/UnwiredMail.app" \
  com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro
```

Run it again with `com.apple.CoreSimulator.SimDeviceType.iPad-Pro-11-inch-M5-12GB`.

After connecting the synthetic Gmail mailbox, the journey opens a New Message and
adds a recipient, a subject, body text and a photo from the library as an
Attachment. It waits past the two-second journal delay without saving, ends the
app with XCUITest's terminate, which runs no Close or save, and relaunches it.
The relaunch must ask **Recover unsaved message?** with only **Your unsaved
changes were kept on this device.**, Restore and Discard. **Restore** must open the
composer with that recipient, subject, body and Attachment. A second force quit
and relaunch asks again, **Discard** closes the alert without opening a composer,
and a third relaunch asks nothing. The alert and the restored composer are kept as
attachments. The journey then continues with the Thread steps under
[Mock Mail Sessions](mock-mail-sessions.md). CI does not run this scenario; it is
local native evidence.

The `testDraftEditorRecovery` journey checks the same for the Draft editor page
([#2944](https://github.com/unwired-dev/product/issues/2944)) in a
`registration-draft-editor` Release build, which the
[Draft editor evaluation](draft-editor-evaluation.md#run-the-evaluation) builds:

```sh
UNWIRED_JOURNEY=testDraftEditorRecovery mise exec -- bun run --cwd apps/mobile test:native \
  "$PWD/artifacts/mock-mail/DerivedData/Build/Products/Release-iphonesimulator/UnwiredMail.app"
```

After signing in, a New Message gets body text typed into the page and a subject.
Five seconds later the journey terminates and relaunches the app, and **Restore**
reopens the page with the same body and subject. A second termination offers the
record again, Discard removes it, and a third launch offers nothing. The offer and
the restored page are kept as attachments. CI does not run it.

## iPhone and iPad keyboard and accessibility journey

The Expo native journey for a `registration-performance` Release build drives
the same loop with hardware key presses on iPhone and iPad. Build it with
`UNWIRED_MOCK_SCENARIO=registration-performance` as in the
[mobile entry point](mock-mail-sessions.md#mobile-entry-point), then run it
on the built app:

```sh
mise exec -- bun run --cwd apps/mobile test:native \
  "$PWD/artifacts/mock-mail/DerivedData/Build/Products/Release-iphonesimulator/UnwiredMail.app"
```

Add `UNWIRED_APPEARANCE=light` to audit Light; the runner's default is Dark.

On iPad, XCTest's count of the app's running animations can stay above zero
after the keyboard or a text selection changes, and each action then waits a
minute for the app to idle. Once that wait runs out for an app process,
`InboxTests.swift` stops waiting on animations for it and still waits for its main
run loop to idle ([#1873](https://github.com/unwired-dev/product/issues/1873)).

On the iOS 27 simulator, XCUITest's `typeKey(.escape, modifierFlags: [])` never reaches
the app, while letters and Command shortcuts do. UIKit delivers Command-period as Escape
to key commands, so journeys press Command-period to check Escape, as the Inbox
journey does for the iPad Filters popover (#1396).

The journey signs in with Apple and connects the synthetic Microsoft mailbox.
On iPhone it then drags the Inbox up 200pt and checks that the first row follows
the finger, scrolls further, and checks that the navigation title and the floating
bar keep their frames, attaching a screenshot of each state.
Each Command Palette command is typed and run with Return: Account opens Settings,
Inbox, from the palette Command-K opens over Settings, leaves it, and Search Mail focuses search. It types a query into search,
then selects, cuts and pastes it back with Command-A, Command-X and Command-V,
and Return submits it. On iPad each audit permits the Mailboxes sidebar's
SwiftUI Edit button to fail Dynamic Type, which the audit reports though the button's text
grows with the text size: after the Mailboxes audit the journey relaunches at the largest
accessibility size, checks that the button is more than two and a half times as tall and still
in reach, and relaunches at the system's size ([#2769](https://github.com/unwired-dev/product/issues/2769)).
The Mailboxes audit also permits the message list's search field, React Native's text input,
which it sometimes reports for Dynamic Type though the field grows: at the same relaunch the
journey checks that the field is more than one and a half times as tall
([#3519](https://github.com/unwired-dev/product/issues/3519)). Each iPad audit also permits
the message list's **Select**, a SwiftUI glass button, to fail Dynamic Type, which it grows with:
the same relaunch, before Mailboxes covers the list, checks that Select is more than one and a
half times as tall and still in reach
([#3727](https://github.com/unwired-dev/product/issues/3727)). They permit its contrast finding
too: its drawn label measures 12.4:1 against its capsule in Light and 6.9:1 in Dark
([#3604](https://github.com/unwired-dev/product/issues/3604)). The expanded
composer is modal, but the audit still measures that Edit button's contrast
under it, so its Composer audit permits that finding. In the reader, Command-K with no field focused opens the palette
([#3484](https://github.com/unwired-dev/product/issues/3484)), whose
**Move to…** row, tapped, opens the folder picker, whose virtualized list draws the hittable
**Projects** folder ([#3698](https://github.com/unwired-dev/product/issues/3698)) and whose **Back to commands**, a system button,
returns to the commands, and **Cancel** closes the palette
([#3149](https://github.com/unwired-dev/product/issues/3149)); on iPad that is the
**esc** key cap, a system button too ([#3198](https://github.com/unwired-dev/product/issues/3198)).
Reopened with Command-K, `file` lists Archive first and Move to… second;
Down Arrow highlights Move to…, which Return opens
([#3755](https://github.com/unwired-dev/product/issues/3755)), and the journey keeps a screenshot
of that highlight. Command-period then returns to the commands
and a second Command-period closes the palette
([#3726](https://github.com/unwired-dev/product/issues/3726)).
The command rows are system buttons as well
([#3209](https://github.com/unwired-dev/product/issues/3209)): a scroll of the list that starts on
**Move to…** runs nothing. Reply from the palette opens a Draft. With its subject
focused, Command-K opens the palette, over the sheet on iPhone, and Command-period closes it. Typing extends its
subject, Tab moves focus to its recipients, and the body takes typing.
Shift-Option-Left selects the reply's last word for the Link Editor, opened from
iPad's format bar as a popover and from iPhone's Format panel as a sheet. It
opens as Add Link with Text from the selection and Link focused and empty, shows
the invalid-link reason after Return, and leaves the body and selection as they
were when dismissed. A valid destination applied with Return makes the control
Edit Link, which offers Remove Link; one Undo removes the link and keeps the
text, leaving Edit Link unavailable at the caret as on the Mac, and Redo
restores it ([#3699](https://github.com/unwired-dev/product/issues/3699)), in iPad's expanded composer. After relaunch, which on iPhone first shows the
restored reader and goes Back ([#3407](https://github.com/unwired-dev/product/issues/3407)), the Drafts screen lists the saved Draft,
which reopens with both edits and the link's destination; when the docked reply's iPad format bar is too narrow
for it, Edit Link comes from **More Lists and Links**
([#2357](https://github.com/unwired-dev/product/issues/2357)). Each relaunched
at Accessibility XXXL ([#2730](https://github.com/unwired-dev/product/issues/2730)),
Settings and each destination it lists pass the clipped-text and Dynamic Type
audits, and no text of four or more characters is narrower than 60 points, the
width of a title squeezed beside its value a letter to a line. On another fresh
launch each button and switch, on iPhone and in iPad's detail, scrolls into
reach, taken from the top of the page down
([#3524](https://github.com/unwired-dev/product/issues/3524)). Relaunched at
that size ([#2230](https://github.com/unwired-dev/product/issues/2230)),
the reopened Draft's composer passes the clipped-text audit, expanded on iPad,
and its fields scroll into reach with **Show Cc and Bcc**, where the Dynamic Type
audit runs too. It permits the body, a React Native multiline input like the
signature field, to fail Dynamic Type once it holds text, plain or formatted,
although a text size change made in Settings reaches it
([#2231](https://github.com/unwired-dev/product/issues/2231)). Before iPad
expands it, the docked reply shows From on a row of its own, wider than it is
tall and within the screen, with the body in reach and Subject and To each
scrolling into reach
([#2882](https://github.com/unwired-dev/product/issues/2882)); the journey
keeps a screenshot of it.

These steps still use touch on iPhone and iPad:

- Opening the palette, by the header swipe or the iPad command input. iOS
  offers no Command-K without native key commands.
- Opening a row on iPhone. On iPad, J and K open rows beside the reader, and Down
  and Up Arrow in the search field open its results
  (`testIPadNextPreviousMessage`, [#3742](https://github.com/unwired-dev/product/issues/3742),
  [#3858](https://github.com/unwired-dev/product/issues/3858)).
- Returning the caret to the reply's body after Tab moves it to To, and
  placing it after the link in the reopened Draft for Edit Link.
- The Format panel and format bar controls, including Add Link, Edit Link,
  Undo and Redo, and dismissing the Link Editor.

These gaps belong to [#849](https://github.com/unwired-dev/product/issues/849).

It runs XCTest's accessibility audit on the Inbox, Mailboxes, Command Palette,
Settings, reader, composer and Link Editor, and prints each issue as an `ACCESSIBILITY` JSON
line in the test log, with a screenshot of each audited screen. An audit that includes the
description audit runs it first, on its own, then the other types: run with every type, it
reported views it could not locate on iPad Mailboxes in each of ten runs, and alone in none of ten
([#2843](https://github.com/unwired-dev/product/issues/2843)).
The audit handler permits these known findings:

- the software keyboard's suggestion cells;
- an email address used as a label: a sender's, or the Apple relay address
  that names the signed-in account;
- the reader's sender monogram, whose initials repeat the sender name beside it
  and for which the handler permits at most one unlocated-text finding;
- the contrast of a disabled button, which WCAG does not require, such as the
  iPad Link Editor's Apply before a link is entered;
- unlocated text while an iPad popover is open, such as the Link Editor,
  Filters or Sync Status details: the popover hides the window behind it from
  accessibility, and the audit reports the text it still sees there, such as
  the Mailboxes sidebar's rows. A plain UIKit split view behind a SwiftUI
  popover does the same (#1403).

Other findings fail the journey. On iPad the composer and its Link Editor are
audited expanded:
floating, it leaves the message visible behind it as a backdrop hidden from
accessibility and touch, which the audit reports as text it cannot locate.
CI does not run this scenario; it is local native evidence.
It does not replace VoiceOver, Full Keyboard Access or the
owner's physical-device runs. On iPad, XCUITest sometimes waits 60 seconds per
step for the app to settle while the software keyboard is shown, so a run can
take an hour; the iPhone run takes about two minutes.

## Inbox visual journey

`testInboxVisual` runs on an `open-read-relaunch` Release build through `bun run test:visual`
([#1061](https://github.com/unwired-dev/product/issues/1061)), on iPhone in portrait and on
iPad in landscape ([#1062](https://github.com/unwired-dev/product/issues/1062)). It launches the preview Inbox in
Light and then Dark with a fixed clock, locale, text size and time zone, and keeps a
whole-screen capture of each once it stops changing, named `Visual Inbox (light)` and
`Visual Inbox (dark)`, with a `Visual environment` record. The [visual report](visual-report.md)
compares them with the pinned Figma frames and the reviewed baselines; CI runs it in the
non-required **Expo visual report** job.

## Reference device history

The iPhone reference, the owner's physical iPhone 17 Pro Max on iOS 27, was
nominated in [#1106](https://github.com/unwired-dev/product/issues/1106) on
2026-10-21. Evidence from the former iPhone 17 reference does not qualify its
replacement; [ADR 0018](adr/local-mail.md#adr-0018-set-a-local-mail-performance-budget) records that
decision. Qualification uses the available physical iPhone, iPad and Mac;
standard non-Pro iPhone access is not required. This qualification scope does
not change product hardware support.

The iPad reference, the owner's physical iPad Pro 13-inch with Apple M4
(`iPad16,5`), was nominated in
[#1105](https://github.com/unwired-dev/product/issues/1105) on 2026-10-21. At
nomination it ran iPadOS 27.0.1 (24A446). Its RAM and storage capacity were not
exposed by the host tooling.

## Swift Inbox pilot

Use the [signed Debug apps](architecture/swift-client-architecture.md#signed-inbox-pilot)
on fresh iPhone and iPad Simulators and a Mac with an unused pilot container.
Use the same [Archive trace](../native/mail-client/Tests/Fixtures/archive-v1.json)
on each host. The fixture has one message per Thread. Check Light and Dark,
the accessibility names for unread rows and actions, and the body in WebKit.

1. In the offline connection open **Lisbon weekend — final plan**. Verify the
   letter ends with Ana, with no tracking image or script output. On Mac open
   a second window and select the contract from Tomáš there.
2. Archive Lisbon from the first window (E on a keyboard). Check one waiting
   action and no Lisbon row in either list. The second window keeps its own
   reader. Close the first window and quit. Relaunch before refreshing. The
   pending change must still be there.
3. Refresh to reconnect. The waiting count clears. Relaunch and verify the row
   stays absent. The controlled provider must show two requests and one effect.
4. Switch to the undo connection. Lisbon has the same ID and is still present.
   Archive and Undo. Both replies are lost. Relaunch, refresh and relaunch
   again. Lisbon stays present with no pending work. The provider must show
   two requests and two effects. Compare with the nine checkpoints in the
   [worker replay](architecture/swift-client-architecture.md#compare-archive-across-restarts).

### Swift iPhone Mark as Read

Run the [Reading UI test](architecture/swift-client-architecture.md#signed-inbox-pilot)
on a fresh iPhone Simulator with the interactive pilot. Set Personal to
**Manually**, open **Lisbon weekend — final plan** for longer than two seconds
and return to the Inbox. The row stays unread. Set Personal to **Immediately**
and open the same message again. The row is now read.

### Swift Mac warm-cache comparison

Use the Mac [mock signing setup](macos-client.md#verification) on the reference
host. Generate the testing project. The Mac runner signs a disposable copy
with the same [registration-performance](../apps/macos/native-tests/WindowTests.swift)
scenario marker, writes timing evidence beside it and removes the copy and keys.
Only mark the dedicated pilot build from this command.

```sh
mise exec -- ruby apps/apple/create-project.rb --testing
mise exec -- zsh scripts/with-native-build-lock.zsh xcodebuild \
  -project apps/apple/PilotTesting.xcodeproj -scheme UnwiredMac \
  -configuration Release -destination platform=macOS \
  -derivedDataPath "$PWD/apps/apple/DerivedData/timing" -onlyUsePackageVersionsFromResolvedFile \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG' CODE_SIGNING_ALLOWED=NO build || exit 1
app="$PWD/apps/apple/DerivedData/timing/Build/Products/Release/UnwiredMac.app"
codesign --force --sign "$UNWIRED_SIGNING_IDENTITY" "$app/Contents/Frameworks/Sentry.framework"
plutil -replace UnwiredMockScenario -string registration-performance "$app/Contents/Info.plist"
mise exec -- bun run --cwd apps/macos test:native "$app" testSwiftPilotPerformance
```

The [fixture](../native/mail-client/Sources/MailScenarios/Performance.swift)
uses the maintained Thread counts (126 and 128), interleaved dates and five
sample subjects per mailbox. Both connections use synthetic Gmail storage.
Every body is rich HTML, so the endpoint always includes isolated WebKit.
The maintained sample mixes plain and rich messages.

After seeding, measure ten warm launches, prime five opens per connection,
rotate through both and All Inboxes seven times, then open the five bodies twice
per connection. Use the runner's nearest-rank p95 from mouse release to the
first successful accessibility query, or from the launch request for launches.
`PERFORMANCE` reports the last app process's peak physical footprint in bytes.
XCUITest evaluates its queries on the app's main thread, so a launch sample's own
query can log a stall of over 100 ms. For stalls, the test uses separate launches that
nothing queries: the first launch for 10 seconds and ten warm launches for 3 seconds
each. It fails when one of them blocks the main thread for 100 ms or longer after
`bootstrap`. Compare any other stalls in `lifecycle.jsonl`
with the preceding launch timestamp. Keep the samples and host load with the issue. The app uses the
Release configuration. `DEBUG` adds the synthetic mailbox and the pilot's local
Draft storage, and also applies to Swift package dependencies. It is not the
shipping archive, which [excludes the fixture](../apps/apple/check-archives.rb),
and does not substitute for physical devices.

### iPhone and iPad warm-cache comparison

Use the [physical references](#reference-device-history), unlocked and connected
by USB, one at a time. Use a fresh checkout with the [Expo tools](expo-client.md#install-and-run),
a development signing team with both devices registered, and Xcode 27.3. Export
`UNWIRED_DEVELOPMENT_TEAM` and set `device` to the device UDID. Check first that
none of the three mock IDs below is installed. Keep the person's own apps and
Keychain intact. The [build](../apps/mobile/native-tests/performance/build.zsh)
uses automatic provisioning for separate mock IDs. It generates the Expo
workspace in a temporary copy under `scratchpad/` so ordinary device builds
cannot reuse the mock scenario. It temporarily adds the same timing probe
to each generated app target and omits push and Apple sign-in entitlements
from the synthetic Expo app.

```sh
bench=apps/mobile/native-tests/performance
d="$PWD/scratchpad/comparison"
mise exec -- zsh "$bench/build.zsh" "$d"
timeout 30 xcrun devicectl device info apps --device "$device"
timeout 90 xcrun devicectl device install app --device "$device" \
  "$d/pilot/Build/Products/Release-iphoneos/UnwiredMobile.app"
timeout 90 xcrun devicectl device install app --device "$device" \
  "$d/mobile/Build/Products/Release-iphoneos/UnwiredMail.app"
mise exec -- zsh "$bench/run.zsh" "$d" "$device" pilot phone-pilot-1
mise exec -- zsh "$bench/run.zsh" "$d" "$device" mobile phone-mobile-1
```

Run each client twice per device, with a new run name each time. If XCTest
asks for a passcode, the owner enables UI Automation on the device. Stop if a
system prompt or notification interrupts the test and discard the incomplete
run. After the last run on a device, remove only the apps installed by this
comparison.

```sh
for suffix in pilot.mobile performance inboxprobe.xctrunner; do
  timeout 45 xcrun devicectl device uninstall app --device "$device" "dev.unwired.mock.$suffix"
done
```

The [journey](../apps/mobile/native-tests/performance/WarmCache.swift) opens
five bodies per connection, returns to All Inboxes and measures ten relaunches,
21 switches and ten opens per connection. Before each relaunch, except on the
maintained iPhone app, the runner backgrounds the app so it can save the
selected view. Each timed launch must show both mailboxes without help.
Both fixtures have 126 and 128 Threads. The maintained Release app uses the registration-performance Microsoft
and Gmail mailboxes with plain and rich bodies. The Swift pilot uses the
[Mac fixture](#swift-mac-warm-cache-comparison), two synthetic Gmail stores
and HTML throughout. Both apps use the Release configuration. The pilot also
sets `DEBUG` for its synthetic mailbox, as on Mac, so it is not the shipping
archive. The Mac-only spare WebKit view does not run on iOS.

The app and runner share device uptime. Launch starts at the request. A
selection starts at touch release, excluding the tap to reveal the sidebar or
menu. Timing ends when accessibility finds the expected rows from both
mailboxes or the selected mailbox alone, or the expected body text in the
reader (in WebKit for Swift). The runner skips its post-event idle wait during
sampling. Event completion and queries still make these upper bounds. An
overrun leaves the [budget](agents/native-validation.md#performance-qualification)
unproven. Keep the run directory with the log, host load, result bundle,
app evidence and nearest-rank p50 and p95 report. Samples remain in run order.
The maintained synthetic relay records a timestamp for each provider body
read. Check that the first run on a fresh install records priming requests.
The report rejects a provider body read at or after the first measured
relaunch, a missing launch or touch and an incomplete sample group. It does
not check reads between priming and that relaunch. A repeat may prime from disk.
The app pings the main queue every 10 ms after the preceding ping finishes,
starting at process initialization. The report lists observed delays of at
least 100 ms and identifies overlapping samples. The last observed lifetime
peak physical footprint is for the final app process alone, excluding WebKit
child processes.

XCTest needs about a second to attach to a launched app, and its queries run on
the app's main thread, so judge launch time and stalls by the samples that
nothing queries. After the Swift app's test, `run.zsh` starts it ten more times
with `devicectl` and opens Settings after each, so iOS saves the selected
mailbox. `launchAlone` gives the time from the kernel starting the process until
All Inboxes is on screen, and the stalls of the first 2.5 seconds. The report
rejects a launch that shows another list, reads a provider body or never answers
on the main queue after them. For both apps the test also opens five messages
and queries nothing for a second after each; `bodyAloneStallsMs` lists the
stalls of that second. XCTest is still attached and recording the screen during
those opens.

On an iPhone or iPad, the UI test's switch and message-open times stay above
200 ms because of its own queries and waits. To judge the
[200 ms budget](agents/native-validation.md#performance-qualification) for the
Swift app, run [`shown.zsh`](../apps/mobile/native-tests/performance/shown.zsh)
twice after `run.zsh`, before removing the apps:

```sh
mise exec -- zsh "$bench/shown.zsh" "$d" "$device" phone-shown-1
```

It opens the same bodies and switches the same mailboxes in a newly launched app.
Nothing queries the app for a second after each tap; then the test checks that
the right mailbox or message is there. The app checks its own views on every
frame. These endpoints stand in for what a person sees; they do not observe the
display itself:

- `shown.switch`: the frame after the list last changed height within the second.
  More than one value for a mailbox in `heights` means that a list was still
  settling. The iPad does this on its first switch to All Inboxes after a launch.
- `found`: the reader has given the web view its height, and WebKit has answered
  with the message text.
- `shown` for a message: WebKit's next presentation after `found`.

The checks themselves take time that has not been measured, so a result just
over the budget does not prove a miss. The first open after a launch is included.
Each sample ends about a second after the tap, when the test logs its `SHOWN`
line. `shown.py` rejects the whole run when the probe has not recorded the message
by then, or when the list's last recorded event is a change, even if the UI test
passed. Keep the logs of a rejected run: the app may have been slow, but the
rejection alone does not prove it.
Discard a run that a notification or system prompt interrupts.
