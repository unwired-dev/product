---
'@private-email/mobile': patch
'@private-email/macos': patch
---

A sign-in token whose contents cannot be read is now refused as an invalid identity instead of failing as unavailable. In the Swift client, a Gmail Sent lookup whose reply cannot be read leaves the message's outcome unknown until the next check, as Microsoft's already did, instead of repeating the lookup every 30 seconds. Neither sends the message again.
