---
'@private-email/macos': patch
'@private-email/mail-core': patch
---

On the Mac, an IMAP message whose Thread this Mac saved other messages of, in any folder but Drafts, Sent included, opens the whole Thread in one flat scroll, as a Gmail or Microsoft message does. It reads only the saved mail; a message opened outside Spam and Trash leaves out the Thread's messages there, and one opened from Spam or Trash lists only that folder's. Mail-core's IMAP Inbox adds `savedThread` (#3768).
