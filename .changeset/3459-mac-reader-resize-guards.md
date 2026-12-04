---
'@private-email/macos': patch
'@private-email/mobile': patch
---

A width change in the Mac reader withdraws the remote images its replaced message view had brought near, and late scrolls from that view are ignored, so images the new view never brings near are no longer loaded. On every host, a near-image check that runs after such a replacement no longer reports the replaced view's images (#3459).
