---
'@private-email/mail-core': patch
---

A Gmail connection can be asked for the `gmail.settings.basic` grant only when the person edits Out of Office, through the registration store's `authorizeMailboxSettings(connection, 'write')`; reading asks Google nothing, and a cancelled, declined or failed request changes nothing and mail stays available (#3917).
