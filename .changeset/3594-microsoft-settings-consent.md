---
'@private-email/mail-core': patch
---

A Microsoft connection can be asked for the `MailboxSettings.Read` or `MailboxSettings.ReadWrite` grant only when a settings feature needs it, through the registration store's `authorizeMailboxSettings`; a cancelled, declined or failed request changes nothing and mail stays available (#3594).
