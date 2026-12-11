---
'@private-email/mobile': patch
'@private-email/macos': patch
'@private-email/mail-core': patch
---

iPhone and iPad Mailboxes list each Mail Profile's Saved Searches, reopen one as a search of its view headed with its name and result count, and rename or delete one from its context menu, saying so when storage refuses. The Saved Searches store's change-watching wrapper moves to mail-core, shared by both apps (#3907).
