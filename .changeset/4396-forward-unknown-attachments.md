---
'@private-email/apple': patch
'@private-email/mobile': patch
---

On the Swift iPhone and iPad clients, Forward no longer creates a Draft without the original files when a message's attachments are unknown, as for some Microsoft mail opened offline. It says that the attachments couldn't be checked and to open the message again online (#4396).
