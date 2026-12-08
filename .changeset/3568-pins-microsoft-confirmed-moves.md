---
'@private-email/mail-core': patch
---

For a Microsoft account, a move Graph confirms now records the message's removal in each folder history it left, and an action that finds the message gone records it in each folder it was in. Pins and the latest Sent message to an address stop counting it there at once, instead of after that folder's next read (#3568).
