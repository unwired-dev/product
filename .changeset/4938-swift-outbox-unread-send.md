---
'@private-email/apple': patch
---

Keep a message's send time when storage does not confirm that it was added to the Outbox. It could wait there until the app was opened again or another message was sent. The composer now says that the message may have been sent, not that it wasn't.
