---
'@private-email/mail-core': patch
---

For a Microsoft account, a move Graph confirms now records the message's removal in the history of the folder it was moved from, and an action that finds the message gone records its removal in every folder's history. Pins and the latest Sent message to an address stop counting it there at once, instead of after that folder's next read (#3568).
