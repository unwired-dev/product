---
'@private-email/mobile': patch
'@private-email/macos': patch
---

A Gmail mailbox that is removed and added again while Private Sync is failing keeps receiving new-mail wakes. Before, the earlier removal deleted its new push route once Private Sync worked again.
