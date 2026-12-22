---
'@private-email/apple': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

Move mail out of Trash and Spam in the Swift clients. Move to Inbox replaces Archive for mail in Trash, and Not Spam replaces Move to Spam for mail in Spam, where the provider allows the move. Not Spam returns the whole Thread and offers Undo. On iPad, the toast for the last change now sits above the search bar, which covered it.
