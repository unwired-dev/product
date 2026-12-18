---
'@private-email/mobile': patch
'@private-email/macos': patch
---

The Swift engine can move a Gmail message into a folder of an iCloud or other IMAP mailbox in the same Profile. It copies the original message unchanged, with its read state, star and date. It moves the Gmail message to Trash only after the copy arrives. An interrupted move resumes without making a second copy. Undo returns the message and moves only that copy to Trash. The Move pickers will list these folders in a later release.

Filing a Sent copy on an IMAP server now keeps every byte of the message, including 8-bit text that is not UTF-8.
