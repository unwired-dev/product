---
'@private-email/macos': patch
---

Mac Inbox rows draw again only when what they show changes, not on every Inbox
render; a click, menu item or accessibility action still runs the Inbox's
latest handler.
