---
'@private-email/mobile': patch
'@private-email/macos': patch
---

On iPhone, iPad and Mac, Mark as Read and Mark as Unread in the Swift client do what the menu says when the message's read state changes while the menu is open, for example because the mailbox refused to mark the message read. A choice that needs no change leaves the notices on screen (#4491).
