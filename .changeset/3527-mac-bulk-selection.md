---
'@private-email/macos': patch
'@private-email/mail-core': patch
'@private-email/localization': patch
---

On the Mac, Select in the message list's title row selects messages: a click selects a row, Shift-click selects the rows from the last click, and Select All or Edit › Select All (Command-A) selects every listed message. The reader pane names how many and from whom, with Mark as Read or Unread and Pin or Unpin, and the toolbar offers Archive and Delete when every selected message takes them. One toast reports the change, with one Undo when every mailbox can undo its part (#3527).
