---
status: accepted
---

# Present composing inside the mail shell

## iPad placement amendment, 2026-11-13

The owner decided on 13 November 2026 that the approved iPad frames win over the
regular-width placement below. On regular-width iPad a new message opens as a
card centred on the window, at most 874 points wide, 40 points below the status
bar and 32 points above the bottom edge, over a dimmed window that stays usable.
A reply or forward docks across the reading column's lower two thirds, edge to
edge. This supersedes, for iPad, the statements below that the composer starts
in a bottom-anchored overlay contained by the detail column, and that the
collapsed overlay spans the detail column with 12-point outer insets at 70
percent of its available height.

Composing stays nonmodal: the sidebar and Thread list remain interactive, Expand
still takes the composer over the whole window, and the Mac's bottom overlay at
70 percent is unchanged. [The Draft guide](../drafts.md#composing) already
describes this placement, which the iPad app has.

Following that decision, #3540 moved the card to 30 points below the status bar
and 36 points above the bottom edge or docked keyboard, where the approved #2071
frames draw it.

## Compact sheet amendment, 2026-11-13

The owner decided on 13 November 2026 that the approved frames win over this
record: on compact layouts the composer is presented as a sheet over the screen
it was started from, as the iPhone Compose frames draw it, and is no longer
pushed into the navigation stack. For compact layouts this supersedes four
statements below: that composing is navigation-owned editor state rather than
modal presentation, that the mail shell pushes the composer into its existing
navigation stack as an editor destination, that the client does not use a sheet
for these composer states, and that compact iPhone omits the expansion control
because the pushed editor already fills its navigation destination. The control
is still omitted on compact iPhone, where the sheet has no second state.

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

[ADR 0077](0077-remove-friction-that-privacy-does-not-require.md) supersedes the Mac saving amendment's acceptance below that edits are lost if
the app ends before they are stored, and the same consequence of the iPhone and
iPad amendment. An open composer journals its unsaved
edits to an encrypted device-local recovery record and offers them after an
unexpected end ([#1989](https://github.com/unwired-dev/product/issues/1989)). The
explicit Save and Close contract below is unchanged.

## Mac save decision amendment, 2026-10-30

The owner-approved [#991 design](https://github.com/unwired-dev/product/issues/991)
and [#1609 slice](https://github.com/unwired-dev/product/issues/1609) supersede the
Mac autosave and automatic parking clauses below. The regular Mac composer keeps
authored edits local until Save on Close or Send stores them. Close asks before
abandoning changed content; Don’t Save deletes the Draft. Expand retains its
explicit save before handing the Draft to a new window. The
[Draft guide](../drafts.md#saving) owns the complete close and navigation contract.

This accepts loss of edits if the app ends before they are stored, matching the
Mac evaluation composer's save model. Encrypted
storage, account and Profile ownership, conflict preservation and durable Outbox
admission remain unchanged. This amendment chooses no provider Draft transport
or replacement body editor and does not qualify native sheet behavior.

## iPhone and iPad saving amendment, 2026-10-31

The owner-approved [#1612](https://github.com/unwired-dev/product/issues/1612)
replaces continuous autosave and save-on-Close in the regular iPhone and iPad
composer with explicit **Save Draft** or **Send**. Close removes an empty Draft
and closes an unchanged stored one; otherwise it offers **Delete Draft** and
**Save Draft**. Guarded navigation waits for that choice, and dismissal keeps
editing. Failed saving or invalid recipient entry keeps the composer open.
This supersedes the mobile autosave clauses below and in
[ADR 0025](0025-use-semantic-rich-text-drafts-with-encrypted-assets.md).
The [Draft guide](../drafts.md#saving) owns the observable contract. The Mac
amendment above covers Mac saving; composer placement, ownership, encryption, conflict preservation and delivery remain unchanged.

## Mac composer window amendment, 2026-10-24

The owner-approved [#1058 design](https://github.com/unwired-dev/product/issues/1058)
and [#1266 slice](https://github.com/unwired-dev/product/issues/1266) supersede the
Mac expansion and collapse clauses below. The Mac composer starts in the same
nonmodal overlay. Expand saves the Draft, opens it in its own native New Message
window and closes the overlay, with no return or Collapse action. Failed saving
keeps the overlay open. The new window starts a new editor and Undo history,
retains Close/Save guards, and is not restored by AppKit. The Inbox remains usable
and several New Message windows may be open. AppKit owns window identity,
resizing, lifetime and command routing. The iPad and compact iPhone contracts
below are unchanged. [The Draft guide](../drafts.md#composing) owns the observable
contract. Draft storage, Product Account and Profile ownership, encryption and
delivery boundaries remain unchanged.

Composing is navigation-owned editor state rather than modal presentation. On iPad, Mac, and other regular-width layouts, a new message, reply, forward, or product-authored Draft starts in a bottom-anchored nonmodal overlay contained by the detail column, leaving the sidebar and thread list visible and interactive. Expanding the same composition session takes over the entire app surface rather than only the detail column; collapsing restores the detail-column overlay without recreating the editor or Draft. On compact iPhone layouts, the mail shell pushes the composer into its existing navigation stack as an editor destination. Adaptive layout changes preserve the same composition identity, Semantic Message Document, selection, focus, undo history, and autosave state. The client does not use a sheet or full-screen cover for these composer states, and selecting a product-authored Draft enters editing directly with no read-only Draft screen.

While the regular-width composer is collapsed, the sidebar and Thread list remain interactive and the covered detail column does not. Selecting another Thread updates the reader behind the composer without dismissing or resetting its Draft. Closing reveals the latest selected Thread; expanding temporarily makes the composer the app-wide interaction surface.

The collapsed overlay spans the detail column with 12-point outer insets and uses 70 percent of its available height, clamped from 420 through 720 points. The composer has only this overlay state and its full-app expanded state, with no freeform drag resizing. Its direct control toggles those states and remains visible in both; compact iPhone omits it because the pushed editor already fills its navigation destination.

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

Each mail window owns one active composer. The `x` closes the editor only after its latest autosave succeeds and never discards the Draft; Discard remains an explicit destructive overflow action. Starting another message or selecting another product-authored Draft autosaves and parks the current Draft, then switches the same editor to the requested Draft. A save failure blocks closing or switching and remains visible inline.
