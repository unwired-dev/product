---
'@private-email/apple': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

When a mailbox is added, removed or moved on the Swift iPhone and iPad clients, the text of every open composer is offered back, even if its window closed or was in the background. If two iPad windows show the same Draft, the newest text is offered. On every Swift client, a second mailbox change or a device lock right after the first change no longer loses that text (#4397).
