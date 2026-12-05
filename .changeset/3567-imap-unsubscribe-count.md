---
'@private-email/mobile': patch
'@private-email/macos': patch
---

The Unsubscribe banner on Mac, iPhone and iPad also counts an IMAP list's
messages in this Inbox over the last 30 days (#3567, #2978). IMAP envelope reads
now fetch `List-Id` beside References and Content-Type, and the Inbox cache keeps
each message's Mailing List Identity. The line stays out unless the cache reaches
back past the 30 days or holds the whole Inbox, and the last synchronization
completed.
