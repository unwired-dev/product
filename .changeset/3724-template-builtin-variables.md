---
'@private-email/mail-core': minor
'@private-email/mobile': patch
'@private-email/macos': patch
---

Applying a Mail Template now fills its built-in variables from the Draft: `{First Name}` and `{Full Name}` from the first To recipient's name, `{Profile Email}` from the From address and `{Today’s Date}` with today's date, in the subject and body, keeping the formatting of the variable each replaces. A variable without a value, `{My Name}` and variables people add stay as written. `fillTemplate` fills a template with the values `templateValues` reads from a Draft (#3724).
