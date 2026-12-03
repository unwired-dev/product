---
'@private-email/mobile': patch
'@private-email/macos': patch
---

On iPhone and iPad, a relaunch shows the Mail Profile's last chosen view and selected message again, from the mail this device holds. The place is kept for each Profile in the encrypted, device-local window places document; a link, notification or Draft opened while the place is read shows instead, and a message that has gone, or whose Profile has no mailbox left, leaves nothing selected (#3406). On the Mac, a restored window whose Mail Profile has lost its last mailbox no longer keeps its saved message selected.
