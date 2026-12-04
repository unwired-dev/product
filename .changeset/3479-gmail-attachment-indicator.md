---
'@private-email/mail-core': patch
---

Gmail Inbox rows on Mac, iPad and iPhone show the attachment paperclip, and VoiceOver reads "Attachment", when the message's top-level Content-Type is `multipart/mixed`. Gmail's listing, history, search and Thread metadata reads ask for that header, so no further request is made (#3479).
