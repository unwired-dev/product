---
'@private-email/mail-core': minor
'@private-email/localization': patch
'@private-email/mobile': minor
'@private-email/macos': minor
---

A Microsoft message's row in the message list now starts its preview with the message's Outlook categories, as the approved #1684 frames draw it: "Planning · Travel — The offsite is confirmed…", or only the names when the message has no preview (#3608). Mail-core adds `messageRowPreview` for that line. Other rows keep their preview.
