---
'@private-email/localization': patch
'@private-email/mobile': patch
'@private-email/macos': patch
---

The Swift Mac composer body scales with AppKit's preferred body size, which macOS 27 keeps at its default for apps, so the body stays 15 pt there today. At the accessibility text sizes attachment names, the iPhone Inbox title, the Inbox filter addresses and the iPad composer's From address wrap instead of truncating, and the iPhone composer shows the From address on its own lines below From. Text that joined pieces, such as the composer's From pop-up at the usual sizes and Try Again — Discard Draft, now comes from one catalog string each. English wording is unchanged.
