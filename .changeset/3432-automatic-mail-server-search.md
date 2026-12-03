---
'@private-email/mobile': patch
'@private-email/macos': patch
'@private-email/mail-core': patch
'@private-email/localization': patch
---

Search asks the mail servers on its own once the query has stayed unchanged for half a second, so Search Mail Servers for “…” is gone on iPhone, iPad and Mac. Their results still appear below the saved ones under From mail servers. Until they answer, the search reads as Searching, so No Results never shows early. Closing search before the pause asks nothing (#3432).
