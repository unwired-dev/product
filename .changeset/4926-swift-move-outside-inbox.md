---
'@private-email/apple': patch
---

**Move to…** now works for a message outside the Inbox, such as one in Archive, on iPhone, iPad and Mac (#4926). It used to be unavailable there. On IMAP mail, such as iCloud, the message can go to any other folder, including back to the Inbox, and Undo returns it. A Gmail message can go to another label, and a Microsoft message to another folder. On the Mac, a move that has no Undo now shows a toast too. A move that the provider refuses is now reported.
