---
'@private-email/apple': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

The Swift clients never offer back a Draft that is being discarded, even when mailboxes change before the Discard finishes. If the Discard fails, the last saved edit is still offered. On the Mac, the Command Palette's Move picker says No longer available when its message leaves the reader (#4399).
