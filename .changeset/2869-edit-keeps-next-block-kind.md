---
'@private-email/mail-core': patch
---

Deleting or replacing whole lines of a Draft up to the start of a heading, quote, list item or other block now keeps that block's kind, alignment and level instead of turning it into the first line's kind, and a table before that block stays before it (#2869).
