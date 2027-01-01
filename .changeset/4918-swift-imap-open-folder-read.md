---
'@private-email/apple': patch
---

Opening a folder of an iCloud, Seznam or other IMAP mailbox in the Swift iPhone, iPad and Mac apps now checks it for new mail, and a message moved in the app makes its new folder load again right away (#4918). Both used to wait for the check every five minutes or for Refresh.
