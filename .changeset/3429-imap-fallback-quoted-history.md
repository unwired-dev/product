---
'@private-email/mail-core': patch
---

An IMAP message whose rich view fails now keeps its version without trailing
quoted history in the plain-text fallback, as Gmail and Microsoft messages do
(#3429).
