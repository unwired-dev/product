---
'@private-email/mobile': patch
'@private-email/macos': patch
---

The shared Swift reader decodes bounded IMAP messages, checks attachment
downloads against the opened message and blocks remote images until authorized.
The maintained clients also verify that a downloaded IMAP body matches its
requested UID, section and size.
