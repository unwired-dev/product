# Composer journey

One end-to-end pass that proves the composer works. Run it on **iPhone, iPad and
Mac** for each client family in scope: Expo on iPhone and iPad with React Native
macOS, and Swift on iPhone, iPad and Mac. Run it for each composer the client
ships, including the [Draft editor page](../../../docs/draft-editor-evaluation.md)
in the `registration-draft-editor` scenario. Expected behavior is in
[Drafts](../../../docs/drafts.md); when a step's result differs from it or from the
approved frame, it is a candidate finding.

## Run the automated journeys first

Run every composer, Draft editor, Send and recovery journey that the
[journey catalog](../../../docs/native-journeys.md) lists for the client and
device class, one at a time. A failing journey is a candidate finding; keep its
result bundle. Then drive each step below by hand, including the ones a journey
covered, since journeys assert only what they name.

## Steps

Do every step in Light and Dark. On iPad, do steps 1–8 in a regular window and
again in a compact one (Slide Over or a narrow Split View).

1. **Open.** Start a New Message from the Inbox, a Reply, Reply All and Forward
   from the reader, and reopen a saved Draft from Drafts. Check the presentation
   the device calls for (iPhone sheet, iPad card or docked reply, Mac overlay),
   where keyboard focus lands, and that the opening animates without a jump.
2. **Address.** Add recipients to To, Cc and Bcc by typing, by a suggestion and
   by paste. Remove one with Delete and with its menu. Enter an invalid address.
   Change **From** to an alias and back. Send stays blocked while the Draft
   cannot send, and says why.
3. **Write.** Type a subject and a long body, then edit in its middle. Apply every
   formatting command the toolbar, format bar, menus and shortcuts offer, add and
   edit a link, and use the Slash Command Menu where it exists. Paste rich and
   plain text. Undo and Redo through all of it. With the software keyboard up,
   the caret line stays visible while typing and scrolling.
4. **Insert.** Add a file and a photo, drop a file on the Mac, convert an Inline
   Image with **Attach Instead** and **Show Inline**, and remove an Attachment.
   Insert a signature and a template where the client offers them.
5. **Gestures.** Long-press, secondary-click (iPad pointer) or right-click and
   Control-click (Mac) Send, recipient tokens, Attachment rows and selected text.
   Each menu the docs or frames define shows their items in their order, and
   each item does what the matching button or command does. Swipe the composer sheet down on
   iPhone, and cancel the swipe halfway: the Draft stays open and unchanged.
6. **Resize.** On iPhone and iPad rotate with the keyboard up. On iPad Expand and
   Collapse, and resize the window between compact and regular. On the Mac use
   **Open in Window** (Expand), then close that window with Save Draft, Discard
   Draft and Cancel. Text, selection and Undo history survive wherever
   [Drafts](../../../docs/drafts.md#composing) says they do.
7. **Save.** Close with Save, then reopen: every field, format and Attachment
   returns. Force-quit with unsaved text and relaunch: the recovery offer appears,
   and Restore and Discard each do what they say. Discard a Draft and confirm it
   leaves Drafts. Saving is debounced, never one write per keystroke.
8. **Send.** Send with the button and with Command-Return. Undo Send within its
   window and confirm the Draft returns intact. Send again and confirm the
   composer closes, the Draft leaves Drafts and the Outbox shows the message at
   once. From Send's menu, use **Send Now** (no Undo) and **Remind Me to Send…**,
   then remove the reminder. Where the build has no mock delivery, record Send as
   not checked with that reason.
9. **Keyboard and accessibility.** With a hardware keyboard, Tab through every
   field and control and use each documented shortcut. With VoiceOver, every
   control has a name and the composer's actions are reachable.

## Record

Add a composer matrix to the report: one row per step, one column per client and
device class, each cell passed, failed with its finding, not checked with a
reason, or not ported. A row that cannot run on the Mac because desktop
interaction is not authorized is not checked, never passed.
