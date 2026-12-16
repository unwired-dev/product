---
'@private-email/localization': patch
'@private-email/mobile': patch
'@private-email/macos': patch
---

The shared Swift composer checks the native editor’s final text before closing, saving or handing a Draft to Send. A refused operation leaves the message open for editing. The maintained apps keep their current composers.
