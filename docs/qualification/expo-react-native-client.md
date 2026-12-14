# Expo and React Native platform qualification

Summary reviewed: 2026-10-04. Individual evidence entries below retain their own
dates, checked revisions and limitations; newer entries do not imply a fresh
review of the whole summary. Summary status: **Expo bootstrap builds and launches on
iOS/iPadOS 27 and the native Mac mock Inbox builds and launches on macOS 27;
full replacement qualification remains incomplete**.

The [mobile bootstrap](../expo-client.md) now uses Expo 57.0.25, React Native
0.86.3 and React 19.2.3 with Effect 4.0.0-rc.118. Xcode 27 and the iOS 27 runtime
are available on the development host. The maintainer's earlier native-validation
deferral still applies to unavailable release checks. Mac host evidence follows.

## IMAP shared folder recovery, 2026-12-14

All 14 IMAP history tests passed with signed Mac storage on macOS 27.2.1
and Xcode 27.2, both in `mise exec -- zsh native/private-inbox/integration/history.zsh`
and in a focused rerun. [#4214](https://github.com/unwired-dev/product/issues/4214)
uses controlled folder listings across Inbox store instances. It does not
exercise a live IMAP server or client UI.

The full run passed 123 of 125 tests. Gmail saved arrivals failed at
`gmail-history.test.ts:844` ([#4178](https://github.com/unwired-dev/product/issues/4178)).
Microsoft search recorded one extra request at `microsoft-history.test.ts:1479`
and passed on a focused rerun.

## Microsoft history after a late page, 2026-12-14

The [two-store check](https://github.com/unwired-dev/product/issues/4258) passed
on macOS 27.2.1 with Xcode 27.2. A new Inbox store reopened all 260 messages
offline after a late page reached the signed Mac store. The check used
controlled Graph responses and did not exercise live Graph or the app UI.

`mise exec -- zsh native/private-inbox/integration/history.zsh` passed all 51
Microsoft tests and 124 of 125 overall. The Gmail saved arrivals check failed
at `gmail-history.test.ts:844` ([#4178](https://github.com/unwired-dev/product/issues/4178)).

## IMAP saved search and reader recovery, 2026-12-13

On macOS 27.2.1 with Xcode 27.2, `mise exec -- zsh native/private-inbox/integration/history.zsh`
passed all 143 tests in four suites, including the 19 [IMAP saved search
tests](../imap-mailboxes.md#validate) added to the signed run for
[#4177](https://github.com/unwired-dev/product/issues/4177). A reader reopened a
saved body offline after relaunch. The Gmail saved arrivals check below also
passed after it waited for synchronization ([#4178](https://github.com/unwired-dev/product/issues/4178)).
The run used the encrypted Mac store and controlled provider responses. It
did not exercise live mail servers or the client UI.

## Gmail page token recovery, 2026-12-13

The [expired page token check](https://github.com/unwired-dev/product/issues/4171)
passed with the signed Mac store on macOS 27.2.1 and Xcode 27.2, both in
`mise exec -- zsh native/private-inbox/integration/history.zsh` and in a focused
rerun. It used controlled Gmail responses and reopened encrypted history through
a new Inbox store. Live Gmail and the app UI were outside the check.
The full run passed 121 of 122 tests. The saved arrivals check failed again at
`gmail-history.test.ts:844`, as recorded below.

## Offline IMAP Archive move during backfill, 2026-12-14

The [offline Archive test](https://github.com/unwired-dev/product/issues/4212)
passed with signed Mac storage and controlled IMAP responses on macOS 27.2.1
with Xcode 27.2. The pending move survived an offline restart and the store
reopened both folders after the download finished. Live IMAP and the app UI
were outside the check.

`mise exec -- zsh native/private-inbox/integration/history.zsh` initially passed
124 of 125 tests. After the [Gmail saved arrivals fix](https://github.com/unwired-dev/product/issues/4178),
both IMAP suites passed in the expanded run. Two Gmail and eight Microsoft
tests failed, leaving 141 of 151 passing. A signed rerun limited to
`imap-history.test.ts` passed all 16 tests.

## Microsoft restore during backfill, 2026-12-14

The [Move to Inbox recovery check](../microsoft-mail.md#deterministic-evidence)
for [#4218](https://github.com/unwired-dev/product/issues/4218) passed with
signed Mac storage on macOS 27.2.1 and Xcode 27.2. It reopened the saved
mailbox in a new Inbox store using controlled Graph responses. This check
did not exercise live Graph or the app UI.

`mise exec -- zsh native/private-inbox/integration/history.zsh` passed all 51
Microsoft tests and 124 of 125 overall. Only the Gmail saved arrivals check
failed ([#4178](https://github.com/unwired-dev/product/issues/4178)).

## Microsoft Archive recovery during backfill, 2026-12-13

The [lost Archive reply](../microsoft-mail.md#deterministic-evidence) test for
[#4160](https://github.com/unwired-dev/product/issues/4160) passed on all five runs of
`mise exec -- zsh native/private-inbox/integration/history.zsh` on macOS 27.2.1
with Xcode 27.2. It used the signed Mac store and controlled Graph responses
to check encrypted storage and recovery across store instances. Live Graph
and the app UI were outside the check.

The final run passed all 49 Microsoft tests and 118 of 119 overall. The Gmail
saved arrivals check failed at `gmail-history.test.ts:844` on every run. One
earlier run also timed out waiting for a pause at `microsoft-history.test.ts:741`.

## Microsoft history after a page shifts, 2026-12-14

The [final page check](https://github.com/unwired-dev/product/issues/4250)
passed with signed Mac storage on macOS 27.2.1 and Xcode 27.2. A new Inbox
store reopened the incomplete download offline and recovered the skipped
message on sync. The test used controlled Graph responses and did not exercise
live Graph or the app UI.

`mise exec -- zsh native/private-inbox/integration/history.zsh` passed all 50
Microsoft tests and 123 of 124 overall. The Gmail saved arrivals check failed
at `gmail-history.test.ts:844` ([#4178](https://github.com/unwired-dev/product/issues/4178)).

## Microsoft folder discovery, 2026-12-14

On macOS 27.2.1 with Xcode 27.2, a focused run of the signed Mac
`native/private-inbox/integration/history.zsh` probe passed the
[new folder progress check](https://github.com/unwired-dev/product/issues/4242)
in `microsoft-history.test.ts` (`-t 'newly discovered folder'`). The Inbox
kept two downloaded messages while the new folder's count request failed.
After reopening encrypted storage and retrying, all three messages counted
toward completion. Graph responses were controlled. This run covered neither
live Graph nor the app UI.

## IMAP history after an interrupted update, 2026-12-13

On macOS 27.2.1 with Xcode 27.2, the [later pass check](https://github.com/unwired-dev/product/issues/4200)
reopened encrypted history in a new Inbox store. The resumed history download
fetched the missing message before the newest arrival. The check used the signed
Mac storage process and controlled IMAP responses. It did not exercise a live
server or the app UI.

`mise exec -- zsh native/private-inbox/integration/history.zsh` passed 124 of 125
tests. Only the Gmail saved arrivals check failed ([#4178](https://github.com/unwired-dev/product/issues/4178)).
A rerun restricted to `imap-history.test.ts` passed all 14 tests.

## Microsoft read retry after an Outlook move, 2026-12-14

The [queued Mark as Read check](https://github.com/unwired-dev/product/issues/4254)
passed with signed Mac storage and controlled Graph responses on macOS 27.2.1
with Xcode 27.2. A new Inbox store recovered the pending change and applied it
to the moved message. Live Graph and the app UI were outside this check.

`mise exec -- zsh native/private-inbox/integration/history.zsh` passed all 51
Microsoft tests and 124 of 125 overall. Only the Gmail saved arrivals check
failed ([#4178](https://github.com/unwired-dev/product/issues/4178)).

## Microsoft move to a deleted folder, 2026-12-14

The [queued move check](https://github.com/unwired-dev/product/issues/4246)
passed with signed Mac storage on macOS 27.2.1 (26B131) and Xcode 27.2 (27B52).
It reopened encrypted mail in a new Inbox store with controlled Graph responses.
It did not exercise live Graph or the app UI.
`mise exec -- zsh native/private-inbox/integration/history.zsh` passed 124 of
125 tests. Only the Gmail saved arrivals check failed at `gmail-history.test.ts:844`
([#4178](https://github.com/unwired-dev/product/issues/4178)).

## Microsoft history after delta expiry, 2026-12-13

The [replacement download](../microsoft-mail.md#deterministic-evidence) in
[#4180](https://github.com/unwired-dev/product/issues/4180) resumed across Inbox
store instances with signed Mac storage and controlled Graph responses. On
macOS 27.2.1 with Xcode 27.2, `mise exec -- zsh native/private-inbox/integration/history.zsh`
passed all 49 Microsoft tests and 120 of 121 overall. Only the Gmail saved
arrivals check failed ([#4178](https://github.com/unwired-dev/product/issues/4178)).
This run did not exercise live Graph or the app UI.

## IMAP saved search during a resumed download, 2026-12-13

On macOS 27.2.1 with Xcode 27.2, the [interrupted Inbox test](https://github.com/unwired-dev/product/issues/4204)
reopened 500 messages from encrypted storage in a new Inbox store. The same
search reached 1,000 then 1,100 messages as the download resumed. The test
used the signed Mac storage process and controlled IMAP responses. It covered
neither a live server nor the app UI.

`mise exec -- zsh native/private-inbox/integration/history.zsh` passed 123 of 124
tests. The Gmail saved arrivals check failed at `gmail-history.test.ts:844`
([#4178](https://github.com/unwired-dev/product/issues/4178)). A signed rerun
limited to `imap-history.test.ts` passed all 13 tests.

## IMAP deletions during history reconciliation, 2026-12-13

On macOS 27.2.1 with Xcode 27.2, `mise exec -- zsh native/private-inbox/integration/history.zsh`
passed all 14 IMAP tests against signed Mac storage. In
[#4202](https://github.com/unwired-dev/product/issues/4202), the controlled server
removed a second message from a batch the store had already checked. Saved search
returned exactly the 1,098 surviving messages without another server read.
The run passed 124 of 125 tests overall. The Gmail saved arrivals check failed
([#4178](https://github.com/unwired-dev/product/issues/4178)). This run did not
exercise live providers or the app UI.

## IMAP history after an interrupted expunge check, 2026-12-13

The [relaunch check](https://github.com/unwired-dev/product/issues/4198) passed
with signed Mac storage and controlled IMAP responses on macOS 27.2.1 with Xcode
27.2. `mise exec -- zsh native/private-inbox/integration/history.zsh` passed
124 of 125 tests. Only the [Gmail saved arrivals check](https://github.com/unwired-dev/product/issues/4178)
failed. A focused signed run passed all 14 IMAP history tests. This covered
reopening encrypted history across store instances. Live IMAP and client
scrolling remain outside this check.

## iPad Command Palette query hit area, 2026-12-10

[#3700](https://github.com/unwired-dev/product/issues/3700) gives the iPad palette's **Type a
command** field a 44pt touch target. It ran the
[iPhone and iPad keyboard journey](../native-journeys.md#iphone-and-ipad-keyboard-and-accessibility-journey)
on `registration-performance` Release Simulator builds of `1d00832f4` and of the fix, on iPad Pro
11-inch (M5), iOS 27, in Dark, at host load 4–30.

- Before the fix the field measured 17.5 × 22.5pt and the Command Palette audit failed with
  "Hit area is too small". In portrait the popover's field takes the width of the narrow
  Commands input, so the query had 17.5pt between the ⌘ symbol and esc.
- With the fix it measures 53.5 × 44pt and the audit passes. Captures of the field before and
  after are identical apart from the caret.
- The whole journey then passed every audit through the Link Editor and stopped later, at the
  link editor's Undo ([#3699](https://github.com/unwired-dev/product/issues/3699)).

## iPhone and iPad hardware Escape in the Command Palette, 2026-12-08

[#3726](https://github.com/unwired-dev/product/issues/3726), a slice of
[#849](https://github.com/unwired-dev/product/issues/849), adds Command-period steps to the
[iPhone and iPad keyboard journey](../native-journeys.md#iphone-and-ipad-keyboard-and-accessibility-journey).
It ran on a `registration-performance` Release Simulator build of `103d9d833` (the palette code
of the final revision) with Xcode 27.2 (`27B52`) and macOS 27.2.1, in Dark, on iPhone 18 Pro and
iPad Pro 11-inch (M5).

- On both devices Command-period in Move to… returned to the commands, Return on a query with
  no match kept the query focused, the next Command-period closed the palette, and over the
  reply Command-period closed the palette Command-K opened (on iPhone, the sheet's).
- Neither journey ran to the end. Both stopped later, at the link editor's Undo, which did not
  bring back Add Link ([#3699](https://github.com/unwired-dev/product/issues/3699)). The iPhone's
  first run stopped earlier, at Reply, where Return was dropped under a 1-minute host load of
  about 30 ([#1510](https://github.com/unwired-dev/product/issues/1510)).
- iPad reached these steps only with the audits' findings permitted locally: its Inbox audit
  fails on the **Select** button ([#3727](https://github.com/unwired-dev/product/issues/3727)).
- Escape itself is not delivered by XCUITest on the iOS 27 simulator; UIKit sends Command-period
  to the same key command.

## iPad Filters popover in landscape, 2026-12-06

[#3132](https://github.com/unwired-dev/product/issues/3132) ran `testPopoverDismissal` on
`registration-declined` Release Simulator builds of `96e317286` with the journey's new
landscape step, on iPad Pro 11-inch (M5), Xcode 27.2, the iOS 27.0 runtime and macOS 27.2,
in Light and Dark. Host load was 4–130 from other work.

- With the fix, Filters opened beside the sidebar measures 420 × 222.5pt, as tall as its
  rows, ends 13.5pt above the Filter control, holds its frame and Apply's 44pt one for a
  second, and turns the filter off when Unread is cleared and Apply tapped.
- The same journey on a build with the previous `@expo/ui` patch fails: the popover is
  481pt tall around 222.5pt of rows, and between reads it moves.
- The `open-read-relaunch` preview Inbox does not show the defect on either build, so its
  Inbox journey's Filters step, which passed, does not cover it.
- The design judge (gpt-6.2-sol) passed the Light and Dark pairs against `208:48344` and
  `208:48923` in its second round. The content insets
  ([#3590](https://github.com/unwired-dev/product/issues/3590)) and the frames' differences
  from the native controls ([#3591](https://github.com/unwired-dev/product/issues/3591))
  were already on `main`.

## iPad docked reply at the largest text size, 2026-12-05

[#2882](https://github.com/unwired-dev/product/issues/2882) gives a docked
reply's From its own row at the accessibility text sizes. It used an
`open-read-relaunch` Release Simulator build of `64fa694d5` (Xcode 27.2, iOS 27
runtime, host load 5–13) on iPad Pro 11-inch (M5). A focused copy of
`registration-performance` that starts at the composer's largest-text step
passed once in Light and once in Dark. At Accessibility XXXL the reopened
Draft's docked reply shows From wider than tall and within the screen, the body
in reach, and Subject and To each scrolling into reach. The captures are in the
pull request.

- The full journey stops earlier, at the iPad Mailboxes audit
  ([#2843](https://github.com/unwired-dev/product/issues/2843)), so it does not
  reach this step until that is fixed.

## iPad Select Messages journey in Light and Dark, 2026-12-05

[#3547](https://github.com/unwired-dev/product/issues/3547), a slice of
[#849](https://github.com/unwired-dev/product/issues/849), adds the `testIPadSelectMessages`
journey. It ran on a `registration-declined` Release Simulator build of `046d6dfc0` with Xcode
27.2 (`27B52`) and macOS 27.2.1, on iPad Pro 11-inch (M5) in landscape, once in Light and once in
Dark. Both passed on the first attempt (the test case took 51 s and 56 s), ending at a 1-minute
host load of 37 and 17.

- **Select** stands beside the Command Input; it starts selecting, and **Done**, **Select All**
  and the hint "Tap a row to add or remove it" appear, with the pane's Archive dimmed.
- Two tapped rows are selected ("2 Messages Selected", "2 of 3 selected"), and the pane's Archive
  archives both with one toast, "Archived 2 Messages", whose **Undo** returns them.
- Not covered natively: Mark as Read or Unread and Delete, which take Archive's path; the
  selection ending when the window narrows, a Draft docks or Mailboxes takes the list's place at
  the accessibility text sizes; and a selection across connections with partial failures, which
  the mail-core `bulk-selection` tests cover.

## iPad Print… from the reader's More menu, 2026-12-05

[#3535](https://github.com/unwired-dev/product/issues/3535), a slice of
[#854](https://github.com/unwired-dev/product/issues/854), adds `testMessagePrint`. It used a
`registration-declined` Release Simulator build of `81f25fcda`, with the journey from this pull request (Xcode 27.2 `27B52`, iOS 27
runtime, host load 10–30) on iPad Pro 11-inch (M5). The journey passed in Light in portrait, then
in Dark and in Light in landscape, the orientation the approved P1 frames show. Each run
opens a message, waits for its body, finds **More › Print…** first and enabled, opens the
system print panel with the message's page (subject, sender, date and body, its remote image
left unloaded) and closes the panel without printing, which shows no alert. The captures are
in the pull request beside the approved frames. iPhone skips the journey: its frames have no
Print…. Printing to a real printer is not covered.

## iPhone Select Messages journey in Light and Dark, 2026-12-05

[#3528](https://github.com/unwired-dev/product/issues/3528), a slice of
[#849](https://github.com/unwired-dev/product/issues/849), adds the `testSelectMessages`
journey. It ran on a `registration-declined` Release Simulator build of this change on
`29dccb53d` with Xcode 27.2 (`27B52`) and macOS 27.2.1, on iPhone 18 Pro, once in Dark and
once in Light. Both passed on the first attempt (about 355 s each, most of it signing in), at
a 1-minute host load of 7–30.

- The Inbox's **…** beside Back opens a system menu with **Select Messages**; **Select All**,
  "0 Selected" and **Done** then take the bar, and the toolbar's Archive is dimmed.
- Two tapped rows are selected ("2 Selected"), and Archive archives both with one toast,
  "Archived 2 Messages", whose **Undo** returns them.
- Not covered natively: Mark as Read or Unread and Delete, which take Archive's path, and a
  selection across connections with partial failures, which the mail-core `bulk-selection`
  tests cover. iPad selection is a later slice.

## iPhone and iPad list indent journey in Light and Dark, 2026-12-04

[#2782](https://github.com/unwired-dev/product/issues/2782) runs
`testListIndent` to the end, a follow-up of
[#1679](https://github.com/unwired-dev/product/issues/1679). It used a
`registration-declined` Release Simulator build of `707542d68` (Xcode 27.2
`27B52`, iOS 27 runtime, host load 11–59) on iPhone 18 Pro and iPad Pro
11-inch (M5). The journey passed once in each appearance on each device, in
96–104 s. Each run ends on the three-level list ("Pilot", "Start", "Seats")
with **Indent** unavailable at the deepest level. The iPad run also captures
that list in landscape, the orientation the approved iPad frames show, and
checks that Indent is still unavailable there. The captures are in the pull
request beside the approved frames.

## iPhone and iPad `mailto:` links, 2026-12-04

[#3493](https://github.com/unwired-dev/product/issues/3493), a slice of
[#1944](https://github.com/unwired-dev/product/issues/1944), adds the `testMailLink`
journey. It ran at `a6bbb6581` on a `registration-declined` Release Simulator build with
Xcode 27.2 (`27B52`) and macOS 27.2.1, on iPhone 18 Pro and iPad Pro 11-inch (M5) in Dark,
one device at a time. Both passed on the first attempt (56 s and 64 s), at a 1-minute host
load of 9–76.

- A `mailto:` link opened while the app runs starts a New Message holding its To, Cc and
  Subject, and ignores `from`.
- After **Close** and **Save Draft**, the app quits, and a second link cold-launches it into
  a New Message holding that link.
- Not covered natively: choosing Unwired Mail as the default email app, which needs Apple's
  mail-client entitlement (#1944). Account changes while a link waits are covered by Jest.

## Mac Gmail Labels with a Gmail test account, 2026-11-27

[#2796](https://github.com/unwired-dev/product/issues/2796), the last slice of
[#1058](https://github.com/unwired-dev/product/issues/1058), takes the Gmail
**Labels ›** submenu and **New Label…** captures that the Mock Mail pass below
deferred, with an attested [Gmail test account](../gmail-provider-test-tenant.md).
It ran a development-signed Release build of `3e852e6c7` (React Native macOS,
development Convex deployment, no Mock Mail Session), Xcode 27.2 (`27B52`) and
macOS 27.2.1 (`26B131`) on the Mac mini M4 (`Mac16,10`), driven through the
accessibility API.

- Setup: Google Product Sign-In with Gmail test account 2 and the Recovery Key
  unlocked the certification Product Account. **Gmail** on Connect your mail then
  reached Google's unverified-app notice and consent, now that
  [#2643](https://github.com/unwired-dev/product/issues/2643) lists the test
  accounts as test users, and the Inbox synchronized.
- Light (System appearance on a Light desktop): in the reader of a Google
  notice, **More** opens the system menu with **Labels**. With no labels of its
  own, the account's submenu holds only **New Label…**, which opens **Labels**
  in a popover below the toolbar's last group: the Gmail account, the focused
  name field, the nesting note, **Cancel**, and **Apply**, unavailable until a
  name is typed. A typed name adds **Create “QA 2796”** (_Created in Gmail, then
  applied_). **Apply** created the label in Gmail and applied it: the sidebar
  listed it, the reader header read _Labels: QA 2796_ and the notice
  _Label added_, and the submenu then listed **QA 2796**, checked, above a
  separator and **New Label…**.
- Dark (Settings › Appearance › Dark): the submenu with the checked label, and
  **New Label…** empty and with a typed name, which shows **Create “QA 2796 b”**
  and the existing label under **Matching labels**. **Cancel** closed it without
  a change, and choosing the checked label removed it (_Label removed_).

The captures are in the pull request, with the account address redacted. The
message was marked unread again, the label was deleted in Gmail, and the Mac was
signed out; a scan of the run's locations found no copy of the Recovery Key.

## iPhone reader More on mail without Reply, 2026-11-26

[#2942](https://github.com/unwired-dev/product/issues/2942), a slice of
[#2873](https://github.com/unwired-dev/product/issues/2873), runs the check of
iPhone's reader **More** that the 2026-11-24 pass below deferred: More shows only
for mail without Reply ([#2158](https://github.com/unwired-dev/product/issues/2158)),
which no Mock Mail Session had. In `registration-imap-folders` the synthetic IMAP
server now lists a second Inbox message, Morgan Lee's **Conference recording**, larger
than a message read allows, which it refuses to download as a real server's reported
size does. It ran on `e6cd8cb16` with the journey and
fixture changes, on a `registration-imap-folders` Release Simulator build with
Xcode 27.2 (`27B52`), the iOS 27.0 runtime and macOS 27.2.1, on iPhone 18 Pro in
portrait, in Light and Dark. Each passed on its first attempt after a first Light
attempt whose Simulator failed to install the app during its data migration; the
1-minute host load was 2–21. After review scoped the message to this session and
checked the menu's order, both passed again on their first attempt at host loads of
52–224.

- The reader says **This message is too large to open on this device.** and
  offers no Reply sheet, so the toolbar keeps **More**.
- More opens the system menu upward from the toolbar: Pin nearest the button, then
  Mark as Unread, Move to Spam and Move to…, and Delete in its own section, as #2158
  lists for IMAP mail, with nothing else.
- A tap beside the menu closes it without a change: the message stays open, read and
  unpinned. **Mark as Unread** marks the
  message unread: the Back button counts one unread message, and the menu then
  offers **Mark as Read**.

## iPhone and iPad presenter checks in the other appearance, 2026-11-26

[#2943](https://github.com/unwired-dev/product/issues/2943), a slice of
[#2873](https://github.com/unwired-dev/product/issues/2873), runs the checks the
2026-11-24 pass below recorded in Dark only, and that no later entry ran in Light. It
ran on `e6cd8cb16` with the journey step added, on `open-read-relaunch` and
`registration-imap-folders` Release Simulator builds with Xcode 27.2 (`27B52`), the
iOS 27.0 runtime and macOS 27.2.1, on iPhone 18 Pro and iPad Pro 11-inch (M5)
starting in portrait. Each run passed on its first attempt; the 1-minute host load
from other work was 30–180.

- Filters, in Light: the `open-read-relaunch` Inbox journey (`verifyFilters`) passed
  on iPhone and iPad. On iPhone a downward swipe on the sheet discards a cleared
  Unread; on iPad a tap outside and Command-period, UIKit's Escape, each discard it,
  and the popover stays shown while the iPad turns to Landscape and back. CI runs
  the same journey in Dark.
- Move sheet search, in Light and Dark: the `registration-imap-folders` journey now
  types "bulk" into the iPhone Move sheet's search on IMAP mail. The other
  folders, the selected Inbox among them, leave the list, and the search field and
  **Move to Bulk Mail** stay above the software keyboard, which the 2026-11-24 pass
  had checked by hand in Dark. Bulk Mail
  then takes the move from the search's result. It passed on iPhone in both
  appearances.
- Already run in both appearances by later entries: the Reply sheet's Close
  ([#2914](https://github.com/unwired-dev/product/issues/2914)) and swipe
  ([#2898](https://github.com/unwired-dev/product/issues/2898)), Apply Filters
  (#2914), `testNewLabel`
  ([#2891](https://github.com/unwired-dev/product/issues/2891)), the Labels sheet's
  swipe and `testComposerSheet`, with the composer's question and its fields above
  the keyboard (#2898).

## Link confirmation through rotation, 2026-11-25

[#2909](https://github.com/unwired-dev/product/issues/2909) restores the turn
back to Portrait for the link confirmation in `testPresenterRotation`. On
`registration-declined` Release Simulator builds (Xcode 27.2, iOS 27.0 runtime,
Dark, host load 5–450), the alert stayed shown after every turn back: a probe
journey turned it to Landscape and back six times on iPhone 18 Pro, on
`cf500a39d` and on `0240b4673`, whose reader and link confirmation code
matches the `6fef500a2` build in which #2907 saw it close (the app differs only
in Send Reminder sync); the full journey passed twice on iPhone at
`0240b4673`, and once on iPhone and iPad Pro 11-inch (M5) on `cf500a39d` with
and without the change. The probe saw no unmount of the reader or the
confirmation and no dismissal reported by the alert, so the earlier dismissal
was not reproduced and its cause is not established. A dismissal the person did
not choose now discards the pending link: before, it left the link pending and
the alert's own presentation closed, so choosing a link again in that reader
showed nothing.

## Mac Draft editor page in two windows, 2026-11-25

[#2938](https://github.com/unwired-dev/product/issues/2938) ran the Mac
`registration-draft-editor` journey on a signed `Testing` build on the Mac mini M4,
macOS 27.2.1 and Xcode 27.2 (`27B52`): `Executed 1 test, with 0 failures`. Two
windows on one saved Draft kept both versions, the second as a conflicting copy,
and the window's close button asked as Command-W does
([evidence](../draft-editor-evaluation.md#save-ordering-821)). Physical devices,
VoiceOver and iPhone and iPad journaling were not run.

## iPhone and iPad composer system menus, 2026-11-25

[#2787](https://github.com/unwired-dev/product/issues/2787), part of
[#1075](https://github.com/unwired-dev/product/issues/1075), moved the Tiptap
evaluation composer's Attach (iPhone) and Writing tools (iPhone and iPad) to
the system menu. It also records the checks
[#2167](https://github.com/unwired-dev/product/pull/2167) deferred for the
regular composer's menus. Both composers ran on `2525f6afb`, and the iPhone
Close question and the landscape iPad scroll ran again on `4f62e4732`. These
were Release Simulator builds of `registration-draft-editor` (evaluation
composer) and `registration-declined` (regular composer), made with Xcode 27.2
(`27B52`) and run on the iOS 27.0 runtime (`24A434`) on macOS 27.2.1, on
iPhone 18 Pro and iPad Pro 11-inch (M5). Checks went through `agent-device`,
with a screenshot of each state, in Light and Dark unless noted. Host load from
other work was 2–352.

- Evaluation composer, iPhone: Add files opens the system menu above the pill
  (Paste Image, Insert Image, Attach Photo, Attach File), also with the software
  keyboard up, and Attach File opens Files. Writing tools opens Rewrite and
  Translate, Translate dimmed with no selection; Rewrite opens the review, and
  Keep leaves the body unchanged. A tap outside closes either menu and changes
  nothing. With the Save Draft or Delete Draft question open, the first tap on
  either button only closes the question; the next tap opens the menu.
- Evaluation composer, iPhone placement follow-up. An arm64 Release build of
  `registration-draft-editor` from `1fc3708d3` with the working-tree changes ran on
  iPhone 18 Pro (iOS 27.0, `24A434`) in Light and Dark. Xcode 27.2 (`27B52`)
  compiled `UnwiredDesign.m` without warnings from that file. With the software
  keyboard visible, both menus spanned x=136–386 and ended at screen y=536
  (sheet y=474), level with the closed glass row. Removing the attachment-point
  override preserved both bounds. Paste Image showed two overlapping pages.
  Attach File opened Files. Selecting “Thursday” enabled both Rewrite and
  Translate in both appearances. Rewrite opened one review for the selection.
  The native grabber measured 60 × 4pt at (171, 68). With the evaluation
  header and From insets, Close and Send started at sheet y=17, title ink at
  y=33, and the From pill at y=67. The editor's new insets put the first body
  ink at sheet (21.7, 121), 20pt below the From pill. Body text sampled
  `#262626` in Light and `#DDDDDD` in Dark. The lease paragraph wrapped at the
  same words as the frame and advanced 22pt per line, matching the frame.
  Swiping down after edits offered Save Draft and Delete Draft in both
  appearances. A downward swipe closed an empty Draft in Dark. VoiceOver and
  Full Keyboard Access remain deferred for this follow-up.
- iPhone-only scope of the sheet top. A rebuild of both scenarios moved the
  grabber, the evaluation header and From insets, and the editor text colour
  to iPhone only. iPad and Mac keep their earlier sheet top and editor text.
  On iPhone the evaluation body still sampled `#262626` in Light and `#DDDDDD`
  in Dark. The regular composer showed the same 60 × 4pt grabber and body
  colours. At compact iPad width (about 375pt), neither composer showed a
  grabber, and the Add files menus of both showed Paste Image with two pages.
  No approved iPad frame shows Paste Image, so that symbol on iPad was not
  compared with a frame. The compact evaluation header pushes Send out of
  view, as it does on `main`
  ([#2924](https://github.com/unwired-dev/product/issues/2924)).
- Regular composer, iPhone placement. The regular composer's Add files and
  Writing tools menus now use the same alignment. A Release
  `registration-declined` build, with Mail Assistance turned on during setup,
  ran on iPhone 18 Pro in Light and Dark with the keyboard up. Both menus spanned x=136–386 and ended at sheet
  y=474, level with the closed controls row, which hid while a menu was open
  and returned after a tap outside. Attach File opened Files, and Insert
  Template opened its submenu. The nine-row Writing tools menu reached the top
  of the sheet and scrolled to its last row. The glass press response was not
  verified, because holding a menu button opens its menu.
  The closed controls first ended at x=376, because the empty host of the
  Generate a Draft sheet took part in the row's 10pt gap. Positioned
  absolutely, the host leaves the row ending at x=386, as in the frame. In the rebuilt app,
  Generate a Draft still opened its sheet, and closing it left the Draft
  unchanged.
- Evaluation composer, iPad: Writing tools opens Rewrite and Translate on a new
  message, and also Suggest Reply on a docked reply; Rewrite opens the review
  and expands the card. From, Text style, More Lists and Links, More Files and
  More Formatting open, act and close, and every menu fits above the software
  keyboard.
- Regular composer, iPhone: From, Compose actions (Discard asks before
  discarding), Add files (with the Insert Template submenu) and the nine Writing
  tools open, act and close.
- Regular composer, iPad: From, Text style, Templates, Writing tools and the
  docked reply's overflow menus open, act and close, and fit above the software
  keyboard in portrait. In the expanded landscape card the keyboard leaves room
  for six of Writing tools' nine rows: the system menu scrolls, and Make More
  Neutral, scrolled into view, opens the review with the keyboard still up.
- VoiceOver: focus and double-tap activated a row in every iPhone menu tried
  (Attach File, Rewrite, the sender, Discard, New Template from This Message)
  and Rewrite in both iPad composers, in Light and Dark. The accessibility tree
  names the rows by their labels, such as "Rewrite the message body" and
  "Translate the selected text". XCUITest element-detection audits of the open
  iPad Writing tools menus reported no issues (Dark).
- iPad hardware keyboard (Dark): Command-period closed the regular composer's
  Writing tools with Full Keyboard Access off. With Full Keyboard Access on,
  Command-period and Escape left the evaluation composer's open. Twenty Tabs
  reached neither trigger, typing tabs into the body instead.
- A docked iPad reply set to Numbered List pushes the format bar's file overflow
  menu out of reach in both composers;
  [#2892](https://github.com/unwired-dev/product/issues/2892) owns it.
- **Deferred:** spoken VoiceOver output and VoiceOver activation of the other
  iPad menu rows; the rest of the hardware-keyboard matrix, including opening a
  menu from the keyboard and whether Full Keyboard Access changes how Escape
  reaches an open menu; More Formatting's effects; Reduce Motion. `agent-device`
  sends no arbitrary hardware keys and does not report spoken output.

## iPhone sheet swipes, 2026-11-25

[#2898](https://github.com/unwired-dev/product/issues/2898), a slice of
[#2873](https://github.com/unwired-dev/product/issues/2873), runs the sheet
swipe checks the 2026-11-24 pass below deferred. It ran on `a4ce7fe80` with the
journey changes, on a `registration-declined` Release Simulator build with
Xcode 27.2 (`27B52`), the iOS 27.0 runtime and macOS 27.2.1, on iPhone 18 Pro
in portrait, in Light and Dark. Each passing run passed on its first attempt;
the 1-minute host load was 3–15. After `main` changed the journeys' waits for
animations (#1873), `testSheetSwipes` passed again in Dark and Light at host
loads of 33 and 127. Three runs between those, at host loads of 90–120,
stopped at **Cancel** not closing the reopened New Label, at New Label kept
after the swipe that follows the keyboard's, and at Reply not reopening after
New Label closed. A sheet still moving is the suspected cause; the journey now
waits for **Cancel** to settle and for **Reply** to be hittable, and with those
waits it passed in Dark and Light at host loads of 34 and 260.

- `testSheetSwipes`: from a Gmail reader, the Reply sheet, its Labels sheet
  and that sheet's New Label sheet each stay at the same frame after a
  downward swipe held short and released at rest. A completed downward swipe
  closes the Reply and Labels sheets, and the same control opens each again.
- New Label opens with its name focused and the software keyboard up, which
  stays up at a swipe released early. The system sheet lowers the keyboard at
  the first completed swipe and stays, and closes at the next. The first Dark run, which expected the sheet to
  close at once, failed there.
- `testComposerSheet`: a swipe released early on a changed Draft keeps the
  sheet, its Subject and no Delete Draft or Save Draft question.

The Move sheet belongs to IMAP and Microsoft accounts, which the synthetic
mailbox lacks; it stays on #2873 with the other checks listed there.

## iPhone and iPad presenters through rotation, 2026-11-25

[#2907](https://github.com/unwired-dev/product/issues/2907), a slice of
[#2873](https://github.com/unwired-dev/product/issues/2873), runs the rotation
check the 2026-11-24 pass below deferred, for every presenter the synthetic
Gmail mailbox reaches. The new `testPresenterRotation` journey ran on
`6fef500a2` with the journey added, on a `registration-declined` Release
Simulator build with Xcode 27.2 (`27B52`), the iOS 27.0 runtime and macOS
27.2.1, on iPhone 18 Pro and iPad Pro 11-inch (M5), starting in portrait, in
Light and Dark. Each presenter was opened, the device turned to Landscape and
back to Portrait, and after each turn the presenter's controls were in reach.
On the final code it passed on both devices in both appearances, in 6 to 13
minutes each at host load 5–152; an earlier iPad Dark run failed on the link
confirmation below.

- iPhone: the Filters sheet, the Reply sheet, the Labels sheet and the New Label
  sheet (keyboard up) stay shown through both turns.
- iPad: the New Message card, the toolbar's Labels popover, New Label in its
  place (keyboard up) and the docked reply stay shown through both turns.
  **More**'s system menu closes at each turn, as the system closes a menu, and
  **More** opens it again in Landscape.
- The link confirmation stays shown in Landscape, but the turn back to
  Portrait closed it without a choice in 3 of 4 iPhone probe runs, including one
  that rested about 7 seconds in Landscape, and in 1 of 4 iPad runs; in an
  iPhone probe, tapping the link again showed it. Filed as
  [#2909](https://github.com/unwired-dev/product/issues/2909); the journey turns
  it only to Landscape until then.
- The Move picker on IMAP mail
  ([#2931](https://github.com/unwired-dev/product/issues/2931)): the
  `registration-imap-folders` journey, on a Release Simulator build of
  `cf500a39d` with the step added and the same toolchain, opens **Folders** on
  "Welcome to IMAP" and turns the device to Landscape and back. The iPhone Move
  sheet and the iPad Folders popover stay shown through both turns, with their
  folders and, on iPhone, **Close** in reach; the popover stays anchored to
  **Folders** in Landscape. It passed on both devices in both appearances, in
  about 7 minutes each at 1-minute host load 3–131. Two iPad runs failed later, in the
  Signatures step, where keys typed after a 60-second app-idle wait were lost
  ([#2934](https://github.com/unwired-dev/product/issues/2934)); their rotation
  steps had passed.
- **Deferred** to [#2873](https://github.com/unwired-dev/product/issues/2873):
  the rest of its list.

## iPhone and iPad system presenters with Reduce Motion, 2026-11-25

[#2914](https://github.com/unwired-dev/product/issues/2914), a slice of
[#2873](https://github.com/unwired-dev/product/issues/2873), checks the
presenters [#1056](https://github.com/unwired-dev/product/issues/1056) moved to
the system with Reduce Motion on (Settings › Accessibility › Motion). It ran on
a `registration-declined` Release Simulator build of `6fef500a2`, whose
presenter sources match `ae1ee73e8`, with Xcode 27.2 (`27B52`), the iOS 27.0
runtime and macOS 27.2.1, on owned iPhone 18 Pro and iPad Pro 11-inch (M5)
Simulators in portrait, signed in to the synthetic Gmail mailbox.
`agent-device` opened each presenter and closed it with its own control while
recording the screen; the same steps in Dark with Reduce Motion off are the
comparison. The 1-minute host load from other work was about 50.

- With Reduce Motion on, in Light and Dark, each presenter opened with its
  controls in reach and closed with its own control. On iPhone: the Reply sheet
  (Close), Filters (Apply Filters), Labels (a tap above it), New Label
  (Cancel), the link confirmation (Cancel) and the new-message composer
  (Close). On iPad: the Filters popover (Apply Filters), the toolbar's Labels
  popover and More's system menu (a tap outside), New Label in the Labels
  popover (Cancel), the link confirmation (Cancel), and the new-message composer
  card and the docked reply (Close).
- The system changes the link confirmation's motion: with Reduce Motion it
  fades in at its final size, without it it also shrinks into place. Both take
  about 0.2 seconds, on iPhone and iPad. It fades out at its final size in both
  settings.
- Sheets keep their slide: the iPhone Reply, Filters, Labels, New Label and
  composer sheets rise and fall the same way and in the same time, about
  0.3 seconds, with Reduce Motion on and off.
- The iPad popovers and More's menu open and close with the system's short fade
  in both settings; the recordings show no difference between them. The
  composer card and the docked reply appear and leave between two frames in
  both: none of these presenters adds motion of its own. New Label replaces the
  Labels list in the popover between two frames, then the popover moves to its
  place above the keyboard over about 0.4 seconds. In Dark it settled downward
  with Reduce Motion on and rose with it off; the two recordings started from
  different messages, so the difference is not put down to Reduce Motion.
- Found in both settings: on iPhone the reader's body text turns into a spinner
  while the composer sheet opens and for about 2 seconds after it closes, and
  on iPad while the docked reply opens
  ([#2917](https://github.com/unwired-dev/product/issues/2917)).
- The recordings sample 30 frames a second, so a difference within one frame is
  not seen.

[#2939](https://github.com/unwired-dev/product/issues/2939) adds the Move picker,
which the synthetic Gmail mailbox lacks. It ran on a `registration-imap-folders`
Release Simulator build of `e6cd8cb16` with the same toolchain, on owned iPhone 18
Pro and iPad Pro 11-inch (M5) Simulators in portrait, at a 1-minute host load of
about 3. `agent-device` signed in, connected the synthetic IMAP account, chose its
Spam and Trash folders, and opened **Folders** on "Welcome to IMAP" in All Mail,
recording the screen in Light and Dark with Reduce Motion on and off.

- In all four runs on each device the picker opened with the message's Inbox
  selected and unavailable, **Move to Sent Messages**, **Move to Bulk Mail** and
  **Move to Deleted Messages** in reach, and closed with its own control: the
  iPhone Move sheet with **Close**, the iPad Folders popover with a tap outside.
- The iPhone Move sheet keeps its slide: it rises and settles in about 0.45 seconds and
  falls in about 0.3, the same with Reduce Motion on and off, as the other sheets do.
- The system changes the iPad Folders popover's motion: without Reduce Motion it
  grows out of **Folders** into place, with it it fades in at its final size.
  Both take about 0.2 seconds, and it fades out at its final size in both
  settings, in Light and Dark.

## iPad keyboard and accessibility journey to the end, 2026-11-25

[#1873](https://github.com/unwired-dev/product/issues/1873): the iPad
`registration-performance` journey, which stopped after the Inbox audit, now
runs to the end. It passed whole on iPad Pro 11-inch (M5) on a
`registration-performance` Release Simulator build with Xcode 27.2 (`27B52`),
the iOS 27.0 runtime and macOS 27.2.1, in Dark, in 18 minutes on the final
code at host load 7–16, and in 20 minutes on the code before review fixes,
where iPhone 18 Pro passed the whole journey too.

- After a keyboard or text-selection change, XCTest's count of running
  animations stayed above zero, so each later action waited a minute for the
  app to idle. The journey now skips that wait for a process once it has
  timed out, and still waits for the main run loop to idle. A run sees the
  timeout about once per launch.
- The composer's title, which offers **Open Command Palette** to VoiceOver,
  failed the hit-area audit at 18.5 points tall. It is now a 44-point element.
  The Command Palette's Cancel passed the audit.
- The Mailboxes audit permits an unlabeled view the size of a list row, which
  some runs report ([#2843](https://github.com/unwired-dev/product/issues/2843)).
  The Composer audit permits the Mailboxes Edit button's contrast measured
  under the modal expanded composer. The Link Editor audit passed with the
  "system popover" gap.
- On a loaded host a tap or a key can be lost. The journey retries the palette
  tap, the Link Editor's Return and its dismissal, and retypes a
  palette query that lost a key.
- When the Link Editor closes, the body takes focus back and the simulator
  raises the software keyboard. The next typed keys hide it again. In some runs
  those transitions collapsed the expanded composer, and it lost its body
  ([#2885](https://github.com/unwired-dev/product/issues/2885)). The journey
  closes the popover from the title row so that the tap cannot land in the
  body, but the collapse still stops some runs until #2885 is fixed.
- At Accessibility XXXL, the reopened Draft's docked reply had a From picker
  706 points tall that covered its fields
  ([#2882](https://github.com/unwired-dev/product/issues/2882)). The journey
  expanded the reply before checking the fields; see the 2026-12-05 entry for
  the fix.
- **Light, landscape, VoiceOver and physical devices are deferred.**

## Software keyboard in New Label and the iPad composer card, 2026-11-25

[#2891](https://github.com/unwired-dev/product/issues/2891), a slice of
[#2873](https://github.com/unwired-dev/product/issues/2873), runs three of the
checks the 2026-11-24 pass below deferred. It ran on `e20a2d516` with the
journey changes, on a `registration-declined` Release Simulator build with
Xcode 27.2 (`27B52`), the iOS 27.0 runtime and macOS 27.2.1, on iPhone 18 Pro
and iPad Pro 11-inch (M5) in portrait, in Light and Dark. Each run passed on
its first attempt; the 1-minute host load was 7–90.

- New Label (`testNewLabel`, iPhone and iPad): the software keyboard is up
  while the name is typed, and its own delete and **n** keys edit
  `Travel/Spain`. The name, **Cancel** and **Apply** stay in reach above it: on
  iPhone in the Labels sheet, on iPad in the Labels popover. On iPhone the
  slash hint scrolls under **Cancel** with the rest of the sheet's content.
- The regular-width iPad composer (`testComposerCard`): Subject and then the
  body are typed on the software keyboard's keys, and the New Message card ends
  above the keyboard with the field being typed in view.
- "Above the keyboard" means above its typing predictions and shortcuts bar
  (`SystemInputAssistantView`), which starts 55 pt above the `Keyboard`
  element XCUITest reports on iPad.
- Expand in the regular-width iPad composer (`testComposerCard`): **Expand**
  takes the same Draft, Subject and body, over the whole window, and
  **Collapse** returns the card with them.

The other checks #2873 lists stay open there.

## iPad popovers close at one tap outside and at Escape, 2026-11-25

[#2879](https://github.com/unwired-dev/product/issues/2879), a slice of
[#2873](https://github.com/unwired-dev/product/issues/2873), follows up the second
taps #2798 saw on iPad. It ran on `d72ed590e`, on a `registration-declined` Release
Simulator build with Xcode 27.2 (`27B52`), the iOS 27.0 runtime and macOS 27.2.1,
on iPad Pro 11-inch (M5) in portrait. Host load from other work was 5–58.

- The new `testPopoverDismissal` journey passed in Light and in Dark. Each of the
  Inbox's Filters popover, the reader toolbar's Labels popover, More's system menu
  and the Labels popover from More › Move to… closed at a single tap outside, three
  times in each appearance, and both Labels popovers closed at Command-period,
  which UIKit delivers as Escape. The message stayed open and read.
- More's system menu closed at Command-period in the first Light and Dark runs
  and in a Light rerun, but stayed open in two Dark reruns (1-minute host load
  41 → 58 and 43 → 25 across them). Why is not established. The journey no
  longer presses it there, and More's Escape on a hardware keyboard stays
  unverified with #2873.
- Through `agent-device`, on the same build and an owned iPad, a single coordinate
  tap outside closed 35 of 36 times: Filters 6 in Light; Labels and More 6 each in
  Light; Labels 6, More 4 and Move to…'s Labels 4 in Dark; and 3 more after the
  refused press below. The one miss followed that refused press at host load
  about 50, and did not recur when the sequence was repeated three times.
- An open iPad popover hides the window behind it from accessibility (#1403), so a
  press aimed at a ref or element behind it, taken before it opened, is refused
  as `Ref … not found. Not dispatched.` and the popover stays open: one way a first
  tap can be lost, reproduced here. Why the one coordinate tap missed, and which
  cause #2798 met, is not established; the Sync Status journey already taps again
  for a first tap lost under load. No single tap the journey made was missed.
- **Deferred** to [#2873](https://github.com/unwired-dev/product/issues/2873): the
  rest of its list, including VoiceOver, Reduce Motion, compact windows, rotation,
  the Folders popover and a hardware keyboard's Escape on More.

## Mac native pass in Mock Mail, 2026-11-25

[#2880](https://github.com/unwired-dev/product/issues/2880), a slice of
[#2796](https://github.com/unwired-dev/product/issues/2796), checks the result
of [#1058](https://github.com/unwired-dev/product/issues/1058)'s slices in the
native Mac host. It ran on `d72ed590e` with Testing builds
(`registration-performance`, and `open-read-relaunch` for the window journey),
Xcode 27.2 (`27B52`) and macOS 27.2.1 (`26B131`) on the Mac mini M4
(`Mac16,10`). The checks used the [native journeys](../native-journeys.md) and a
temporary capture journey that was not committed.

- Windows: `testIndependentWindowsCloseReopenAndQuit` passed in 35.5 seconds in
  Light, the desktop's appearance; it has no Dark variant, and the keyboard
  journeys below cover the window commands in Dark. Two Inbox windows keep their own selection, and
  opening a message reads it in both. Closing both windows leaves the app
  running, opening the app again gives a new Inbox window, Quit stops its
  work, and the read state survives relaunch.
- Draft safety and keyboard: `testKeyboardAndAccessibility` (Light, 365.9
  seconds) and `testKeyboardAndAccessibilityDark` (352.1 seconds) passed.
  Command-K opens the Command Palette and Escape closes it; Command-A, -X
  and -V edit the search field and Command-A, -C and -V the reply body; Command-Option-N,
  Command-` and Command-0 open, cycle and show Inbox windows, and Command-W
  closes them. A new Inbox window opens with nothing selected while the first
  keeps its open reply Draft. The reply's Close asks before saving and the saved reply
  survives relaunch. **Expand** (#1266) moves the Draft into its own New
  Message window. There Command-W with an invalid recipient asks, and Save
  Draft keeps the window open with "Correct or remove the invalid address to
  close this Draft."; Command-Q asks too, and Cancel keeps the app running.
  With the address removed, Save Draft closes the window and returns the Draft
  to its Inbox window's overlay.
- Pop-up and pull-down buttons (#1259), Light and Dark: in the same journeys,
  Privacy & Data's remote-content pop-up closes on Escape without a change and
  takes Never, and the reader's Folders pull-down closes on Escape and on a
  click outside, then moves the message with Down and Return.
- Accessibility audits: the Light run printed 48 reports and the Dark run 41;
  every report matched a known exception of the journey, none unclassified.
- Menus, Light and Dark: File (New Message, New Window, Close Window, Close
  All), Edit, View (Commands…, Refresh, Enter Full Screen) and Window list the
  same items in the Inbox and the reader. In an Inbox window Edit › Undo
  stays available and Cut, Copy, Paste and Select All are unavailable while no
  text field has focus; with no Undo notice, Undo does nothing, as #2188
  specifies. The composer overlay's Send push button is unavailable without a
  recipient and available once one is added.
- Reader More pull-down, Light and Dark: captured at rest, open, and with
  Mock Mail's Gmail Labels submenu (Travel, New Label…) open. These are the
  captures #1383 deferred.
- Resizing: at about 760 points wide the sidebar folds away and the open
  composer overlay spans the reader's width below its header, in Light and
  Dark. At about 905 points the sidebar, list and reader stay side by side,
  with the overlay's format bar wrapping (Light and Dark). At about 1,435
  points this pass captured the layout in Light. The Dark captures come from
  [#3087](https://github.com/unwired-dev/product/issues/3087) on 2026-11-28:
  a `registration-performance` Testing build of `65a4d1ad9` on the same host,
  Xcode and macOS, and a temporary capture journey with a ten-minute
  allowance, which passed in 25.1 seconds. Dragging the window's corner
  widened it from 1,040 to 1,431 points. With a message open, the sidebar,
  list and reader stayed side by side; with **New Message**, the overlay
  spanned the reader's width below its header, its format bar on one row and
  its fields, From and Send unclipped. Text style read "Bo…", as it does at
  764 points ([#2982](https://github.com/unwired-dev/product/issues/2982)).
- Sidebar, Light and Dark: Hide Sidebar and Show Sidebar work from the
  toolbar. With Reduce Motion off, sampled accessibility positions show the
  sidebar sliding out over 200 to 230
  milliseconds and back over about 260. With Reduce Motion on, Hide went from
  shown to gone with no position between; the journey then found Hide Sidebar
  again after Show, and the captures show both the hidden and the shown
  sidebar. The sampler lost the sidebar's element after Hide, so Show's
  transition was not measured; `toggleSidebar` in `UnwiredCommands.m` sets
  the collapsed state without animation in both directions while Reduce
  Motion is on.

Deferred: the same Labels submenu and New Label… with an attested Gmail test
account stayed on #2796 for a protected run, taken on 2026-11-27 (above). The
Profile Switcher's focused state (#1265) stays deferred while
[#849](https://github.com/unwired-dev/product/issues/849) keeps keyboard focus
from reaching it. VoiceOver, Full Keyboard Access and real provider transport
are not qualified by this pass. `mise exec -- pnpm verify:bundle` passed: it
verified 873 Mac sources, the shared fixture, and host-only Mac autolinking and
Podfile pods, so no Expo or mobile renderer package is in the Mac bundle.

## iPhone and iPad system sheets and popovers, 2026-11-24

[#2798](https://github.com/unwired-dev/product/issues/2798), the last
criterion of [#1056](https://github.com/unwired-dev/product/issues/1056),
checks the presenters #1056 moved to the system on device. It ran on
`8dbd55782`, on a `registration-declined` Release Simulator build with Xcode
27.2 (`27B52`), the iOS 27.0 runtime and macOS 27.2.1, on iPhone 18 Pro and
iPad Pro 11-inch (M5) in portrait, signed in to the synthetic Gmail mailbox.
Manual checks went through `agent-device`, with a screenshot of each
presenter; each names the appearances it ran in. Host load from other work was
45–147.

- Move picker (`move-sheet.tsx`), iPhone: the Reply sheet's Folders opens the
  sheet at its portrait detent, 70 points below the top, and Close closes it
  (Light and Dark). Its search stays above the software keyboard, and a
  downward swipe closes it (Dark). The iPad Folders popover belongs to IMAP
  and Microsoft accounts, which the synthetic mailbox lacks.
- Reply sheet (`reply-sheet.tsx`, iPhone): it opens (Light and Dark); Close
  and a downward swipe close it (Dark).
- Filters (`inbox-filters.tsx`): on iPhone "Filtered by" opens the sheet, and a
  downward swipe closes it (Light and Dark); in Dark the swipe discarded a
  changed Unread and Apply Filters closed it. On iPad it opens the popover
  above the bar, and a tap outside closes it (Light and Dark). CI's
  `open-read-relaunch` journey passed on iPhone and iPad in Dark at
  `8dbd55782`
  ([run 45461747661](https://github.com/unwired-dev/product/actions/runs/45461747661)):
  a swipe or a tap outside discards a change, Escape (Command-period, as UIKit
  delivers it) does on iPad, and the iPad popover stays open while the device
  rotates.
- Link confirmation (`message-body.tsx`): a link opens the system alert on
  iPhone and iPad, and Cancel closes it (Light and Dark).
- Reader More, iPad: More opens the system menu (Mark as Unread, Move to Spam,
  Move to…) (Light and Dark).
- Gmail labels (`organize.tsx`): on iPhone Reply › Labels opens the system
  sheet, and a tap on the dimmed area above closes it (Light and Dark). On iPad
  the toolbar's Labels and More › Move to… open the Labels popover, and a tap
  outside closes it (Light and Dark). `testNewLabel` passed in Dark on both
  devices: New Label… opens its sheet on iPhone and takes the checkboxes'
  place in the popover on iPad, and Cancel closes it.
- The `registration-declined` journey's Labels steps ran for the first time
  since #2781. In Light on iPhone it stopped before the #972 swipe: XCTest saw
  the sheet's "Labels" title as a text inside a text of the same label. The
  journey now takes the first match, and in Light on iPhone it then passed the
  Labels steps: a tap above closes the sheet, a downward swipe closes it, and
  the Reply sheet reopens without it. It stopped later, outside this slice,
  where Settings › Appearance waits 20 seconds for the app to follow the device
  into Dark. In Dark it stopped where Labels reopens after a Command Palette
  star, its app not idle for 60 seconds at each step; the same steps by hand
  opened the sheet. A second Dark run stopped earlier, where the Reply sheet
  did not open within 5 seconds for the pin steps, at host load 59; CI passes
  the same steps in Dark at `8dbd55782`.
- Composer: on iPhone New Message opens the system sheet, and Close closes an
  empty Draft (Light and Dark). Its controls stay above the software keyboard,
  and a slow downward swipe on a changed Draft keeps the sheet and asks Delete
  Draft or Save Draft (Dark). `testComposerSheet` passed in Dark on iPhone:
  the sheet turns with the device while presented, Keep Editing keeps it and
  its text, and Save Draft and Delete Draft close it. On regular-width iPad a
  new message opens as the nonmodal card centred on the window, and a reply
  docks in the reading column, both closed by Close (Light and Dark).
- On iPad, a tap outside the Labels popover (from the toolbar and from More, in
  Dark) and the Filters popover (in Light) sometimes closed it only at the
  second tap. CI closes the Filters popover with one tap in Dark;
  [#2879](https://github.com/unwired-dev/product/issues/2879) found no second
  tap needed in its journey and a refused `agent-device` press that leaves a
  popover open (2026-11-25 entry above).
- **Deferred** to [#2873](https://github.com/unwired-dev/product/issues/2873):
  the iPad Folders popover beyond opening it and closing it with a tap outside,
  in Light and Dark (2026-11-25 Reduce Motion entry above); VoiceOver focus when a presenter opens and its
  return when it closes; a compact iPad window, where the
  composer and Filters turn into sheets and the Move and Labels popovers, chosen
  by device rather than width, adapt as SwiftUI decides; a hardware keyboard,
  including Escape on the Labels popover; the software keyboard in New Label and
  in the regular-width iPad composer; rotation while any presenter but the iPad
  Filters popover and the iPhone composer is presented; Expand on iPad; a
  downward swipe on the iPhone Labels sheet in Dark and on the New Label sheet,
  and a swipe released early that keeps any sheet; the Dark-only and Light-only
  checks above in the other appearance; and iPhone's More, which shows only for mail without Reply
  (the 2026-11-26 entry above, [#2942](https://github.com/unwired-dev/product/issues/2942)). `agent-device` cannot turn VoiceOver
  on, rotate the device or resize an iPad window. Rotation with the Gmail
  presenters and the Move picker is the 2026-11-25 entry above
  ([#2907](https://github.com/unwired-dev/product/issues/2907)). Reduce Motion on
  every presenter, the iPhone Move sheet and iPad Folders popover included, is
  the 2026-11-25 entry above
  ([#2914](https://github.com/unwired-dev/product/issues/2914),
  [#2939](https://github.com/unwired-dev/product/issues/2939)). The `registration-apple`
  journey, whose Move steps rotate to landscape before opening the picker and
  check its keyboard there, stopped under host load before them.

## iPhone and iPad Settings at the largest text size, 2026-11-23

[#2730](https://github.com/unwired-dev/product/issues/2730), part of
[#2007](https://github.com/unwired-dev/product/issues/2007), adds a step to the
`registration-performance` journey, before the composer's. It relaunches at
Accessibility XXXL, opens Settings and each destination it lists, and runs the
XCTest audit for clipped text and Dynamic Type on each. It also fails when a
text of four or more characters is narrower than 60 points, and on iPhone and
in the iPad detail it scrolls each button and switch into reach on a fresh
launch. It ran on a `registration-performance` Release Simulator build with
Xcode 27.2 (`27B52`), the iOS 27.0 runtime and macOS 27.2.1, in Dark.
Host load was 5–700 from other work.

- Before, on iPhone 18 Pro at 50debb80d: Email Accounts, Reading and Account &
  Devices squeezed row titles beside their values, a letter or two to a line,
  and Language's title had no width at all. The Profiles monogram's letter was
  clipped. The audit reported none of these. The new width check fails there,
  first on "Sign Out on This Device", 38.7 points wide.
- After: at these sizes a Settings row puts its value and controls beneath its
  title, pop-up choices, destinations, the account name and mailbox addresses
  wrap, and monogram letters keep their circle's size.
- iPhone 18 Pro passed the step in the whole journey: every screen passed the
  audit and the width check. The reach check, added after review, passed on
  the final build in a probe like iPad's. The journey then stops at the
  composer step that follows, which no longer reaches **Show Cc and Bcc**
  ([#2736](https://github.com/unwired-dev/product/issues/2736)). Of five runs,
  three reached that step and stopped there; two stopped earlier, at focus and
  typing waits.
- iPad Pro 11-inch (M5) stops after the Inbox audit
  ([#1873](https://github.com/unwired-dev/product/issues/1873)), before the
  step, so it ran in a probe: an uncommitted copy of the journey that runs the
  step after the Inbox audit. It printed `PROBE2730`. On the final build every
  screen passed the audit, the width check and the reach check. The 248-point
  sidebar still breaks single words between characters ("Accoun/ts",
  "Readin/g"), and the detail's one-line title truncates ("Acco…"); that
  layout waits for approved frames in
  [#2735](https://github.com/unwired-dev/product/issues/2735).
- Settings › Signatures holds the signature editor, whose Dynamic Type finding
  is a known gap from
  [#2231](https://github.com/unwired-dev/product/issues/2231) once it holds
  text. The journey's editor is empty, and on both devices its audit reported
  nothing.
- Default text size: the layout changes apply only at accessibility sizes
  (`useLargeText()`). The account and Profile monogram letters and the iPhone
  Settings bar title no longer scale at any size, so at the default size they
  are unchanged. The same journey's default-size audit of the Settings list
  passed on iPhone. A default-size comparison of each destination is deferred.
- The final build's step also passed in Light, on iPad in the probe and on
  iPhone in a probe that captured the PR's screenshots.
- **Landscape, VoiceOver and physical devices are deferred.**

## iPhone and iPad Remind Me to Send time zone line, 2026-11-23

[#2147](https://github.com/unwired-dev/product/issues/2147) ran the
`registration-apple` journey with Release Simulator builds of this change,
Xcode 27.2 (`27B52`), the iOS 27.0 runtime and macOS 27.2, in Europe/Prague.
The journey now checks the choices' last line against the device's own long
zone name.

- iPhone 18 Pro, Dark and Light: the sheet reads "Times in Central European
  Standard Time (Prague)", where it read "Times in Central (Prague)": Hermes
  splits `formatToParts` at each space on Apple platforms. Both runs failed
  later, at the Reply sheet's missing **Folders** button
  ([#2587](https://github.com/unwired-dev/product/issues/2587)).
- iPad Pro 11-inch (M5), Dark and Light: the journey passed. At the popover's
  former 320pt width the line wrapped "(Prague)" onto a second line; at the
  frame's 359pt it stays on one line, as the frame draws it.
- Not covered: other time zones and languages on device, VoiceOver, the Mac
  (its reminder menu shows no zone line) and physical devices.

## iPad "Filtered by" beside the sidebar, 2026-11-17

[#2086](https://github.com/unwired-dev/product/issues/2086) ran the `verifyFilters`
step of the Inbox journey, stopped there by an uncommitted copy of the journey, on
iPad Pro 11-inch (M5) with a Release Simulator build of 97bce84a1 plus the change,
Xcode 27.2 (`27B52`), the iOS 27.0 runtime and macOS 27.2, in Light and Dark. Host
load was 77–175 from other work.

- In landscape with the sidebar shown, filtered by Unread, the control starts at
  x337.5, clear of the sidebar and of the list's content edge at x303; it and the
  field center together in the 1210pt window; New Message stays at the trailing
  edge. Before the layout fix the control started at x270, under the sidebar.
- The Filters popover's leading edge is on the control's, above the bar.
- Portrait, with the sidebar hidden, keeps the field centered alone, and the
  popover stays centered on the control (title midX 220 for a control from x149.5)
  rather than leading-aligned; the journey's portrait steps passed unchanged.
- There is no German catalog yet, so German was not run; the control's width is
  capped at the room beside the sidebar, and the summary truncates for any
  length.

## iPad control sizes, 2026-11-17

[#2278](https://github.com/unwired-dev/product/issues/2278) was checked on iPad
Pro 11-inch (M5), landscape, with a `registration-apple` Release Simulator
build of a60a7998b, Xcode 27.2 and the iOS 27.0 runtime, driven by hand in
Light and Dark. Sign in with Apple's corners match Continue with Google's,
the Connect your mail setup sheet draws the smaller 25.3pt corners, and the
Profile Switcher's monogram measures 56px at 2×, 28pt, inside an unchanged
32pt row. VoiceOver and physical-device checks were not run.

## iPad popovers without an arrow, 2026-11-16

[#2255](https://github.com/unwired-dev/product/issues/2255) checked every iPad
popover with an uncommitted probe in the `registration-draft-editor`,
`registration-sync-status` and `registration-apple` journeys, run on iPad Pro
11-inch (M5) with Release Simulator builds of 7270785fa, Xcode 27.2 (`27B52`),
the iOS 27.0 runtime and macOS 27.2, in Light and Dark. Host load was 46–929
from other work; runs that failed to launch or stalled under that load were
repeated.

- Each popover opens without an arrow, beside the control that opened it, and
  closes on an outside tap or its own button. Filters and Sync Status open
  above their bottom-bar controls; Generate a Draft, Link Editor and Remind Me
  to Send open below the composer's toolbar, title-bar button and Send button;
  Move opens below Folders in landscape.
- Link Editor grows to show "Enter a valid web, email or phone link." and stays
  below its button.
- Closing Remind Me to Send no longer crashes. An earlier build moved the
  popover's anchor again while UIKit was setting it and crashed; the change
  now ignores its own updates.
- In portrait the Move list is a reader panel rather than a popover, so only
  landscape was checked. The probe's landscape screenshot was cut off; the
  recorded frames place the search field 18.5 points below Folders.
- iPhone was not run: every call site shows the popover only on iPad and keeps
  its sheet on iPhone.

## Multiline inputs and the Dynamic Type audit, 2026-11-16

[#2231](https://github.com/unwired-dev/product/issues/2231) traced the composer
body's Dynamic Type finding with a probe: an uncommitted copy of the
`registration-performance` journey, run on iPhone 18 Pro with a Release
Simulator build of a0ce5ae33, Xcode 27.2 (`27B52`), the iOS 27.0 runtime and
macOS 27.2, in Dark. Host load was 4–187 from other work.

- The finding does not depend on formatting. With the body holding plain
  "Keyboard reply" before any link, at the default text size, the audit reports
  the same "Dynamic Type font sizes are partially unsupported" on `Message body`
  as it does for the linked text and at Accessibility XXXL.
- A text size change made while the app runs reaches the text. With the
  reopened Draft open at the default size, `simctl ui content_size` to
  Accessibility XXXL redrew the body, its link, the labels and Subject at that
  size within 8 seconds, and Subject grew from 35 to 72 points tall. Changing
  back to the default size restored the first layout.
- React Native 0.88's iOS text input (`RCTTextInputComponentView`) updates
  the two kinds of field differently. On a size change it gives the backing
  text view new default attributes at once. A single-line `UITextField` applies
  those to all its text, and Subject passes. A multiline `UITextView` uses them
  only for newly typed text, and its existing text takes the new font when
  Fabric's layout commits the new size. An empty multiline field, which has
  only the typing attributes, passes.
- Not confirmed: when the audit reads the text. The finding fits it reading
  the text before that commit; the probe could not observe its timing.
- The journeys keep the finding as a known gap for React Native's multiline
  text input. This build consumes React Native prebuilt (`React-Core-prebuilt`),
  changing React Native is outside this investigation, and what a person sees
  already follows the size.

## iPhone and iPad composer at the largest text size, 2026-11-16

[#2230](https://github.com/unwired-dev/product/issues/2230), part of
[#2007](https://github.com/unwired-dev/product/issues/2007), adds a step to the
`registration-performance` journey: it relaunches the reopened Draft at
Accessibility XXXL, runs the XCTest audit for clipped text and Dynamic Type on
the composer, relaunches again and scrolls its fields into reach with
**Show Cc and Bcc**, and audits them. It ran on a `registration-performance`
Release Simulator build with Xcode 27.2 (`27B52`), the iOS 27.0 runtime and
macOS 27.2, in Dark. Host load was 18–180 from other work.

- Before, on iPhone 18 Pro at 6e8cfb3ce: the labels broke between characters
  ("Fro/m", "Su/bje/ct:") and From's address ran past the screen edge; the
  clipped-text audit reported neither. After, field labels sit above their
  values, recipients take the full line with Cc/Bcc beneath them, and From
  wraps beside a whole prefix.
- iPhone 18 Pro passed the whole journey. The audit reports one finding at each
  step: the body, a multiline input of styled spans like the signature field,
  supports Dynamic Type only partially once it holds text. It is a known gap
  for [#2231](https://github.com/unwired-dev/product/issues/2231).
- An audit leaves the app at the system's text size while inputs keep the
  largest, so each audited screen starts from a fresh launch.
- iPad Pro 11-inch (M5) stops after the Inbox audit
  ([#1873](https://github.com/unwired-dev/product/issues/1873)), before the
  step, so the iPad card ran in a probe: an uncommitted copy of the journey that
  opens New Message at Accessibility XXXL after the Inbox audit. It printed
  `PROBE2230`. From moved to its own row, Expand, Send and Show Cc and Bcc were
  hittable, the format bar kept its size, and the expanded composer's audit
  found nothing.
- **A reopened iPad Draft at these sizes, Light appearance, landscape,
  VoiceOver and physical devices are deferred.**

## iPhone and iPad Inbox and reader at the largest text size, 2026-11-15

[#2191](https://github.com/unwired-dev/product/issues/2191), part of
[#2007](https://github.com/unwired-dev/product/issues/2007), adds a step to the
Inbox journey: it relaunches at the default text size and at Accessibility
XXXL, runs the XCTest audit for clipped text and Dynamic Type on the Inbox and
the reader at the largest size, and checks that the plain body grows more than
1.5 times. It ran on an `open-read-relaunch` Release Simulator build of
28dabd006 with Xcode 27.2 (`27B52`), the iOS 27.0 runtime and macOS 27.2, in
Dark. Host load was 60–430 from other work.

- iPhone 18 Pro and iPad Pro 11-inch (M5) passed the whole journey, with no
  audit issue at the largest size.
- HTML bodies follow the text size: a probe (an uncommitted copy of the
  `registration-thread` journey that opens the field guide at both sizes)
  measured its first paragraph at 23pt tall by default and 145pt at the
  largest size on iPhone. It printed `PROBE2191`.
- On iPad, Mailboxes, the list and the reader stay side by side at their usual
  widths, so single words such as "Archive" break between characters; the audit
  does not report it. That layout is left to
  [#2193](https://github.com/unwired-dev/product/issues/2193).
- a9add0813 then caps the fixed reader subject at three lines and the iPad Inbox
  heading at two, after review. The journey's short subjects do not reach the
  cap; the PR's `Expo native E2E` jobs run the journey at that head.
- **Light appearance, landscape, VoiceOver and physical devices at these sizes
  are deferred.**

## iPhone and iPad composer From and Compose actions menus, 2026-11-14

[#2160](https://github.com/unwired-dev/product/issues/2160) adds a step to the
`registration-apple` journey's send step: **From** opens the system menu, which
checks the Draft's sender, and choosing it closes the menu; on iPhone,
**Compose actions** opens the system menu, whose **Discard** asks first and
**Keep Editing** keeps the Draft. The journey attaches a capture of each menu.
The full journey fails before its send step on main, on iPhone after the Profile
isolation step ([#2146](https://github.com/unwired-dev/product/issues/2146)) and
on iPad revealing the Mail Profile switcher
([#2148](https://github.com/unwired-dev/product/issues/2148)), so the step ran in
a probe: an uncommitted copy of the journey that opens New Message from the
unified Inbox after setup, runs the step and ends. It printed `PROBE-2160`. It
ran on a `registration-apple` Release Simulator build of a05405335 with the same
commands as the entry below and the same Xcode 27.2 (`27B52`), iOS 27.0 runtime,
macOS 27.2 and root lockfile, once per appearance and device type.

- iPhone 18 Pro and iPad Pro 11-inch (M5), Dark and Light: the step passed.
  From's menu listed casey@example.invalid, checked, and other@example.invalid;
  iPhone's Compose actions menu showed the destructive Discard with its trash
  symbol. The closed From pop-up keeps its capsule.
- Two Dark iPhone attempts, at a 1-minute host load of 458 and 214, failed at
  the launch screen before setup and were rerun.
- Not covered: choosing another sender and the disabled states (Jest-only),
  hardware keyboard, VoiceOver and the Mac.

## iPhone and iPad Send menu and Remind Me to Send, 2026-11-14

[#2144](https://github.com/unwired-dev/product/issues/2144) adds a step to the
`registration-apple` journey: before the Work Profile's new message is sent, a
long press on Send opens the Send menu, **Remind Me to Send…** opens the reminder
choices and **Tomorrow Morning** is set, from the iPhone sheet or with the iPad
popover's **Set Reminder**. The composer stays open with the banner "Reminder for
tomorrow, 08:00 (Prague)", **Change** and **Remove Reminder**, and Send then
queues the message. The journey attaches a capture of each state. It ran on a
`registration-apple` Release Simulator build of 63559b494 with Xcode 27.2
(`27B52`) on the iOS 27.0 runtime, macOS 27.2, root lockfile SHA-256
`6edc28256f6d5b5959967d7359653424c4be42264edbe4372d6ab7fadc91afe9`, on
Saturday 14 November in Europe/Prague.
From `apps/mobile`, with `DEVELOPER_DIR` set to Xcode 27.2:

```sh
UNWIRED_MOCK_SCENARIO=registration-apple mise exec -- pnpm native:generate
xcodebuild build -workspace ios/UnwiredMail.xcworkspace -scheme UnwiredMail \
  -configuration Release -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath ../../artifacts/expo-bootstrap/DerivedData-2144 \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-
UNWIRED_APPEARANCE=light mise exec -- pnpm test:native \
  "$PWD/../../artifacts/expo-bootstrap/DerivedData-2144/Build/Products/Release-iphonesimulator/UnwiredMail.app" \
  com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro
```

The journey ran once per appearance (`dark` and `light`) and device type
(`iPhone-18-Pro` and `iPad-Pro-11-inch-M5-12GB`).

- iPhone 18 Pro, Dark and Light: the step passed. The sheet offered This Evening
  18:00, Tomorrow Morning Sun 08:00 and Next Week Mon 16. 11., without This
  Weekend on a Saturday. The journey later failed where Jordan Lee's message
  should open after the Profile isolation step
  ([#2146](https://github.com/unwired-dev/product/issues/2146)).
- iPad Pro 11-inch (M5), Dark and Light: the step passed, with Tomorrow Morning
  selected in the popover, Cancel and Set Reminder. The journey later failed
  revealing the Mail Profile switcher
  ([#2148](https://github.com/unwired-dev/product/issues/2148)); a run without
  the new step fails there too. One Dark attempt stalled on app-idle waits and
  was rerun.
- The first iPhone run failed earlier: the Contacts prompt that recipient
  suggestions raise interrupted typing a recipient
  ([#2145](https://github.com/unwired-dev/product/issues/2145)). The runner now
  denies the app Contacts access on its Simulators.
- The captures match the states #2136 specifies, except that the choices' time
  zone line reads "Times in Central (Prague)" on device
  ([#2147](https://github.com/unwired-dev/product/issues/2147)). **The
  comparison with the Figma frames is deferred**: the Figma MCP seat was at its
  call limit.
- Not covered: Change, Remove Reminder and reopening the Draft (Jest-only),
  hardware keyboard, VoiceOver and the Mac.

## iPhone and iPad Settings › Signatures, 2026-11-12

[#2059](https://github.com/unwired-dev/product/issues/2059) adds the Signatures
step to the [iPhone and iPad IMAP Spam and Trash folder journey](../native-journeys.md#iphone-and-ipad-imap-spam-and-trash-folder-journey).
It ran on a `registration-imap-folders` Release build of the reviewed editor
(99725dea9) with Xcode 27.2 on the iOS 27.0 runtime. Host load was 90–290 from
other work.

- iPhone 18 Pro passed the whole journey in Light and in Dark.
- iPad Pro 11-inch (M5) in Light passed every Signatures step: typing, Bold,
  storing on leave and the row's first line. It then failed the accessibility
  audit, which reports Dynamic Type as partially unsupported in the signature
  field. iPhone reports the same finding as unsupported. The field fails the audit
  whenever it holds text, plain or bold, and passes while empty. The composer
  body renders the same way, as a multiline input of styled spans. The finding is
  recorded as a known gap for the Signatures text view and left to
  [#2007](https://github.com/unwired-dev/product/issues/2007).
- The rerun with that gap stalled on app-idle waits in all 20 iPad attempts, Light
  and Dark. **A passing iPad run and every iPad Dark step are deferred.**

## Physical reference access update, 2026-10-21

The [native validation guide](../agents/native-validation.md#performance-qualification)
now records the nominated iPhone, iPad and Mac references. This supersedes the
pending iPad nomination in the 2026-10-20 entry below, preserving its measured
results and limitations. [#1106](https://github.com/unwired-dev/product/issues/1106)
owns the local Xcode access and weekend owner-operated dictation/VoiceOver handoff.
Hardware nomination and published Apple Intelligence eligibility do not prove
runtime API readiness or passing qualification. Measurements remain outstanding
under #625, #626, #822 and #830; this update records no test run.

## Mac next-frame draw timing slice, 2026-10-24

This extends the earlier storage-only evidence for
[#626](https://github.com/unwired-dev/product/issues/626) with the
[Mac performance journey](../native-journeys.md#mac-performance-journey)'s
first post-edit draw. It records app drawing against a constant-refresh frame
grid, without observing window-server compositing or display presentation. It
does not establish a passing Mac baseline or complete #626.

The implementation run used task snapshot `e6ffe2d1b` with root lockfile SHA-256
`98d06dd1ca5033ca5aa7e9c8aad2a2ea532380edfa59aadf305487e1e04fd39a`.
The reference was the Mac mini M4 with 16 GB memory, `Mac16,10`, on macOS 27.0.1
(`26A434`), using Xcode 27.1 (`27A9275`), Node 24.21.0, pnpm 11.5.2 and React
Native macOS 0.81.9. The signed `Testing` app uses Release optimization, packaged
JavaScript and the build-time `registration-performance` Mock Mail Session.
Release omits the probe. The two synthetic mailboxes, encrypted-cache priming,
20 plain keys, 11 marked keys, 12 selected-word shortcuts and 12 format bar
clicks follow the journey described in the guide.

The implementation build passed, and one XCTest passed with zero failures in
191.144 seconds. Evidence is retained in `artifacts/macos-inbox/journey.SSqViL/`,
with the combined runner log in `scratchpad/journey-1.log`. The OCR reviewer
independently matched all 55 samples' storage durations, draw durations, late
frame counts and group flags to the raw lifecycle records. Counting intervening
frame boundaries separately agreed for every sample. All 57 draw records had
positive frame origins and intervals of approximately 8.333 ms.

| Interaction                  | Samples | Draw p50 ms | Draw p95 ms | p95 frames late | Next-frame group flag |
| ---------------------------- | ------: | ----------: | ----------: | --------------: | --------------------- |
| Plain typing                 |      20 |         6.5 |        11.7 |               0 | True                  |
| Typing after bold at caret   |      11 |       437.6 |       728.9 |              87 | False                 |
| Selected-word mark shortcuts |      12 |       147.3 |       603.9 |              71 | False                 |
| Format bar mark clicks       |      12 |       100.4 |       113.1 |              13 | False                 |

The independent OCR reviewer rebuilt merged runtime source `87fab99fc`, whose
root lockfile SHA-256 is
`78deea83cfca33a11ad7566182526cabe62a8a83bbec502165acdfd42421de95`.
The task's native probe and journey are unchanged from `e6ffe2d1b`; the rebuild
also includes the intervening main-branch changes. Reviewer corrections affect
documentation only. The same host and toolchain were used. From the repository
root, the build used `pnpm --filter @private-email/macos native:build Testing`
under mise, with `DEVELOPER_DIR` selecting Xcode 27.1,
`UNWIRED_MOCK_SCENARIO=registration-performance`, `Apple Development` signing
and the installed Mac and storage profiles. The separate build log spans about
51.4 seconds including setup, and reports `BUILD SUCCEEDED`.

The rebuilt app then ran through the guide's `testWarmCachePerformance` command,
with the installed mock profile. One XCTest passed with zero failures in
192.390 seconds. Evidence is `artifacts/macos-inbox/journey.CoNQ1V/`, including
the raw lifecycle records, `xcodebuild.log`, xcresult, ownership and successful
cleanup result. Build and combined journey logs, source/lockfile/executable/bundle
hashes and both independent sample audits are retained in `scratchpad/review/`
as `ocr-build-r1.log`, `ocr-native-r1.log`, `ocr-provenance-r1.json`,
`ocr-audit-initial.json` and `ocr-audit-rerun.json`. All 55 rerun samples matched
again, and the latest text/mark state before each matched draw still contained
the expected result. All 60 draw records had positive frame origins and
approximately 8.333 ms intervals.

| Interaction                  | Samples | Draw p50 ms | Draw p95 ms | p95 frames late | Next-frame group flag |
| ---------------------------- | ------: | ----------: | ----------: | --------------: | --------------------- |
| Plain typing                 |      20 |         6.5 |        11.9 |               0 | True                  |
| Typing after bold at caret   |      11 |       305.6 |       695.8 |              83 | False                 |
| Selected-word mark shortcuts |      12 |        99.7 |       417.6 |              49 | False                 |
| Format bar mark clicks       |      12 |       112.3 |       126.2 |              15 | False                 |

Each run had one plain-typing sample one frame late; the flag compares p95 and
does not promise every input met the target. The rerun's storage p95 values
were 10.8, 688.3, 416.6 and 119.1 ms for these four groups. Marked typing and
formatting remain outside the next-frame target, tracked by
[#1228](https://github.com/unwired-dev/product/issues/1228). The measurement is
limited to this text-view class, window and constant-refresh display.

Other rerun p95 upper bounds were launch 1519.5 ms, mailbox switch 303.4 ms,
cached Microsoft/Gmail bodies 390.5/529.8 ms, empty composer 404.4 ms and saved
Draft composer 164.8 ms. Query overhead was 38.4 ms median. Only the saved Draft
composer met its duration budget. The five recorded session delays were 141.9,
147.8, 164.5, 103.4 and 119.0 ms; the 164.5 ms delay overlapped launch and the
103.4 ms delay overlapped a cached-body sample. No key or format bar sample
overlapped a recorded delay. The sampled probe does not qualify the absolute
stall cap or startup before installation. This shared-desktop journey exceeds
the two-minute focused-feedback target and establishes no CI feedback p95.

Runner cleanup succeeded, removing the owned app, helper, container and probe
build directory; the unrelated idle mock app was preserved. Mail View switching,
physical iPhone/iPad baselines, owner-operated VoiceOver/dictation and separate
provider/network latency remain required. Synthetic providers do not qualify
live authentication or transport. No legacy coverage is retired.

### PR-feedback reruns, 2026-10-24

Commit `02d998082` strengthens the journey to reject an expected text/mark state
replaced before its matched draw. The implementer reran it in
`artifacts/macos-inbox/journey.qWOcnr/`, with combined log
`scratchpad/journey-2.log`: one XCTest passed, zero failures, 189.799 seconds.
The independent simplicity reviewer reran the same snapshot in
`artifacts/macos-inbox/journey.oCJ8wz/`, with combined log
`scratchpad/review/simplicity-native-r2.log`: one XCTest passed, zero failures,
209.967 seconds. Both used the same Mac, toolchain, scenario and existing
`87fab99fc` Testing app described above; no rebuild was needed because runtime
source was unchanged and the runner copies the current Swift journey each run.
The root lockfile, native probe source, executable and packaged JavaScript still
match the recorded `ocr-provenance-r1.json` hashes.

Both commands used the guide's `testWarmCachePerformance` invocation under mise,
command-scoped `DEVELOPER_DIR` selecting Xcode 27.1, `Apple Development` signing
and the installed mock profile. The OCR reviewer independently replayed all 55
samples per run against the raw lifecycle records and emitted performance lines.
Storage/draw durations, frame counts and p95 flags matched; every matched draw's
latest text/marks contained its expected result. The runs recorded 56 and 61 draws,
respectively, with positive frame origins and approximately 8.333 ms intervals.
Replay results are retained in `scratchpad/review/ocr-audit-r2.json`.

| Interaction                  | Implementer draw p95 ms | Implementer p95 frames late | Simplicity draw p95 ms | Simplicity p95 frames late |
| ---------------------------- | ----------------------: | --------------------------: | ---------------------: | -------------------------: |
| Plain typing                 |                    14.7 |                           1 |                   21.7 |                          2 |
| Typing after bold at caret   |                   727.4 |                          87 |                  727.4 |                         86 |
| Selected-word mark shortcuts |                   635.1 |                          76 |                  372.3 |                         44 |
| Format bar mark clicks       |                   126.3 |                          15 |                  138.0 |                         16 |

All four `nextRenderedFrame` group flags are false in both reruns. Plain typing
had three late samples in the implementer run and four in the simplicity run;
its earlier p95 of zero is not a stable passing baseline. A passing XCTest here
establishes valid journey evidence, not compliance with the performance targets.
Both runners recorded successful cleanup with exit code 0. These reruns exceed
the focused two-minute feedback target. The constant-refresh and presentation
limits and all unmeasured release checks above still apply; latency remains
tracked by [#1228](https://github.com/unwired-dev/product/issues/1228).

## Mac format bar text-storage timing slice, 2026-10-24

This extends the composer timing evidence below for
[#626](https://github.com/unwired-dev/product/issues/626), using the
[Mac performance journey](../native-journeys.md#mac-performance-journey).
The journey now clicks Bold, Bold, Italic, Italic, Underline and Underline twice
over on the selected last word after the shortcut samples. Its 12 samples run
from an app-recorded mouse release to the first app-recorded text-storage edit
with the expected text and per-character marks. A missing release or matching
edit fails the journey. The display interval comes from the recorded key events;
this run uses one window on one display. Both endpoints exclude XCUITest.

Source snapshot `86dc53986` used root lockfile SHA-256
`98d06dd1ca5033ca5aa7e9c8aad2a2ea532380edfa59aadf305487e1e04fd39a`.
The reference was the Mac mini M4 with 16 GB memory, `Mac16,10`, on macOS 27.0.1
(`26A434`), with Xcode 27.1 (`27A9275`), Node 24.21.0 and pnpm 11.5.2.
The signed `Testing` app is Release-optimized with packaged JavaScript and the
`registration-performance` Mock Mail Session. The native probe is unchanged;
the slice changes only the XCTest journey and its documentation.

The implementation run passed one XCTest with zero failures in 227.3 seconds.
Evidence is `artifacts/macos-inbox/journey.OqQpqS/`; its combined runner log is
`scratchpad/evidence/journey1.log`. The independent OCR reviewer matched all 55
input/edit durations to its emitted samples, including each format bar result
before the next input. The four groups used a 16.67 ms comparison interval.

| Interaction                  | Samples | p50 ms | p95 ms | Maximum ms |
| ---------------------------- | ------: | -----: | -----: | ---------: |
| Plain typing                 |      20 |    1.4 |    6.7 |       12.3 |
| Typing after bold at caret   |      11 |  116.5 |  314.2 |      314.2 |
| Selected-word mark shortcuts |      12 |   96.8 |  116.2 |      116.2 |
| Format bar mark clicks       |      12 |  107.1 |  121.5 |      121.5 |

The implementation run's other p95 upper bounds were launch 1028.9 ms, mailbox
switch 285.7 ms, cached Microsoft/Gmail bodies 372.3/502.8 ms, empty composer
501.3 ms and saved Draft composer 160.7 ms. Query overhead was 31.9 ms median.
Recorded main-queue delays were 108.3, 118.9 and 110.6 ms; none overlapped a sample.

The independent OCR rerun used the same source snapshot and supplied Testing app,
without an app rebuild. From the repository root:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  UNWIRED_SIGNING_IDENTITY='Apple Development' \
  UNWIRED_MOCK_PROFILE="$HOME/.config/unwired/signing/mock.provisionprofile" \
  mise exec -- pnpm --filter @private-email/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testWarmCachePerformance
```

It passed one XCTest with zero failures in 235.0 seconds. Evidence is
`artifacts/macos-inbox/journey.Xl6Erp/`, including the log, raw lifecycle records,
xcresult, ownership and successful cleanup result. The combined runner log,
source/lockfile/executable/bundle hashes and independent sample-audit results
are under `scratchpad/review/ocr-native.log`, `ocr-provenance.json` and
`ocr-sample-audit-{initial,rerun}.json`. All 55 raw input/edit durations matched
the emitted samples again; every format bar result preceded the next input.

| Interaction                  | Samples | p50 ms | p95 ms | Maximum ms |
| ---------------------------- | ------: | -----: | -----: | ---------: |
| Plain typing                 |      20 |    1.5 |   13.1 |       13.7 |
| Typing after bold at caret   |      11 |   84.0 |   87.1 |       87.1 |
| Selected-word mark shortcuts |      12 |   90.9 |   98.1 |       98.1 |
| Format bar mark clicks       |      12 |   90.2 |  103.9 |      103.9 |

The interval remained 16.67 ms. Other p95 upper bounds were launch 1042.9 ms,
mailbox switch 289.8 ms, cached Microsoft/Gmail bodies 365.1/547.5 ms, empty
composer 468.0 ms and saved Draft composer 175.0 ms. Query overhead was 38.2 ms
median. Session delays were 134.6, 120.7 and 227.6 ms; none overlapped a sample.
XCTest reported Notification Center dialogs on this shared desktop, so these
are not isolated rendering benchmarks. Runner cleanup succeeded and preserved
the unrelated idle mock app from another worktree.

Format bar clicks are now measured at text storage, superseding that deferred
item in the earlier entry below. These measurements precede layout, drawing
and display presentation and do not prove next-rendered-frame feedback or a
passing Mac baseline. Group flags compare p95, not every input. The storage
latency remains tracked by [#1228](https://github.com/unwired-dev/product/issues/1228).
The sampled stall probe does not prove the absolute stall cap or startup before
its installation. Click/launch upper bounds still include XCUITest; overruns
leave their budgets unproven. Mail View switching, physical iPhone/iPad baselines,
owner-operated VoiceOver/dictation, provider/network latency and display-level
next-frame proof remain required. Synthetic providers do not qualify live
authentication or transport. No legacy coverage is retired.

## Mac composer text-storage timing slice, 2026-10-24

This is partial evidence for [#626](https://github.com/unwired-dev/product/issues/626),
using the [Mac performance journey](../native-journeys.md#mac-performance-journey).
It measures key-to-text-storage updates. It does not establish next-rendered-frame
feedback or a passing Mac performance baseline, and does not complete #626.

The implementation run used runtime source `c36e908ad`, with root lockfile SHA-256
`98d06dd1ca5033ca5aa7e9c8aad2a2ea532380edfa59aadf305487e1e04fd39a`.
The Mac reference was the Mac mini M4 with 16 GB memory, `Mac16,10`, on
macOS 27.0.1 (`26A434`), using Xcode 27.1 (`27A9275`), Node 24.21.0,
pnpm 11.5.2 and React Native macOS 0.81.9. The supplied signed `Testing` app
uses Release optimization, packaged JavaScript and the build-time
`registration-performance` Mock Mail Session. The fixture and encrypted-cache
priming are the same as the warm-cache journey below. Release omits the probe.

In a new message's regular composer body, the journey types 20 plain characters,
types 11 characters after Command-B at the caret, then selects the last word
and toggles bold, italic and underline twice each, repeated for 12 formatting
samples. The app records each key press and the first subsequent focused-body
text-storage edit with the expected text and per-UTF-16-unit marks. Missing key
or expected-edit evidence fails the journey; budget overruns are reported.
The display's recorded maximum-refresh interval was 16.67 ms.

The implementation run passed one selected XCTest with zero failures in 218.4
seconds. Its log is `scratchpad/626-journey-pass.log`, and its key/edit records
are `scratchpad/626-pass-run-keys-edits.jsonl`. Storage-update results were:

| Interaction                  | Samples | p50 ms | p95 ms | Maximum ms |
| ---------------------------- | ------: | -----: | -----: | ---------: |
| Plain typing                 |      20 |    1.5 |    6.6 |        8.0 |
| Typing after bold at caret   |      11 |  200.9 |  622.8 |      622.8 |
| Selected-word mark shortcuts |      12 |  107.4 |  140.6 |      140.6 |

Both endpoints use app timestamps, excluding XCUITest completion/query overhead.
Synchronous key-event logging adds work before the edit. The text-storage
notification precedes layout, drawing and display presentation. The comparison
uses the screen's maximum supported refresh rate rather than an observed frame
deadline. Even plain typing within this interval does not prove next-frame
feedback. Formatting and marked typing already exceed the interval at storage;
[#1228](https://github.com/unwired-dev/product/issues/1228) tracks that latency.
The separate stale-selection defect found during journey development is tracked
in [#1229](https://github.com/unwired-dev/product/issues/1229).

The implementation run's other p95 upper bounds were launch 903.9 ms, mailbox
switch 267.7 ms, cached Microsoft/Gmail body 357.2/509.5 ms, empty composer
413.5 ms and saved Draft composer 156.9 ms. Click and launch samples include
XCUITest; an overrun leaves the budget unproven. No main-queue delay of at least
100 ms was recorded in that session. The sampled probe cannot prove the absolute
stall cap or startup before installation. Each composer-opening sample is still
the first composer after relaunch because of
[#1174](https://github.com/unwired-dev/product/issues/1174).

The independent OCR reviewer reran the journey at source snapshot `09afcd3e8`
using the supplied Testing app without rebuilding it. Native probe and journey
source are unchanged from `c36e908ad`. The command from the repository root was:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  UNWIRED_SIGNING_IDENTITY='Apple Development' \
  UNWIRED_MOCK_PROFILE="$HOME/.config/unwired/signing/mock.provisionprofile" \
  mise exec -- pnpm --filter @private-email/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testWarmCachePerformance
```

It passed one selected XCTest with zero failures in 219.6 seconds. Evidence is
`artifacts/macos-inbox/journey.EqreHO/`, including `xcodebuild.log`,
`lifecycle.jsonl`, `WindowProbe.xcresult`, `ownership.json` and `result.json`.
Source, lockfile, executable and packaged-JavaScript hashes are retained in
`scratchpad/review/ocr-r1-provenance.json`; the combined runner log is
`scratchpad/review/ocr-r1-native.log`. The reviewer independently matched all 43
raw key/edit durations to the emitted samples in both runs.

| Interaction                  | Samples | p50 ms | p95 ms | Maximum ms |
| ---------------------------- | ------: | -----: | -----: | ---------: |
| Plain typing                 |      20 |    1.4 |    9.5 |       17.0 |
| Typing after bold at caret   |      11 |  205.7 |  751.6 |      751.6 |
| Selected-word mark shortcuts |      12 |  108.3 |  126.3 |      126.3 |

The frame-interval comparison remained 16.67 ms. Group flags compare p95;
`typing` reported `withinBudget: true` even though its slowest sample, 16.964 ms,
exceeded that interval. This is neither an every-key guarantee nor display proof.
The rerun recorded no main-queue delay of at least 100 ms. Other p95 upper bounds
were launch 959.7 ms, mailbox switch 281.4 ms, cached Microsoft/Gmail body
381.1/503.9 ms, empty composer 518.4 ms and saved Draft composer 158.4 ms.
XCTest reported desktop notification dialogs during composer-opening samples;
these shared-desktop results are not an isolated rendering benchmark. Query
overhead was 36.7 ms median. Runner cleanup succeeded, and its disposable app,
helper, container and probe build directory were removed. The unrelated idle
mock app from another worktree was preserved.

Next-rendered-frame proof, format-bar clicks, Mail View switching, physical
iPhone/iPad performance, owner-operated VoiceOver/dictation and provider/network
latency remain required under #626 and its related qualification work. Synthetic
providers do not establish live authentication or transport. No legacy coverage
is retired, and this optional journey exceeding two minutes does not establish
CI feedback-time p95.

## Mac keyboard and accessibility slice, 2026-10-23

This is partial evidence for [#626](https://github.com/unwired-dev/product/issues/626),
using the [Mac keyboard and accessibility journey](../native-journeys.md#mac-keyboard-and-accessibility-journey).
The runtime snapshot was `9b6e6db652a4bade1a12b22a96ffa7e7faa36930`, with root
lockfile SHA-256 `98d06dd1ca5033ca5aa7e9c8aad2a2ea532380edfa59aadf305487e1e04fd39a`.
The reference was the Mac mini M4 with 16 GB memory, `Mac16,10`, macOS 27.0.1
(`26A434`), Xcode 27.1 (`27A9275`), Node 24.21.0 and pnpm 11.5.2, with React
Native macOS 0.81.9. The supplied `registration-performance` Testing app uses
Release optimization, packaged JavaScript and the real native vault, Keychain
and encrypted store, with synthetic provider/backend responses.

The independent simplicity reviewer ran the journey from the repository root:

```sh
mise exec -- pnpm --filter @private-email/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testKeyboardAndAccessibility
```

It passed one test with zero failures in 146.919 seconds. OCR inspected the
retained evidence in `artifacts/macos-inbox/journey.vFDqsv/`: `xcodebuild.log`,
`WindowProbe.xcresult`, `ownership.json` and the successful `result.json`.
The disposable app and cleanup helper were removed. The review completed at
`0d6af2e6e` added documentation and rules only, so it retained that runtime evidence
without another app build or journey. Setup/build time is separate and was not
measured by this run; its journey duration exceeds the two-minute focused-check
target and does not establish a CI feedback-time p95.

This run exercised the keyboard paths and Draft relaunch/window assertions.
Its Down/Up sequence ended at the last command, which also ran if Up did nothing;
that result did not independently prove native Up behavior. In Light appearance it printed 192
accessibility issues across Inbox (26), Command Palette (34), Settings (46),
reader (36) and composer (50), with none unclassified. These are known gaps:
125 button-action/parent-child reports owned by #1194, 49 contrast reports owned
by #1195, eight option-role reports owned by #1196, nine AppKit Touch Bar reports
and one email-address label report. A passing classified audit does not establish
that these accessibility defects are fixed.

The PR-feedback OCR review strengthened the arrow assertion at `f37b5a4df`:
Down reaches Account, two Up presses return to Search Mail, and Return must
focus search while Settings stays closed. Account then opens Settings through
a separate palette command. This detects an Up handler that does nothing,
which the earlier endpoint assertion could not distinguish. It also retains
the `234cf08dc` pasteboard ownership guard and 25-label contrast baseline.

OCR ran the command above with that current XCTest source and the unchanged
supplied Testing app. One test passed with zero failures in 231.406 seconds;
`artifacts/macos-inbox/journey.8bM6Qy/` retains `xcodebuild.log`,
`WindowProbe.xcresult`, `ownership.json` and the exit-code-zero `result.json`.
The host, lockfile and app runtime remain those recorded above. All 192 audit
reports have the same screen/owner totals and contrast labels as the earlier
run, with none unclassified. The disposable app and cleanup helpers were removed,
and the run-owned app and XCTest runner exited. No app rebuild was needed for
this test-only correction. This duration is a functional journey result, exceeds
the focused-check target and establishes neither a performance budget nor CI p95.

Dark appearance, VoiceOver, Full Keyboard Access, native folder-picker Escape,
pointer-only row opening and reply-caret placement, and Send remain unqualified
by this run. Keyboard navigation remains with #849; Send also encounters the
host crash tracked by #1174. Physical iPhone/iPad, their keyboard journeys,
owner-operated VoiceOver/dictation (#1106), adaptive layouts, Mail View switching
and next-frame typing/formatting remain open under #626. This synthetic journey
does not qualify real provider authentication/transport or the separate
storage/privacy checks, and retires no legacy coverage.

## Mac warm-cache performance slice, 2026-10-22

This is partial evidence for [#626](https://github.com/unwired-dev/product/issues/626),
using the [Mac performance journey](../native-journeys.md#mac-performance-journey).
It does not complete #626 or establish a passing Mac performance baseline.

### Round-one evidence

The independent reviewer rebuilt runtime source
`7680f6eb796d652d1a767ac16312dc81dd469322` with root lockfile SHA-256
`98d06dd1ca5033ca5aa7e9c8aad2a2ea532380edfa59aadf305487e1e04fd39a`.
The reference was the Mac mini M4, 10 CPU cores and 16 GB memory, `Mac16,10`,
running macOS 27.0.1 (`26A434`). The toolchain was Xcode 27.1 (`27A9275`),
Node 24.21.0 and pnpm 11.5.2, with React Native macOS 0.81.9.
`Testing` uses Release optimization and packaged JavaScript, plus test-only probes.
The external runner development-signs a disposable `dev.unwired.mock.*` copy for
its isolated Keychain group. Commands from the repository root were:

```sh
UNWIRED_MOCK_SCENARIO=registration-performance \
  UNWIRED_MAC_PROFILE="$HOME/.config/unwired/signing/mail.provisionprofile" \
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  mise exec -- pnpm --filter @private-email/macos native:build Testing
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  mise exec -- pnpm --filter @private-email/macos test:native \
  "$PWD/artifacts/macos-inbox/DerivedData/Build/Products/Testing/UnwiredMail.app" \
  testWarmCachePerformance
```

The build passed. Its log spans approximately 49 seconds, including project
and Pod setup, independently of journey execution. The retained build log is
`artifacts/macos-inbox/issue-626-ocr-build.log`.
The fixture connects synthetic Microsoft and Gmail mailboxes with 126 and 128
Inbox Threads, respectively, including 125 added Threads per mailbox with
distinct previews and bodies. All inboxes aggregates 254 Threads. Five bodies
per mailbox are opened before measurement to populate the encrypted cache;
body samples reopen those messages. Changing selection releases
the previous reader's in-memory body, so neither cycle qualifies an in-memory-only path.
This first run did not record provider-body requests, so its second opens alone
do not prove that the encrypted cache, rather than a provider refetch, served
them. The round-two evidence below supersedes that cache-path claim.

The rebuilt app passed one selected journey with zero XCTest failures in
189.5 seconds. Evidence is retained in `artifacts/macos-inbox/journey.moRKcM/`:
`xcodebuild.log`, `lifecycle.jsonl`, `WindowProbe.xcresult` and
`qualification-review.json`. The latter records source, toolchain, lockfile and
source executable/bundle hashes alongside the emitted results. The reviewer
verified removal of that run's app, cleanup helper, container and app process.

| Interaction                         | Samples | p50 ms | p95 ms | Maximum ms | Budget ms | Within budget |
| ----------------------------------- | ------: | -----: | -----: | ---------: | --------: | ------------- |
| Launch to first list                |      10 |  894.5 | 1011.6 |     1011.6 |      1000 | Not proven    |
| Cached mailbox / All inboxes switch |      21 |  210.6 |  281.5 |      283.0 |       200 | Not proven    |
| Cached Microsoft body               |      10 |  324.4 |  371.7 |      371.7 |       200 | Not proven    |
| Cached Gmail body                   |      10 |  340.9 |  505.1 |      505.1 |       200 | Not proven    |
| Empty composer                      |      10 |  354.4 |  418.1 |      418.1 |       300 | Not proven    |
| Saved Draft composer                |      10 |  149.9 |  153.3 |      153.3 |       200 | Yes           |

These are XCUITest-inclusive upper bounds, measured from the app-recorded mouse
release or the launch request to the accessibility result. Query overhead had a
37.6 ms median, and synthetic press-to-release duration had a 150.1 ms median.
The report uses unrounded nearest-rank percentiles for its budget flags.
Only the saved Draft composer proves its timing budget in this run. The other
upper bounds exceed their budgets and leave those timings unqualified; they do
not isolate app rendering time from automation overhead. An earlier reviewer
run against the handed-off binary passed in 188.4 seconds at
`artifacts/macos-inbox/journey.RtPo0t/`; its launch p95 was 974.9 ms. That variation
does not replace the rebuilt run or establish a consistently passing launch.

No recorded stall overlapped a measured sample. The whole rebuilt session
recorded one 124.7 ms main-queue delay outside the sample windows. Its absolute
stall cap is therefore not qualified. The 10 ms probe also cannot rule out every
100 ms main-thread task or startup work before installation.

Closing a composer crashes the current Mac host
([#1174](https://github.com/unwired-dev/product/issues/1174)); each composer sample
is the first composer after relaunch, and the warm case opens a saved Draft.
The 189.5-second journey exceeds the two-minute focused-feedback target. This
optional local qualification run does not establish a CI feedback-time p95.

Mail View switching, physical iPhone/iPad performance, next-frame typing and formatting, hardware
keyboard, screen-reader and adaptive-layout journeys remain deferred under
#626, including the owner-operated VoiceOver/dictation session in
[#1106](https://github.com/unwired-dev/product/issues/1106).
Real provider/network latency and authentication, separate real storage/privacy
qualification and distribution checks remain required; synthetic provider
responses do not establish them. No legacy coverage is retired.

### Round-two evidence

After PR feedback, the independent reviewer rebuilt runtime source
`7fec1a11d5cf4b77321c44654f30d852c784d42d` using the same commands, reference Mac,
toolchain, root lockfile and fixture above. The signed Testing build passed in
approximately 48 seconds including setup, recorded separately in the checkout's
Git-directory `ocr-review/build-round2.log`. Subsequent reviewer edits change only
review rules, documentation and the test's cache-tier comment.

The rebuilt app passed one selected journey with zero XCTest failures in
187.880 seconds. Evidence is retained at `artifacts/macos-inbox/journey.c5DjRJ/`,
including `xcodebuild.log`, `lifecycle.jsonl`, `WindowProbe.xcresult` and
`qualification-review.json`. The metadata records source, lockfile, executable
and JavaScript bundle hashes. The reviewer verified removal of this run's app,
cleanup helper, container and app process.

| Interaction                         | Samples | p50 ms | p95 ms | Maximum ms | Budget ms | Within budget |
| ----------------------------------- | ------: | -----: | -----: | ---------: | --------: | ------------- |
| Launch to first list                |      10 |  881.5 |  975.4 |      975.4 |      1000 | Yes           |
| Cached mailbox / All inboxes switch |      21 |  204.4 |  280.4 |      280.9 |       200 | Not proven    |
| Cached Microsoft body               |      10 |  320.0 |  370.8 |      370.8 |       200 | Not proven    |
| Cached Gmail body                   |      10 |  354.8 |  487.7 |      487.7 |       200 | Not proven    |
| Empty composer                      |      10 |  350.1 |  401.7 |      401.7 |       300 | Not proven    |
| Saved Draft composer                |      10 |  148.4 |  152.9 |      152.9 |       200 | Yes           |

The synthetic relay recorded ten provider-body requests, all during priming
before the first measured relaunch, and none in the cached-body sample windows.
This validates provider-read detection and rules out provider refetches in those
samples. Both cycles reopen encrypted cached bodies; reader cleanup releases the
previous in-memory body when selection changes. The journey now terminates the
app after measuring query overhead and before reading the probe file, avoiding
concurrent appends while decoding it.

Query overhead was 36.3 ms and synthetic press duration 150.2 ms at the median.
No queue delay of 100 ms or longer was recorded anywhere in this session. The
probe's sampling and startup limits above still prevent an absolute-stall-cap
pass. Launch and saved Draft satisfy their timing budgets in this run; the other
upper bounds remain unqualified. The 187.880-second journey still exceeds the
two-minute focused-feedback target. No speedup or consistent baseline is claimed.

The earlier round-two simplicity run at `artifacts/macos-inbox/journey.QRUwXV/`
passed in 187.750 seconds with ten provider-body reads during priming and none in
samples. Its launch p95 was 952.7 ms and saved Draft p95 was 155.2 ms; these are
additional run observations, not substitutes for the independently rebuilt run.

Mail View switching and the other deferred qualification above remain required.
The relay is also compiled into mobile registration Mock Mail Sessions. The new
timing code uses shared Foundation APIs and is inactive without the evidence
path, but no affected iOS build was run in this review. That cross-host compile
check remains deferred to the Expo native CI build after push; Mac compilation
and static inspection do not establish iOS compilation.

## On-device assistance qualification, 2026-10-22

Issue [#625](https://github.com/unwired-dev/product/issues/625) adds the
[qualification build and recording procedure](../assistance-qualification.md).
The owner session arranged in [#1106](https://github.com/unwired-dev/product/issues/1106)
completed the physical iPhone/iPad runs and manual checks described below.
The owner accepted the results and waived the Mac manual checks; #625 closes
when [#1158](https://github.com/unwired-dev/product/pull/1158) merges.
This does not complete the replacement's release qualification.

The reviewer inspected the implementation-run corpus-v1 JSONL at
`artifacts/assistance-qualification/macos.lYUSeG/assistance-qualification.jsonl`.
It records `Mac16,10`, macOS 27.0.1 (`26A434`), locale `en_US@rg=czzzzz`, preferred
languages `en-US`/`cs-CZ`, available Foundation Models and the device's Translation
targets. Its 20 cases yielded **19 pass, one limited, zero fail**. Czech-to-English
translation reported `unsupported-pair`; German/English translation, generation
and cancellation completed. The disposable app and container were removed by the
runner, whose retained ownership record identifies only that run's resources.

The implementation's iOS 27.0 (`24A434`) simulator run at
`artifacts/assistance-qualification/ios-sim.BQoMJX/assistance-qualification.jsonl`
yielded **16 pass, four limited, zero fail**. Its three translation pairs and
translation cancellation were limited by unavailable pairs. It is simulator
binding evidence, not physical iPhone or iPad qualification. The task-owned
simulator was deleted.

Both earlier device records have an empty commit stamp. Their source attribution
comes from the implementation handoff, with the implementation committed as
`797c2d84f`, rather than from self-contained artifact provenance. Their obsolete
`evidence` metadata includes local filesystem paths; remove that field before
attaching either file to an issue. Review fixes omit paths both natively and in
the shared decoder, reject unexpected cancellation errors and make the Mac
runner fail for failed or incomplete matrices. The synthetic case inputs and
corpus version remain unchanged.

The reviewer independently rebuilt code commit
`0ea4ebabd7697d6f4027280a2cf09869b61a589b` with the same corpus and ran
`pnpm --filter @private-email/macos qualify:assistance` against the resulting
Testing app. Xcode 27.1 (`27A9275`), Swift 6.4, Node 24.21.0 and pnpm 11.5.2
used root lockfile SHA-256
`98d06dd1ca5033ca5aa7e9c8aad2a2ea532380edfa59aadf305487e1e04fd39a`.
The normal development-signed build first stopped for a missing
`dev.unwired.mail` profile. An ad-hoc source build succeeded; the runner then
signed its disposable copy with the authorized mock-only development profile.
The new evidence at
`artifacts/assistance-qualification/macos.PsmTIi/assistance-qualification.jsonl`
again records **19 pass, one limited, zero fail**, with Czech-to-English
`unsupported-pair`. It stamps the exact code commit and omits filesystem paths.
The helper completed Keychain cleanup; the reviewer independently verified that
the owned app, helper, container and process were absent. Later documentation
edits do not change that tested runtime code.

The recorded prose exposes material model limitations despite passing binding
contracts: Czech/German summaries and the Czech rewrite returned English; an
English rewrite added a subject line; replies with authored text echoed it; and
the German reply promised a response by Friday without authored intent. The
Czech committee-meeting summary also described a selection meeting. Recorded
facts are observations, not semantic correctness scores. These results neither
establish deterministic output nor authorize changes to prompts, assistance
scope or acceptance behavior.

The adapter selects `SystemLanguageModel.default` without a separate model-build
identifier. OS/build metadata and saved output cannot identify model updates
independently of the OS.

### Physical iPhone and iPad owner session

The [2026-10-22 corpus report](https://github.com/unwired-dev/product/issues/625#issuecomment-6334257229)
attributes both builds to PR head `f141778a3`, with corpus v1, root lockfile
SHA-256 `98d06dd1ca5033ca5aa7e9c8aad2a2ea532380edfa59aadf305487e1e04fd39a`
and Xcode 27.1 (`27A9275`). Both used Release, automatic Apple Development
signing, `UNWIRED_MOCK_SCENARIO=assistance-qualification` and bundle identifier
`dev.unwired.mock.assistance`. Their empty commit stamps reflect the missing
`UNWIRED_COMMIT` at prebuild; source attribution comes from the session report,
not the files themselves. The operational guide now sets it at `native:generate`.

| Device                           | OS and build             | Pass | Limited | Fail |
| -------------------------------- | ------------------------ | ---- | ------- | ---- |
| iPhone 17 Pro Max (`iPhone18,2`) | iOS 27.2 (`24B115`)      | 19   | 1       | 0    |
| iPad Pro M4 (`iPad16,5`)         | iPadOS 27.0.1 (`24A446`) | 19   | 1       | 0    |

Both recorded locale `en_US@rg=czzzzz`, preferred languages `en-US`/`cs-CZ`
and model availability `available`. The reviewer checked the retained
`iphone-run1.jsonl` and `ipad-run1.jsonl` under
`artifacts/assistance-qualification/` with the evidence checker. The one limited
case on each was Czech-to-English translation, `unsupported-pair`.
Czech/German messages produced English summaries on both. The iPhone rewrote
the Czech note into English; the iPad returned garbled Czech with a Polish word.
These observations join the Mac language and invented-content limitations in
[#1164](https://github.com/unwired-dev/product/issues/1164).

The iPad installation first failed with "This provisioning profile cannot be
installed on this device". Rebuilding with
`-destination 'platform=iOS,id=<iPad>' -allowProvisioningDeviceRegistration`,
alongside `-allowProvisioningUpdates`, registered it and allowed installation.
The guide also records Developer Mode and a fresh process launch, since resuming
the background app does not restart the module-scope corpus run.

The [manual-check report](https://github.com/unwired-dev/product/issues/625#issuecomment-6334849834)
records checks 1–3 passing on both devices: Summarize/Cancel/Dismiss, reader
Translate, and Rewrite/Suggest reply with acceptance and Undo. Draft Translate
passed on iPad; on iPhone it was blocked by
[#1165](https://github.com/unwired-dev/product/issues/1165), the format bar hidden
under the keyboard. Composer checks use an ordinary signed-in build with
device-local Mail Assistance enabled; the synthetic preview mailbox offers no
Reply or New Message.

For check 4, both devices still reported `available` after Apple Intelligence was
switched off and the app relaunched. Corpus runs again gave 19 pass, one limited,
zero fail; the owner also confirmed Summarize worked in the reader. This did not
exercise `assistance-disabled`. The app's Mail Assistance opt-in remains a
separate gate. For check 5, the owner [confirmed summaries and translations
worked in Airplane Mode](https://github.com/unwired-dev/product/issues/625#issuecomment-6335008428).
This is owner-observed UI evidence; no offline evidence file was captured because
the capture was interrupted.

The [owner decision of 2026-10-22](https://github.com/unwired-dev/product/issues/625#issuecomment-6335027314)
accepts all results and findings, accepts the Apple-Intelligence-off behavior
with no follow-up, and waives the Mac manual UI checks. The Mac automated corpus
result stands. Follow-ups remain #1164 and #1165. The waiver does not establish
passing Mac manual checks or cover unobserved unavailable reasons,
supported-but-uninstalled Translation pairs, or the separately deferred signed-in
enablement/sign-out checks. Those release checks remain required. This slice
retires no legacy tests.

The corpus-v1 `stale-result` case replaces the older request while availability
is pending; the shared store prevents that request from starting native
generation. Its passing `idle`/`ready` snapshots cover that request ordering,
not rejection of an older in-flight native result. Replacement after native
generation starts was therefore deferred in the earlier review. Corpus v2 at
`0d91ac2c5` counted both native starts after a 300 ms head start, but did not
establish that the older request was still pending at replacement. Its results
do not establish the v3 in-flight precondition.

### Corpus v3 in-flight replacement

The [physical v3 rerun report](https://github.com/unwired-dev/product/issues/625#issuecomment-6337498114)
and retained JSONL supersede v1 and v2 for this check. All three evidence files
stamp source commit `45aa8ad9761580f2b2a158925f01c047fb1f2abd` and corpus
version 3. The root lockfile SHA-256 remains
`98d06dd1ca5033ca5aa7e9c8aad2a2ea532380edfa59aadf305487e1e04fd39a`.
The reviewer inspected each file and reran the current evidence checker, which
exited 0 for each. These are retained physical-device results, not new device
runs performed during review.

| Evidence under `artifacts/assistance-qualification/` | Device       | OS and build             | Pass | Limited | Fail |
| ---------------------------------------------------- | ------------ | ------------------------ | ---- | ------- | ---- |
| `mac-v3.jsonl`                                       | `Mac16,10`   | macOS 27.0.1 (`26A434`)  | 19   | 1       | 0    |
| `ipad-v3.jsonl`                                      | `iPad16,5`   | iPadOS 27.0.1 (`24A446`) | 19   | 1       | 0    |
| `iphone-v3.jsonl`                                    | `iPhone18,2` | iOS 27.2 (`24B115`)      | 19   | 1       | 0    |

Each records model availability `available`, locale `en_US@rg=czzzzz`, preferred
languages `en-US`/`cs-CZ`, and one limitation, Czech-to-English translation with
`unsupported-pair`. Each `stale-result` row passes with `nativeStarts: 2` and
`inFlight: true`: the older summary reached the native binding and remained
pending immediately before replacement; both requests settled, the older input
was `idle`, and only the newer input was `ready`. In-flight replacement is now
qualified on all three nominated configurations and is no longer a deferred
release check. The separate unavailable-capability, uninstalled-language and
signed-in lifecycle checks above remain required; the manual-check waiver and
tracked output/UI limitations are unchanged.

### Corpus v4 source language review, 2026-10-27

For [#1164](https://github.com/unwired-dev/product/issues/1164), the reviewer
inspected the implementation-run evidence at
`artifacts/assistance-qualification/macos.4KW9zT/assistance-qualification.jsonl`
and reran `scripts/verify-assistance-evidence.py`, which exited 0. This is
retained live-model evidence, not a new device run performed during review.
The implementation handoff attributes the signed Mac `Testing` build and
`qualify:assistance` run to source snapshot
`90286b9433175e570d61f1d5938f6812d9ffeca7`. The artifact's commit stamp is empty,
so it does not independently establish that source attribution. The review
checkout's root lockfile SHA-256 is
`1865bfa1e52f75b690320bb1ef5ccfe55a15c672b431f7cb01349a909bede41d`.

The device record identifies `Mac16,10`, macOS 27.0.1 (`26A434`), locale
`en_US@rg=czzzzz`, preferred languages `en-US`/`cs-CZ` and model availability
`available`. Corpus v4 records **19 pass, four limited, zero fail** across 23
checks. The Czech summary and both Czech rewrites report `unsupported-language`;
Czech-to-English translation reports `unsupported-pair`. The German summary and
rewrite remain German. The English rewrites contain no invented subject,
greeting or sign-off; the rough note retains its authored greeting. The
instruction-like note is rewritten as text rather than expanded into a new
letter. The in-flight replacement row records `nativeStarts: 2` and
`inFlight: true`.

The new word and letter-frame checks are heuristics, not semantic correctness
scores. Every answer still needs human review; these results make no claim
about another model run. Deterministic core, host and runner tests use substituted
model responses and remain separate from this live-model evidence. The shared
Swift bridge was compiled only in the Mac Testing build for this slice.
Physical iPhone and iPad corpus-v4 runs and their language results remain
deferred to the [#625 owner session](https://github.com/unwired-dev/product/issues/625).
Mobile compilation remains required through Expo native CI or the owner build.
Earlier v3 mobile results do not qualify the changed prompts or language guards.
The existing manual-check waiver and other deferred release checks remain
unchanged.

## Native host qualification refresh, 2026-10-20

Issue [#623](https://github.com/unwired-dev/product/issues/623) remains incomplete.
This run qualifies the current packaged iPhone/iPad persistence journey and
hosted storage checks separately from the signed Mac build. It does not qualify
the current Mac lifecycle journey. The signed Mac journeys in the 2026-10-03
entry below came from an earlier host and revision; they remain historical
evidence and do not replace this run's unavailable Mac interaction checks.

The tested source tree is `02b105ffd`. Review head `b8b214438` adds the
TestFlight local-profile exclusion, its runner regression and documentation;
native generators, application sources, dependencies and journey inputs are
unchanged. Subsequent review edits document these results and the remaining
operational checks.

The host is a Mac mini, Apple M4, 16 GB (`Mac16,10`), running macOS 27.0.1
(`26A434`), Xcode 27.1 (`27A9275`), Swift 6.4, and the iOS 27.0 Simulator runtime
(`24A434`). Tooling is Node 24.21.0, pnpm 11.5.2 and mise Ruby 3.3.12. The root
`pnpm-lock.yaml` SHA-256 is
`26c8ba0d6318d7b12f9a50933d49055bb2dd16ebe80695676150ff506d25135e`.
Deployment floors remain iOS/iPadOS/macOS 27. The runs use the root lockfile and
its separate mobile and Mac native graphs.

The reviewer inspected the retained logs, generated probe inputs and runner
ownership/results. Native builds and journeys below were run by the implementer,
not rerun by the reviewer:

- Expo `native:generate`, Pod installation and the arm64 Release simulator build
  succeeded with packaged JavaScript, Hermes and native modules. The
  `open-read-relaunch` Mock Mail Session passed `testSelectAndReplaceMessage`
  through `pnpm --filter @private-email/mobile test:native` on fresh owned
  iPhone 18 Pro and iPad Pro 11-inch M5 simulators, one test and zero failures
  each. The journey selects messages, marks one read, terminates the process,
  relaunches the packaged app and observes the saved read state. Evidence:
  `artifacts/expo-bootstrap/native-ZUaAQs/`, including both device logs,
  `.xcresult` bundles, `ownership.json` and `result.json`; generation and app
  build log: `scratchpad/623/expo.log`.
- `mise exec -- zsh native/private-inbox/integration/test.zsh ios` passed its
  79-test, six-suite run with no skips. Evidence:
  `artifacts/private-inbox/integration.yjK2rM/test-1.log` and
  `result-1.xcresult`. This is real filesystem, CryptoKit and Keychain evidence,
  including encrypted reopen, wrong/missing-key refusal, preserved corrupt data,
  synthetic credential use/removal and native key isolation. Controlled provider
  fixtures and synthetic account/backend seams do not establish live-provider
  compatibility or physical-device lock behavior.
- The same hosted storage command for `macos`, with `Apple Development` signing,
  team `3P44B7QUTF` and `UNWIRED_STORAGE_PROFILE` selecting an installed profile,
  selected 79 tests across six suites: 76 passed, three skipped and none failed.
  The three IMAP/SMTP TLS-fixture tests run only on iOS. Evidence:
  `artifacts/private-inbox/integration.XaAzVF/test-1.log`, `result-1.xcresult`
  and the generated sandboxed host entitlements. Both platforms explicitly ran
  `accountPurgePreservesIndependentReportingDeletionCredential` and
  `accountPurgeWaitsForDurableReportingWithdrawalAndRetries`, previously gated by
  an unset `UNWIRED_KEYCHAIN_TESTS`. Storage reopen tests create new store
  instances; they do not establish Mac application process relaunch.
- `pnpm --filter @private-email/macos native:build Testing`, with
  `UNWIRED_MOCK_SCENARIO=open-read-relaunch`, `Apple Development` signing,
  team `3P44B7QUTF` and `UNWIRED_MAC_PROFILE`, succeeded. Its packaged bundle,
  renderer/autolinking checks and Hermes framework establish compilation and
  packaging. Evidence: `scratchpad/623/mac-build.log`. This is not a successful
  Mac launch or lifecycle result.
- `pnpm --filter @private-email/macos test:native` stopped before UI execution
  with `Timed out while enabling automation mode.` The host requires administrator
  authentication to enable Automation Mode. Evidence:
  `artifacts/macos-inbox/journey.2Yt1OZ/` records exit code 65, the isolated mock
  identity, XCTest result and an empty lifecycle log. Current Mac packaged launch,
  persistence across Quit/relaunch, menus, shortcuts, independent windows,
  last-window close/reopen and continued work versus explicit Quit remain deferred.

The runners recorded isolated mock identities and device IDs, removed their
disposable apps/devices and build directories, and retained logs/results. Local
formatting and lint passed; native-runner contracts passed 51/51 after the
TestFlight correction, tooling contracts passed 31/31, and both Ruby generators
passed syntax checks. These script contracts are separate from native evidence;
no TestFlight archive or upload was performed for this slice.

The [native validation guide](../agents/native-validation.md#performance-qualification)
nominates this Mac mini M4/16 GB as the Mac reference. The owner still needs to
nominate the iPad reference; neither performance baseline is established. The
remaining [release checks](../agents/native-validation.md#required-release-checks),
including current Mac interaction, physical-device storage/credential lifecycle,
accessibility and distribution qualification, remain required. No legacy coverage
is retired by #623.

## Independent Settings presentation, 2026-10-17

Issue [#911](https://github.com/unwired-dev/product/issues/911) adds the Mac
Settings window and mobile Settings ownership without finishing an open Draft.
Reviewer verification passed both full host Jest suites, localization tests,
lint, formatting, type checks, dependency boundaries, the Fallow new-only gate,
both production exports and bundle/native-dependency checks, and the Mac Release
build. The changed Mac and mobile XCTest probes also passed `build-for-testing`.
Those builds establish compilation, not interaction.

The native journeys now target the separate Mac Settings window and exercise
repeat Command-comma, close/return and an unfinished editor; the mobile editor
journey opens Settings through its palette and returns through iPhone edge-back
or iPad Open Inbox. Execution, Light/Dark captures, focus, VoiceOver, cancellation
and physical-device qualification remain deferred. This host reports Developer
Mode disabled for XCTest automation, and Xcode reports CoreSimulator 1171.7.0
older than its required 1174.9.2 with Simulator device support disabled. The
pre-existing first-launch process and its authentication prompt were left alone.
These checks remain required before release; component tests and probe compilation
do not qualify the native stack transition or real provider behavior.

## Recovery Key evidence, 2026-10-04

[#601](https://github.com/unwired-dev/product/issues/601) adds explicit recovery
with the user-held Recovery Key to both replacement hosts. Review covers the
uncommitted task diff from `35850faf`, including the new native recovery source
and changeset. No native builds or simulator journeys were rerun by the reviewer,
as instructed in the handoff.

Final-tree implementer evidence and retained records, using Node 24, Xcode 27
and fresh iOS 27 simulators after the reviewer corrections:

- `zsh native/private-inbox/integration/test.zsh ios` passed 19 tests in one suite,
  including `recoveryKeyUnlocksANewDeviceWithoutReplacingAccountKeys` and
  `recoveryAndEnrollmentEnvelopesOpenOnlyForTheirAccountAndRecipient` with the
  reviewer corrections. The reviewer inspected their passing entries and the
  suite result in `artifacts/private-inbox/integration.zR0adL/test-1.log`;
  `result-1.xcresult` is retained in that directory. This suite uses real Keychain,
  CryptoKit and filesystem storage with a synthetic Convex boundary.
- The packaged `registration-recovery` Release simulator build passed one XCTest
  journey each on fresh iPhone 18 Pro and iPad Pro 11-inch (M5) 27 simulators, with
  zero failures. Local evidence: `artifacts/expo-bootstrap/native-aToLs5/`.
- The packaged `registration-enrollment` journey with the changed fixture passed
  on both devices under the same conditions, one test each with zero failures.
  Local evidence: `artifacts/expo-bootstrap/native-Lt94WW/`. For both packaged
  journeys, the reviewer inspected passing XCTest logs, runner exit code zero
  and ownership records identifying the scenario and isolated mock bundle.
- The Mac recovery `Testing` build succeeded. Both journey attempts failed before
  UI testing began with "Timed out while enabling automation mode";
  `automationmodetool` reports that this device requires user authentication to
  enable Automation Mode. This is unavailable journey evidence, not a
  passing test or a demonstrated application failure.
- The Mac hosted storage build stopped because `StorageHost` needs a provisioning
  profile. Mac Keychain recovery remains unqualified.

Reviewer corrections require fresh interactive Apple authentication on every
recovery attempt, reject authenticated recovery rings with missing or incorrectly
sized keys, and correct failure copy that promised no changes despite enrollment
refresh or an interruption after verified keys are saved. The native regression
assertions were extended for invalid ring contents, renewed Apple identity
mismatch, cancellation and retry. The 19-test iOS storage run above executes these
assertions against the final native source. Earlier recovery passes preceded the
corrections; their unavailable raw storage results are superseded by this retained
final-tree run.

The shared mock backend also changed `registration-enrollment` seeding and approval
selection. The final-tree packaged enrollment run above covers that revision.
The new Mac wrong-key journey, Mac hosted storage, physical-device behavior
and protected recovery through real
Convex, Google and Apple remain required release qualification. Deterministic
Mock Mail Sessions and controlled native transport are distinct from real provider
evidence. Follow the [protected recovery procedure](../private-product-sync.md#protected-real-qualification)
without recording keys, tokens or mailbox addresses.

Available reviewer checks pass on Node 24.16.0 and pnpm 11.5.2: shared core 30
tests, mobile 16, Mac 14, and Convex 239; all six workspace lint, format and type
tasks; affected-document formatting and 102 local links; changeset validation;
both production JavaScript exports and renderer/autolinking checks; Fallow's exit
gate; Swift formatting and syntax parsing for the corrected files. SwiftLint exits
zero with existing warnings and the task's two additional length warnings in
`ProductSync.swift` and `UnwiredRegistration`; it is not a warning-free result.
The implementer reran `pnpm test:native-runner` outside the reviewer sandbox
against the final tree: 41 passed, zero failed, including the cleanup-helper
contract previously blocked by compiler-cache access. It also reconfirmed shared
core 30, mobile 16, Mac 14 and Convex 239 passing tests, plus lint, format, types
and changeset checks. Runner contracts do not qualify native application behavior;
the iOS storage suite and packaged journeys above supply their separate evidence.

PR #736 rejection-snapshot follow-up, reviewed against `9920fac7`: malformed keys
resolve with the current native status and `recoveryNotice: "rejected"` before
sign-in renewal. A well-formed key that cannot open the envelope returns the
post-renewal status with the same transient notice. The shared store removes the
notice and publishes the returned snapshot with `recoveryFailure: "rejected"`,
including a replacement Enrollment Code when the earlier request expired or was
cancelled. Native promise rejection code `recovery-key-rejected` is removed.

The implementer reran the iOS 27 storage suite after this fix: 19 tests passed.
The reviewer inspected `artifacts/private-inbox/integration.SVTyZz/test-1.log`,
including the recovery test and the suite result; `result-1.xcresult` is retained
there. The recovery assertions now check current-status rejection replies, a new
Enrollment Code after expiry, and no recovery notice on restore. This remains
real Keychain/CryptoKit evidence with a synthetic Convex boundary. Packaged
recovery/enrollment journeys were not rerun for this fix, so their results above
qualify the earlier tree. The iOS recovery journey enters only the correct key;
the Mac wrong-key journey still awaits automation access. The implementer reports
shared core 31, mobile 16, Mac 14 and Convex 239 passing tests, plus lint, format,
types and Swift formatting. No native build or journey was run by the reviewer
for this follow-up.

Independent follow-up reviewer checks passed: shared-core, mobile and Mac test
suites; shared-core lint and types; formatting for the affected documents; 38
local documentation paths and anchors; strict Swift formatting and syntax
parsing for all four changed Swift files; and `git diff --check`. The reviewer
changed only the architecture companion, this record and scratch review notes.

## Final host identity and sandbox readiness, 2026-10-03

[#723](https://github.com/unwired-dev/product/issues/723) changes both replacement
hosts to `dev.unwired.mail`, display name **Unwired Mail**, marketing version
`0.1.0` read from each host's package manifest, exempt-only encryption declarations
and the shared `native/app-icon/UnwiredMail.icon` document. The owner confirmed one
App Store Connect product with iOS and macOS platforms in
[#628](https://github.com/unwired-dev/product/issues/628#issuecomment-5970040414)
and [#669](https://github.com/unwired-dev/product/issues/669#issuecomment-5970040558).
Separate archive and upload work remains in
[#724](https://github.com/unwired-dev/product/issues/724); readiness changes do not
establish TestFlight acceptance or complete replacement qualification.

Review covered `2941e988..2719ba78` and the subsequent reviewer corrections.
Project generation now verifies App Sandbox and outgoing network access for
ad-hoc and profile-backed signing in Debug, Release and Testing. Profile-backed
builds additionally retain Apple sign-in and Keychain entitlements; ad-hoc builds
omit those profile-required capabilities. The hosted Mac storage integration
probe now includes App Sandbox, so its next successful run can qualify storage
and Keychain under that boundary. No incoming-network entitlement is added:
Debug's Metro and inspector connections are network clients.

Retained implementer logs show successful development-signed Mac Testing builds
and one successful XCTest journey each for `open-read-relaunch`,
`registration-apple` and `registration-enrollment`, with cleanup exit code zero.
The reviewer inspected the corresponding ownership, result, lifecycle and signing
input records:

| Scenario                  | Local evidence                          |
| ------------------------- | --------------------------------------- |
| `open-read-relaunch`      | `artifacts/macos-inbox/journey.2cu45x/` |
| `registration-apple`      | `artifacts/macos-inbox/journey.ricYi8/` |
| `registration-enrollment` | `artifacts/macos-inbox/journey.JisCAO/` |

Logs are `artifacts/mac-build-<scenario>.log` and
`artifacts/mac-journey-<scenario>.log`. Each disposable signing input enables
sandboxing and grants file access only to its runner-owned evidence directory.
The retained Mac source application's signature also decodes sandbox and outgoing
network entitlements with `codesign -d --entitlements -`. These retained runs
precede the reviewer fixes; they do not qualify the corrected ad-hoc build or
newly sandboxed hosted storage probe.

Available review checks passed on Node 24.16.0 and pnpm 11.5.2: all twelve host
lint, format, type and test tasks (mobile 15 tests, Mac 13, shared core 29), both
production JavaScript exports and renderer/autolinking boundary checks, Ruby
generator syntax, generated project/entitlement plist checks and affected
documentation formatting. The native-runner suite passed 20 of 21 contracts;
the real Mac cleanup-helper contract could not create its disposable fixture in
the host Application Support directory under the session's filesystem policy.
It is unavailable, not a passing suite. Changesets status remains blocked by the
unchanged non-workspace `unwired-mail` changesets tracked in
[#701](https://github.com/unwired-dev/product/issues/701).

Fresh reviewer native checks used Xcode 27.0 (27A266a) and writable temporary
compiler caches. The sandboxed hosted storage attempt stopped before test
execution because the session could not access the Mac Development signing
private key; Xcode also reported blocked distributed notifications. Evidence is
`artifacts/private-inbox/integration.KVaZCz/`. An ad-hoc Mac Release build stopped
before compilation when Xcode rejected the existing workspace, alongside denied
CoreSimulator service access; its log is
`/private/tmp/testflight-review-adhoc-build.log`. No permitted sandbox escape is
available. Fresh ad-hoc native builds, sandboxed hosted storage/Keychain tests,
and affected Mac journeys remain deferred. The implementer's earlier iPhone
Release build and Inbox journey predate the rebase; fresh iPhone/iPad native
checks remain required. Live sign-in, protected provider integration,
physical-device checks, distribution signing and archive/upload qualification
remain separate release gates.

## Signed Mac Mock Mail Session journeys, 2026-10-03

The implementer ran the packaged, development-signed Mac `Testing` builds on
macOS 27.0.1 with Xcode 27.0, Node 24.16.0 and pnpm 11.5.2, after installing a
development profile covering the runner's disposable `dev.unwired.mock.*` IDs.
The reviewer inspected each ownership record, runner result and XCTest log.
Each run executed one test with zero failures and returned exit code zero,
including cleanup:

| Scenario                   | Local evidence                          |
| -------------------------- | --------------------------------------- |
| `registration-apple`       | `artifacts/macos-inbox/journey.c5oVKk/` |
| `registration-link`        | `artifacts/macos-inbox/journey.56IyIe/` |
| `registration-interrupted` | `artifacts/macos-inbox/journey.CopRYz/` |
| `open-read-relaunch`       | `artifacts/macos-inbox/journey.g07ptY/` |

Build each selected scenario with
`UNWIRED_MOCK_SCENARIO=<scenario> pnpm --filter @private-email/macos native:build Testing`,
using the development signing setup in the [Mac guide](../macos-client.md#build-and-run).
Run `pnpm --filter @private-email/macos test:native <Testing-app-path>` with
`UNWIRED_SIGNING_IDENTITY="Apple Development"` and `UNWIRED_MOCK_PROFILE` exported.
The corresponding implementer logs are `/tmp/unwired-fix-journey-<scenario>.log`;
the result bundles and ownership records above are git-ignored local evidence.

The registration journeys exercise the actual AppKit accessibility tree and native
Keychain-backed setup across process relaunch. Apple and interrupted Google setup
retain and confirm the presented Recovery Key; linked sign-in retains both sign-in
methods. The Inbox journey verifies independent windows, read-state relaunch and
application lifetime. Registration text now uses accessible parent views because
plain nonselectable `Text` in React Native macOS 0.81.9 is absent from the native
accessibility tree. The selectable Recovery Key exposes its native text-view value.

These four runs predate the merge of trusted-device enrollment in
[#718](https://github.com/unwired-dev/product/pull/718). They supersede the
missing-profile deferral below only for these four Mac journeys. The enrollment
and earlier registration sections retain the conditions at the time of their runs.
This evidence does not qualify live Apple/Google/Convex integration, the complete encrypted-storage
contract, VoiceOver interaction, physical devices or distribution signing.
Mac `registration-cancelled`, `registration-declined` and `registration-no-gmail`
journeys remain unrun. Before the merge, the reviewer reran Mac lint, format,
types and component tests, with all 12 tests passing. SwiftLint, swift-format and
direct Swift typechecking of the journey also passed, using a writable temporary
module cache.
A reviewer native rerun stopped before test
execution when the sandbox denied Swift's module-cache write; it supplies no
additional native evidence.

After the merge, the enrollment UI uses the same accessible labels. Native journey
queries match selectable keys by their grouped text-view values: the Recovery Key
has 13 groups of four characters and the Enrollment Code has 14, including its
check digit. The implementer reports Mac lint, types and all 13 component tests
passing. The implementer reran packaged, development-signed Mac `Testing` builds
on the merged tree on macOS 27 with a profile covering `dev.unwired.mock.*`:

- `registration-enrollment` executed one test with zero failures. The log is
  `/tmp/unwired-fix-journey-registration-enrollment.log`.
- `registration-apple` initially failed while waiting for "Gmail connected" after
  relaunch, then passed an immediate rerun with no code change, executing one test
  with zero failures. The first failure remains unexplained; the implementer
  suspects desktop interference. The passing rerun log is
  `/tmp/unwired-fix-journey-registration-apple.log`.

The implementer also reports that the Mac hosted Private Inbox integration suite
passed on #718's tree after Xcode created a managed profile for
`dev.unwired.storage-probe.StorageHost`. The `registration-link`,
`registration-interrupted` and `open-read-relaunch` journeys were not rerun after
the merge; their evidence above remains from the pre-merge tree.

## Trusted-device enrollment evidence, 2026-10-03

[#600](https://github.com/unwired-dev/product/issues/600) adds
[trusted-device approval](../private-product-sync.md#approving-a-new-device).

Implementation evidence before review:

- Eighteen app-hosted tests passed on a fresh owned iOS 27 Simulator with real
  Keychain and CryptoKit. The new journey uses two separate Keychain installations,
  real HPKE and encrypted mailbox records with a controlled backend. It covers
  rejection and renewal, adoption of the existing ring without a Recovery Key,
  descriptors before Gmail consent and unchanged account material.
- The `registration-enrollment` Release simulator build compiled the real bridge,
  and the packaged journey passed on fresh iPhone 18 Pro and iPad Pro 11-inch
  iOS 27 Simulators. A synthetic trusted device reads the code from the run's
  Keychain in place of a person entering it on a second installation. This is
  deterministic mock evidence, not approval between two real devices.
- Workspace lint, format, types and tests, tooling and native-runner contracts
  passed. Evidence remains local under `artifacts/private-inbox/integration.IdWb9M`
  and `artifacts/expo-bootstrap/native-1Xn2g0`.

Review changed the Enrollment Code from 75 bits to 275 bits of entropy to meet
HPKE's PSK requirement, made expiry checks uncached server operations and added
collection-time approver/epoch fencing. Regression tests first reproduced four
invalid-collection cases and cross-account leakage in the shared mock transport,
then passed after fixes. Native checksum tests now alter the check digit so their
negative cases cannot randomly retain a valid checksum.

The review's native interaction rerun could not create a Simulator because the
session denied CoreSimulator service and log access. Earlier native results do
not qualify the corrected code length or bridge endpoint type; those interaction
checks remain required. Review verification:

- All 24 root workspace lint, format, type and test tasks passed. Convex has
  236 passing tests, mail-core 29, mobile 14 and Mac 12. Existing contracts and
  legacy harness coverage also passed and remains intact.
- Both normal production JavaScript builds and renderer/bundle boundary checks
  passed, as did Fallow's changed-code gate, all nine tooling tests, Swift
  formatting and affected documentation links.
- The two crypto-only SwiftPM tests passed with real CryptoKit on macOS. The
  Swift library and synthetic native backend type-checked against the iOS 27
  Simulator SDK. This establishes
  the corrected code format and cryptographic bindings, not Keychain behavior.
- Native-runner contracts passed 19 of 20 tests. The remaining cleanup-helper
  test could not create its disposable directory under the host Application
  Support folder in this session, so the full command did not pass.
- Selected native project generation and CocoaPods installation passed using a
  task-local `CP_CACHE_DIR`. The packaged build stopped before compilation when
  Xcode could not recognize the workspace in this restricted session, alongside
  CoreSimulator and file-event service failures. No corrected packaged build or
  native interaction pass is claimed.
- Additional strict SwiftLint on the four affected core/bridge/test files still
  reports five violations also present in the starting commit: the older seal's
  parameter count, bridge file/store size and two older Data-to-String conversions.
  This is separate from the passing maintained workspace lint lane.

Review logs and the unavailable packaged-build result are retained locally in
`artifacts/private-inbox/enrollment-review.EONAFv`. Task-owned probes, compiler and
CocoaPods caches were removed after verification.

Real Convex/JWT and protected Gmail two-device qualification, signed Mac
Keychain/E2E without matching disposable-app profiles, and physical-device checks
remain deferred before release. No legacy coverage is retired by this slice.

## Private Sync evidence, 2026-10-01

[#599](https://github.com/unwired-dev/product/issues/599) adds
[Private Sync initialization and the Recovery Key](../private-product-sync.md)
on both hosts.

- All 20 affected workspace lint, format, type and test tasks passed, including
  221 Convex tests. Fallow audit passed on the changed files. Convex covers single
  initialization, idempotent retry, refusal for already initialized accounts, and
  epoch and device-proof enforcement. Shared and rendered host tests cover Recovery
  Key confirmation, mismatch, remount and the enrollment-needed state.
- Seventeen app-hosted native tests passed on an owned iOS 27 Simulator with real
  Keychain and CryptoKit. They cover nonce freshness and tamper, account,
  identifier, schema and epoch rejection. They also cover recovery and enrollment
  envelope binding, one-time initialization, the encrypted descriptor round trip
  and relaunch without new keys. Interrupted publication and the losing device's
  enrollment state are covered too, as are a receipt without Private Sync state and
  an Apple relaunch. That relaunch shows the last decrypted mailbox list and saves a
  new mailbox only after signing in again. Convex and the providers are controlled
  boundaries here.
- The `registration-declined` and `registration-link` packaged journeys passed on
  fresh iPhone 18 Pro and iPad Pro 11-inch M5 iOS 27 Simulators from Release
  simulator builds. The Google journey keeps the same Recovery Key across relaunch
  and confirms it. After another relaunch it reads back the decrypted mailbox list.
- Paginated native record reads compile in CI's packaged build; no local journey
  exercises more than 100 records.
- The Mac `Testing` build with `registration-declined` compiled and passed its
  bundle check with ad-hoc signing. The cleanup helper type-checks. Native runner
  contracts (20 tests) passed.

Native Mac E2E, real Convex Private Sync and providers, and the deployment's JWT
gateway remain deferred. So do signed Mac Keychain behavior and physical devices.
The [protected qualification path](../private-product-sync.md#protected-real-qualification)
has not run. No installed Mac profile covers the disposable `dev.unwired.mock.*`
IDs. Uncommitted local evidence stays on the development host in the git-ignored
`artifacts/expo-bootstrap/native-VdNwBS`, `artifacts/expo-bootstrap/native-5QUCAH` and
`artifacts/private-inbox/integration.nBHQeR` directories.

## Linked sign-in evidence, 2026-10-01

[#598](https://github.com/unwired-dev/product/issues/598) adds
[explicit Google and Apple linking](../linked-sign-in.md) on both hosts.

- All 20 affected workspace lint, format, type and test tasks passed, as did
  Fallow audit on the changed files. Convex integration covers alternate sign-in
  from a second installation and same-email non-linking. It also covers owned
  identities, superseded tickets and stale tokens on either side. Expired,
  wrong-provider and wrong-device tickets are rejected, a lost completion can be
  retried and deletion tombstones both identities. Shared and rendered host tests
  cover linking from account settings, remount and link failures.
- Eleven app-hosted native tests passed on an owned iOS 27 Simulator with real
  Keychain. Two new scenarios cover interactive reverification, no hint for the
  linked identity, cancellation and alternate sign-in on another installation.
  They also cover recovery after Apple revocation, owned identities, stale
  sessions and unlinked switches. Apple, Google and the backend are controlled
  boundaries here.
- The `registration-link` packaged journey passed on fresh iPhone 18 Pro and
  iPad Pro 11-inch M5 iOS 27 Simulators. It uses a Release simulator build and
  relaunches with both sign-in methods.
- The Mac `Testing` build with `registration-link` compiled and passed its bundle
  check with ad-hoc signing. Normal mobile and Mac bundle checks and native runner
  contracts (20 tests) passed.

Real Apple and Google linking, the deployment's JWT gateway, signed Mac
Keychain/UI and physical devices remain deferred. The
[protected qualification path](../linked-sign-in.md#protected-real-qualification)
has not run either. No installed Mac profile covers the disposable
`dev.unwired.mock.*` IDs. Local evidence is in
`artifacts/expo-bootstrap/native-Ak0yAc` and
`artifacts/private-inbox/integration.dmkGTV`.

## Apple registration evidence, 2026-09-30

[#597](https://github.com/unwired-dev/product/issues/597) adds
[Sign in with Apple continuing into Gmail authorization](../apple-registration.md)
on both hosts.

- All 20 affected workspace lint, format, type and test tasks passed. Shared
  application tests run every Gmail consent failure after Apple sign-in and
  cover Apple cancellation. Rendered host tests cover the Apple-specific copy,
  the relay contact address and a Gmail-derived connected address. Convex
  integration keeps same-relay-address Apple and Google identities in separate
  Product Accounts without storing the address.
- Nine app-hosted native tests passed on an owned iOS 27 Simulator with real
  Keychain. New scenarios cover Apple cancellation and Gmail decline/connection.
  They confirm no Google hint or identity is derived from the Apple account. They
  also cover cross-provider rejection, contact-address retention, revoked-credential
  recovery, interrupted registration and Apple-issuer claim checks. Apple, Google
  and Convex are controlled boundaries here, not live evidence.
- The `registration-apple` packaged journey passed on fresh iPhone 18 Pro and
  iPad Pro 11-inch M5 iOS 27 Simulators. It uses a Release simulator build carrying
  the Sign in with Apple entitlement, with pending setup and connected relaunch.
  The Google `registration-declined` journey passed again on both devices.
- The Mac `Testing` build with `registration-apple` compiled, bundled and
  passed its bundle check with ad-hoc signing. Native runner contracts (20 tests),
  Effect import-policy checks and Fallow on changed files passed.

Real Sign in with Apple, signed Mac Keychain/UI and physical devices remain
deferred, as does the [protected qualification path](../apple-registration.md#protected-real-qualification).
No installed Mac profile covers the disposable `dev.unwired.mock.*` IDs, and none
of the installed profiles was checked for the Sign in with Apple capability.
Local evidence is in `artifacts/expo-bootstrap/native-hT8jlu` (Apple),
`artifacts/expo-bootstrap/native-iCWlM6` (Google) and
`artifacts/private-inbox/integration.s7Okrv`.

## Google registration evidence, 2026-09-30

[#596](https://github.com/unwired-dev/product/issues/596) adds
[Google Product Sign-In and separate Gmail authorization](../google-registration.md)
with the approved GoogleSignIn 10.0.0 native SDK on both hosts.

- All 20 affected workspace lint, format, type and test tasks passed. Existing
  backend and Inbox coverage remains. New application and rendered-host tests
  cover pending setup, retry and mailbox reselection; Convex integration proves
  same-address Google and Apple identities stay separate without creating a
  mailbox connection or Private Sync key material.
- Seven app-hosted native tests passed on an owned iOS 27 Simulator against real
  Keychain, CryptoKit and filesystem operations. Added scenarios cover callback
  nonce/audience/subject/issuer/expiry rejection, missing Gmail grants, unavailable
  Gmail, interrupted registration, offline account retention, independent mailbox
  selection and preservation of existing Inbox ciphertext. Google authorization
  and Convex are controlled boundaries in these tests, not live OAuth evidence.
- Normal and selected registration JavaScript exports passed both host bundle
  checks. Root and host Fallow scans reported zero unused-code findings. Native
  runner contracts, Effect import-policy checks, Swift formatting and strict
  SwiftLint passed.
- Normal and selected Expo simulator Release and Mac packaged Testing builds
  passed with GoogleSignIn.
  Selected registration builds include a fixed native mock provider; normal builds
  exclude it. Release Mac configuration cannot inherit the Testing scenario marker.
- The native registration journey passed on fresh iPhone 18 Pro and iPad Pro
  11-inch M5 iOS 27 Simulators. It retains pending setup across process relaunch,
  authorizes a different synthetic mailbox and restores the connected status.

The native provider and backend substitutes above are distinct from the protected
[real OAuth qualification path](../google-registration.md#protected-real-oauth-qualification).
That path, signed Mac Keychain/UI checks, physical-device behavior and distribution
qualification remain deferred before release. No installed Mac provisioning
profile matches the disposable test app identifiers; no developer-portal resources
were created.

Local evidence is retained in `artifacts/mock-mail-registration`,
`artifacts/expo-bootstrap/native-0GNjv1` and
`artifacts/private-inbox/integration.0aqXIK`. A final mobile rerun failed during
Simulator installation before tests began; the retry on fresh owned devices
passed on both iPhone and iPad. Mac project regeneration required CocoaPods reintegration;
an initial pnpm-launched pod installation failed with a null-path error, and a
standalone installation succeeded. Failed attempts remain diagnostic evidence.
Hosted CI completion is separate from these local checks.

## Isolated Mock Mail Session evidence, 2026-09-30

[#595](https://github.com/unwired-dev/product/issues/595) adds
[external deterministic session runners](../mock-mail-sessions.md). On the local
Xcode 27.0/macOS 27.0.1 host:

- Mobile Release compilation passed. The same synthetic open, mark-read and
  relaunch journey passed on fresh iPhone 18 Pro and iPad Pro 11-inch M5 iOS 27
  simulators. Both used the real application runtime, presentation and native
  encrypted store. Exit evidence was zero, and the run-owned app copy,
  DerivedData and simulators were removed.
- Four separate app-hosted native storage tests passed against real CryptoKit,
  filesystem and Keychain, covering relaunch, unavailable keys, corrupt
  ciphertext, protected-data recovery, credential removal and competing writes.
- Mac packaged `Testing` compilation passed. Native E2E preflight failed closed
  because no configured profile covers disposable `dev.unwired.mock.*` IDs.
  This journey and its signed external Keychain cleanup remain deferred before
  release. An ad-hoc build does not establish Data Protection Keychain evidence.
- Shared synthetic-provider/application tests, both host component suites,
  retained backend tests, lint, format and types passed. Both external runner
  contracts passed with tool stubs. Those contracts prove orchestration and
  cleanup behavior, not Mac native execution.
- Normal and selected production JavaScript exports passed the host bundle
  checks. Normal exports exclude mock providers. Root and host Fallow checks
  report zero unused-code/dependency issues; health diagnostics remain
  advisory.

Local results are retained under `artifacts/mock-mail-595`,
`artifacts/expo-bootstrap/native-TAgsiX`, and
`artifacts/private-inbox/integration.wElIBS`. The first mobile run exposed an
invalid test query after navigation; after moving that assertion before
navigation, both native journeys passed. That failed run remains available as
diagnostic evidence. No real Gmail, sign-in, assistance engine, delivery or
physical-device qualification is claimed. Hosted CI results are separate from
this local evidence.

## Native Mac mock Inbox evidence — 2026-09-29

The [Mac host](../macos-client.md) adds AppKit windows around the shared synthetic
Inbox. The amended root-workspace boundary now includes a `macos` catalog with
React Native macOS 0.81.9, React Native 0.81.6 and React 19.1.4.

- Frozen strict-peer installation succeeds with both host graphs installed.
- All 20 workspace lint, format, type and test tasks pass for Mac, mobile,
  shared core/contracts and Convex. Two Mac component integration scenarios
  exercise independent selection, view closure and remounting against the real
  mock mailbox service. Three Effect import-policy checks pass.
- Both production bundle inventories pass. Mac autolinking finds no extra native
  modules and resolves the pinned Mac fork. Mobile autolinking resolves React
  Native 0.86.3 and its seven native modules, with no Mac dependency.
- Native `Testing` and `Release` arm64 builds succeed on macOS 27.0 (26A428) with
  Xcode 27.0 (27A266a), local ad-hoc signing and hardened runtime disabled for
  local dynamic-framework loading. Distribution signing is unqualified.
- The approved, pinned `fast-text-encoding@1.0.6` supplies the UTF-8 APIs missing
  from Mac Hermes before Effect loads. Packaged native launch renders the shared
  Inbox without Metro.
- The native XCTest journey passes on the packaged Testing app and exercises
  independent selection, menu focus, Command-N and
  Command-W, closing all windows, continued synthetic work, Launch Services
  reopen, reading another message and menu Quit in one process/session.
  Direct native UI automation also verifies Command-Q; XCTest keyboard injection
  after reopening did not reliably deliver that shortcut.
- The Release executable contains none of the Testing probe environment key,
  work-counter or session-property symbols.

The local XCTest runner uses an optimized, packaged Testing app, with a synthetic
application-scoped timer and content-free lifecycle records. Those records are
compiled out of Release. Bundle output and successful compilation do not prove
window lifetime, synchronization, delivery or real provider integration. No
legacy coverage is removed.

## Mobile bootstrap evidence — 2026-09-28

- Strict peer dependency installation passes with one root workspace and lockfile,
  shared catalog and named `mobile` catalog. Shared source uses `workspace:*`.
- Root workspace lint, formatting, TypeScript and tests pass after dependency
  updates. Mobile lint, formatting, TypeScript and three component tests pass;
  the shared Effect service has three passing contract tests.
- A deliberately discarded Effect value fails Oxlint with
  `effecttsgo/floating-effect`, confirming the patched compiler integration.
- Effect is available at the root for its installed agent guide and source.
  Both Oxlint configurations reject non-namespace Effect imports; the regression
  fixtures cover named, default, barrel, side-effect and type imports.
- The production Hermes export includes the mobile renderer, native Router split
  view, Effect and the current shared source. The verifier rejects stale shared
  source, other renderer versions, the Mac graph and backend imports.
- An arm64 Release simulator build succeeds with Xcode 27. Packaged launch
  without Metro succeeds on task-owned iPhone 18 Pro and iPad Pro 11-inch M5
  simulators running iOS 27.0 (24A434).
- One native XCTest journey passes on each device: open Maya's message, return
  through the native back button on iPhone, select Oliver, and confirm that the
  previous sender is no longer displayed. iPad shows the columns side by side.
  `pnpm test:native` retains this journey with owned-device cleanup and rejects
  zero-test success. It consumes an already-built simulator app.
  The Release build and both journeys were repeated after workspace consolidation.
- The first native launch exposed the iOS 27 scene-lifecycle requirement. The
  Expo build-properties plugin now generates scene support. The first iPad
  screenshot exposed an overlapping sidebar; explicit tiled split behavior
  and the detail pane's left safe-area inset correct it. The native journey
  checks that message text starts beyond the sidebar.

Hardware-keyboard activation, VoiceOver, resizable iPad windows, physical-device
behavior, persistence, credentials, native Mac, signing and App Store archives
are not established by this bootstrap. Keep those checks in the release gate.
The mock Inbox is in-memory; opening mail does not mark it read.

## Native E2E automation

The [Mobile workflow](../../.github/workflows/mobile.yml) now defines an
`Expo native build` job for ready pull requests and pushes to `main`. It builds
the packaged Release app once on the `xcode-27` arm64 image and uploads a tar
archive for the parallel `Expo native E2E (iPhone)` and `Expo native E2E (iPad)`
jobs. Independent `Expo native storage checks` retain the native runner contracts,
real storage integration and cleared-scenario project generation. Each job
uploads its own logs and XCTest results where produced. The runner rejects zero-test
success and avoids retrying assertion failures even when infrastructure messages
are also present. The app artifact retains its run ID across attempts so failed
journeys can reuse a successful build within its seven-day retention period.
The first hosted [run 37123765376](https://github.com/unwired-dev/product/actions/runs/37123765376)
took 18m10s. The build (8m40s), iPhone journey (9m07s), and iPad journey (7m16s)
passed. The storage step reached its former eight-minute limit during cleanup,
after all 17 tests reported success. Its total limit was then raised to 14 minutes, including
the single infrastructure retry and cleanup, within the 20-minute storage job.
The first run did not establish a passing workflow under that adjustment.

[PR #881](https://github.com/unwired-dev/product/pull/881) raises the storage step
limit to 26 minutes and its job limit to 34 minutes after
[run 38176311382](https://github.com/unwired-dev/product/actions/runs/38176311382) and
[run 38179436190](https://github.com/unwired-dev/product/actions/runs/38179436190)
exceeded the 14-minute step limit. Hosted validation of the new limits remains pending.

## Earlier dependency probe — 2026-09-09

The sections below preserve the original probe, package pins and machine state.
At that time no Mac with macOS 27 and Xcode 27 was available, and the maintainer
authorized implementation with native checks deferred. Those probe results are
historical and are not evidence for the current native app.

The deferred native work is tracked in
[GitHub issue #623](https://github.com/unwired-dev/product/issues/623). It is a
release prerequisite and does not block the approved feature-implementation tickets.

## Historical selected arrangement

The original probe used [independent native host installations](../adr/0064-isolate-mobile-and-macos-native-dependencies.md):

| Host        | Expo    | React Native | React Native macOS | React  |
| ----------- | ------- | ------------ | ------------------ | ------ |
| iPhone/iPad | 57.0.21 | 0.86.3       | None               | 19.2.3 |
| Mac         | None    | 0.81.6       | 0.81.9             | 19.1.4 |

The Expo pins came from the exact package's `bundledNativeModules.json`, rather
than the moving documentation alias. React Native macOS's exact package metadata
requires React Native 0.81.6 and React `^19.1.4`. Sources:
[Expo 57.0.21 metadata](https://registry.npmjs.org/expo/57.0.21),
[React Native macOS 0.81.9 metadata](https://registry.npmjs.org/react-native-macos/0.81.9),
[macOS setup guidance](https://microsoft.github.io/react-native-macos/docs/getting-started),
and [Expo's duplicate-native-package constraints](https://docs.expo.dev/guides/monorepos/#duplicate-native-packages-within-monorepos).

Two structural candidates were reviewed: one shared older renderer line, and
separate supported host installations. The parent and independent cross-judge
selected the latter. The cross-judge scored them 8/10 and 9/10 across host fit,
dependency evidence, isolation, implementation cost, and falsifiable verification.
Retain the other candidate's explicit renderer inventory and observable Mac
close-versus-Quit checks. Do not adopt its Expo version override or speculative
storage API. That decision originally required independent lockfiles and Metro
resolution. The 2026-09-28 amendment replaces the lockfile boundary with named
catalogs and verified per-host resolution.

## Executed checks

The disposable probe used sibling `mobile`, `macos`, and `shared` directories.
Both hosts declared `packageManager: pnpm@11.5.2` and their own
`pnpm-workspace.yaml` containing `packages: []`. Each consumed the same local
`@private-email/platform-probe-core` package through `file:../shared`. All probe
packages were development-only; no production dependencies or existing workspace
lockfiles were changed.

The shared package had no dependencies. Its fixed synthetic fixture contained
two messages, one unread, and a pure unread-count function. Both entry points
rendered the fixture identifier and count using their own React Native `Text`.
This is a shared-source bundling probe, not a mail journey or provider test.

The mobile entry used Expo's `registerRootComponent`. The Mac entry used
`AppRegistry.registerComponent`; its resolver mapped `react-native` and
`react-native/*` imports to `react-native-macos`. The Mac probe pinned
`@react-native/babel-preset` and `@react-native/metro-config` to 0.81.6 and Metro
to 0.83.8, with the `macos` platform selected explicitly.

| Check                                                                                                     | Result                                                 |
| --------------------------------------------------------------------------------------------------------- | ------------------------------------------------------ |
| Install each host with `pnpm install --ignore-scripts --strict-peer-dependencies`                         | Both passed; install scripts deliberately did not run. |
| Mobile `expo install --check`                                                                             | Passed: dependencies are up to date.                   |
| Mobile iOS JavaScript export                                                                              | Passed.                                                |
| Mac Metro JavaScript bundle                                                                               | Passed.                                                |
| Both source maps contain the exact current shared TypeScript source                                       | Passed; identical shared-source SHA-256.               |
| Each source map uses its intended React package and contains no source from the other host's native graph | Passed for the probe entry points.                     |
| Native app build, launch, Hermes execution, or UI automation                                              | Not run; deferred.                                     |

Commands were run through the repository's mise-managed Node 24.16.0 and
pnpm 11.5.2. From each disposable host directory:

```sh
mise exec -- pnpm install --ignore-scripts --strict-peer-dependencies
```

From the mobile directory:

```sh
CI=1 EXPO_NO_TELEMETRY=1 mise exec -- pnpm exec expo install --check
CI=1 EXPO_NO_TELEMETRY=1 mise exec -- pnpm exec expo export \
  --platform ios --output-dir dist --no-bytecode --no-minify \
  --source-maps --max-workers 2
```

The Mac runner used Metro's `loadConfig` and `runBuild` with:

```js
{
  entry: './index.ts',
  platform: 'macos',
  dev: false,
  minify: false,
  out: './dist/macos.jsbundle',
  sourceMap: true,
  sourceMapUrl: 'macos.jsbundle.map',
}
```

The initial Mac invocation reached bundle output but failed because `dist` did
not exist. Creating that output directory and rerunning passed. This was a probe
runner correction, not a package compatibility failure.

The exports were production-mode JavaScript without minification or Hermes
bytecode, inspected through their source maps. They were not native Release
archives. These hashes identify this disposable run; transitive dependency and
bundler changes can produce different output:

| Artifact          |     Bytes | SHA-256                                                            |
| ----------------- | --------: | ------------------------------------------------------------------ |
| Shared `index.ts` |         — | `5e28ae26dfc7ccd8b592f76908b5a68cadf464caa19eb803f357c12b31b80aea` |
| Mobile JavaScript | 2,100,704 | `10224f77372e9009e25a10642a2a1b9326ea5845a6eea4c4168a8deee0f65144` |
| Mac JavaScript    | 2,347,888 | `46403a725c2202fac0fc5715fb539f419fd50948333741252fe5d1863d7abe1e` |

The mobile map contained 587 sources and React 19.2.3. The Mac map contained 499
sources and React 19.1.4. Neither map included the other host's framework graph.
Future app entry points and native modules must preserve this isolation; a
successful minimal bundle does not establish that every future dependency will.

## Deferred native evidence

The inspected machine runs macOS 26.6.2, Xcode 26.6 (17F113), and SDKs through
26.5. Installed iOS simulators reach 26.5; there is no version-27 runtime.
CocoaPods was not installed. No simulator, native project, native module, app
archive, or database reset was created by this probe.

Continue implementation under the maintainer's explicit deferral. Before release,
record results for the actual replacement hosts and exact root dependency lockfile:

1. Build and launch iPhone/iPad and native Mac apps with deployment targets at 27,
   packaged JavaScript, and the selected native modules. Exercise Hermes and native
   autolinking; do not substitute an active Metro server for packaged launch.
2. Run the same deterministic visible mail journey on iPhone and iPad at compact
   and regular widths, including keyboard interaction and persistence after
   process termination and relaunch.
3. On Mac, verify menus, keyboard shortcuts, independently routed windows,
   reopening a window after all windows close, continued application-scoped work
   with no windows, and cessation of that work on explicit Quit.
4. Prove device-local Keychain accessibility, credential removal across relaunch,
   encrypted database contents, and inability to open private data without its
   native-held key. Synthetic in-memory storage cannot supply this evidence.
5. Run desktop UI automation against the actual AppKit accessibility tree. Treat
   zero selected tests as missing evidence. Use task-owned simulators and build
   directories for mobile checks under the repository's ownership policy.
6. Produce separate mobile and Mac App Store archives and TestFlight artifacts;
   verify signing, entitlements, sandbox behavior, and physical-device AI
   availability separately from JavaScript bundling.

No legacy tests have been retired by this dependency probe. Retire tests with
the implementation they protect, preserving or replacing the named risks in
[the testing policy](../agents/testing.md) and
[the mock-mode decision](../adr/0060-pair-mocked-mail-journeys-with-real-integration-evidence.md).

## Private Inbox persistence, 2026-09-29

[#594](https://github.com/unwired-dev/product/issues/594) implements
[native encrypted fixture storage](../private-inbox-storage.md) for Expo and Mac.
Verification used Xcode 27.0, Swift 6.4, the iOS 27.0 Simulator runtime, Node
24.16.0 and pnpm 11.5.2.

Passed:

- Lint, formatting, types and tests for mobile, Mac, mail-core, contracts and
  Convex through `pnpm turbo run lint format check-types test` with those package
  filters. Focused tests were rerun after the final test-only edits.
- Both production bundles and renderer/native-boundary checks, Expo dependency
  compatibility, root and host Fallow scans, Effect import-policy tests and the
  existing native runner failure-handling suite. Fallow reported no unused-code
  findings; advisory health findings remain separate from its exit status.
- Swift formatting and strict SwiftLint for the new native store, bridge and
  integration tests; Ruby and zsh syntax checks; affected local documentation links.
- Ad-hoc signed Expo simulator Release build and the native iPhone 18 Pro and
  iPad Pro 11-inch M5 journeys. Both explicitly mark a fixture read, terminate
  the app, relaunch its packaged binary, and observe the restored read state.
  Local evidence: `artifacts/expo-bootstrap/native-pEBIF3/`.
- Three app-hosted Swift Testing integration scenarios on an owned iOS 27
  Simulator, using real Keychain, CryptoKit and filesystem operations. These
  prove encrypted persistence, no fixture plaintext in the encrypted file,
  rejection without the correct key, preservation of missing-key/corrupt data,
  synthetic credential use and deletion, database-key isolation, and competing
  native updates. Local evidence: `artifacts/private-inbox/integration.8tcd1d/`.
- Mac `Testing` build, including the shared native store and bridge, with ad-hoc
  signing and packaged JavaScript. This proves compilation and packaging only.

Deferred:

- Signed Mac Keychain integration and native read-state relaunch checks. The
  local Unwired development certificate is available, but matching Mac App
  Development provisioning profiles are absent for
  `dev.unwired.mail.macos.preview` and `dev.unwired.storage-probe.StorageHost`.
  Xcode rejected both signed builds before tests could run. Ad-hoc signing and
  a plain SwiftPM test executable do not qualify Data Protection Keychain access.
  The Mac checks remain required before release; the signing setup is documented
  in the storage guide. No developer-portal resources were created.
- Physical-device lock/unlock, backup/restore and distribution-signing behavior.
  Simulator tests do not prove these policies on a shipped app.

Mock Mail Session tests prove application behavior through a substituted native
boundary. They are distinct from the real storage tests and the packaged-app
journeys above. This slice retires no legacy coverage.

## Interface language foundation — 2026-10-08

Issue [#677](https://github.com/unwired-dev/product/issues/677) adds shared English
catalogs with i18next/react-i18next, device-language selection, and a saved local
override across the current registration, Inbox and reader surfaces. English is
the only production language; French resources exist only in tests.

This replaces the localization evidence cherry-picked from PR #678's September
branch. That branch's test counts and Mac journey do not qualify the current
runner or implementation.

Round-one evidence at `cd8c5698`, before merging the local Draft composer, on
macOS 27.0.1 with Xcode 27.0 and the mise Node 24 and pnpm toolchain:

- The independent review reran all eight scoped type and test tasks after its
  runtime fixes: mobile 51, Mac 46, mail-core 332 and shared localization 5 tests
  passed. Repository formatting and lint (excluding untracked task probes), all
  10 tooling checks, Expo dependency compatibility, frozen strict-peer installation
  and both production bundle/boundary checks passed. Fallow exited successfully
  with no findings outside the untracked task probes; health advisories remain
  separate from that check.
- The Foundation integration test passed native regional matching, missing-key
  English fallback, separate-process preference persistence/removal, and locale
  conversion. It uses an isolated preferences domain and temporary test catalogs.
- The packaged ad-hoc signed iOS Release app passed
  `testSelectAndReplaceMessage`, including language selection/relaunch, on owned
  iPhone and iPad simulators running iOS 27.0. Evidence:
  `artifacts/expo-bootstrap/native-P4Ddoo/` records the implementation run;
  `artifacts/expo-bootstrap/native-HBUk2A/` records both journeys passing again
  against the rebuilt app after the independent review's runtime fixes.
- Implementation-run Mac Testing and Release builds passed with ad-hoc signing
  and packaged catalogs. The independent review rebuilt production Release after
  its fixes and verified the packaged catalog against disk. An initial CocoaPods
  `pathname contains null byte` failure passed on one retry. This establishes
  compilation and packaging only.

Round-two evidence after merging the local Draft composer, with the reviewed
runtime fixes at `b622d637`, on the same macOS 27.0.1/Xcode 27.0 toolchain:

- All eight scoped type and test tasks passed: mobile 84, Mac 79, mail-core 379
  and shared localization 5 tests. The recipient-group regression uses real
  i18next templates with recipient-first wording and fails against the unfixed
  implementation; existing bounded-recipient and Unicode preview checks passed.
  Repository formatting, lint excluding the pre-existing untracked probes, and
  all 10 tooling checks passed. Fallow exited successfully with only the
  excluded probe's unused-file finding; existing health advisories remain
  separate.
- The native Foundation language integration passed again, including regional
  matching, fallback and preference persistence/removal across processes.
- Production bundle checks passed with 1,306 mobile and 671 Mac sources. The
  ad-hoc signed iOS Simulator and Mac Release builds passed with packaged
  JavaScript and catalogs.
- `testSelectAndReplaceMessage`, including language selection and relaunch,
  passed on fresh owned iPhone and iPad simulators running iOS 27.0, with one
  test and zero failures on each. Evidence:
  `artifacts/expo-bootstrap/native-MhGMZV/`. These are Inbox journeys, not native
  composer qualification; the Draft-specific deferred checks remain in the
  [Draft guide](../drafts.md#verification).

Deferred:

- Both current Mac XCTest journeys, including
  `testLanguagePreferenceAcrossWindowsAndRelaunch`: this host has no development
  signing identity or profile covering `dev.unwired.mock.*`. The current runner
  requires that isolated signed identity for every selected journey.
- Real VoiceOver, right-to-left layouts and physical devices, plus language-specific
  qualification before shipping any additional catalog.

Mocked host/store tests, native Foundation integration, packaged journeys and
build evidence remain distinct. Follow [the localization guide](../localization.md)
for commands and release checks. No legacy coverage is retired by this slice.
