---
'@private-email/apple': patch
---

After an update from the React Native app, the Swift apps read the Message-ID of the IMAP mail already saved on the device, once per folder and without downloading that mail again. Copies of one message in several folders are then recognized exactly. Until now the apps guessed from the sender, subject and time (#4693).
