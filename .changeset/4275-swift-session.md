---
'@private-email/convex': patch
'@private-email/mail-core': patch
'@private-email/mobile': patch
'@private-email/macos': patch
---

The Swift clients now share Google and Apple sign-in, mailbox consent and
account removal with the existing credential vault. An interrupted removal
keeps mailbox access closed until the request is settled.
A different sign-in's deleted account can no longer clear the saved account
during a switch, link or removal. If the saved account is deleted during linking,
the device removes its local data when completion confirms the deletion.
Linked deletion now checks the saved account
even when an earlier request already completed.
