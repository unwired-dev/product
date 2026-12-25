---
status: accepted
---

# Present composing inside the mail shell

## Swift iPhone and iPad control placement amendment, 2026-12-25

On regular-width iPad the Swift composer keeps attachments, Subject, To, Cc and Bcc
at the bottom of the composer while the body scrolls above them, as the approved
frames show (owner decision of 25 December 2026,
[#4608](https://github.com/unwired-dev/product/issues/4608)). When they need more height
than there is, as above a docked keyboard, they scroll in an area of their own. This
supersedes, there only, the single outer content scroll view of the platform control
placement amendment below. Compact layouts keep that scroll view.

The approved frames also place these regular-width controls differently from that
amendment. The card and the expanded composer have Close, the title, From and Send in the
header, with From in a row beneath it only at the accessibility text sizes, and Expand or
Collapse and Discard in the format bar. A docked reply has From and Send in a fixed row
below its fields, Expand and Discard in its header, and no Close button.

The compact header centers its title, as the approved iPhone frames do.

## iPad placement amendment, 2026-11-13

Follow the approved iPad frames rather than the Mac overlay geometry. On
regular-width iPad a new message opens in a card centred on the window, at most
874 points wide. [#3540](https://github.com/unwired-dev/product/issues/3540)
aligned it to the approved #2071 frames: 30 points below the status bar and
36 points above the bottom edge or docked keyboard. A reply or forward docks
edge to edge across the reading column's lower two thirds. The dimmed window,
sidebar and Thread list stay usable. Expand covers the whole window.

## Compact sheet amendment, 2026-11-13

The system sheet over the originating screen replaces the navigation-stack
editor on compact layouts. Compact iPhone has no second state or Expand control.

The sheet is the system's, with its own size, motion and gestures. Dismissing it
is Close and passes the same guard: changed content is kept until the person
chooses **Save Draft** or **Delete Draft**. Composing stays owned by the mail
window, one active composer per window, and adaptive layout changes still
preserve the composition identity, Semantic Message Document, selection, focus
and Undo history. The regular-width overlay on iPad, the Mac contracts, Draft
storage, ownership, encryption and delivery are unchanged.
[#2113](https://github.com/unwired-dev/product/issues/2113) builds it, and
[the Draft guide](../drafts.md#composing) owns the observable contract once it
ships.

Clarified on 22 November 2026
([#2645](https://github.com/unwired-dev/product/issues/2645)): a composer keeps
the presentation it opened in until it closes. A sheet opened in a compact iPad
window stays a compact sheet when the window widens, and an overlay opened at
regular width covers the window when it narrows. Moving an open composer
between the sheet and the window would remount its editor and lose its
selection and Undo history.

## Crash recovery amendment, 2026-11-11

[ADR 0077](0077-remove-friction-that-privacy-does-not-require.md) supersedes the Mac saving amendment's original acceptance that edits are lost if
the app ends before they are stored, and the same consequence of the iPhone and
iPad amendment. An open composer journals its unsaved
edits to an encrypted device-local recovery record and offers them after an
unexpected end ([#1989](https://github.com/unwired-dev/product/issues/1989)). The
explicit Save and Close contract below is unchanged.

## Mac save decision amendment, 2026-10-30

The owner-approved [#991 design](https://github.com/unwired-dev/product/issues/991)
and [#1609 slice](https://github.com/unwired-dev/product/issues/1609) supersede the
original Mac autosave and automatic parking rules. The regular Mac composer keeps
authored edits local until Save on Close or Send stores them. Close asks before
abandoning changed content; Don’t Save deletes the Draft. Expand retains its
explicit save before handing the Draft to a new window. The
[Draft guide](../drafts.md#saving) owns the complete close and navigation contract.

Encrypted storage, account and Profile ownership, conflict preservation and
durable Outbox admission remain unchanged. This amendment chooses no provider
Draft transport or replacement body editor and does not qualify native sheets.

## iPhone and iPad saving amendment, 2026-10-31

The owner-approved [#1612](https://github.com/unwired-dev/product/issues/1612)
replaces continuous autosave and save-on-Close in the regular iPhone and iPad
composer with explicit **Save Draft** or **Send**. Close removes an empty Draft
and closes an unchanged stored one; otherwise it offers **Delete Draft** and
**Save Draft**. Guarded navigation waits for that choice, and dismissal keeps
editing. Failed saving or invalid recipient entry keeps the composer open.
This supersedes the mobile autosave rules, including those in
[ADR 0025](drafts.md#adr-0025-use-semantic-rich-text-drafts-with-encrypted-assets).
The [Draft guide](../drafts.md#saving) owns the observable contract. The Mac
amendment above covers Mac saving; composer placement, ownership, encryption, conflict preservation and delivery remain unchanged.

## Mac composer window amendment, 2026-10-24

The owner-approved [#1058 design](https://github.com/unwired-dev/product/issues/1058)
and [#1266 slice](https://github.com/unwired-dev/product/issues/1266) supersede the
previous Mac expansion and collapse rules. The Mac composer starts in the same
nonmodal overlay. Expand saves the Draft, opens it in its own native New Message
window and closes the overlay, with no return or Collapse action. Failed saving
keeps the overlay open. The new window starts a new editor and Undo history,
retains Close/Save guards, and is not restored by AppKit. The Inbox remains usable
and several New Message windows may be open. AppKit owns window identity,
resizing, lifetime and command routing. The iPad and compact iPhone contracts
are unchanged. [The Draft guide](../drafts.md#composing) owns the observable
contract. Draft storage, Product Account and Profile ownership, encryption and
delivery boundaries remain unchanged.

### Shared behavior

Selecting a product-authored Draft enters editing directly. A regular-width Mac
composer starts over the detail column with 12-point outer insets and 70 percent
of its available height, clamped to 420–720 points. It has no freeform resize.
While docked, the covered detail column is inert. Selecting another Thread
updates the reader behind the composer without resetting it. Closing reveals
the latest selection.

Expansion is transient to the open editor and never changes how a later Draft opens. Compose preference schema version 2 ignores and omits the legacy synchronized partial-height or full-screen opening field. Version 1 clients reject that newer payload, so they cannot recreate the retired preference.

## Platform control placement amendment, 2026-10-14

The #903 review decision panel preserves the platform control placement in
[the Draft guide](../drafts.md#composing) and the Compose design frames. This
supersedes the earlier requirement that only the header remain fixed and every
other control scroll. The compact header remains fixed, with a visible `x`
Close control labeled "Close Composer," a left-aligned Draft title, overflow and the regular-width
expansion control. On iPhone and iPad, Send stays at the trailing header edge
and From in a fixed row beneath it. On Mac, From and Send share the fixed bottom
row. Formatting controls remain fixed beneath the header on Mac and iPad and
above the keyboard on compact iPhone.

Recipients, subject, the authored body, attachments, quoted text, assistance
panels, save status, errors and confirmations share one outer content scroll
view. Variable-height feedback must scroll away rather than consume the editor
viewport. The rich body editor grows with its content and never owns a competing
internal vertical scroll.

Closing or switching composers must pass the applicable Save or Close guard.
Keep a failed save visible inline and leave the editor open.
