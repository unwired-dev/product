---
'@private-email/apple': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

The Swift clients no longer show an empty or partial Drafts list when they cannot read which Mail Profile a mailbox belongs to. The list says that Drafts could not be loaded, and the stored Drafts stay unchanged (#4494).
