---
'@private-email/mobile': patch
'@private-email/macos': patch
---

Inbox rows match the approved frames more closely on iPhone, iPad and Mac: an
unread row's subject is now regular under its semibold sender, iPhone sets every
sender outside search semibold, each row's separator is a 1pt line (1.15pt on
iPad) across the row's full width, drawn as the row's last point on iPhone rather
than 2pt above the next row and left out of the lifted menu preview, and iPad rows end in their separator's own band, so they stand
1.15pt further apart (#4024).
