---
'@private-email/macos': patch
---

The Swift Mac sidebar counts unread mail beside a Gmail label or Microsoft folder whose view this device has saved, as the React Native sidebar does, and the counts no longer wait for an Inbox to be on screen. A folder whose last read failed shows a warning in place of its count. An IMAP mailbox lists its folders even when the server cannot move messages, and leaves out the folders Favorites already lists, such as its Trash.
