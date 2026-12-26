---
'@private-email/apple': patch
---

In the Swift clients, a Gmail sender whose display name holds an angle bracket, an escaped quote or a comment shows by name with its real address, so blocking the sender matches its mail. A header that names several senders gives no single address to block (#4729).
