---
'@private-email/mobile': patch
'@private-email/localization': patch
---

In the Swift iPhone and iPad client, verify an alias that your provider doesn't list. Open Settings → Email Accounts and choose Verify… under Sending Identities. The app sends a message from the address to itself, and you enter the code from it. The verified alias then appears under Sending Identities and in From. This works for iCloud Mail, Microsoft 365 and other IMAP accounts. Gmail aliases still come from Gmail's own settings.
