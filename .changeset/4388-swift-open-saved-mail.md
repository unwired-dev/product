---
'@private-email/mobile': patch
---

In the Swift client on iPhone and iPad, a new mail notification or an `unwired-mail://` message or thread link opens the message even when it is older than the first Inbox page or has since been archived or moved, for Gmail, Microsoft and IMAP mail this device has saved. IMAP mail is followed through moves made on this device. A message another IMAP client moved still can't open (#4447). The reader's actions follow the message's current folder, and the Inbox list loads no extra pages (#4388).
