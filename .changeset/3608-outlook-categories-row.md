---
'@private-email/mail-core': minor
'@private-email/localization': patch
'@private-email/mobile': minor
'@private-email/macos': minor
---

A Microsoft message's row in the message list now starts its preview with the message's Outlook categories, as the approved #1684 frames draw it: "Travel · Planning — The offsite is confirmed…", or only the names when the message has no preview, and the row's VoiceOver label names them after the subject (#3608). Mail-core adds `messageRowPreview` for that line, and `messageRowLabel` reads a message's `labels`. Other rows keep their preview.
