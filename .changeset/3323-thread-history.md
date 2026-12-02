---
'@private-email/mail-core': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

The open Inbox's `findThread(id)` reads the rest of a message's Thread from Gmail (`threads/<id>`, which the native Gmail read now admits) or Microsoft (messages with its `conversationId` in every folder, at most 100) and holds those messages as search results are held, so the Thread lists them. No reader calls it yet (#3323).
