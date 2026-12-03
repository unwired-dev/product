---
'@private-email/localization': patch
'@private-email/mail-core': patch
'@private-email/mobile': patch
'@private-email/macos': patch
---

A malformed synchronization time no longer shows "Updated NaN days ago", and a message with a malformed arrival time no longer crashes the message list: it is listed with the earlier mail under a divider without a month. Years before 100 keep their century when the list counts days, and the list's month sections follow the display calendar its dividers name, so a Hebrew month is one section (#3354).
