---
'@private-email/apple': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

Suggested replies, Writing tools results and summaries no longer show a literal `\n` where a line
break belongs, or extra backslashes before quotes and in paths. A `\n` the person wrote, as in
`C:\new`, stays as written (#4650).
