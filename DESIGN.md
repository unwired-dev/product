---
name: Unwired Mail
description: A calm, private, precise mail client for macOS 27 and iOS 27.
---

# Design System: Unwired Mail

This document records the agreed native design target, including planned screens
such as Catch Up. It does not describe shipped coverage or change release scope;
the feature guides and launch specification own those requirements. Layout
dimensions describe the Figma reference mockups.

The [12 December 2026 review](docs/product/mail-design-review.md) records the
approved screen changes and their Light and Dark references. The single row
action (35) and compact iPhone reader buttons (37) use Graphite:
`accent/on-fill` on `accent/fill` in both appearances.

The visual reference for screens and components is the Figma file
[Unwired Mail — Design](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T).
Its `Unwired` variable collection holds the color, spacing and radius values in
Light and Dark modes, and this document names them without repeating them.
[`export-figma-variables.js`](packages/mail-core/scripts/export-figma-variables.js)
exports them to [`figma-variables.json`](packages/mail-core/test/figma-variables.json).
Both clients read the tokens, and the type ramps, from
[`theme.ts`](packages/mail-core/src/theme.ts), and
[`theme.test.ts`](packages/mail-core/test/theme.test.ts) fails when it disagrees
with the export. A new token becomes a variable and is exported again, or joins
the test's commented list of tokens without one, such as the Mac glass edges.
The Figma frames are drawn at 1×, so 1px equals 1pt on Apple platforms.
Component recipes and dimensions below describe design intent and supported
customization; they do not require rebuilding system controls or overriding
their intrinsic metrics.

## Overview

**Creative North Star: "The quiet desk"**

Unwired Mail should feel like a well-kept desk: calm, private and precise. It is
a native Apple app first. It uses Apple's system materials, controls, SF Pro and
SF Symbols, and adds brand only where it carries meaning. Almost every pixel is
an Apple system neutral; the brand shows in three places: the graphite accent,
the cinnabar seal on work done on the device, and the deep graphite of brand
moments such as Welcome and the Recovery Key.

The palette is called "Graphite & Cinnabar". Graphite keeps selection, buttons
and links close to Apple's own Graphite accent, so the interface recedes behind
the mail. Cinnabar is the seal: it marks summaries, incoming translations and
unaccepted on-device Mail Assistance previews and suggestions as made on this
device, and the one brand action on Welcome. Accepted assistance becomes ordinary Draft
content without the marker.

**Key characteristics:**

- Native macOS 27 and iOS 27 structure, controls and type.
- Liquid Glass only on the navigation layer, on the surfaces
  [Elevation & Depth](#elevation--depth) lists. Content surfaces stay opaque.
- One accent, used sparingly; meaning is never carried by color alone.
- Light and Dark are designed as separate modes, not an inversion.

## Colors

Graphite neutrals with a single warm seal.

| Role                   | Token                           | Use                                                                             |
| ---------------------- | ------------------------------- | ------------------------------------------------------------------------------- |
| Accent fill            | `accent/fill`                   | Selected message row, primary button, sent bubble                               |
| Accent fill hover      | `accent/fill-hover`             | Hovered primary button                                                          |
| On accent              | `accent/on-fill`                | Text and icons on the accent fill                                               |
| Unread                 | `accent/unread`                 | Unread dot without a Color; Dark is lighter than the fill for contrast          |
| Accent ink             | `accent/ink`                    | Links, tinted sidebar icons, New Message                                        |
| Subtle selection       | `accent/selection-subtle`       | Selected sidebar item, pressed controls                                         |
| Focus ring             | `accent/focus-ring`             | iPad Command Palette outline around the focused query                           |
| On device ink          | `on-device/ink`                 | The cinnabar seal: On device marker text and icon                               |
| On device surface      | `on-device/surface`             | Summary card and on-device Mail Assistance surfaces                             |
| Brand deep             | `brand/deep`                    | Welcome, Recovery Key                                                           |
| On brand deep          | `brand/on-deep`                 | Text and icons on brand deep; the Recovery Key steps' action                    |
| Brand seal             | `brand/seal`                    | Welcome "Continue" only                                                         |
| Brand seal hover       | `brand/seal-hover`              | Hovered Welcome "Continue" button                                               |
| On brand seal          | `brand/on-seal`                 | Text and icons on brand seal                                                    |
| Monogram               | `brand/monogram`                | Account monograms; a Mail Profile in Graphite                                   |
| Brand well             | `brand/well`                    | Recovery Key's well, iPad tile and iPad field on brand deep                     |
| Brand well border      | `brand/well-border`             | The Recovery Key well's outline                                                 |
| Brand action           | `brand/action`                  | iPhone Recovery Key Copy and Save to Files on brand deep                        |
| Brand disabled fill    | `brand/disabled-fill`           | Disabled button fill on `brand/deep`, replacing opacity dimming                 |
| Brand disabled ink     | `brand/disabled-ink`            | Disabled button text and icon on `brand/disabled-fill`                          |
| Profile Blue           | `profile/blue`                  | A Mail Profile monogram in this Color                                           |
| Profile Indigo         | `profile/indigo`                | A Mail Profile monogram in this Color                                           |
| Profile Purple         | `profile/purple`                | A Mail Profile monogram in this Color                                           |
| Profile Pink           | `profile/pink`                  | A Mail Profile monogram in this Color                                           |
| Profile Teal           | `profile/teal`                  | A Mail Profile monogram in this Color                                           |
| Profile Green          | `profile/green`                 | A Mail Profile monogram in this Color                                           |
| Profile Brown          | `profile/brown`                 | A Mail Profile monogram in this Color                                           |
| Apple button           | `apple/button`                  | Sign in with Apple only, per Apple's button styles                              |
| On Apple button        | `apple/on-button`               | Text and the Apple logo on the Apple button                                     |
| Primary text           | `text/primary`                  | Mirrors macOS Labels/Primary                                                    |
| Secondary text         | `text/secondary`                | Previews, timestamps, captions, section headers                                 |
| Disabled text          | `text/disabled`                 | Disabled control text and icon, replacing opacity dimming                       |
| Detail text            | `textDetail` (code only)        | Settings Row second line, Mac and iPad review card lines: 60% black or white    |
| Text on glass          | `textOnGlass` (code only)       | Mac and iPad review card title and names (Thank and Reply): opaque black/white  |
| Secondary label        | `labelSecondary`                | Code only: Mac Labels/Secondary (50% black Light, 55% white Dark)               |
| Tertiary label         | `labelTertiary`                 | Code only: Mac and iPhone Labels/Tertiary, a disclosure chevron                 |
| Content surface        | `surface/content`               | Message list and reading pane                                                   |
| Sidebar surface        | `surface/sidebar`               | Opaque stand-in for the sidebar material                                        |
| Panel surface          | `surface/panel`                 | iPad floating sidebar panels, as the frames' glass reads                        |
| Sidebar backing        | `material/sidebar-backing`      | Mac sidebars only, between the glass and its text                               |
| Glass tint             | `material/glass-tint`           | iPhone and iPad Liquid Glass tint; over content reads as panel                  |
| Bubble surface         | `surface/bubble`                | Received Catch Up bubbles                                                       |
| Quiet fill             | `fill/quiet`                    | Secondary buttons, search field, banners, chips and hovered sidebar items       |
| Control fill           | `fill/control`                  | Pop-up button disc within a grouped row                                         |
| Disabled fill          | `fill/disabled`                 | Disabled button and control fill, paired with `text/disabled`                   |
| Banner fill            | `fillBanner` (no variable)      | Mac Unsubscribe and remote images banners (`#F2F2F5` Light, `#2B2B2E` Dark)     |
| Track                  | `fill/track`                    | Off switch track                                                                |
| Row hover              | `hover/row`                     | Subtle pointer hover wash on an unselected message row                          |
| Subtle hover           | `hover/subtle`                  | Pointer hover wash on borderless toolbar/format buttons and disclosure chevrons |
| Quiet fill hover       | `hover/quiet-fill`              | Pointer hover fill on secondary buttons, chips and banner actions               |
| Subtle selection hover | `hover/selection-subtle`        | Pointer hover on selected sidebar items and subtle-selection controls           |
| Separator              | `separator`                     | Hairlines between rows and panes                                                |
| Scrim                  | `scrim/touch`                   | iPad composer and setup sheet; link alert backdrops on touch                    |
| Mac scrim              | `scrim/mac`                     | The Mac frames' backdrop behind alerts and sheets                               |
| Warning                | `status/warning`                | Authorization needed, Pin indicator                                             |
| Destructive            | `status/destructive`            | Delete Unwired Account, Delete                                                  |
| Destructive hover fill | `status/destructive-hover-bg`   | Hovered destructive secondary button fill                                       |
| Destructive press fill | `status/destructive-pressed-bg` | Pressed destructive secondary button fill                                       |
| Destructive menu fill  | `status/destructive-menu-fill`  | Highlighted destructive menu item fill with white text                          |
| Success                | `status/success`                | Sync Status: a connection that is up to date                                    |

Contrast (WCAG 2.x, AA is 4.5:1 for text and 3:1 for non-text):

| Pairing                                   | Light | Dark  |
| ----------------------------------------- | ----- | ----- |
| On accent on accent fill                  | 10.88 | 5.10  |
| On accent on accent fill hover            | 13.42 | 4.61  |
| Accent ink on content                     | 10.88 | 10.26 |
| Primary text on content                   | 15.08 | 12.30 |
| Secondary text on content                 | 8.14  | 7.72  |
| Secondary text on sidebar                 | 7.30  | 6.63  |
| Secondary text on panel                   | 7.67  | 8.06  |
| Secondary text on bubble                  | 7.22  | 6.45  |
| Disabled text on disabled fill            | 5.13  | 5.36  |
| Brand disabled ink on brand disabled fill | 5.05  | 5.05  |
| On device ink on on device surface        | 6.11  | 7.22  |
| Warning on content                        | 5.43  | 9.35  |
| Destructive on content                    | 5.38  | 5.91  |
| White on destructive menu fill            | 5.38  | 4.93  |
| Success on content                        | 5.43  | 7.98  |
| White on brand deep                       | 17.94 | 17.94 |
| White on brand well                       | 14.46 | 14.46 |
| White on brand seal                       | 5.14  | 5.14  |
| White on brand seal hover                 | 6.15  | 6.15  |
| White on monogram                         | 17.94 | 5.10  |
| White on Profile Colors (lowest)          | 5.36  | 4.62  |
| Unread dot (non-text) on content          | 10.88 | 4.10  |

`text/secondary` uses the solid colours approved for #1195. The ratios above use
the opaque surface tokens; `fill/disabled` is measured over `surface/content`,
and `brand/well` and `brand/disabled-fill` over `brand/deep`. In Dark, the Mac Inbox and Settings sidebars lay
`material/sidebar-backing` over their glass, so secondary text keeps 4.5:1
whatever is behind the window
([#1574](https://github.com/unwired-dev/product/issues/1574)). The Mac journeys
check flagged text against its drawn pixels
([#1550](https://github.com/unwired-dev/product/issues/1550)).
The macOS Labels/Secondary 50% black reaches only 3.95:1 on white and fails AA for text.
`brand/well` is measured over `brand/deep`. `material/glass-tint` is measured on iOS 27 so the
glass over `surface/content` renders `surface/panel`. The `accent/focus-ring` outline follows the
iPad Palette frames at 1.79:1 (Light) and 1.35:1 (Dark) against `surface/panel`; it is not the
field's only focus indicator, as its caret and the keyboard show focus. The Dark `scrim/touch`
dims `surface/content` to `#121212`, as the iPad Compose frames draw it.

## Typography

SF Pro throughout the app UI, using Apple's text styles; no custom UI typeface. The Figma file
keeps local copies of the macOS 27 and iOS 27 kit ramps (`macOS/…` and `iOS/…`
styles) so the file stays editable.

- **macOS:** Body 13/16 for lists, sidebars and controls; Body Emphasized 13/16
  semibold for unread senders and primary buttons; Subheadline 11/14 for
  timestamps and section headers; Title 3 Emphasized 15/20 for list and page
  titles; Title 3 15/20 regular for the empty reader.
- **Empty reader:** with no message selected, the Mac and iPad reader shows only
  **No Thread Selected**, centred in `text/secondary`: Title 3 on the Mac, Body
  17/22 on iPad. The Inbox and Core frames that still read "No Message Selected"
  predate the owner's
  [decision](https://github.com/unwired-dev/product/issues/2090#issuecomment-7130359486)
  ([#2349](https://github.com/unwired-dev/product/issues/2349)).
- **iPad message list:** the Inbox frames use the Mac recipe at 1.15× in both
  orientations, with type rounded to whole points: Body 15/18, Subheadline 13/16
  and Title 3 Emphasized 17/23. Row insets, unread indicators and dividers use
  the same scale; interactive controls retain at least 44pt touch targets.
- **iPad composer:** the body is the Mac composer's 15/22 at 1.15×, rounded to
  17/25.
- **iPad reader:** Reading Body 17/25 and Reading Subject 23/29, the Reading pane
  recipe at 1.15× rounded.
- **iPad onboarding:** Welcome, Sign In and the Recovery Key use the same 1.15×:
  Title 1 25/30, Body 15/18, and 41.4pt and 46pt buttons with 6.9pt corners.
- **Reading pane:** Reading Body 15/22 for message text (larger than Mac Body for
  long-form reading) and Reading Subject 20/25 bold for the Thread subject. The
  iPhone reader sets message text in iOS Body 17/22, as its Thread frame does. These
  reference sizes respect the [reader's accessibility sizing](docs/gmail-inbox.md#presentation-accessibility-and-fallback).
- **iOS:** Large Title 34/41 bold, Headline 17/22 semibold, Body 17/22,
  Subheadline 15/20 for list subjects, timestamps, previews and bubble text,
  Footnote 13/18 for supporting labels,
  Caption 1 12/16 for the inline title's subtitle and Title 3 Emphasized 20/25
  for empty-state titles.
- **List column title at rest:** Large Title Emphasized, 30/37 bold on iPad and
  26/32 bold on the Mac; see the scroll states under Elevation & Depth.
- **Emphasis:** Subheadline Emphasized 11/14 semibold and Caption 1 Emphasized
  10/13 medium on the Mac; banner titles are Footnote (iPad: list Body) in
  medium.
- UI emphasis comes from weight, not size. Never set long UI text in bold.
  Received message content retains permitted sender formatting, including fonts,
  sizes and emphasis, under the [sanitization contract](docs/gmail-inbox.md#sanitization-contract).

## Layout

- **iPhone account setup:** the approved #907 adaptations use 24pt side margins
  and 10pt content gaps. Scrollable setup content starts 62pt below the top safe
  area and ends 26pt above the bottom safe area. Respect the horizontal safe area
  when the phone rotates.
- **macOS window:** 1280×800 reference, three columns. A floating glass sidebar
  236pt wide inset 8pt, a 340pt message list, and the reading pane. The reading
  pane uses 40pt side padding and starts below the toolbar at 72pt. A 900pt
  narrow window hides the sidebar. Compact layouts collapse the three destinations
  into native navigation, per the [organization requirements](docs/product/organization.md).
- **Mac Original Message window:** Show Original Message opens the message's
  [Raw Message Source](docs/domain/messages-and-delivery.md) in its own 760×640
  resizable window
  ([Light](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3627-83264),
  [Dark](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3627-83324)).
  Its 52pt title bar holds the "Original Message" title over the message's
  subject, and Copy Source; it has no Command Input. The source is read-only
  plain text in the system monospaced font, 12/18 at the default text size and
  scaled with it, 33pt from the sides and 20pt below the title bar. Nothing in it is rendered or clickable, and long lines
  wrap. While it downloads, a progress row stands over four placeholder bars. A
  failure is explained in a `fill/quiet` card with Try Again. Copy Source is
  disabled in both, and confirms with the "Source copied" toast for three
  seconds, 16pt above the window's bottom edge.
- **iPad top row:** the sidebar's buttons, the Command Input with Select, and the
  reader toolbar share one centre line, 36pt below the top safe area. The
  full-screen frames, with their 32pt status bar, draw it 68pt from the top.
- **iPad Portrait:** when the columns sit side by side, Mailboxes hides; at
  834×1210 the 391pt list sits beside a 442pt reader, whose content is inset 23pt with no initials beside the sender and
  whose Thread lies flat between separators, as on iPhone; **Show Sidebar** beside the Command Input brings Mailboxes back. Settings
  keeps its 248pt sidebar beside the detail.
- **iPad at accessibility text sizes:** in either orientation Mailboxes hides
  beside the list and reader; **Show Sidebar** shows it in the list's column,
  beside the reader, with Drafts and Settings pinned below its scrolling list.
  In the top row only the Command Input's title grows, and it shrinks before it would end in "…".
  The Command Input is 44pt high, and its symbol, its key cap and the buttons beside it keep their
  standard size. The symbols in the bottom bar's round buttons, also on iPhone, and in the two Back
  buttons of iPad Settings do too, because their circles do not grow.
- **iPhone at accessibility text sizes:** text grows with the system setting up to a limit
  ([frames](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=4032-4695)). Senders,
  messages, Mailbox names and Draft fields stop at 33/40, list subjects at 30/37, previews and
  supporting labels at 25/31, Large Titles at 40/48 and the Thread subject at 36/44. iPad keeps its
  own, larger sizes. Symbols, the top and bottom bars and their buttons keep their standard size.
  - Inbox: one full-width pop-up replaces the Mail View chips, and the bottom bar's Search field
    becomes a button. A row shows the sender and time, then up to two lines each of subject and
    preview. Senders and subjects wrap between words, and a word wider than the line shrinks by up
    to a fifth to stay whole. The command hint is its one instruction and Dismiss, and scrolls with
    the list.
  - Mailboxes: a Mailbox Connection's address takes the line under its provider.
  - Thread: the subject scrolls with the messages instead of staying on a fixed row beneath the bar,
    and message headers show no initials.
  - Composer: each label sits above its field, and the From pop-up shows the address alone. An
    address too long for one line breaks only before its "@". On iPad an address keeps breaking after
    "@" and ".", as the Swift app does on both today.
- **Sidebar order:** the Mail Profile switcher (full column width) at the top,
  then the primary Unified Mailboxes (Inbox, Snoozed, Pins and Sent),
  secondary Archive, All Mail, Spam and Trash, one collapsible section per
  Mailbox Connection ("Gmail · address") with
  its folders and labels, Saved Searches, and Drafts above Settings pinned to the bottom.
  Synchronization and authorization problems appear beside the affected Mailbox
  Connection. Conditional [Outbox](docs/outbox.md#sending) follows Sent.
  Drafts opens its own screen: the Drafts list, grouped Needs Attention first, with
  the selected Draft editable beside it on Mac and iPad. On iPhone, where Drafts is
  the last row of Mailboxes, selecting a Draft opens the composer as a sheet, per
  the [composer requirements](docs/product/messages-and-delivery.md). Drafts shows a badge only
  when a Draft is offline or needs action. The amber `status/warning` badge counts
  only those Drafts. Hide it when all Drafts are available and need no action.
  The main screen's status capsule
  says when Drafts are not synced, as the approved #1269–#1276 and
  [2026-11-30 design review](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2764-3596)
  frames show.
  Profile scoping follows the [mailbox requirements](docs/product/mailboxes.md#unified-mailboxes).
  iPhone Mailboxes puts Settings in a glass **Account** circle at the header's trailing
  edge and a glass New Message at the bottom trailing corner.
  **Edit**, beside Hide Sidebar in the iPad sidebar's top row and beside Account in
  iPhone's Mailboxes header, turns Favorites into the Edit Favorites list until
  **Done**, a prominent capsule on iPad and a checkmark circle that replaces Edit and
  Account on iPhone (#2611). The same list follows with each Mailbox Connection: a
  checkmark and handle on its header, and its folders as Edit rows without counts;
  a hidden connection collapses to its header.
- **Message list header:** mailbox title, a subtitle carrying unread count and
  sync status, and a row of up to five Mail View chips in the order the
  [Mail View requirements](docs/product/organization.md#prototype-mail-views-and-interface-behavior)
  set. On iPhone the title and subtitle sit centered in the system navigation bar,
  whose Back returns to Mailboxes; the bar hides while searching.
- **Floating controls and panels:** the Search Bar, Command Palette, reader
  Toolbar and Compose placement are described under [Components](#components).
- **Synchronization status:** a bottom-anchored overlay whose states, progress
  and controls follow the
  [sync-status requirements](docs/product/privacy-and-sync.md#local-storage-and-background-freshness).
  The header subtitle does not replace the overlay or connection-local problem
  indicators.
- **Conversation reader:** one flat scroll, subject and Thread summary first,
  then every message expanded newest to oldest with compact sender-and-date headers,
  disclosed recipients, bodies and thin `separator` hairlines between every
  message, per the
  [reader loading and image requirements](docs/product/messages-and-delivery.md#thread-identity-and-reader-behavior).
  On iPhone, long Threads may collapse older messages behind a trailing
  `"N earlier messages"` capsule at the end of the scroll, as the approved
  [iOS Thread](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2764-3601)
  frames show. A message's Show and Hide Quoted Text control under its body is
  Footnote Emphasized in `accent/ink`, its text 10pt below the body, as those
  frames draw it. On iPhone each message is a block 8pt from the screen's
  edges, its contents inset 16pt and 14pt from its top and bottom, above a 1pt
  `separator`; the header sets the sender in Headline over a Footnote line of
  its recipients, such as "to Mara, Jonas", and the body is Body 17/22, as the
  approved [iOS Thread](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2758-445)
  frame draws them.
  In the Swift iPad and Mac readers a sender's address stays on one line. When
  it does not fit beside the name and the date it shortens in the middle, never
  with a hyphen. Where the header shows both the name and the address, the
  address takes the line under the name at accessibility text sizes, and the
  date takes its short form when the full one does not fit on the first line.
  The frames show neither layout; both were approved by the owner, 2026-12-28.
  On iPhone the navigation bar's system Back returns to the list and shows the
  mailbox's unread count on a disk beside its chevron, as Mail does; Previous
  (`chevron.up`) and Next (`chevron.down`) share one glass capsule at the bar's
  trailing end; the subject sits on a fixed row beneath the bar, except at
  accessibility text sizes, where it scrolls with the messages.
  No message is tinted while the Thread is simply open; the Selected Message
  takes `accent/selection-subtle` and a 4pt bar only while the Command Palette
  targets it.
  Received attachments sit below their message body, with availability and actions
  following the [received-attachment contract](docs/gmail-inbox.md#received-attachments).
- **Settings:** the Mac reference is a 900×732 independent window, opened with
  `Command-,`, with a glass sidebar grouped as Accounts, Mail, Composing,
  Automation and Application, and grouped forms on the right. Its trailing
  `Commands` input aligns flush with the detail cards' trailing edge, and
  trailing row status labels such as `Current Device` use `text/secondary` so
  they keep AA contrast in Light and Dark
  ([Mac Settings](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2764-3598)). iPad uses an in-app
  two-column workspace whose sidebar starts with a 44pt glass back button that
  returns to mail; iPhone pushes one column into the existing navigation
  stack. Detail failures follow the
  [Settings requirements](docs/product/organization.md#prototype-mail-views-and-interface-behavior).
- **Modal placement:** alerts and sheets are centred in the Mac window and on the
  iPad screen. iPhone alerts are centred. An iPhone sheet at a medium or smaller
  detent floats 8pt inside the screen's sides and bottom, as iOS 27 draws it; at
  or near full height, as the Move picker's detent is, it attaches to the screen
  edges. A backdrop covers the whole window or screen. Popovers have no arrow,
  except the Swift Mac client's system popovers.
- **Dates and times:** the system formatter writes them in the interface
  language's conventions, and one language never mixes formats. The English
  reference frames write `13 Oct`, `Tue 13 Oct, 8:00` and `Today, 18:00`; the
  German ones `Heute, 8:12` and `So. 11. Okt., 21:14`.
- **Translated strings:** interface strings, the system mailbox names and the
  Mail View names follow the interface language. The person's own folders, Saved
  Searches and Mail Profile names, and mail content, stay as written. Where a
  longer string does not fit, the neighbouring control gives up width, the text
  wraps, or it truncates with an ellipsis, as the German frames show
  ([iOS German stress](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213519)).
- **Spacing scale:** the `space/…` variables. Sizes off the scale, such as
  the iPad's 1.15× insets, are fixed layout sizes. Hit targets are at least 28pt on the Mac
  and 44pt on iPhone and iPad, with 8pt dead zones between adjacent touch targets
  (12pt between From and Send on iPad compose;
  [iPad Touch Targets](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213516)).
  The [iPad Signatures toolbar](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=101-56528)
  is an [owner-approved exception](https://github.com/unwired-dev/product/issues/4373#issuecomment-7911672102).
  Its 32.2pt-wide buttons have 4.6pt gaps and retain 44pt of vertical touch reach.
  The iPad compose format bar and dock header follow their frames too: their buttons are 36.8pt
  wide with 4.6pt gaps in a card's bar, none in the dock's bar and 9.2pt in its header, and have
  44pt of vertical touch reach. The dock header's extends up and the format bar's down, which keeps
  8pt between them.
  In iPad Mailboxes, contiguous list rows have a minimum height of 44pt and share vertical
  edges. The 8pt dead zone applies between independent controls within a row and between
  toolbar controls
  ([iPad Mailboxes: 44pt rows](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3659-202202)).

## Elevation & Depth

Depth comes from Apple's Liquid Glass and opaque layering, not from shadows on
content.

- Liquid Glass is reserved for the navigation layer: the sidebar, toolbar groups,
  the search bar, menus, popovers, sheets and toasts, and the controls that float
  above content: the iPhone compose pill, the Writing tools button and the Format
  panel. Message content, cards and the iPad and Mac compose format bar never
  take glass. This is the one list; other sections link here. Use the macOS 27 and iOS 27 kit
  material ("Liquid Glass - Medium") in its Light or Dark variant. On iPhone
  and iPad, toolbar control groups use interactive system glass with their
  controls inside the material and no opaque backing fill; menus, sheets and
  structural surfaces keep passive material. The Mac Link Editor popover and
  the Mac Slash Command Menu back their controls with `surface/panel` at 92%
  over the glass, so hints and menu rows keep AA legibility over content behind
  ([#1794](https://github.com/unwired-dev/product/issues/1794),
  [Mac Slash Command Menu](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2764-3597)).
  The Slash Command Menu clamps cleanly above the composer's Subject, To and Cc
  rows with internal scrolling and a bottom fade.
- Small glass controls (48pt or less) use a soft shadow: 8pt blur, 2pt down, 8%
  black in Light and 30% in Dark. Large glass (sidebar) uses 16pt blur, 4pt
  down. Menus and sheets (but not the iPad New Message card, under Composer)
  keep a deeper shadow so they read as floating: 8pt down
  with 24pt blur at 16% black in Light; in Dark, 18pt down with 48pt blur at 45%,
  and 8pt down with 24pt blur at 40% under the Mac's glass menu panels, such as
  the Command Palette. The iPad Command Palette's command list draws the Mac's
  shadow 1.15 times larger, 9.2pt down with 27.6pt blur; its Move picker keeps
  the Mac's size, and a compact window draws the iPhone's. In the Swift palettes, a
  SwiftUI shadow `radius` of 3/8 of the frame's blur draws the same fall-off;
  half of it spreads too far.
  A toast keeps the glass material's own shadow.
- Content rows are transparent so the list surface and edge effects show
  through. Never stack glass on glass.
- Where floating chrome overlaps content, use a scroll edge fade instead of a
  divider. Top edges are the exception: see the scroll states below.
- **Scroll states** (#4526): once content scrolls under a header, a full-width
  Liquid Glass bar (`Liquid Glass - Medium`) sits behind the status bar and
  header. It has a hard bottom edge, no fade and no drop shadow, and does not
  show at rest. On iPhone, Inbox, Mailboxes, Settings and pushed Settings pages
  start with a Large Title in the content, which moves into the header as the
  inline title once it scrolls away. The Thread shows its subject inline the
  same way. The Inbox Mail Views stay pinned below the header, and the bar
  extends to cover them. In the iPad and Mac list column, the title shrinks
  from Large Title Emphasized to Title 3 Emphasized, and on the Mac it moves
  back into the toolbar row. The list header and Mail Views stay pinned on the
  bar. The reading pane's toolbar and an overflowing iPad sidebar's titlebar
  get the same bar, which follows the window or panel corner radius.

## Shapes

- Controls use `radius.control`, message rows `radius.row`, cards and banners
  `radius.card`, and windows `radius.window`.
- iPhone Settings root groups, account cards and other inset groups use
  `radius.mailboxGroup`. Settings detail groups use
  `radius.settingsDetail`, as their reference frames draw them. Mac and iPad keep `radius.card` groups.
- iPhone sheets have 34pt top corners. A floating sheet also rounds its bottom
  corners, concentric with the screen's; the system sheet draws both.
- Regular-width iPad popovers, such as Filters, are system popovers and keep
  the iOS corner radius. They are drawn without an arrow.
- iPad Sign In's deep brand panel uses `radius.brandPanel`, and the iPad's
  centred setup sheet, as Add a Mailbox draws it, `radius.ipadSheet`:
  the shared sheet's 22pt at the iPad's 1.15.
  iPhone's Profile Switcher above the Mailboxes groups uses `radius.profileSwitcher`.
- Pills and chips are fully rounded (`radius.chip` at 28pt tall). Catch Up bubbles
  use `radius.bubble`. Glass groups take half their height.
- The iPhone meeting invitation card uses `radius.touchCard`; iPad keeps
  `radius.card`. Its status badge, such as Cancelled, uses `radius.badgeMac`
  on Mac and `radius.badgeTouch` on iPhone and iPad.
- The iPhone compose Format panel uses `radius.formatPanel`. Its inset
  control groups use `radius.mailboxGroup` corners and 18pt inset selections.
  Its frames fit each symbol to a 20pt box, so the point size varies by symbol:
  Undo 17, Redo 16, Underline 19, Strikethrough 18, Link 16, Bold and Italic 23
  ([#3614](https://github.com/unwired-dev/product/issues/3614)). The iPad
  format bar's Link fits its 18.4pt box the same way, at 14.72pt
  ([#3793](https://github.com/unwired-dev/product/issues/3793)); its frames
  fill the box with each mark's 16pt glyph, so Bold draws at 21.8pt, Italic at
  24pt and Underline at 22.2pt
  ([#3799](https://github.com/unwired-dev/product/issues/3799)).
- The iPhone and iPad composers' signature caption fits the `signature` symbol
  to the S1 frames' 16.5 × 12pt box (17.875 × 13pt on iPad), at 9.6pt (10.4pt),
  starting at the body text's edge with the label 6pt after it; the signature
  text keeps the frames' 4pt gap below the caption (5pt on iPad), its field adding no top inset and the gap
  giving back the half of the line's extra leading that UIKit, unlike Figma, draws above the text
  ([#3905](https://github.com/unwired-dev/product/issues/3905)).
- The iPhone and iPad composer Close question (Delete Draft / Save Draft) is a
  220pt glass panel with `radius.closeQuestion`, `spacing.m` padding and `spacing.s` gaps
  between 48pt `fill/quiet` capsules with centred Body labels;
  [Components](#components) describes how it opens.
- A Mailbox Connection's display Color uses the system colors in
  `connectionPalette`, not the darker Profile Colors: a `●` before its name in
  Settings › Accounts, beside its Mac pop-up and on each choice of the iPhone and iPad
  Color page, and as its unread dots. A connection without one shows a gray `○` and keeps
  `accent/unread`. The pop-up, and on iPhone and iPad the row, names the Color in words.
  iPhone and iPad draw the dot and ring as the `circle.fill` and `circle` symbols in the
  name's text style at small scale, not as text, which the contrast audit would measure,
  and hide them from accessibility. The row ends with the Color's name before its
  chevron, 8pt on iPhone and 10.5pt on iPad: on iPhone in Body, `text/secondary` in Light and `labelSecondary` in Dark as
  the I1 frames bind them, with a 17pt semibold `labelTertiary` chevron; on iPad in
  Subheadline Medium `text/secondary` with a 12pt semibold `text/secondary` chevron symbol, the 6×11pt ink of P1's 15pt text chevron.
  The Color page's separators start under the dot. Its failed-save toast, and Accounts'
  order-failure toast, sit where the I2 and P2 frames place it: 74pt from the bottom of
  the iPhone screen, clear of the home indicator, and 12pt above the window's edge on
  iPad, where it is P2's capsule, up to 502pt within the detail column's insets, with Try Again at its end. While the toast shows, the Color page's list ends above it.
- Monograms and avatars are circles. A Mail Profile monogram fills the circle
  with its Profile Color (Graphite is `brand/monogram`) and shows its Icon, an SF
  Symbol at regular weight, or its name's first letter in `brand/on-deep`. On Mac
  the glyph scales with the circle: 24pt in Settings with a 10pt symbol or an
  11pt semibold letter, 22pt in the Profile Switcher with 9pt or 10pt, and 20pt
  in the Profile Menu with 8pt or 9pt. On iPhone and iPad the symbol is 40% and
  the semibold letter 45% of the circle, rounded up: 30pt in iPhone Settings, 28pt
  in iPad Settings and in the Profile Switcher, and in the Profile Menu 28pt on
  iPhone and 24pt on iPad.
  Message list rows show a real contact photo
  only when the contact-images preference is on and a photo exists, and never
  generate initials. Catch Up bubbles and the Thread view show the contact photo
  or neutral initials.
- iPhone Mailboxes uses `radius.mailboxGroup` groups of 52pt rows, as shown in the Mailboxes frames.

## Components

The Figma Components page holds each component with its variants and a
description. Apple kit components are used wherever they fit (window controls,
form accessories, keyboards, status bar).

- **Button:** Primary (graphite), Secondary (quiet fill), Brand (cinnabar, Welcome
  "Continue" only). 28pt tall. Disabled buttons swap to AA tokens
  (`fill/disabled` with `text/disabled`, or `brand/disabled-fill` with
  `brand/disabled-ink` on `brand/deep`) instead of lowering opacity
  ([macOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213514),
  [iOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213519)).
  Those tokens are for the Primary, Secondary and Brand buttons; toolbar and
  format buttons dim as a whole to 35% opacity when disabled, as the frames draw
  them ([#3603](https://github.com/unwired-dev/product/issues/3603)). On iPhone
  and iPad the format controls' Link button is a SwiftUI button, which the system
  dims to half; it adds 70% opacity to reach the same 35%
  ([#3614](https://github.com/unwired-dev/product/issues/3614)).
  Pointer hover uses `accent/fill-hover`, `brand/seal-hover`, `hover/quiet-fill`
  and `status/destructive-hover-bg` / `status/destructive-pressed-bg`, easing
  in over 100ms and out over 120ms (`0ms` instant press; instant or opacity-only
  under Reduce Motion). Keyboard focus draws a 2pt `accent/ink` ring on Mac
  custom controls (3pt on Dark native/Profile Switcher controls; 2pt inner
  `accent/on-fill` ring on selected rows) and keeps the system focus indicator
  on iPhone and iPad, with `accent/focus-ring` around the focused iPad Command
  Palette query field
  ([macOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213514),
  [iPadOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213516)).
- **Message Row:** Mail.app-style hierarchy: sender and time, subject, then the
  preview. The preview is one line by default; density and preview length follow
  the person's saved preferences. Essential attachment, Pin, Category and source-connection status
  accompany the preview, with Category badges and attachment indicators following
  the saved Inbox presentation preferences; every unified-list Thread identifies
  its Mailbox Connection as plain typographic text (such as `Gmail` or `iCloud`,
  or the canonical address when disambiguating) in `text/secondary`
  (`accent/on-fill` when selected) with no extra account icons, per the
  [list requirements](docs/product/mailboxes.md#unified-list-behavior)
  ([macOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213513),
  [iPadOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213515),
  [iOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213517)).
  Unread shows a stronger sender weight, with the subject regular, and an accent
  dot; on iPhone every sender outside search is semibold, so the dot alone marks
  unread. Search emphasizes matching words in sender and subject and retains
  the unread dot. Search text is regular except for semibold senders in the
  [Swift iPhone results](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=96-5878).
  A 1pt separator (1.15pt on iPad) across the row's full width, drawn as the
  row's last point, ends each row, except a selected row, a row directly above a
  date divider and iPhone's lifted menu preview.
  An eligible row has **one** trailing action, Copy Code or Track, beside the
  preview and connection. Never add a banner or an action row. Keep the ordinary
  row height (111pt iPhone, 97pt iPad, 86pt Mac in the examples) and a 44pt
  mobile target. Secondary actions belong in the reader. A grouped Thread
  offers Copy Code only for a clear code in its newest message.
  Selected is the graphite fill with white text. Pointer hover tints an
  unselected row with `hover/row` and adds no hover actions
  ([macOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213514)).
  No generated initials; a real contact photo may appear, per the
  [list requirements](docs/product/organization.md#prototype-mail-views-and-interface-behavior).
- **Sidebar Item / Sidebar Section Header:** 28pt items with tinted SF Symbols
  and counts. A selected item uses the subtle selection fill and an emphasized
  label, so selection does not rely on the low-contrast fill alone. Pointer
  hover tints an unselected item with `fill/quiet` and a selected item with
  `hover/selection-subtle`
  ([macOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213514)).
  Section headers collapse with a trailing disclosure chevron whose pointer
  hover uses `hover/subtle`; the Settings sidebar turns that off.
  On iPad, rows, headers and the Profile Switcher are at least 44pt tall and grow with
  Dynamic Type. Use the iPad variant instead of scaling a 28pt Mac row.
- **Profile Switcher / Profile Menu:** monogram, Mail Profile name and chevron.
  The menu lists Mail Profiles with their Mailbox Connections, unread counts and
  a checkmark, then New Profile… and Manage Profiles…, which opens
  [Settings › Profiles](https://github.com/unwired-dev/product/issues/1038). It is the system
  menu, so each Profile's connections and unread count share its subtitle, the
  checkmark leads and the Profile's monogram is the item image. The Default Profile is named Primary
  Profile.
- **Mail View Chip (Figma: Category Chip):** each header chip has an icon,
  label and unread-Thread count badge capped
  at 99+. `All Messages` leads the chip rail, followed by `Important`, `Orders`
  and any further views, with a trailing horizontal scroll-edge fade when chips
  overflow. Selected chips are graphite with an emphasized label and count in
  full `accent/on-fill` (passing AA in Dark); others use the quiet fill
  ([macOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2764-3596),
  [iPadOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2764-3599),
  [iOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2764-3600)).
  Details follow the
  [Mail View requirements](docs/product/organization.md#prototype-mail-views-and-interface-behavior).
- **Category Control:** the reader's multi-select control shows Apply, Cancel and
  Add New, per the
  [Category control requirements](docs/product/organization.md#category-controls).
- **On Device Marker / Summary Card:** the cinnabar `cpu` symbol with "On device" marks
  on-device Mail Assistance output while it is a summary, an incoming translation, or a
  preview or suggestion awaiting acceptance. On a result it heads the card as
  "<Kind> · On device" (Summary · On device, Rewrite · Shorter · On device), never a
  sentence; Shorten Text, Expand Text, Make More Friendly and Make More Neutral
  read Rewrite · Shorter, Rewrite · Longer, Rewrite · Friendlier and Rewrite · More
  Neutral, as the #806 frames draw the first (owner, 2026-12-02,
  [#3258](https://github.com/unwired-dev/product/issues/3258)); what that means (made on this device, may be inaccurate, not saved)
  follows the result as secondary text. Accepted rewrites, Draft
  translations and subjects become ordinary Draft content without the marker.
  The Summary card sits at the top of a Thread with a trailing `xmark` dismiss
  control on its header row and `"Made on this device · may be inaccurate"`
  secondary text beneath the summary; while summarizing it shows quiet
  placeholder lines with Cancel. Only the header `xmark` closes the whole card.
  Dismiss sits beside Remind Me and Snooze and dismisses only that suggestion.
  Verification Code, Package Tracking and Summary cards share the cinnabar
  `on-device/surface` and `on-device/ink` tokens for the surface and marker,
  distinct from the Graphite action buttons in 35 and 37
  ([macOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213513),
  [iPadOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213515),
  [iOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213518)).
  Dismissible, non-authoritative previews sit beside unchanged mail
  and show source, truncation and unavailable-state explanations, per
  [message summaries](docs/message-summaries.md#behavior) and
  [translation](docs/message-translation.md#behavior). Thread summary items follow
  the source-linking and disclosure contract for
  [Understanding Assistance](docs/product/assistance.md#assistance-inputs-previews-and-acceptance).
  Reader Summarize and Translate
  sit side by side when the body is local and assistance is enabled. Hide explicit
  assistance controls while device-local, default-off
  [Mail Assistance Enablement](docs/message-summaries.md#mail-assistance-enablement)
  is off.
- **Prepared Reply** ([#1757](https://github.com/unwired-dev/product/issues/1757);
  [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3726-4079),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3728-8256),
  [Mac](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3727-7515)):
  a reply prepared with Private Cloud follows the newest message, like the next
  message in the Thread, marked Not sent. It uses no cinnabar surface or On device
  marker. Its outlined field is edited in place, and
  the first change saves it as a Draft and marks it Draft. The field holds "Prepared
  with Private Cloud" with the `cloud` symbol, Expand, which opens the full composer
  with the same text, and Send. A missing fact is a bracketed blank that a tap or click
  selects, and Send waits until every blank is filled. A reply taller than the reader
  scrolls with the Thread, with Send at its end. When the reply starts below the edge,
  a Reply ready bar shows its first words and goes to it. The bar has no Send. On
  iPhone it takes the place of Reply and New Message.
  The bar turns into the reply as the Thread scrolls
  ([iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3734-24274),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3735-15862),
  [Mac](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3735-26745)):
  only the scroll position drives the change, so it runs backward too. Send works from
  the end of the change, when the bar has become the reply. Activating the
  bar scrolls with a spring (response 0.5 s, no bounce). A finger that lets go in
  between goes on to the nearer end; on Mac the page stays where it stops. With Reduce
  Motion, the bar and the reply cross-fade in 0.2 s.
  A close button named Dismiss Reply sits beside Not sent and in the bar
  ([iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3760-163626),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3758-148154),
  [Mac](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3758-146694)),
  also where older frames do not draw it. In the iPhone bar it takes the place of the
  arrow; the words still go to the reply. An untouched reply leaves at once, the Thread
  closes up, a toast offers Undo, and the reply does not return for the same message.
  An edited reply is a Draft, so the button first asks the composer's
  [Close question](docs/drafts.md#saving): Delete Draft or Save Draft on iPhone and
  iPad; Save, Don't Save or Cancel on Mac.
  The [motion specification](docs/product/interaction-motion.md#motion-specification)
  covers how the bar appears, dismissing, sending and editing.
- **Banners:** Translation, Remote Content and Authorization Needed use the quiet
  fill and 10pt radius. Stack actions below the message. Wrap for localization
  and larger type rather than clipping, shrinking targets or hiding consent
  details. Translation and remote-content
  consent belong beside their message in the reader, per
  [translation](docs/message-translation.md#behavior) and
  [remote-content requirements](docs/gmail-inbox.md#links-and-blocked-remote-content);
  authorization problems identify the affected Mailbox Connection. In the Swift
  apps, [Attachments Not Loaded](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3939-4288)
  sits above the sender in the compact reader, on iPhone and in narrow iPad windows,
  and between the header and the text elsewhere on iPad and on Mac. It keeps its size while the files load. Schedule and
  security notices (Figma: Schedule Banner) share the fill and radius. Stacked:
  a 13pt medium label, a 13/16 summary, and up to three 28pt `fill/track`
  capsule buttons or text links. Inline, for a notice without a title: a 13pt
  symbol on the first line of the summary, which wraps beside it. A warning
  tints the banner with `status/warning` at 12%. iPad draws both at 1.15.
- **[Mac Inbox recovery](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3608-62410):**
  stack one warning banner per blocked change above the first day in the
  scrolling list. Name the mailbox and message. Keep the attention count in
  the pinned subtitle. Retry and Discard stay visible during Retry, disabled
  beside each other under a neutral progress message. If Retry fails, restore
  both actions at once. An uncertain IMAP move checks with the server first.
  For a move between providers, explain that Discard restores the source
  message and leaves any copy in the destination.
- **Compact notices:** the Mac automatic replies notice (36) and iPhone reader
  offers (37) put one action beside the status when both fit. Stack the action
  below the text when space is tight.
- **Compact iPhone reader:** the three examples in 37 represent different
  messages, not a stack. The mailing-list offer pairs Mailing list with
  Unsubscribe… (52pt). Verification shows the code, Not saved and Copy Code
  (88pt). Package shows the carrier, arrival, number, destination domain and
  Track (80pt); Copy Number moves to the number's menu. Both on-device cards
  keep their marker and close control. These heights are examples, not caps.
- **Toast / Outbox Row:** a toast is a Liquid Glass capsule with no fill of its
  own, 48pt tall with a 24pt radius, centred with its bottom edge 12pt above the
  search bar: 16pt leading and 20pt trailing padding, an 18pt symbol and the
  message in 15/20 semibold `text/primary`, and at most one action in 17/22
  semibold, `accent/ink` in Light and `text/primary` in Dark. On iPhone a
  message that does not fit one line wraps to a 64pt two-line toast. A toast
  that reports progress draws a 3pt bar 4pt above its bottom edge, `accent/fill`
  on a `fill/track` track. The Undo
  Send toast offers Undo during the Undo Send Window. On iPhone and iPad a change
  that took a message out of the Inbox, or Not Spam
  ([#845](https://github.com/unwired-dev/product/issues/845)), shows its outcome as a toast with Undo
  until the next outcome. On Mac every move does, never in the list, with Undo
  where it can be reversed (#2814). Move to Inbox from Trash has no Undo: in the
  Swift clients its toast leaves after 6 seconds on Mac, and iPhone and iPad show none.
  Star and Remove Star follow the same rule in the Swift clients: the Mac's toast says
  Starred or Star Removed, and iPhone and iPad only announce it. So does a move that has no
  Undo, such as archived Gmail mail to a label. Window preferences follow the
  [delivery requirements](docs/product/messages-and-delivery.md#authored-content-and-delivery-attempts).
  [Outbox rows](docs/outbox.md#sending) show waiting, refusal and unknown-outcome
  states with recovery controls after the toast ends. On iPhone the reason shows
  in full and the controls are 44pt `fill/quiet` capsules on a line under it. Its
  refusal state follows the [Outbox delivery rules](docs/outbox.md#delivery-rules).
- **Search Bar:** search and New Message share one floating glass bar at the
  bottom of the window, as the [organization requirements](docs/product/organization.md)
  specify. The centered search field is 400pt wide on Mac and 460pt on
  regular-width iPad. New Message sits at the trailing edge, and Close replaces it
  while search is open. On iPad with the sidebar shown, a filtered Inbox's
  "Filtered by" control, an 8pt gap
  and the field center together, the control starting no further left than the
  list's content, and the Filters popover opens with its
  leading edge on the control's. In compact-width iPad windows the bar spans the
  screen width and sits 4pt above the bottom safe area, or 12pt above the software
  keyboard. Rows scroll under it behind a 72pt scroll edge fade. On iPhone, Filter, the system
  search field and New Message are items of the system toolbar instead, which
  UIKit places and lifts above the software keyboard: 48pt glass with its bottom
  edge 28pt above the screen's bottom and 28pt from each side, a 226pt field and
  12pt gaps. While searching, Filter disappears, the field
  [widens to 286pt](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3711-3958)
  and Close replaces New Message. The Quick Look, Select Messages and Ask About
  Calendar bars sit on the same line. Whether it shows while composing
  follows [Drafts](docs/drafts.md#composing).
  In regular-width iPad portrait windows, search
  [rests as a glass circle](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3684-28574)
  the size of New Message, 8pt before it. Tapping it opens the centered field
  and closes Mailboxes if it is open; closing an empty or cleared search returns to
  the icon. Filter starts 16pt inside the list's leading edge and expands in place into
  Filtered by. Both leave while Mailboxes covers the list, at every window width.
  In a regular-width iPad window the field is 46pt high at every text size, and its symbol and
  text keep their standard size.
  In the Swift app the Filtered by capsule keeps its height at every text size. Its two
  lines stop growing where they fill it, at 18pt in compact width and 15pt in regular width,
  and touching and holding them shows them large.
  A focused empty search field shows Recent Searches in the list, or Search Mail when
  there are none to show, on
  [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3711-3933),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3693-30768) and
  [Mac](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3711-12853).
  Swiping a recent search or opening its context menu offers Remove, in the
  destructive color and without confirmation; a full swipe removes it. On iPad and Mac
  the reader is empty until a result is opened; closing search restores the mail
  that was open. The
  [motion specification](docs/product/interaction-motion.md#motion-specification)
  covers opening search and removing a recent search.
- **Command Palette:** on the Mac a glass command input (command symbol,
  "Commands", ⌘K key cap) sits in the window's toolbar row: 36pt at the leading
  end of the Inbox reader's row, beside its glass groups, and 32pt at the trailing
  end of the Settings title row and in the New Message toolbar, where it is 75pt
  wide and drops the "Commands" label so the window title has room; open,
  it becomes the focused query with a 460pt glass panel and menu shadow beneath it.
  The focused query shows an esc key cap except in the standalone New Message
  window, where only the footer shows esc ([Light](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=694-72524)
  and [Dark](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=694-72695)).
  Rows are 28pt with an SF Symbol, the name, a disabled reason in secondary text
  or a chevron for a picker, highlighted in the accent fill; section headers read
  Selected Message · subject, App and Go To, and a footer names the keys. In the
  Swift Mac client the name of a command that cannot run, and the icons of a reader
  toolbar without a message, are primary text at 35% opacity, as in the No Selection
  [Light](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=111-28407)
  frame, not `text/disabled`; the reason beside the name keeps its full contrast. The
  highlighted row's shortcut is white at 85%, as in the frames, and at 91% in Dark,
  where 85% gives 4.21:1.
  An unread selection keeps its dot and offers Mark as Read, as in the
  [Light](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=111-27859)
  and [Dark](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=112-29563)
  Mac frames. A read selection offers Mark as Unread. iPhone
  and iPad show a panel attached to the top with the input, Cancel and 44pt rows;
  iPad keeps the command input in the Inbox heading and in the reader and
  composer headers too, except a docked reply's in the Swift client, whose
  frames draw none. The [regular-width iPad composer](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3137-794)
  orders its top bar Close, New Message, Commands, From and Send. The 200 × 32.2pt
  input omits the ⌘K key cap. It focuses in place with an esc key cap and a
  460pt palette aligned to its leading edge 8pt below it. The format bar and
  fields stay in place. A compact window's reader shows the input in the navigation
  bar and its composer sheet on the From row, both ending in the ⌘K key cap. The [Command Palette guide](docs/command-palette.md) owns
  its entry points, including iPhone's header swipe.
- **Toolbar:** one fixed reader toolbar of glass button groups over the reading
  pane. On iPhone its 52pt glass groups and New Message sit 2pt above the bottom
  safe area, and the reading pane runs to the screen's bottom edge beneath them,
  its text fading out behind a 140pt scroll edge fade (clear, then 85% and 97%
  of the surface). A regular-width iPhone keeps the window bar's fade instead.
  On Mac and iPad it holds Archive, Delete, Move, Reply, Reply All, Forward, Pin,
  Snooze and More; on iPhone Archive, Move and Reply. On iPad, reader toolbar
  buttons use `40×36pt` visual targets inside `44pt` Liquid Glass capsules at a
  `52pt` center-to-center pitch (`12pt` intra-group visual gap giving an `8pt`
  dead zone between `44×44pt` touch frames, and a `12pt` visual gap giving
  `16pt` touch separation between glass capsules;
  [iPadOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213516)).
  On the Mac, pointer hover uses `hover/subtle` (100ms enter, 120ms exit) and
  opens a 500ms shortcut discovery tooltip 6pt below the control
  ([macOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213514)).
  More holds Mark as Unread,
  Mute Thread and Move to Spam, and the multi-select Category control sits in
  the reader header;
  the [conversation reader requirements](docs/product/messages-and-delivery.md#thread-identity-and-reader-behavior)
  and [Thread Snooze requirements](docs/product/organization.md#snooze-and-follow-up-notes)
  set what each targets.
- **Compose presentation:** the
  [composer presentation requirements](docs/product/messages-and-delivery.md#prototype-composer-presentation)
  and [Drafts](docs/drafts.md#composing) own its states, Expand, Close, Discard,
  interactivity beside it and save behavior.
  On the Mac it opens as a bottom-anchored overlay docked across the reading
  pane's full width, as the inline composer frame shows, at 70% of the window
  height, clamped from 420 to 720pt. On regular-width iPad a reply or forward
  docks across the reading column's lower two thirds, at most 720pt tall as the
  Portrait Compose Inline frame draws it, and a new message opens as
  a card centred on the window, at most 874pt wide, 30pt below the status bar and
  36pt above the screen edge or keyboard. The card is a 1.15× Mac Sheet: 18.4pt
  corners, a 1.15pt `separator` stroke and a shadow 25.3pt down with 80.5pt blur
  at 22% black in both appearances. Expand covers the app window on iPad and moves the Draft into
  its own New Message window on the Mac, where the Swift overlay calls it Open in Window
  ([38 · #1058](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=528-66002)).
  Compact
  layouts present the composer as a sheet. Order: body, attachments,
  Subject, To, then Cc and Bcc, which a trailing "Cc/Bcc" control on the To
  field reveals together. The Swift iPhone and iPad composer always shows Cc, and offers Bcc
  at the end of its row while Cc is edited
  ([#4608](https://github.com/unwired-dev/product/issues/4608)). The sender is a From pop-up beside Send. The Send
  button's menu, a long press on iPhone and iPad and a right click on the Mac,
  lists Remind Me to Send… after Send Later; no composer carries a reminder bell.
  The Mac New Message window has no composer header or bottom row: its toolbar
  row holds the window controls, the "New Message" title, the Command Input, the
  From pop-up, the Compose actions overflow and Send.
  In the Swift Mac composer an empty line between two written lines draws as a
  12pt gap in the overlay and a 14pt gap in the New Message window, as their
  frames do ([#4379](https://github.com/unwired-dev/product/issues/4379)). Both
  are for the default text size and scale with it.
  In the approved compose design ([iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=279-19140),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=295-50811),
  [Mac](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=297-46535)),
  which the Tiptap evaluation editor follows and the regular composer adopts in
  [#991](https://github.com/unwired-dev/product/issues/991), iPad also uses the glass
  close cross, and Delete Draft and Save Draft grow out of Close on iPhone and
  iPad; the Mac asks in an alert sheet. iPhone moves the format bar into a floating Liquid Glass
  pill (Aa and paperclip) with a separate Writing tools button above the keyboard;
  Aa replaces the keyboard with the glass Format panel. The iPhone body's first
  line starts 12pt below From, and an empty line between two written lines draws
  as a 12pt gap, so paragraphs sit 34pt apart
  ([#2925](https://github.com/unwired-dev/product/issues/2925)). Attachment Chips sit
  bottom-aligned above those floating buttons with a `space/m` (12pt) clearance
  gap so the controls never overlap a chip or its Remove button
  ([iOS Compose](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2764-3602)).
- **Close question:** the composer's Delete Draft / Save Draft panel on iPhone
  and iPad opens over Close, its corner on Close's, and grows out of Close from a
  fifth of its size, as a system menu opens over its button; a tap outside it
  keeps editing. The approved frames still draw it beneath Close; the owner chose
  the placement over Close ([#2610](https://github.com/unwired-dev/product/issues/2610)).
  A docked Swift reply has no Close, so the question opens from its title.
- **Compose:** Compose Format Bar (text style, bold, italic, underline,
  strikethrough, inline code, lists, link, the Writing tools sparkles menu with
  Rewrite, Suggest Reply, Proofread, Break into Paragraphs, Translate, Expand
  Text, Shorten Text, the tone tools and Generate a Draft…, whose prompt
  follows the Generate a Draft frames: a popover on Mac and iPad, a sheet on
  iPhone, without the prompt-history control, in the
  [grouped order](docs/draft-assistance.md#behavior)), the file controls and
  Templates; no glass on iPad and Mac),
  Compose Field (Filled, Placeholder, Recipients, Suggested), Attachment Chip,
  From Pop-up. On iPhone a Compose Field is 44pt tall with a 1pt rule, its label,
  value and recipient tokens Body 17/22 (a token is its name alone); the From
  Pop-up is 34pt of Subheadline 15/20; an Attachment Chip's name is Subheadline
  Emphasized and its size Footnote; the On device marker is Caption 1 Emphasized.
  On regular-width iPad a recipient token is its name alone too, 23.6pt tall in
  the list's Body 15/18 with 6.9pt corners; a compact iPad window draws iPhone's.
  A suggested subject carries the On device marker until explicit
  Use Subject acceptance makes it ordinary Draft content. A subject the person
  types is ordinary Draft content.
- **Compose editing and assets:** text styles cover paragraphs, headings 1–3,
  quotes and code blocks. Link editing, Undo/Redo, native text behavior, Markdown
  shortcuts, the caret-anchored Slash Command Menu and nonmodal assistance panels follow
  the [authored-content contract](docs/product/messages-and-delivery.md#authored-content-and-delivery-attempts).
  The global Formatting Toolbar Preference hides only the bar. Attachment and
  image affordances follow [Files and images](docs/drafts.md#files-and-images):
  iPhone/iPad offer Attach File, Attach Photo, Insert Image and Paste Image; Mac
  offers Attach Files… and Insert Image… plus paste/drop. Attachment Chips show
  name, size, Remove, import progress/Cancel and failure state; on pointer
  hover, the chip body takes `hover/quiet-fill` to signal Quick Look while
  hovering the trailing `×` Remove control suppresses the chip-body Quick Look
  hover cue, shows a calm neutral hover circle and switches to
  `status/destructive-pressed-bg` on press
  ([macOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213514)).
  Inline Images retain their authored position, with explicit conversion actions
  between images and attachments. Keep reasons for blocked Send visible. No client shows save status;
  saving follows [Draft saving and asset availability](docs/drafts.md#saving).
- **Compose recipients and sender:** Recipient Suggestions appear beneath the
  active To/Cc/Bcc field; recipients are removable tokens. A selected token
  takes the accent fill with `accent/on-fill` text. An invalid one takes a solid
  `status/destructive` fill with `surface/content` text on iPhone and iPad, where
  the frames draw the name in the fill's own red, and `status/destructive` text
  on a 14% tint of it on Mac. Entry, validation and From follow the
  [recipient and sender requirements](docs/product/messages-and-delivery.md#sending-identities-and-recipient-entry)
  and [Draft sender contract](docs/drafts.md#composing).
- **Draft assistance panels:** Rewrite, Translate and Suggest Reply show progress,
  Cancel, Keep Original and Replace Text, Replace Selection or Use Reply, per
  [Draft assistance](docs/draft-assistance.md#behavior) and
  [Draft translation](docs/message-translation.md#behavior). All sit at the
  body's inset above the text. On iPhone a Writing tools card (Rewrite Review,
  clarification, dropped result) is an `on-device/surface` card with 14pt
  padding, 10pt between its parts (14pt above a clarification's Edit Draft and
  Close) and 18pt corners, without a rim, its message Body 17/22; on iPad it is
  the Mac's card at 1.15×, 23pt beneath the format bar, its marker 12/15 medium
  and its message 17/25. On the Mac a running request shows that card too, with
  its marker, a 16pt activity indicator and its text, and Cancel alone on its row
  ([#3280](https://github.com/unwired-dev/product/issues/3280)). In the Swift composer on
  [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3556-2448)
  and [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3556-10829),
  every Writing tools request keeps the tinted card through progress, preview
  and recovery. The language chooser stays available during translation and
  after an unsupported pair. The whole preview scrolls with the Draft. Actions
  follow the last line and stack when they no longer fit. Acceptance replaces
  the card with a neutral Undo notice. The Swift composer
  on the Mac puts every request, translation included, on the Mac card above
  ([#4439](https://github.com/unwired-dev/product/issues/4439)). The React Native
  Mac app keeps its rimmed Translate panel.
  With an expanded iPad reply, or the iPhone sheet with the keyboard hidden, the card
  sits in the composer chrome the
  [#3258 frames](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2832-2)
  draw ([iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2832-540)).
  A reply's or forward's Show and Hide Quoted Text control above the quote is
  Footnote Emphasized in `accent/ink` (iPad 13/16). The
  [Response Assistance](docs/domain/assistance.md) chooser's options and previews
  follow the
  [assistance requirements](docs/product/assistance.md#assistance-inputs-previews-and-acceptance).
- **Catch Up:** received bubbles show the avatar, sender, a muted subject, the
  summary or preview (up to three lines), time, unread dot and attachment icon.
  Sent bubbles are right-aligned in the accent fill. Also: the collapsed category
  bubble ("12 newsletters"), the unread divider, day separators and the List/Chat
  Inbox View Toggle in the Inbox header. Order, quick reply, long-press actions
  and quoted history follow the [Catch Up requirements](docs/catch-up.md#behavior).
  Quick reply uses a bottom composer bar with a quote/recipient chip.
  [Background-summary states](docs/catch-up.md#summaries) show a preview with
  Summary coming soon while pending, or a preview alone when assistance is disabled
  or unavailable.
- **Alert / Sheet:** a dialog that only asks or tells is the system alert; one
  that holds a form, a list or choices is a sheet. Both keep their native size.
  The frames draw every alert one way: a glass card, 320pt wide on the Mac and
  310pt on iPhone and iPad, with an optional symbol tile, a centred title and
  message, and full-width stacked buttons, 28pt tall on the Mac and 48pt
  capsules on iPhone and iPad. On the Mac the frames stack the confirming
  action first in the accent fill; when it is destructive, Cancel comes first
  and the destructive action last, with a `status/destructive` label on the
  quiet fill. On iPhone and iPad the cards follow the system alert, which
  places its buttons by role: stacked, Cancel is last, under the confirming
  action; a destructive action keeps its `status/destructive` label on the
  quiet fill and is never the filled button. Two short buttons may sit side by
  side instead, Cancel at the leading side, whichever kind the action is. A
  popover that hangs from a control is neither.
- **Menu / Menu Item:** the system menu, which keeps its own size. On iPhone and
  iPad, menus grow directly from their trigger button, as the approved iPhone
  Inbox **…** menu (`Select Messages`, `Mark All as Read`, `List Density`,
  `Show Contact Photos`, `Manage Mail Views…`) and iPad Snooze and Writing Tools
  menus show
  ([iOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213517),
  [iPadOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213516)).
  The frames draw every Mac menu in one recipe: 12pt glass, 28pt items (40pt
  with a detail line) with a 13pt label, a check column where items can be
  checked, a 14pt symbol in `text/secondary`, and a trailing role, shortcut or
  submenu chevron; a highlighted destructive item uses
  `status/destructive-menu-fill` with white text
  ([macOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213514)).
- **Key Cap:** Regular, 17pt tall with 10pt `text/secondary` type, is the hint
  beside a command. Large, 22pt tall with 11pt semibold `text/primary` type, is
  the key itself in Keyboard Shortcuts. Both have a 5pt radius.
- **Pop-Up Button:** a control that picks a value shows the up-down chevron, as
  the From Pop-up does. A pull-down that opens a menu of actions shows the down
  chevron.
- **Settings Row:** title, optional subtitle and icon, and one trailing control
  (switch, pop-up, value, button or disclosure). Within a group every row has a
  leading icon or none, so the titles share one edge. The switch track uses the
  accent fill when on and `fill/track` when off. On iPhone the title is Body
  17/22 and the subtitle Footnote 13/18, the icon's 15pt symbol (Signature's
  12.5pt) sits in a 24pt slot, and a row pads 13pt: at least 52pt tall, 56pt
  with a switch and 62pt with its 36pt push button. A destructive label alone in
  its row, such as Delete Unwired Account…, is a 52pt row too. Rows are divided
  by a 1pt `separator` rule inset 16pt from each side. The Settings list's
  destinations end in a 17pt semibold `chevron.right` in `labelTertiary`. An
  iPhone pop-up's `chevron.up.chevron.down` is light, 12.3pt and at 88.5%
  opacity in its 22pt `fill/control` disc, to match the frames' softer artwork.
- **Quiet settings on iPhone and iPad:** in Notifications, a Profile
  Interruptions row opens the Quiet menu with the current end time checked and
  End Quiet last ([iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3244-2934),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3247-6348)).
  An edited row says Waiting to sync until Private Sync confirms it. When two
  devices changed the same value, a Status Card directly above its group offers
  Keep This iPhone (or iPad) and Keep with the other device's name, and each
  version has a row with its device and time. Until the person chooses, a
  notification is held back when
  [either version would hold it back](docs/adr/profiles.md#amendment--2026-12-18-unresolved-quiet-conflicts)
  ([iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3558-7092),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3558-19608),
  [#4378](https://github.com/unwired-dev/product/issues/4378)).
- **Sample notification on iPhone and iPad:** Preview Sample Notification ends
  Profile Interruptions. Its button shows a system notification banner, whose
  content follows the Lock Screen choice, and no in-app confirmation. While
  notifications are not allowed, the button is disabled and the row says Allow
  notifications to preview
  ([iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3308-16411),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3308-29813),
  [#4658](https://github.com/unwired-dev/product/issues/4658)).
- **Settings icons on iPhone and iPad:** leading icons in fixed-width slots, the
  account's monogram and the symbol in a device page's circle keep their default size
  as the text grows, as in Mailboxes. So do the symbols beside a Quiet Schedule
  conflict and an alias verification status, and the chevron in a pop-up's disc
  ([#4770](https://github.com/unwired-dev/product/issues/4770),
  [#4776](https://github.com/unwired-dev/product/issues/4776)).
- **Settings rows without a page or a choice:** a connected mailbox in Email
  Accounts has no chevron, because it opens no page. In Privacy & Data,
  Attachment Downloads shows When Opened as plain text, because
  [ADR 0030](docs/adr/attachments.md#adr-0030-gate-incoming-attachment-downloads-in-message-presentation)
  allows only downloads the person asks for. The row above it says Tracking Pixels,
  not Known Tracking Pixels, because Mail blocks images by their size, not from
  a list ([#4658](https://github.com/unwired-dev/product/issues/4658)).
- **Account setup on Mac** uses the shared sign-in explanation. Signing in starts
  encrypted sync setup. A new account creates a Recovery Key, and an existing
  account may need device approval. Recovery Key instructions and confirmation
  hints use `text/secondary` in both appearances. While account removal is
  pending, setup shows only Try Again and hides account details and Settings
  navigation ([owner decision](https://github.com/unwired-dev/product/issues/4488#issuecomment-7905286205)).
- **First mailbox on iPhone and iPad:** Back
  ([iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=60-2905)) and Cancel
  ([iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=75-15681)) ask for
  confirmation, then sign out of this device and return to Sign In. A new account's
  Recovery Key must be confirmed before sign-out, so its approved step
  ([iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=60-2970),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=76-24235))
  comes between the two, with a Cancel that returns to setup. Sign In Again shows
  only after setup was interrupted or the account could not be verified
  ([owner decision](https://github.com/unwired-dev/product/issues/4656#issuecomment-8069687246)).
- **Account setup forms on iPhone and iPad:** iCloud Mail opens the IMAP form with
  only Email Address and Password; Sign In appears once both are filled and the
  form names both servers ([iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3208-284),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3208-2663)).
  Continue stays enabled with an empty Recovery Key and shows an inline
  `status/destructive` error, not an alert
  ([iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3213-404),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3214-842)).
- **Verify Alias on iPhone and iPad:** the sheet first asks for the address, then for
  the code. Each failure is an inline `status/destructive` message under the fields
  ([iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3242-1845),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3246-5521)).
- **Icons:** SF Symbols only, regular weight, tinted with a color token. In the
  Swift clients' Gmail pause, the clock and the check are semibold, as its frames draw them. The
  approved compose Writing tools control uses `sparkles`; other controls never use
  sparkle or "AI" iconography. A provider tile in Add a Mailbox shows an SF
  Symbol (`envelope`, `icloud`, `building.2`, `at`), never a provider logo or a
  typed letter; it is semibold `text/primary`, 13pt in the Mac's 28pt tile,
  14.95pt in iPad's 32.2pt tile and 17pt in iPhone's 36pt tile.
- **App Icon:** "Horizon", the Icon Composer document
  `native/app-icon/UnwiredMail.icon` that the iPhone, iPad and Mac hosts share.
  It is an open envelope seen edge to edge: a pocket with a V-shaped lip in
  front of the cinnabar seal, each a glass layer over the ground. Light has a
  paper ground (`#FBFBFC` to `#D3D6DD`, top to bottom) and a graphite pocket
  (`#3A3D44` to `#17191D`). Dark has a deep graphite ground (`#191B1F` to
  `#0C0D0F`) and a lighter pocket (`#4A4E57` to `#25282E`). The seal runs
  `#D9553C` to `#B23924`, around `brand/seal`, in both. In Clear and Tinted the
  seal is white and the pocket 45% gray, so the seal stays the brightest shape.

## Do's and Don'ts

- **Do** use cinnabar only for the On device seal, the Welcome "Continue"
  action and the app icon's seal. **Don't** use it on routine or destructive
  actions; it sits too close to system red.
- **Do** mark summaries, incoming translations and unaccepted assistance
  previews and suggestions made on this device with the On device marker.
  **Don't** keep the marker on accepted Draft content.
- **Do** pair every Category icon and color with its text label. **Don't**
  communicate meaning by color alone.
- **Do** design Light and Dark explicitly, and check AA contrast in both.
  **Don't** invert one mode to get the other.
- **Do** keep glass on the surfaces [Elevation & Depth](#elevation--depth)
  lists. **Don't** put glass on message content or cards.
- **Do** keep hit targets at 28pt on the Mac and 44pt on iPhone, and test layouts
  with German strings.
- **Don't** generate initials avatars or add hover actions in message list rows.

## Known frame differences

Everywhere else the frames win over this document, as the
[frames rule](AGENTS.md#design) says.

These frame sizes differ from the device on purpose. Here the system wins, as the
[native component rule](docs/agents/native-components.md#native-behavior-and-design)
decides for what cannot be customized in a provided control:

- **Mac Inbox retry** ([Light](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3608-65810)
  and [Dark](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3608-66232)):
  SwiftUI’s small progress indicator keeps its system size, gray spokes and
  spinning motion. The frames use `text/secondary` for the spokes. On macOS
  27.3 the spinner ignores `tint` and `foregroundStyle` in both appearances.
  The two capsule buttons keep native press and keyboard focus behavior.
- **Swift Attachments Not Loaded** while it loads
  ([iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3939-4420),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3939-13389)
  and [Mac](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3939-20520)):
  the mini progress indicator keeps its system size, gray spokes and motion.
- **Settings Rules** ([Mac](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=93-25733),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=101-57846) and
  [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=134-102962)): rules belong to a
  Profile, so each Profile has its own group with its name, footer and New Rule,
  where the frames draw one group named Rules. A rule's summary names all of its
  conditions and actions. It says Label where the frames say Category, because the
  action applies a Gmail label. The iPad editor opens without focus in Description,
  because focus would raise the keyboard. The Mac editor opens with the name selected, as
  the system does for a focused field. As for
  the Mac’s Templates below, separators stand between the rows on Mac and iPad,
  where the frames draw one above each row and hide the last. The Mac's On and Off keep
  the contrast of `text/secondary` in Light, where the frame's 50% black is fainter. The
  system draws the editor sheet's corners, rim and shadow on Mac and iPad.
  Apply Rules to Inbox Now and Test on Recent Mail
  are not built yet ([#852](https://github.com/unwired-dev/product/issues/852)).
- **Filter in iPad portrait:** the frames of
  [Search in iPad portrait](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3684-28574)
  show no Filter while the Inbox is not filtered, which would leave no way to turn a filter on.
  The app keeps the 46pt Filter circle where Filtered by starts, 16pt from the leading edge
  (owner decision, 2026-12-29, [#4836](https://github.com/unwired-dev/product/issues/4836)).
- **iPad Move picker:** by the owner's decision of 2026-12-19
  ([#4391](https://github.com/unwired-dev/product/issues/4391)), the iPad
  Command Palette's Move picker is the Mac's, at the
  [Mac frame's](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=111-28232)
  sizes. Its rows are 44pt tall for touch. Its text keeps the Mac's fixed 13pt
  and 11pt and does not follow Dynamic Type or the iPad type rule below.

- **Swift Notifications on iPhone and iPad:** Q1–Q4 in
  [iPhone Quiet](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3558-7092)
  and [iPad Quiet](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3558-19608)
  draw a time with an up-down chevron. SwiftUI’s compact `DatePicker` draws
  its own time capsule and opens the system time picker. It and the switches
  keep their system size and motion. The Quiet Schedule switch row uses the
  approved minimum height of 86pt on iPhone and compact-width iPad, and 61pt
  on regular-width iPad. It omits the shared `settingsRow` padding so its
  description and **Waiting to sync** can share that space. The row grows
  when the text needs more room. The Profile row’s `Menu` keeps the system’s
  anchor, size, spacing, leading checkmark and opening motion.
  SwiftUI hides the source row while the menu is open and draws the
  explanation as a section heading above the destructive End Quiet action in
  [iPhone N1](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3244-2934)
  and [iPad N1](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3247-6348).
  Dates and times follow the device’s region and clock preference.
- **Sample notification banner on iPhone and iPad:** the system draws the banner
  in the [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3308-16411)
  and [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3308-29813)
  frames: its place, size, glass, app icon, type and motion. The app sets only the
  title, the body and the sound.
- **iPad Settings height:** frames whose Settings sidebar lists more rows than
  the screen holds are drawn 912pt tall, or 880pt for Storage & Export, to show
  the whole list. On the device the sidebar scrolls.
- **iPad type:** the iPad text styles use whole points, but the frames place Mac
  components such as Sidebar Item, Message Row, Settings Row, Category Chip and
  Sheet as 1.15× instances, whose text draws at 14.95pt, 12.65pt or 11.5pt. The
  app rounds each size to a whole point, as [Typography](#typography) lists
  ([#2650](https://github.com/unwired-dev/product/issues/2650)). Those
  instances also set SF Pro's letter spacing to 0, where the system applies the
  font's own tracking, so a label on the device runs a few points narrower,
  about 5pt across Delete Unwired Account…
  ([#3045](https://github.com/unwired-dev/product/issues/3045)). The iPhone
  frames' text sets it to 0 too, so a line can wrap a word later on the device:
  the still-importing reason's "Wait" ends its first line on iPhone, where R2 of
  #2092 starts the second with it
  ([#2795](https://github.com/unwired-dev/product/issues/2795)).
- **Mac type tracking:** the Mac frames also set SF Pro's letter spacing to 0;
  the app keeps the system's tracking, so 13pt labels run about 0.08pt per
  letter narrower and 11pt captions about 0.06pt wider, such as 2pt across Fit
  wide messages to the screen
  ([#2803](https://github.com/unwired-dev/product/issues/2803)). A 13pt Semibold
  label runs wider, such as 2pt across Open Invitation
  ([#1279](https://github.com/unwired-dev/product/issues/1279)).
- **Mac menus, alerts and sheets:** AppKit draws a menu's highlight, dims the window
  behind a sheet and colors an alert's destructive button. The frames show a blue
  or graphite highlight, an even dim and `status/destructive`
  ([#4291](https://github.com/unwired-dev/product/issues/4291)).
- **Alert cards:** the system's two-button alert has leading text, on a card about
  260pt wide on the Mac and 320pt on iPhone and iPad. The Mac puts Cancel beside the
  action, or under it when a label is long, such as **Use Separate Storage**. iPhone and iPad do too when both labels are short; a long label, such as
  **Respond Again**, stacks the buttons with Cancel last.
  The frames, such as Remove Profile (467:56241, 469:23549), center the text and
  stack the buttons. No API changes the card. The owner approved the system's
  card and the iPhone and iPad From menu's system greys below on 2026-12-20. Their frames are on the
  Review pages for
  [macOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3448-740),
  [iPadOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3452-152135) and
  [iOS](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3452-144628).
- **Swift Remove Mailbox alert:** the system's alert holds only text, so the messages that the
  frames (macOS 1367:129823; iPadOS 1367:298583, 1367:298962; iOS 3097:579, 3097:610) list in a
  card are lines of its message. The lines use the Mac and iPad wording on every device. Removing
  starts from the mailbox's row in Email Accounts, because the Swift apps have no page for one
  mailbox. The frames' rows for changes that are not on Gmail yet and for Scheduled Sends wait for
  [#1298](https://github.com/unwired-dev/product/issues/1298); the message says that waiting
  changes are deleted ([#4914](https://github.com/unwired-dev/product/issues/4914)).
- **Swift suspicious link alert and link menu:** both follow the system's card and menu above. The
  frames (macOS 90:19457, 91:36587; iPadOS 98:57344, 98:57734; iOS 134:91465, 134:91743) center the
  text and the shield. On the Mac the app's text and the shield in its tile are leading, and iPhone
  and iPad alerts take no symbol. The message lists each reason and then the exact destination,
  where the frames join one reason and a shortened address in a sentence. The buttons keep the
  names **Cancel** and **Proceed** until
  [#2868](https://github.com/unwired-dev/product/issues/2868) adopts the frames' **Go Back** and
  **Open Anyway**. The system draws the heading of the iPhone and iPad link menu (2551:20992,
  2551:21281) without the frames' divider, and lifts the held link. The menu's text starts 28pt
  from its edge and its rows are 42pt apart, against 16pt and 56pt. The heading is `#868686` in
  Light and `#7A7A7A` in Dark, against `#4F4F54` and `#B0B0B5`, and the items are `#090909` and
  `#F7F7F7`, against `#242424` and `#DDDDDD`. The Mac's help tag is the
  system's, `#E3E3E3` in Light and `#282828` in Dark, where the frames (2550:268432, 2550:268817)
  show `#F8F8F8` and `#1A1A1A`. iPadOS has no help tag, so the app draws the frames' tag under
  the pointer, or above it in the lower half of the reader ([#4825](https://github.com/unwired-dev/product/issues/4825)).
- **Error Reporting switches and alert:** the system draws a switch's off track; `tint` colors
  only the on state. Off measures `#BCBCBE` in Light and `#646467` in Dark on iPhone and iPad,
  and `#D9D9D9` and `#414141` on the Mac, where the frames (386:139385, 386:55705, 386:133907)
  show `#DCDCDC` and `#4E4E4E`. A disabled switch fades from the same colors. The Delete Reports
  alert follows Alert cards above and has no symbol, and the Mac's puts the red action first. The
  Mac draws the on track with a slight gradient, a few steps around `accent`
  ([#4689](https://github.com/unwired-dev/product/issues/4689)).
- **Error Reporting row on the Mac:** in Light, the frame (386:133133) draws Off at 50% black,
  which is 3.9:1 on the card. The app keeps `text/secondary`, as for other trailing row status
  labels. Dark follows its frame.
- **iPad Privacy & Data before sign-in:** the frames (386:55142, 386:55424) draw the Command Input.
  The app omits it, because the [Command Palette](docs/command-palette.md) acts on an Inbox, which
  does not exist before sign-in.
- **iPad Sign In Back:** the frames (76:19125, 76:19158) draw no way back. The app adds the
  Settings pages' 44pt glass Back at the top of the sign-in column, because Welcome holds the
  error reporting choice.
- **Privacy & Data during account setup:** the iPhone and iPad device approval step adds a plain
  Privacy & Data link beside Sign Out, the first mailbox step below the providers on iPhone and
  opposite Cancel and Continue on iPad, and the Recovery Key step beside Confirm. On the last two
  iPad steps and the iPhone Recovery Key step it opens a sheet. Their frames do not draw it. An
  updated device can wait there with the legacy app's error reporting on. On the Mac, Settings
  opens to the same page.
- **Error Reporting reinstall note:** Off and On also say that a reinstall removes the ability to
  delete earlier reports, below the delete explanation. The frames show that text only with
  Missing deletion access, but the [reporting guarantee](docs/telemetry.md#approved-error-reporting-slice)
  requires it before a person relies on deletion
  ([#4689](https://github.com/unwired-dev/product/issues/4689)).
- **iPhone and iPad alert placement:** the system centers an alert in the safe area; the
  frames center it on the whole screen. Against Unavailable link, generic (1230:4,
  1230:200), the app's alert sits 14pt lower on a 402×874 iPhone and 6pt lower on a
  1210×834 iPad. No API moves it
  ([#4396](https://github.com/unwired-dev/product/issues/4396)).
- **Swift Mark as Read menus:** the owner [approved the native presentation](https://github.com/unwired-dev/product/issues/4443#issuecomment-7891470990)
  in Light and Dark on 2026-12-20. The choice order, wording, descriptions and
  selected check follow the frames on all three platforms.
  - On Mac (2550:226203 and 2550:226544), AppKit controls the menu's translucent
    background. Over Reading it measures about #FAFAFA in Light and #434343 in
    Dark, where the frames draw #F4F4F4 and #1A1A1A.
  - On iPhone (2551:23364 and 2551:23588) and iPad (2551:23857 and 2551:24489),
    the system chooses the menu's width and position, title weight, detail
    color and checkmark styling. The descriptions wrap to two lines. On the
    reference devices the iPhone menu opens upward at about 251 × 254pt and
    the iPad menu measures about 225 × 233pt. The frames show 320 × 184pt and
    320 × 152pt respectively. On iPad the check alone marks the selection
    where the frames also fill the row.
- **iPhone and iPad From menu text:** the system draws the menu's heading and detail
  lines in its own greys, where the frames (iPad 100:50506 and 100:51009, iPhone
  131:81975 and 131:82059) use `text/secondary`. No API colors them there
  ([#4395](https://github.com/unwired-dev/product/issues/4395)).
- **iPhone neutral device symbol:** the app draws SF Symbol
  `laptopcomputer.and.iphone` as the system does, with the laptop cut away
  behind the phone. The iPhone device detail's T2 frames show the same drawing,
  as `Icon/laptopcomputer.and.iphone.system`, not the Components page's
  composite, which draws the laptop's right edge and base behind the phone
  ([#2802](https://github.com/unwired-dev/product/issues/2802)).
- **Outdent and Indent symbols:** the app draws SF Symbols `decrease.indent`
  and `increase.indent` as the system does, the Outdent arrow trailing. The
  #1679 frames name the same symbols, but their artwork puts both arrows leading
  between full-width strokes
  ([#3603](https://github.com/unwired-dev/product/issues/3603)).

- **Swift Mac list divider:** the split view draws the line between the list and the
  reader. In Dark it is `#3D3D3D`, where the frames show `#353535`
  ([#4411](https://github.com/unwired-dev/product/issues/4411)).
- **Swift iPad list divider:** the split view draws this line too, 1pt wide at x678.5 from the
  top of the screen, where the frames (70:10332, 70:10711) draw it at x678 from y32, below the
  status bar. It is `#E7E7E8` in Light and `#2A2A2C` in Dark, where
  the frames show `#E5E5E5` and `#353535`. SwiftUI offers no color for it
  ([#4657](https://github.com/unwired-dev/product/issues/4657)).
- **Search scope control:** the iPhone search frames draw it 36pt high. The
  Swift client uses the system's segmented control, which is 32pt high, in a
  44pt row. Its right edge follows the result rows at x386, where the frames
  draw it to x390.
- **Recent Searches swipe action:** SwiftUI's `swipeActions` draws Remove as a capsule 68pt wide and
  36pt high in a 44pt row, and dims the row while it is open. The iPhone (3711:5053 and 3711:5290)
  and iPad (3700:10972 and 3700:11393) frames draw a 44pt circle and leave the row's text as it is.
  The action ignores `buttonBorderShape` and `controlSize`
  ([#4891](https://github.com/unwired-dev/product/issues/4891)).
- **Recent Searches context menu:** the system places and draws the menu. It dims the screen without
  the blur of the iPhone (3711:5570 and 3711:5786) and iPad (3700:11247 and 3700:11664) frames,
  draws the lifted row at 1/1.1 of its width, and puts the menu 16pt (iPhone) or 20pt (iPad) below it with the
  symbol before **Remove**, where the frames draw it 10pt below with the symbol after the word.
  The symbol is the frames' `status/destructive`, but the system draws the word #F43034 in Light
  and #FF6164 in Dark, for #D70015 and #FF6961, whatever tint it gets
  ([#4891](https://github.com/unwired-dev/product/issues/4891)).
- **Swift search progress:** the iPhone (1587:580307 and 1587:580405) and iPad (1597:34025 and
  1597:34239) frames draw a spinner with even `text/secondary` spokes above **Searching…**, 16pt
  on iPhone and 20pt on iPad. The app uses the system's `ProgressView` with that tint. It is 20pt
  on both, and its spokes fade as it spins.
- **System glass on iPhone and iPad:** toasts, iPad's toolbar buttons, iPad's Refresh, menus and
  popovers, such as Message Zoom, keep the system's own
  glass, which Dark draws lighter than the frames' `surface/panel`. Glass the app draws itself, such as
  the composer's Close, takes `material/glass-tint`.
- **Swift top bars on iPhone:** their buttons take `material/glass-tint` too
  ([#4888](https://github.com/unwired-dev/product/issues/4888)). No API tints the glass of the
  system's Back, which also carries the swipe back, so a background image shades it to the same
  color: #1A1A1A in Dark (114:7641, 2758:513, 3511:22466) and #F8F8F8 in Light. The system still
  shades Back's own glass, to #F4F4F4 near its top in Light, and tinted glass comes out #191919 in
  Dark. A disabled button has the system's glass, as Back while a sign-in is checked. The symbols of
  Back, Refresh and Settings keep the system's size, weight and color. On a large iPhone in
  landscape, which no frame shows, the reader's Archive, Move, Reply and More keep the system's
  glass, because the buttons of one system group part when they are tinted.
- **Swift command hint on iPhone:** the system breaks the title before "for", so that no line holds
  a single word. The frames (114:6859, 114:7641) break it after "for".
- **Swift Command Palette glass on Mac and iPad:** in Dark, over the same #1E1E1E reader, the
  frames (112:29563, 113:32785) draw the panel #1A1A1A. The system glass makes it #1D1D1D on the
  Mac and #171717 on iPad. In Light, the Mac's is #FAFAFA for #F8F8F8. The panel's 1pt rim is the
  system glass's too.
- **Swift Inbox title on iPhone:** the system's navigation bar centres the title and its subtitle
  at y84, level with its own buttons, where the frames (39:36, 41:1028) centre them at y87. Both
  lines sit 3pt higher than the frames ([#4695](https://github.com/unwired-dev/product/issues/4695)).
- **Swift reader toolbar on iPad:** the system sets its place, the space between its
  buttons and the size of their symbols; `font`, `imageScale` and extra safe area change none of
  them. On iPad (70:10332, 70:10711) its centre is at y54, where the frames draw it at y68. Its
  first group is 163 × 44pt from x744 for 125 × 42pt from x798, so Move to… is centred at x881 for
  x900. The folder symbol is 24 × 20pt for 19 × 15pt. The glass draws the
  `text/primary` tint as about #323232 in Light and #E4E4E4 in Dark. A color set on the symbol
  itself comes closer (#252525, #E2E2E2), but then the system no longer dims a disabled button.
  The system's bar stays, as decided in [#4655](https://github.com/unwired-dev/product/issues/4655).
- **Swift reader toolbar on a compact-width iPhone:** the system sets the bar's place, and the app
  draws its buttons and their `material/glass-tint` glass, so it matches the Inbox's bottom bar
  ([#4885](https://github.com/unwired-dev/product/issues/4885)). Its centre is at y822, where the
  frames (2758:445, 2758:513) draw it at y812. Its group is 224 × 48pt from x28 for 188 × 52pt from
  x16, because it also holds More, and New Message is 48pt wide for 52pt.
- **Swift iPad More menu:** it opens over More, 224pt wide with 38pt rows, where the frames
  (2551:25951, 2551:26721) hang it below at 290pt with 32pt rows. The system's place and size stay
  too ([#4655](https://github.com/unwired-dev/product/issues/4655)). It leaves out Move to… and its
  letter: a More menu lists only what its toolbar lacks, and
  [#2867](https://github.com/unwired-dev/product/issues/2867) will take the row out of the frames.
- **Swift Snooze menus:** iPad's opens over the Snooze button, 224pt wide with the system's row
  heights and secondary color, where the frames (98:49855, 98:50282) hang it below at 311pt; this
  is the More menu's decision ([#4655](https://github.com/unwired-dev/product/issues/4655)). The
  systems also set the symbols' size and column, the ink of the labels and of the Mac's symbols, and
  the menus' glass, corners and shadow. Both leave out a time that has passed or that repeats
  another row, and add Unsnooze for a snoozed Thread. iPad's Pin, Snooze and More share one toolbar
  item, because as three they are wider than the pane and the system would hide the last two.
- **Swift Snooze notice:** SwiftUI does not leave a last word alone on its line, so “the” moves
  down beside “server.” ([#851](https://github.com/unwired-dev/product/issues/851)). iPhone has no
  frame for the reader's notice, so it takes the layout of its Follow-Up Nudge (132:93803), above the
  message, with the clock and the Snooze text and buttons. The iPad frames draw that text at 1.15
  times the size.
- **Swift Snooze calendar:** Choose Date & Time… has no frame, so it is #2831's Send Reminder picker
  (R4: 2550:164056, 2550:166773, 2550:172015) with Snooze's wording and the system's calendar.
  AppKit's keeps its 139 × 148pt and marks the chosen day in the Mac's accent color. SwiftUI's sets
  its own day size and draws the chosen day black, or white in Dark, whatever the tint. It is also
  taller, so iPad's popover is 102pt higher than the frame, and the system draws the time in a
  capsule. The Mac's popover hangs from the toolbar without an arrow, as Message Zoom does. The
  systems place both popovers and draw their material, corners and shadow.
- **Swift Snooze sheet:** the system draws the iPhone sheet's grabber and dims the page behind it as
  Swift Calendar says, and scales the sheet to 386/402 of its size. The frame (95:5604) starts
  Choose Date & Time… 4pt after the other labels, because its symbol is wider. The app lines them up.
- **Swift Snoozed without mail:** no frame shows an empty Snoozed, so it uses the standard empty list.
- **Swift Snoozed without its list:** when the saved Snoozes cannot be read, an empty Snoozed says so
  in place of its empty text, with the same symbol and layout. No frame shows this.
- **Swift account pages:** the first mailbox is a sheet over an empty, inactive Inbox on
  iPad, which draws only the controls the Swift Inbox has: no Edit or List/Chat
  View Toggle, 44pt sidebar rows, and Hide Sidebar where the Inbox frames
  (70:10332, 70:10711) draw it. A Mail Profile without an Icon shows its first letter. The system draws
  the sheet's dim, rim and shadow: the shadow is broader and fainter than the frames' (75:15681,
  75:18875). It also draws iPhone's Back, which is centred at y84 for the frames' y88
  (60:2905, 61:14441), with a larger chevron and its own glass. On iPhone the system also places
  the IMAP forms' sheet, its bar and what the bar holds (3208:831, 3208:1090): the sheet starts at
  y62 for y58, Back, the title and Sign In are centred at y100 for y107, Sign In ends at x386 for
  x373, and the grabber is 60 × 4pt and fainter for 36 × 5pt in `text/secondary`. Add a Mailbox
  from Settings fills the window, where the frames draw the same sheet. The IMAP form adds an incoming Username row, and its iPad
  fields are 36pt high in 44pt rows, so that each is a 44pt target. In Dark the quiet buttons of
  the iPad mail server forms draw #282828 for the frames' #272727, because the system rounds the 6%
  white over the sheet up ([#4812](https://github.com/unwired-dev/product/issues/4812)). The footers of the
  page that waits for approval use `text/secondary`, which has more contrast than the
  frames' grey.
- **Swift Sync Status:** the capsule, its details and Gmail's pause
  ([#845](https://github.com/unwired-dev/product/issues/845)) keep these differences:
  - The spinner is the system's small one. Its spokes fade, where the frames (iPhone 545:167569,
    iPad 545:164929, Mac 545:66955) draw even `text/secondary` spokes. On the Mac it ignores
    `tint`, as in Mac Inbox retry above.
  - The Gmail pause frames (iPhone 1312:15250, iPad 1312:54198, Mac 1312:95223) use colors outside
    the tokens. As in the Expo and React Native clients, the clock takes `status/warning` for their
    #D97300 and #FF9E0A, the Light check `status/success` for #1A8C40, titles `text/primary` for
    black and white, and status lines `text/secondary` for #737378 and #9999A1. Their panels take
    the system glass on iPhone and iPad, and `surface/panel` in the Mac popover.
  - On the Mac the system places the popover and its arrow. The one beside the sidebar's warning
    is centered on it, so it can reach below the window, where the frames end it 32pt above the
    window's bottom.
  - The iPhone's inset sheet scales its content to 386/402 of its width, as in Swift Generate a
    Draft prompt below.
- **Swift Mailboxes:** iPhone's page and iPad's sidebar
  ([#845](https://github.com/unwired-dev/product/issues/845)) leave out what the Swift client
  does not have yet: Edit
  ([#2106](https://github.com/unwired-dev/product/issues/2106)), Saved Searches
  ([#847](https://github.com/unwired-dev/product/issues/847)), and the Profile menu's New Profile…
  and Manage Profiles…, because Settings › Profiles only lists them. SwiftUI's `Menu` keeps the
  system's anchor over the switcher, size, corner radius, text weight, leading checkmark and image,
  and secondary color, also for Needs sign-in; the frames
  ([iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=716-213696),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=716-93388)) hang it below the
  switcher with the monogram trailing. A Unified Mailbox does not yet name the
  connections it leaves out ([#4570](https://github.com/unwired-dev/product/issues/4570)). Drafts has no
  badge, because the Swift clients do not yet count the Drafts that need attention. The system's
  navigation bar places iPhone's Settings button 4pt and its Large Title 17pt higher than the frames
  and draws the gear at its own size, and once the list scrolls its inline title 4pt higher. The
  Profile Switcher and the lists below follow the title, so they start about 18pt higher. iPad's
  Hide Sidebar and its 44pt target follow the
  [44pt rows frames](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3659-202202) of
  2026-12-22, which center it at x248. Older iPad frames, such as
  [Outbox](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=98-58112), draw a 36.8pt
  button centered at x251.75. On
  iPhone and in the iPad panel, the scrolled bar ends in the hairline of the system's scroll edge
  effect, #DFDFDF in Light and about #282828 in Dark, where the frames draw a 4–5pt glass rim. The
  soft effect has no hairline, but shows the rows through the bar. At the largest text sizes the
  iPad panel's text stops at the system's third accessibility step, 36pt in 51pt rows where the
  frames draw 35pt in 50pt rows, and its counts at the second, 30pt for the frames' 27pt.
- **Swift iPhone and iPad Outbox** ([#4688](https://github.com/unwired-dev/product/issues/4688)):
  a failed or unknown message offers the Mac's Edit, Try Again and Delete, where the iPhone frames
  ([Outbox](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=134-91564)) draw Edit alone
  and Check Again with Edit. The reasons use the Mac's words, and a message shows only the address it
  is sent from, because a Draft stores no name. iPhone's title follows the Swift Inbox title entry
  above. iPad's text follows the iPad type entry above, so each
  action is 2–3pt narrower than in the [frame](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=98-58112)
  and Delete starts 5pt earlier. The reader has no message toolbar, which acts on
  received threads.
- **Swift invitation responses in the Outbox** ([#1279](https://github.com/unwired-dev/product/issues/1279);
  [Mac](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2286-27811),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2286-75786) and
  [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2286-40051)): the frames count
  "4 responses" and draw the View Toggle, Select and iPhone's More. The app keeps the Outbox's own
  header, "2 waiting · 2 need attention", because responses share the list with messages.
- **Swift Add to Calendar** ([#1280](https://github.com/unwired-dev/product/issues/1280)): on the
  Mac the system places the popover
  ([715:208546](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=715-208546)) and its
  arrow, centered above the button, so it can reach past the window's trailing edge, where the frame
  ends it with the button and draws no arrow. The system also draws its rim and shadow, which are
  fainter, and places the open menu with the chosen calendar over the pop-up, whose closed button
  keeps the system's padding and is 81pt wide for 55pt, with the system's fill. The system draws the
  open menus: on the Mac with a lighter glass in Light (`#F9F9F9` for `#E0E0E0`) and the chosen row
  highlighted, and on iPhone and iPad also with its own place, headings, widths, leading checkmark
  and a line between the accounts, rows 42pt (iPhone) and 38pt (iPad) apart for 40pt, iPad's names
  at 15pt for 17pt, and a lighter glass in Dark (`#313131` and `#454545` for `#1A1A1A`). iPad's
  popover has the system's glass, shadow and rim, under the frame's 60% black in Dark. iPhone's
  sheet has the system's height, scale, dimming and grabber, as the Swift Calendar sheets below.
  Where a second line would hold a single word, such as "affected." in C2 (716:250821), the system
  moves one more word to it.
- **Swift iPhone and iPad composer** ([#4608](https://github.com/unwired-dev/product/issues/4608)):
  - The system places iPhone's sheet 4pt lower than the frames (58:2328, 61:15364), and all it holds
    with it. Its grabber is about 60pt wide and light grey, where the frames draw 36pt in
    `text/secondary`.
  - The frames draw no way to discard a saved Draft or to expand the New Message card, which
    [the composer requirements](docs/product/messages-and-delivery.md#prototype-composer-presentation)
    and [ADR 0057](docs/adr/0057-present-composing-inside-the-mail-shell.md) keep. iPhone has a
    **Compose actions** menu beside Send, and the card has Expand and Discard Draft, as the dock
    draws them, before Writing tools in the format bar. The owner accepted this look on 25 December 2026.
  - Recipients and an iPad format bar that wrap have a 52pt line pitch, and so have To, Cc and Bcc when two of them
    have something to touch, so that their touch targets stay 8pt apart. No frame shows either.
  - Two spacings follow the frames instead of the 8pt dead zone. Undo, Redo and Close in iPhone's Format panel are 44pt
    with 4pt gaps (279:19785, 279:20158). iPad's Subject, To and Cc rows have a 41.4pt pitch (3137:797, 75:14829), so a
    recipient's 44pt touch target reaches 1.3pt into the rows beside it while no other row has a recipient.
  - The four marks in iPhone's Format panel, and the lists below them, are 176pt wide for four 44pt touch targets, 3pt
    more than in 279:19785 and 279:20158.
  - When a docked keyboard leaves an iPad composer under 460pt, the format bar and a reply's title, From and Send stop
    at the largest standard text size, not an accessibility size. The fields and the body keep growing.
  - An attachment stays 12pt above the floating buttons, as in 2758:3 and 2758:130. In 58:2328 and
    61:15364 the buttons cover its corner.
  - The buttons of the iPad format bar and dock header keep the frames' width and gaps (3137:797, 75:14829), which are
    smaller than the 44pt targets and 8pt dead zones of 2806:213516. The owner accepted these and the two
    spacings above on 25 December 2026.
  - Every recipient is a token, as in the reply frames (77:18554, 77:18945). The New Message frames
    (3137:797, 3137:1835) draw the only recipient as plain text.
  - A reply docks under the reader, as in 75:14829 and 75:18023. The other reply frames (77:18554,
    77:18945) draw it as a card. A new reply starts empty, where the frames show typed text, and
    **Show Quoted Text** holds the quoted message (accepted by the owner on 25 December 2026).
  - The files keep their place above the fields when iPhone's page scrolls. In 1720:21812 and
    1720:21908 the space between the text and the files is gone.
  - Add files is the system's menu, placed by the system. It has no Insert Image or Paste Image yet
    ([#4635](https://github.com/unwired-dev/product/issues/4635)), calls Photo Library **Attach
    Photo**, as the iPad bar does, and lists the templates in a submenu.
  - The iPad Link Editor is a system popover with the system's glass and corners, wider than the
    16pt of 100:55505 and 100:55988. A link in the text is underlined on iPad too. The card
    keeps its Command Input.
  - The Link Editor's hint also names phone links, on iPhone too (131:82643, 131:82727). There it
    fits one line, so Remove Link sits a line higher, and the system draws the sheet's contents
    about 4% smaller while the sheet is inset from the screen's edges.
  - The Subject field has no on-device suggestion yet
    ([#3934](https://github.com/unwired-dev/product/issues/3934)).
- **iPhone Settings Row symbols:** the frames resize each row's symbol instance
  into the same 22.5 × 16.3pt box, stretching it wider and shorter than its
  artwork (`at` 19 × 19.5pt, `bell` 18 × 19pt), so Reading's `text.book.closed`
  looks like an open book. The app keeps the symbols'
  natural proportions, as #2088 requires: at 15pt their ink matches the frames'
  16pt height, and runs up to about 5pt narrower
  ([#2783](https://github.com/unwired-dev/product/issues/2783)). Mailboxes'
  rows are Settings Rows too, such as a Saved Search's `magnifyingglass`
  ([#3907](https://github.com/unwired-dev/product/issues/3907)). There the frames also draw
  the `pin` about 3pt shorter than the app and the `archivebox` about 3pt taller
  ([#845](https://github.com/unwired-dev/product/issues/845)).
- **Mac quiet push buttons:** AppKit draws a quiet push button's bezel, such as
  Try Again and Close on a Writing tools card, with a slightly stronger tint than the frames'
  `fill/quiet` (#E8DCD8 for #EEE2DE on the Light on-device surface, #493430 for
  #46312D in Dark), as the
  [native component rule](docs/agents/native-components.md#native-behavior-and-design)
  keeps it ([#3278](https://github.com/unwired-dev/product/issues/3278)).
- **Mac menu shortcuts:** AppKit draws a menu item's key equivalent, such as
  Archive's E, in its own lower-contrast shortcut colour (about #B9B9B9 on Light's
  #F9F9F9 menu, #6A6A6A on Dark's #383838) where the Context — Row frames
  (132:83812, 132:84326) draw #4F4F54 and #B0B0B5. NSMenuItem offers no colour
  for it, and the
  [native component rule](docs/agents/native-components.md#native-behavior-and-design)
  keeps the system menu; the owner approved this on 2026-12-12 ([#3986](https://github.com/unwired-dev/product/issues/3986)).
- **Swift Mac Profile menu:** AppKit draws a menu item's subtitle in its own secondary
  color, where the Profile menu frames (425:53291, 425:54665) draw Needs sign-in in
  `status/warning`. NSMenuItem offers no subtitle color, so the words alone carry the warning.
  The New Profile and Manage Profiles symbols keep the menu's own text color instead of
  `text/secondary`, because AppKit does not recolor a tinted symbol on a highlighted row
  ([#4380](https://github.com/unwired-dev/product/issues/4380)). The reader's More menu
  (2550:235208, 2550:236050) keeps it for the same reason
  ([#4381](https://github.com/unwired-dev/product/issues/4381)).
- **Swift Mac From menu:** in Dark, the system menu's glass takes its color from what is
  behind it, about #383838 over the composer, where the From menu frame (1954:105800) draws
  #1A1A1A. `NSMenu` has no setting for its background: its other appearances draw the same
  glass, and over black it is still #202020. The owner approved this on 2026-12-20
  ([#4395](https://github.com/unwired-dev/product/issues/4395#issuecomment-7885184542)).
  The same glass in Light, about #FDFDFD over the white window for the frame's #F8F8F8
  (1954:105700), is kept under that approval.
  `NSMenu` also sets a minimum height for the heading's row, so the heading sits 3pt, the
  addresses 4pt and the lines under them 5pt lower than in the frames (89:17826, 89:35194),
  it draws the menu's edge
  and shadow, darker and longer than the frames do, and it highlights the row under the
  pointer. **Manage Sending Identities…** and its separator are left out until
  [#4430](https://github.com/unwired-dev/product/issues/4430) adds the Mac Settings page
  they open. The text colors, width, rows, check and place below From follow the frames.
- **Swift Mac Writing tools:** AppKit draws the menu (297:46536, 297:46752) and its
  **Translate To** submenu (518:63681, 518:63769). Its symbols are about 11pt instead of 14pt
  and take the menu's text color, its text starts 5pt further right, and its glass takes its
  color from what is behind it, as in the From menu above. AppKit also insets the separators
  4pt more on each side and the highlighted row 5pt, with its arrow 10pt further from the
  menu's edge. The submenu opens to the right
  when the screen has room, where the frames open it to the left. **Translate To** is dimmed while no
  text is selected. The rows, width and place below the button follow the frames. The
  Generate a Draft popover (297:46968, 297:47139) has the system's edge and shadow, shows
  **Generate** dimmed until the prompt has text and offers no prompt history
  ([#4439](https://github.com/unwired-dev/product/issues/4439)).
- **Swift Mac password form:** a refused IMAP mailbox's form
  ([#4824](https://github.com/unwired-dev/product/issues/4824)) is the Other IMAP Account sheet
  (92:21512, 92:38876) on the Settings window, as the owner approved on 2026-12-29. The address is
  fixed text, notes name the servers in place of their fields, and there is no Back. A refusal shows
  above the fields, because the system's password suggestions open below the focused one. The fields
  dim while the app connects. The system's secure field draws larger dots than the frames, and the
  system outlines the sheet in 1px over the glass edge. Email Accounts (33:5001, 34:6168) says
  **Enter the Password…** for an IMAP mailbox, where the frames show **Sign In…** for Microsoft 365.
  So do the Sync Status details. The capsule says **Sign In…** for every provider (2454:5267,
  2454:5368).
- **Swift Mac Settings pop-ups:** the system pop-up draws its value in the regular weight
  directly beside its up-down chevron, where the Settings frames (33:5246, 34:6366) draw
  it in Medium, 12pt before the disc. SwiftUI's pop-up ignores both settings, and the
  [native component rule](docs/agents/native-components.md#native-behavior-and-design)
  keeps its own size ([#4380](https://github.com/unwired-dev/product/issues/4380)).
- **Swift Mac composer:** the New Message window's controls keep the place the system gives
  them in its 52pt title bar. Against the frames (528:66294, 528:66454), the window buttons
  sit 2pt left and 3pt higher, the title 2pt left and 2pt higher, and the other controls
  2pt higher.
  The format bar draws its text mark and list symbols at one size in their natural
  proportions, so Bold is about 2pt shorter, and Italic about 2pt narrower and shorter,
  than the frames, which fit each symbol to a 16pt box.
  The frames draw the Link control at full strength with nothing selected; the app dims
  it while it is unavailable, as [Drafts](docs/drafts.md#composing) describes
  ([#4653](https://github.com/unwired-dev/product/issues/4653)).
  While its menu is open, the system dims the Text Style control, and the selected text
  behind the Link Editor has the system's inactive selection color. The Dark Link Editor
  frame still draws the Command Input expanded; the app follows its Light sibling and
  keeps it compact ([#4379](https://github.com/unwired-dev/product/issues/4379)).
- **Mac system menu items:** macOS adds its own items to the Window, View and Help
  menus, such as Fill, Move & Resize, Enter Full Screen and the Help search field,
  which the #4291 menu frames leave out. The
  [native component rule](docs/agents/native-components.md#native-behavior-and-design)
  keeps them ([#4291](https://github.com/unwired-dev/product/issues/4291)).
- **Inline Image display size:** the M1 frames (Mac 1243:3794, iPad 1243:1553,
  iPhone 1243:2) draw the image at **Medium · 640** 320pt wide on Mac and iPad
  and 240pt on iPhone, a scaled drawing; the Mac caption still reads
  640 × 427. The body draws a display size at its width in CSS pixels, at most
  the body's width, as the sent HTML gives it, so the editor shows what the
  recipient sees (owner decision, 2026-12-04,
  [#3469](https://github.com/unwired-dev/product/issues/3469)).
- **Slash Command Menu's Translate to… symbol:** the iPhone and iPad frames' icon
  slot cuts the sides off the `translate` symbol; the app draws the whole symbol at
  the slot's width. The owner accepted it on 2026-11-30
  ([#3217](https://github.com/unwired-dev/product/issues/3217)).
- **Swift composer preview text:** on iPhone, SwiftUI can move one word to
  the last line to avoid leaving a single word there. In the E2, L2 and
  accessibility samples for [#4377](https://github.com/unwired-dev/product/issues/4377),
  the last lines include “these languages”, “on Thursday” and “the rent”.
  The line count, line spacing and positions of the actions stay the same.
- **Swift composer menus:** the owner [approved the system menus](https://github.com/unwired-dev/product/issues/4377#issuecomment-7917168567)
  on iPhone and iPad on 2026-12-21. SwiftUI controls their position, width,
  row typography and scrolling above the keyboard.
  - The language chooser opens over its button at y189 on iPhone and y179 on
    iPad. The T1 frames put it below the button at y231 (3556:14233, 3556:14440)
    and y216 (3556:19467, 3556:19704), respectively.
  - Writing tools is about 250pt wide on iPhone (279:21233, 279:21622) and
    225pt on iPad (295:53030, 295:53643). Both frames draw it 280pt wide.
    SwiftUI leaves about 21pt between groups where the frames show an 11pt
    divider. Single-line rows measure 42pt on iPhone and 38pt on iPad
    against 44pt in the frames.
    **Break into Paragraphs** wraps, and on iPhone with the keyboard open,
    **Make More Neutral** scrolls into view.
- **Swift Generate a Draft prompt:** the iPhone sheet uses the 156pt detent
  from the [Light](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=279-22011)
  and [Dark](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=279-22357)
  frames. With the keyboard open, the system places its top at y369 on an
  iPhone 16 Pro, 9pt above the frame, and dims the composer behind it.
  The inset sheet scales content to 386/402 of its original width. Keep
  the system headline and subheadline styles so they follow Dynamic Type.
  At the default text size, the 17pt title appears at about 16.3pt and the
  15pt prompt and Generate label at about 14.4pt. The
  420 × 156pt iPad popover aligns with the Writing tools button, 3.5pt left of
  the frames (295:54256, 295:54824). Both show Generate disabled until the
  prompt has text, as [Draft assistance](docs/draft-assistance.md#behavior)
  requires. Neither offers prompt history.
- **Expo Writing tools card buttons:** on iPhone and iPad the card's actions, such as
  Edit Draft and Close, are SwiftUI buttons at the system's size, shape, fill and
  label type: about 50pt tall with a regular 17pt label, where the iPhone frames
  draw 44pt capsules with 15/20 semibold labels and the iPad frames 32.2pt
  buttons with 6.9pt corners; their tinted fill is darker in Light and lighter
  in Dark than the frames' 5% and 6% overlays. The card grows by the difference;
  its inset, padding and gaps follow the frames
  ([#3281](https://github.com/unwired-dev/product/issues/3281)).
- **Draft editor page caret:** the page's caret is WebKit's system caret, about
  23pt tall at 17pt, where the #2071 frames draw it 22pt on iPhone and 21pt on
  iPad. Its bottom follows the frames within 1.5pt, so its top sits up to 2.5pt
  higher and the gap above it from the line before is that much shorter
  ([#3540](https://github.com/unwired-dev/product/issues/3540)).
- **Swift Insert Variable on iPhone and iPad**
  The [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=1235-281)
  and [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=1235-980)
  template editors use a native popover anchored above the action row.
  In regular-width iPad windows the arrowless popover meets the top of
  Insert Variable with no gap. Compact iPad windows and iPhone keep the
  system arrow. The system shifts the popover inward at a window edge.
  The five supported variables use 56pt rows. When a regular-width iPad
  window cannot fit all four actions, Save Template moves to the next
  line to keep the 15pt button insets
  ([#4373](https://github.com/unwired-dev/product/issues/4373#issuecomment-7911672102)).
- **Swift template editor paragraphs on iPhone and iPad**
  The iPhone frames (134:101786, 134:109956, 1235:281 and 1235:482) put
  paragraph starts 32pt below the preceding line. The iPad frames (101:56934,
  101:57130, 1235:980 and 1235:1276) use 27–28pt. SwiftUI’s attributed
  `TextEditor` keeps the normal line spacing of 22pt on iPhone and 20pt on
  iPad. The [iOS 27 probe](docs/agents/native-components.md#what-the-system-draws)
  found that the editor ignores UIKit paragraph spacing
  ([#4373](https://github.com/unwired-dev/product/issues/4373)).
- **Mac template editor paragraphs:** the #1714 M1 frames (Light 1235:1643,
  Dark 1235:1911) draw the template body's 16pt lines with 8pt between
  paragraphs. The body is the native text view that Signatures and the composer
  use too, and it has no paragraph spacing, so paragraphs sit 16pt apart
  (owner decision, 2026-12-09,
  [#3739](https://github.com/unwired-dev/product/issues/3739)).
- **Mac Settings › Templates separators:** the same frames draw a separator
  above each template row and hide the last one. The app's shared Settings
  group draws separators between the template rows instead (owner decision,
  2026-12-09, [#3739](https://github.com/unwired-dev/product/issues/3739)).
- **Delete in the Signatures editor:** the iPad frames (101:56480, 101:56707) and the Mac
  frames (93:24861, 94:42289) fill the button with `fill/quiet` on the card's own
  `fill/quiet`, where `status/destructive` reaches 4.31:1 in Light and 4.16:1 in Dark. The
  app fills a destructive editor button with `surface/content`, as the fields in the same
  card, for 5.38:1 and 5.91:1 ([#4771](https://github.com/unwired-dev/product/issues/4771)).
- **Export Synced Data size:** the E1 frames (iPhone 3245:2439, iPad 3248:5763)
  repeat the 4.1 GB of Downloaded Mail. An export holds message text only, so the
  app shows the size of the saved message bodies without attachments. The
  Mailboxes page and the failure alerts have no frame. The owner approved all
  three on 2026-12-19
  ([#4376](https://github.com/unwired-dev/product/issues/4376)).
- **Responses in the Mac Outbox while selecting:** the approved Outbox selection
  frames (3480:4492 to 3480:15181) show only messages. An invitation response or
  unsubscribe request cannot be picked, so its row has no circle, but it moves
  right by the same 24pt as the messages around it
  ([#4436](https://github.com/unwired-dev/product/issues/4436)).

These frames show a decision the app has not built yet. The frame wins, and the
app follows under the issue named:

- **iPad reader type:** the frames draw Reading Body 17/25 and Reading Subject
  23/29; the app renders the Reading pane's 15/22 and 20/25 until #2654.
- **Message list header:** the iPhone frames' List/Chat toggle beside the title
  waits for #810, and the Mac frames' List/Chat View Toggle waits for #813.
  The iPhone frames' **…** menu items are defined in the approved
  [2026-12-01 iOS frame](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213517)
  and wait for an implementation issue.
- **Mac bulk selection:** the approved Bulk Selection and Bulk Undo frames
  count Threads, such as 3 Threads Selected; the Mac list shows message rows, so
  the app counts Messages until Thread rows ship in #846. The pane's Snooze…
  waits for a later part of #851, because Snooze takes one Thread at a time. The
  pane's hint leaves out “Every action can be undone”, since Pin and Unpin offer no Undo. Above the
  pane, the toolbar holds only Archive and Delete, the changes every selected
  message takes; the frame's Move, Reply and More groups act on one message.
  The two buttons sit at the toolbar's trailing edge, where the reader toolbar
  aligns its groups
  ([#3527](https://github.com/unwired-dev/product/issues/3527)).
- **Compact iPad composer:** the frames draw the sheet a compact iPad window
  opens (#2645), not a window changing width under an open composer. The app
  keeps the composer where it opened, as
  [ADR 0057](docs/adr/0057-present-composing-inside-the-mail-shell.md) records:
  a widened sheet stays the compact sheet, without Expand, and a narrowed card
  covers the window.
- **Send menu:** on the Mac it lists Send and Remind Me to Send… (#2123); on
  iPhone and iPad it lists Remind Me to Send… (#2136). Send and Archive, Send
  Now and Send Later wait for #1673, #1674 and #1262.
- **Reminder menu:** on the Mac, Choose Date and Time… opens #2831's R4 and R5
  popover (#2980) with AppKit's own calendar and time field: the calendar keeps
  its 139 × 148 pt, centred, where the frames draw a 248 × 184 pt grid, and the
  time field the width its region needs. The popover sits AppKit's 14 pt below
  its anchor, where the frames draw 6 pt, and above Send in the Inbox window's
  composer, whose Send sits at the window's bottom. iPhone and iPad offer it
  (#2979).
- **Swift Calendar:** the Swift apps read Google calendars only
  ([#1703](https://github.com/unwired-dev/product/issues/1703)), so what the frames
  (iPhone 3659:227562, 1167:26650, 3659:227468 and 4203:4948, iPad 3659:228141, 3661:34295,
  3661:33801 and 4203:18953, Mac 3659:229168, 1164:2734 and 3659:228974) draw beyond that is left out:
  - iPad offers Day, Week and Month, and the Mac Day and Week (#1745, #1746), because the Mac's
    Month has no approved frame of its own. iPad leaves out the time zone where the pane is
    too narrow for it.
  - In the month frames (4203:4948 and 4203:18953), the button for a new event waits for #1749.
    Until then the header's other buttons stand at its trailing end, and they move left for it.
    Today is marked with a ring once another day is selected. In an iPad month, a day too
    narrow for an event's title and time leaves out the time, and the list of a day near the
    right edge moves left, to stay 10pt inside the window.
  - The Calendar row's context menu leaves out Remove from Favorites, which waits for
    #2106. An account whose refresh failed “hasn’t loaded” for its missing days, where the frame
    says “is still loading” beside the failure. That line moves below events that would cover it.
  - The system places that context menu (1164:3087 and 1164:3707) at the pointer. It is as wide as
    its longest item, about 182pt for the frames' 220pt, with 24pt rows for 28pt and its text 5pt
    further left. Calendar Settings' symbol takes the menu's text color, as in the Profile menu, and
    the highlighted item looks slightly heavier. The menu's glass takes its color from what is behind
    it, about #FAFAFA and #48484A for the frames' #F8F8F8 and #1C1C1D, and its shadow is darker and
    longer, as in the From menu. SwiftUI's `contextMenu` offers no way to change these.
  - In a day, an event's popover opens above or below the event, which is as wide as the day,
    without an arrow on iPad. In a week it opens beside the event, with the system's arrow on the Mac.
    The Mac's has `surface/panel` at 75% over the system's glass, so that events show through it as in
    the frames and secondary text stays legible in Dark.
  - iPhone's heading for today says so, and a line below the list tells how old the events are.
    The system's navigation bar places Calendar's title 4pt higher than the frames and draws the
    Calendars symbol at its own size and color, about 24pt wide for 18pt and #0D0D0D and #F7F7F7
    for the frames' #3A3D44 and #C8CBD2, whatever foreground style it gets.
  - The information button beside a calendar is left out, because no frame shows what it opens.
  - Consent and Settings name reading alone, until the app adds events (#1749). Settings
    lists each Mail Profile's calendars with a switch, Disconnect and Connect Calendar.
    Its Display group waits for #1754.
  - Apple Calendar, Show Invitation and Join Meeting are not offered. Ask About Calendar
    waits for #1756.
  - Hours and dates follow the region, such as 2 PM. The day opens at 8:00, as on the Mac, or
    at an earlier event, where the iPad frames open at 9:00. An early event that arrives later
    moves only a day that the person has not scrolled. The hours scroll on to midnight, where
    the Mac frames end at 18:00. More than four all-day events scroll above the hours, and
    more than two on iPad, 44pt apart, so that each can be tapped.
  - A chosen calendar's checkmark is white only where that reaches 3:1 on Google's color.
    Otherwise it is black, inside the outline of an unselected box: the frames' white
    reaches 2.4:1 on their green, and less on the paler colors that Google offers. In Dark,
    an event's time takes `text/primary` where `text/secondary` misses 4.5:1 on its fill. The
    hour lines show through an event as in the frames, but not behind its text, and not on a day
    that is not fully read.
  - iPhone's week and list draw their text in `text/primary` and `text/secondary` and their lines in the
    separator token. The frames' #3D3D42 at 60% reaches only 3.3:1 on the group in Light, and
    their other text and Dark lines differ from the tokens by a few percent.
  - The system draws a sheet's grabber, about 60 × 4pt and fainter, 6pt below its top, for 36 × 5pt
    in `text/secondary` 10pt below, and dims the page behind to #CCCCCC and #101010 for #C7C7C7 and
    #121212. It scales iPhone's inset sheets, and what they hold, to 386/402 of their size.
  - The Mac's toolbar places its buttons 4pt higher and 9pt further right than the frames, on its
    own glass, which is #3B3B3B in Dark. The system draws the Mac popover's shadow,
    which is fainter, and its corners, about 20pt for the frames' 12pt.
    The Mac consent sheet has no Close, because Not Now and Escape cancel it.
  - After the last mailbox is removed, iPhone and iPad have no Settings to open, so Add a Mailbox
    adds a plain Calendar link with Privacy & Data. It opens the Settings page as Privacy & Data
    does, pushed on iPhone and over the step on iPad.
  - In the consent, SwiftUI moves one word to the last line, so that “mail access.” stays together
    where the frame leaves “access.” alone. The line count stays the same.
- **Mail Views:** the row of Mail View chips in the Inbox list waits for #2131;
  in the Swift clients it also waits for System Categorization (#4469). The
  approved frames select All Messages.
- **Reader More menu:** on iPad More lists Move to Spam after Mark as Unread
  (#2662), after the Print… and Export as PDF… group the P1 frame draws first (#3535,
  #3553), and the iPhone
  Reply sheet lists it; on Mac More lists it first,
  before Labels (#2814), after the Print… and Export as PDF… group the M1
  frame draws first (#3449, #3530); in Spam it reads Not Spam on all three platforms. The Mac frames
  also draw Share and Mute Thread, which the Mac does not offer there yet,
  Show Original Message, which only the Swift Mac client offers (#4437), and
  Mark as Unread, which is its toolbar's own button. Message
  Zoom… (#2806) ends the menu with its level
  as the system menu's subtitle, where the #2804 P1 frame draws it trailing; on
  iPhone, More beside the Reply sheet lists only Message Zoom…, since the Reply
  sheet offers the I1 frame's other actions. In the Swift client the
  iPhone Reply sheet and the iPad More menu also list the message's attachments,
  which the frames do not draw; those that share a name add their size and position
  as the subtitle (#4662). The zoom panel is the system
  popover. On iPhone it opens above the toolbar, centred on More, where the I2
  frame overlaps the toolbar's trailing end; the popover there also keeps a
  13 pt band at its bottom edge and sits its content about 6 pt higher
  (#3103). On iPad it sits 13 pt below More,
  where P2 draws 17 pt, keeps UIKit's 10 pt margin from the window's trailing
  edge, where P2 draws 16 pt, and at the default text size its Use … for All
  Messages title scales down to stay on one line in the system capsule's
  insets. Its dividers separate the three actions, as I2 draws them. On the
  Mac, a separator and Message Zoom… (#2808) follow, and Show Original Message
  ends the Swift client's menu. The zoom level is
  right-aligned at the end of the menu's widest title, where M1 draws it in the
  shortcut column: AppKit keeps its own trailing column after every title. Its
  panel is the system popover, centred below More's toolbar group and kept
  16 pt inside the window, and its Use … for All Messages button sizes to its
  title, where M2 draws it 212 pt wide.
- **iPad Thank and Reply:** the #1676 P2 and P3 frames draw the review card and
  the Recipients changed toast over an empty body, without the keyboard. In
  the app's composer the keyboard is up, so both keep their anchor above the
  Subject row and cover the editor content behind them, such as Show Quoted
  Text, until the card is answered or the toast goes. Their Liquid Glass and
  its shadow are the system's, a little darker below the card in Light than
  the frames draw ([#3999](https://github.com/unwired-dev/product/issues/3999)).
- **Unsubscribe banner:** the Mac, iPhone and iPad banners leave out
  `Unsubscribe & Archive All…`
  ([2026-12-01 iOS frame](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213518)).
  The compact iPhone offer in 37 omits the count even when known. In the
  other presentations the line under the list name reads "N messages in this Inbox in the last 30
  days." in place of the frames' "17 since August, opened 2.", as the owner
  decided on 1 December 2026 (#2978), and is left out when the count isn't
  known, as for IMAP
  Inboxes of more than 200 messages, or that still hold mail never cached
  since they had more (#3570).
- **Compact iPad window:** the reader's navigation bar holds Back and the
  Command input (#2133); the frame's Previous and Next wait for an issue that
  names them. The input there and on the composer's From row ends in the ⌘K key
  cap (#2670), the only iPad inputs whose frames draw it. The Command Input
  component's note to hide the key cap without a hardware keyboard is not
  followed: the app does not detect a keyboard, so the key cap follows the
  frames' placement. A downward swipe on the composer sheet's header closes the sheet, as
  the system sheet does, rather than opening the palette.
- **iPhone composer body:** the body fills the sheet and the fields are below
  the fold, which waits for #2119.
- **iPhone reader navigation bar:** Back and the Previous and Next capsule are
  system bar items, so UIKit places them 4pt higher than the Thread frames
  (Settings pages' titles and Back sit higher in the same way),
  draws their chevrons at the bar's symbol size, weight and tint (`#0F0F0F`
  Light, `#FFFFFF` Dark, where the frames draw label at 85%) and draws its own
  Liquid Glass, with a capsule about 100pt wide where the frames draw 88pt
  (#3926). The Swift client draws the Previous and Next capsule itself, 88 × 44pt with
  `text/primary` chevrons, as the frames do (#4888). Its two 44pt touch targets have an 8pt dead
  zone between them, so Previous's target starts 8pt before the capsule.
- **Slash Command Menu:** iPad and iPhone show its Basic Blocks (#2656) and
  the Insert group's Attach File… and Insert Image… (#2668), then the writing
  tools that apply, with the format bar's symbols (#2687), among them Translate
  to… on the whole body (#3217). The Mac shows the same sections (#2789, #2791,
  #2999). Insert Template… waits for #2117 and Show Formatting Toolbar for #2118. The touch menus draw Heading 1 to 3 with the
  format bar's H1–H3 glyphs and Quote with the `text.quote` symbol. The Mac
  menu's rows draw AppKit text, which covers more ink than the Figma export at
  1×, and its Light glass edge is lighter than the frame's; the owner accepted
  both as native rendering (#2789).
- **Trusted Devices:** the rows show the device symbol, Current Device and
  last activity (#2607 on iPhone and iPad, #2800 on the Mac), with the exact
  time where the frames draw "3 days ago". Each row ends with a chevron that opens
  the device's detail with its Remove (#2805 on the Mac, #2802 on iPhone and iPad);
  the iPhone and iPad removal alert has no device symbol, which the system alert
  does not draw.
- **Recovery Key:** the Mac has Copy and Print… (#2807) and leaves out Save to
  Passwords…: macOS offers no public way to save a secret that is not a website
  login. iPhone and iPad have Copy and Save to Files (#2616).
- **Copy:** one name per action, Spam and Thread wait for #2083.
- **Reader loading:** the reader's states for a message that is loading, failed
  or unavailable wait for #2091.
- **Blocked Send:** the reason beside Send, and the Attachment Chip's Importing
  and Failed states, wait for #2092.
- **Thread view toolbar:** the Thread Long frames draw the reader toolbar over
  the Thread; the Thread view offers its actions once #846 tells message actions
  from Thread actions.
- **Mac Thread recipients:** the Mac Thread Long frames draw a `To:` line under
  each sender. Because mail-core keeps recipients only for Sent mail, the Mac
  reader draws the mailbox line there on the opened message, with the Thread's
  message count ("In … · 6 messages"), and no second line on the others (#3322).
  The Swift Mac draws the frames' `To:` line, from the headers of each message's
  body (#4465).
- **Mac sidebar selected hover (Light):** the approved
  [2026-12-01 Mac hover frame](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2806-213514)
  draws a 16% Light wash on a hovered selected sidebar item, while the exported
  `hover/selection-subtle` variable uses 18% (`rgba(58, 61, 68, 0.18)`) so Light
  steps +6% above `accent/selection-subtle` like Dark.
- **Trusted Devices `Current Device` label:** Mac Trusted Devices currently
  renders `Current Device` in `labelSecondary` until it adopts `text/secondary`
  per the approved
  [2026-11-30 Mac Settings frame](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=2764-3598).
- **German strings:** no check lays the screens out at German lengths until
  #2096.
