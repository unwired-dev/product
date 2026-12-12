# Mail design decisions · 12 December 2026

These are design targets, not release notes. The numbers identify review
examples. Links open the relevant Figma sections; [#4039](https://github.com/unwired-dev/product/issues/4039)
indexes individual Light and Dark frames and the implementation issues. These
decisions do not change launch scope, permission checks or retention policy.
The approved buttons in 35 and 37 use **Graphite** (option B): `accent/on-fill`
on `accent/fill` in Light and Dark. On-device markers and surfaces keep their
cinnabar treatment.

## Inbox and reader

- **35 · [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3117-28973),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3117-90445),
  [Mac](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3117-142485).**
  Use the [Message Row](../../DESIGN.md#components) with one trailing Copy Code
  or Track button. No second button, banner or extra line for the action.
- **37 · [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3117-35116).**
  Use the compact reader notices in [DESIGN.md](../../DESIGN.md#components).
  Keep the [Unsubscribe confirmation](../unsubscribe.md#the-iphone-and-ipad-reader).
  The three examples are independent; only the applicable offer appears.
- **04 · [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3108-57463).**
  In Ask, show the full sender address and explain that loading reveals the IP
  address and open time. Wrap rather than truncate to fit the 101pt example.
  Offer Always for This Sender or honor a saved exception only when the provider
  reports the message as authenticated. Otherwise ask again and offer Load Once
  ([#1995](https://github.com/unwired-dev/product/issues/1995)).
- **07, 26 · [Mac](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3110-112461),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3110-61623).**
  Keep the source day and time without inferring a calendar date. Separate
  closing the summary from dismissing its suggested follow-up.
- **17, 18 · [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3107-82607).**
  Automatic Private Cloud Thread summaries ([#1711](https://github.com/unwired-dev/product/issues/1711))
  are off by default and require separate opt-in. Implementation awaits owner
  approval after the first Private Cloud release. Until then, background
  summaries stay on device.
  Prefix only generated previews with Summary. Preserve partial and stale
  warnings. Explain that turning off automatic summaries cancels pending work
  and deletes saved automatic summaries for selected mailboxes, not on-demand ones.
- **23, 27 · [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3108-26529).**
  Identify the connection without repeating the Profile. Shorten the Mailboxes
  fade above Compose so the last free row remains legible (start at y=800 in
  the 874pt example).
- **28 · [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3108-26530).**
  Keep All Messages first. Report connection changes in the bottom status
  capsule without reordering categories.
- **08a, 08b, 29 · [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3108-26527).**
  Lead [Catch Up](../catch-up.md#behavior) replies with the audience. Combine
  the day and unread markers only when their boundaries coincide.

## Search, organizing and composing

- **01, 12, 25 · [Mac](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3107-95085).**
  Highlight the result open in the reader. Lead partial-results warnings with
  the unchecked count. Give matches their own contrasting ink, including in
  previews and selected rows: dark on amber in Dark, white on deep amber in Light.
- **09 · [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3109-44499).**
  Match sidebar selection to the displayed mailbox before offering Block Domain.
- **19 · [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3110-132097).**
  For an uncached attachment offline, disable Download and Open, explain how to
  reconnect and keep Open Message available. Do not imply a queued download.
- **13 · [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3112-36839),
  [compact iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3112-68948).**
  Leave 12pt between the Attachment Chip and floating controls. Keep Remove clear.
- **24 · [Mac](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3111-48374).**
  Clamp the Slash Command Menu to the editor and scroll commands inside it.
  Leave the subject and recipients unobstructed.
- **30 · [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3107-20817),
  [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3107-82608).**
  When Writing tools need clarification, offer Edit Draft and Close instead
  of resubmitting unchanged text. See [Draft assistance](../draft-assistance.md#behavior).
- **03, 15, 21 · [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3110-7162).**
  Derive the last meeting from the recurrence rule and count (third Tuesday
  every two months from 17 November 2026, tenth meeting 16 May 2028). Give
  each local/recipient time pair a 44pt row. Explain that only selected times
  enter the Draft and show only the action for the current access state.

## Accounts, privacy and automation

- **14, 20, 32 · [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3109-2687),
  [Mac refusal](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3109-54790).**
  After refusal, keep the code editable, promote Scan Code and disable Approve
  Device until the input changes. Use `text/disabled` on `fill/disabled` without
  dimming again. On iPhone put approval under the device, clear of recovery steps.
- **02 · [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3107-20815).**
  Confirm local erasure separately from pending devices. Name the offline device
  and explain when it will erase its copy.
- **11 · [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3108-26528).**
  Before removal, lead with uncertain sends. Distinguish discarded Outbox mail,
  lost local changes and sends that will continue. Offer Review Work first.
- **31 · [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3107-20818).**
  Name the Profile and device in Private Cloud consent. Separate what may leave
  the device from what persists and which other Profiles and devices are unaffected.
- **05 · [Mac](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3108-65724).**
  Leave Move to Trash off by default. Allow Organizing must not silently grant
  Trash. Keep the recoverability limit visible.
- **06, 10, 36 · [Mac](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3106-39608),
  [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3107-20816).**
  State the daily limit and recipients before Allow Automatic Replies. Keep
  final checks visible. Turn Off Automatic Replies stops future replies; Undo
  Send affects one message. Prefer the Mac inline notice (36, 57pt) with usage
  and expiry beside the action. Stack as in 10 when space is tight.
- **16 · [iPad](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3112-79336).**
  Show the same last-edit time in the list and reader. Distinguish who created
  the Draft from who edited it.
- **22 · [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3112-71707).**
  Keep the originating Shortcut visible separately from a Draft error.
- **33 · [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3110-118428).**
  Let the full Export Synced Data row scroll clear of the home indicator.
- **34 · [iPhone](https://www.figma.com/design/d1mHEaUNmnF7YUw6QwIs0T?node-id=3112-89679).**
  Show light system indicators over the dark wallpaper in both examples. This
  corrects the lock-screen reference; the system draws the actual indicators.
