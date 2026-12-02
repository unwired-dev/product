---
'@private-email/mail-core': patch
---

`threadRows` groups a newest-first message list into one row per Thread of a connection, shown by its newest listed message with a count of its listed messages and unread when any is. IMAP mail and messages of other connections stay apart, and a subject never groups messages. The message lists do not use it yet (#3316).
