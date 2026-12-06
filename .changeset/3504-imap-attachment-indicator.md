---
'@private-email/mail-core': patch
'@private-email/mobile': patch
'@private-email/macos': patch
---

IMAP Inbox rows on Mac, iPad and iPhone show the attachment paperclip when the message's top-level Content-Type is `multipart/mixed`. The envelope read fetches Content-Type beside References, so no request is added, and listed messages carry `attachment: true` (#3504). The sign is approximate, and a folder whose header read is refused as too large lists without it, as do rows saved before this change until they are listed again.
