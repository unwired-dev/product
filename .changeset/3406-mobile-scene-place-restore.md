---
'@private-email/mobile': patch
'@private-email/macos': patch
---

On iPhone and iPad, a relaunch shows the Mail Profile's last chosen view and selected message again, from the mail this device holds. The place is kept for each Profile in the encrypted, device-local window places document; a link, including a Draft's, or a notification or Draft opened while the place is read shows instead, and a message that has gone, or whose mailbox the Profile no longer connects or awaits authorization, leaves nothing selected (#3406). On the Mac, a restored window no longer keeps a saved message selected once its Mail Profile no longer connects that message's mailbox, or the mailbox awaits authorization.
