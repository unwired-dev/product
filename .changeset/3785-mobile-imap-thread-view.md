---
'@private-email/mobile': patch
---

On iPhone and iPad, the Thread view lists an IMAP message's Thread as this device saved it, in any folder but Drafts, Sent included, as it does for a Gmail or Microsoft message. It reads only the saved mail; a message opened outside Spam and Trash leaves out the Thread's messages there, and one opened from Spam or Trash lists only that folder's. Opening marks only the opened message read, and each message's quoted history starts collapsed behind Show Quoted Text, as in a Gmail Thread (#3785).
