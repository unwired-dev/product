---
'@private-email/mobile': minor
'@private-email/localization': patch
---

iPhone and iPad Settings' Email Accounts add a mailbox from **Add Account…**, which opens **Add a Mailbox** as the approved frames draw it (#3185).

- iPhone pushes the Add a Mailbox page: Gmail, iCloud Mail, Microsoft 365 and Outlook when configured, and Other IMAP Account, each acting at once.
- iPad presents a centred sheet whose chosen row, Gmail at first, **Continue** connects; iCloud Mail and Other IMAP Account open the IMAP form in Email Accounts.
