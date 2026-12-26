---
'@private-email/mail-core': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

When the device cannot save the Undo of an emailed unsubscribe request, the reader's toast and the Outbox row now say it is still waiting to send and offer Try Again. Before, nothing said that the Undo failed. VoiceOver hears each refused Undo at once, also for an Invitation Response.
