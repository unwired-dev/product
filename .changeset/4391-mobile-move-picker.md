---
'@private-email/mobile': patch
---

The Swift iPhone and iPad Command Palette's Move to… now opens a picker; on iPad it is drawn as the Mac's. It lists the message's own folders, then the folders of the Profile's other mailboxes, such as iCloud, each under its own heading. Choosing one moves the message, and the notice offers Undo. On iPhone that notice now sits above the search bar, where Undo can be seen and tapped; before, the bar covered it (#4456). If the server refuses a move into another mailbox, or the move stops until someone acts, the Inbox shows "Couldn't update Inbox".
