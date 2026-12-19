---
'@private-email/mobile': patch
'@private-email/macos': patch
---

In the Swift client, text directly followed by a combining mark or joiner is now handled like any other: a slash or colon in a Downloaded Attachment's name is always replaced, a line break in composed or quoted text always starts a new paragraph, and an HTML entity in a Gmail preview is always decoded.
