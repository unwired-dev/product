---
'@private-email/mobile': patch
---

In the Swift client on iPhone and iPad, a new mail notification or an `unwired-mail://` message or thread link opens the message even when it is older than the first Inbox page or has since been archived or moved, for Gmail, Microsoft and IMAP mail this device has saved. For IMAP moves made on this device, the app follows the message to its new folder. After another app moves it out of the Inbox, a notification or message link can open it when the device finds one matching saved copy (#4447). The reader's actions follow the message's current folder, and the Inbox list loads no extra pages (#4388).
