---
'@private-email/mail-core': patch
---

Opening an Outlook meeting request reads its calendar from the message's MIME without decoding and re-encoding the files attached beside it (#3428). `parseMime` takes an optional `wanted` predicate naming the leaves to decode, and `calendarType` from `@private-email/mail-core/message-body` names the leaves that can hold a meeting's calendar.
