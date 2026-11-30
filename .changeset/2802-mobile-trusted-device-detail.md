---
'@private-email/localization': patch
'@private-email/mail-core': patch
'@private-email/mobile': patch
---

On iPhone and iPad, each Trusted Device in Account & Devices ends in a chevron and opens its
detail: its name, its kind, when it was added and the exact time it was last active, or Added
alone until it reports. The device in hand shows Current Device. Remove moves from the row into
the detail, where it keeps its confirmation and the new Recovery Key's last four characters, and
iPad's confirmation now says it in iPhone's two sentences. VoiceOver reads a row as one element
that opens the detail, and each field of the detail as one element. A removal settled by Cancel leaves the list even when the list cannot be read again
(#2802).
