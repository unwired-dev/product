---
'@private-email/macos': patch
'@private-email/mobile': patch
---

A link whose label mentions another site than it leads to, such as "Open bank.example", now gets the address warning that a link labelled only "bank.example" gets. A label that is a file name, such as "report.pdf", no longer gets it, unless the name could also be a domain, such as "bank.zip" (#4848).
