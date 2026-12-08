---
'@private-email/mobile': patch
---

On iPhone and iPad, an IMAP message whose rich view fails now keeps its quoted
history behind **Show Quoted Text** in the plain-text fallback, as Gmail and
Microsoft messages do, instead of showing the whole quote with no way to
collapse it (#3429).
