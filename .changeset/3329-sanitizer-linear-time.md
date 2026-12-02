---
'@private-email/mail-core': patch
'@private-email/mobile': patch
'@private-email/macos': patch
---

Untrusted messages can no longer stall or crash reading and Reply preparation. CSS escapes in sender styles validate in linear time on any property; sender and recipient address headers, and recipients entered in a Draft, parse in linear time when long, whitespace-heavy or missing angle brackets; HTML nested past WebKit's 512-level parser depth is flattened as WebKit flattens it before sanitization, so deep messages render instead of overflowing the call stack; and nested narrow boxes check for text once per element (#3329).
