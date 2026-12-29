---
'@private-email/macos': patch
'@private-email/mobile': patch
---

A link whose label mentions another site than it leads to, such as "Open bank.example", now asks before it opens, as a link labelled only "bank.example" does. A label that is a file name, such as "report.pdf", no longer asks, unless it could also be a domain, such as "bank.zip" (#4848).
