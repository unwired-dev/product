---
'@private-email/mobile': patch
'@private-email/macos': patch
---

In the Swift client on iPhone, iPad and Mac, opening an unread message marks it read, as its Mail Profile's Mark as Read setting says: Immediately, the default, After 2 seconds with the app in front, or Manually. It makes the same change as Mark as Read for Gmail, Microsoft and IMAP mail, without a notice, and keeps the latest notice and its Undo. Mark as Unread stands while the message stays open, in every window (#4387).
