---
'@private-email/mail-core': patch
'@private-email/mobile': patch
'@private-email/macos': patch
---

Microsoft Inbox rows on Mac, iPad and iPhone show a paperclip before the time when the message has an attachment that isn't inline, and VoiceOver reads "Attachment" in the row's label. Graph's `hasAttachments` joins the listing, delta and search reads, and listed messages carry `attachment: true` (#3478).
