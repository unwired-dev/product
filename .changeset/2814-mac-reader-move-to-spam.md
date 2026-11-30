---
'@private-email/macos': patch
'@private-email/mail-core': patch
'@private-email/localization': patch
---

The Mac reader's More menu lists **Move to Spam** first, for every connection that can move mail to
Spam, and **Not Spam** in Spam, which moves the message back to the Inbox. The toolbar no longer shows
a Spam button, nor **Move to Inbox** in Spam; Trash keeps it. On the Mac a move's outcome shows in the
toast above the search bar instead of the list, and **Undo** also reverses Not Spam. The toast keeps the
frames' 26pt before its action, and its accessibility frame is where it is drawn (#2814).
