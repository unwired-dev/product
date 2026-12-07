---
'@private-email/mobile': patch
'@private-email/macos': patch
'@private-email/mail-core': patch
---

Search also finds saved mail by its body: a listed message whose body is saved on this device and holds every word of the query is a saved result on iPhone, iPad and Mac, for Gmail, Microsoft and IMAP, offline too. The bodies' text is read from the encrypted cache and kept in memory only while that Inbox is open, and No Results waits for it (#3649).
