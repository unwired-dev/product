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

Do every step in Light and Dark. On iPad, do every step from a regular window,
then repeat steps 1–3 and 5–8 from a compact one (Slide Over or a narrow Split
View). A composer keeps the presentation it opened with until it closes, so
judge each step by the width the composer opened at. Where a build cannot do
what a step needs, record that part as not checked with the reason and test the
rest: the Swift iPhone and iPad testing builds keep Drafts in memory and refuse file imports, so
recovery after relaunch and new files are not checked there, while saving within
the session and the seeded PDF are.

1. **Open.** Start a New Message from the Inbox, a Reply, Reply All and Forward
   from the reader, and reopen a saved Draft from Drafts. Check the presentation
   for the opening width (iPhone and compact iPad sheet, regular iPad card or
   docked reply, Mac overlay), where keyboard focus lands, and that the opening
   animates without a jump.
2. **Respond.** Check each response's defaults in
   [Replies and forwards](../../../docs/drafts.md#replies-and-forwards): From,
   recipients, the `Re:` or `Fwd:` subject and the quoted text or forwarded header.
   They survive editing, saving and reopening. When a synthetic message lacks a
   header the defaults need, record that, not a finding.
3. **Address.** Add recipients to To, Cc and Bcc by typing, by a suggestion and
   by paste, and remove one the way the platform documents. Enter an invalid
   address. Change **From** to another available sender and back, and to a
   verified alias where the build seeds one. Send stays blocked while the
   Draft cannot send, and says why.
4. **Write.** Type a subject and a long body, then edit in its middle. Apply every
   formatting command the toolbar, format bar, menus and shortcuts offer, add and
   edit a link, and use the Slash Command Menu where it exists. Paste rich and
   plain text. Undo and Redo through all of it. With the software keyboard up,
   the caret line stays visible while typing and scrolling. Add a file and a
   photo, drop a file on the Mac, resize and remove an Inline Image, remove an
   Attachment, and Undo each. Insert a signature and a template where the client
   offers them.
5. **Menus and swipes.** Long-press, secondary-click (iPad pointer) or right-click
   and Control-click (Mac) every composer element with a documented menu: Send,
   Recent suggestions, Mac recipient tokens (**Remove … Recipients…** with its
   Cancel and Undo), and Attachment and Inline Image rows (**Attach Instead** and
   **Show Inline** only in the Draft editor page). Each menu shows the documented
   items in order, and each item does what the matching button or command does.
   Swipe the sheet down, and cancel the swipe halfway: the Draft stays open and
   unchanged.
6. **Resize.** On iPhone and iPad rotate with the keyboard up. From a regular iPad
   window Expand and Collapse, then resize the window between compact and regular.
   On the Mac use **Open in Window** (Expand), then close that window with Save
   Draft, Discard Draft and Cancel. Text, selection and Undo history survive
   wherever [Drafts](../../../docs/drafts.md#composing) says they do.
7. **Save and recover.** Typing leaves the stored Draft unchanged until **Save**
   or **Save Draft**; then every field, format and Attachment reopens. Type
   unsaved text, wait more than two seconds for the recovery journal, force-quit
   and relaunch: the recovery offer appears, and Restore and Discard each do what
   they say. Discard a Draft and confirm it leaves Drafts.
8. **Send.** Send with the button and with Command-Return. Undo Send within its
   window and confirm the Draft returns intact. Send again and confirm the
   composer closes, the Draft leaves Drafts and the Outbox shows the message at
   once. From Send's menu, use **Send Now** (no Undo) and **Remind Me to Send…**,
   then remove the reminder. Where the build has no mock delivery, record Send as
   not checked with that reason.
9. **Keyboard and accessibility.** With a hardware keyboard, check the documented
   focus moves between fields and the context-dependent keys, such as Tab
   indenting a list or accepting a suggestion, and each documented shortcut. With
   VoiceOver, every control has a name and the composer's actions are reachable.

## Record

Add a composer matrix to the report: one row per step, one column per client,
composer, device class, appearance and, on iPad, opening width. Each cell is
passed, a candidate finding for confirmation, not checked with a reason, or not
ported. A row that cannot run on the Mac because desktop interaction is not
authorized is not checked, never passed.
