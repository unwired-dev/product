---
'@private-email/mobile': patch
'@private-email/macos': patch
---

Move to another mailbox now works between every pair of Gmail, iCloud or other IMAP, and Microsoft mailboxes in the same Profile. Gmail and Microsoft messages, and IMAP messages, can be moved, and the Move pickers list Gmail's Inbox and labels as destinations. A Microsoft work or school mailbox is listed as a destination only once its tenant administrator grants the app `Mail-Advanced.ReadWrite`. The app asks for it once per session without a prompt and never during sign-in. Personal Microsoft accounts cannot hold it. Microsoft's import of a moved message uses Graph's beta `importMime` API and takes messages of at most 3 MB. The copy keeps its read state, and its received date becomes the time of the move. A Gmail mailbox that already holds the same message refuses the move, so nothing is duplicated or merged.
