---
'@private-email/mobile': patch
'@private-email/macos': patch
---

The Unsubscribe banner on Mac, iPhone and iPad says how many messages a Gmail
list sent to this Inbox in the last 30 days, under the list's name. Gmail's
Inbox listing now keeps each message's Mailing List Identity from its `List-Id`
header, on this device only. The line is left out until the listing covers the
whole 30 days, and for IMAP and Microsoft mail for now (#3555).
