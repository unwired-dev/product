---
'@private-email/mobile': patch
'@private-email/macos': patch
---

Native error-reporting metadata now always carries the fixed public app namespace
`dev.unwired.mail`. A host whose bundle identifier differs, such as a Mock Mail
Session qualification build, previously showed error reporting as unavailable
because the shared schema rejected its namespace (#2819).
