---
'@private-email/mail-core': patch
'@private-email/macos': patch
'@private-email/mobile': patch
'@private-email/localization': patch
---

On Mac, iPhone and iPad, a forwarded file that Gmail or Microsoft is still downloading shows its progress in the Draft: its row reads Downloading 1.9 of 3.1 MB, with a progress bar (#3181). The `registration-forward` Mock Mail Session's attachment is now 3.1 MB and reports its progress each second.
