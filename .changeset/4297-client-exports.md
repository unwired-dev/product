---
'@private-email/macos': patch
'@private-email/mail-core': patch
'@private-email/mobile': patch
---

Keep helpers and types used only within their defining files private. The shared package entry points and client behavior stay the same (#4297).
