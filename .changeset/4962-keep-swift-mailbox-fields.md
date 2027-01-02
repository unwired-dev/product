---
'@private-email/mail-core': patch
---

Keep what the Swift apps saved with a mailbox, such as unfinished moves to another mailbox and what Mail Rules already handled, when the React Native app saves it again. A Gmail or Microsoft change that the React Native app could not send yet no longer stops the Swift apps from opening the mailbox. Undo of Delete or Move to Spam now returns Microsoft mail to the folder it was in, instead of the Inbox (#4962).
