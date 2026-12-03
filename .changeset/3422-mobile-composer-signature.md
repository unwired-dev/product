---
'@private-email/mail-core': patch
'@private-email/mobile': patch
'@private-email/macos': patch
---

iPhone and iPad composer: new messages, replies and forwards start with the sender's signature, shown apart from the body under "Signature for {address}" or "Edited signature". A From change swaps an unedited signature, offers Replace or Remove Signature and Keep Edited Signature for an edited one, and a signature that cannot be read shows a warning with Try Again. With a hardware keyboard, Down Arrow from the body's last line moves into the signature, on iPad Tab outside a list does too and Shift-Tab moves back, and Command-Z and Shift-Command-Z undo and redo, including a From change with its signature swap; Insert Image is unavailable while the signature has the caret. On every platform, VoiceOver hears each From change that keeps an edited signature, not only the first. mail-core now holds the signature area, From-change offer and banner-history rules both composers use.
