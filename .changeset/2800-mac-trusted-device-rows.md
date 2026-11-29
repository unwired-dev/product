---
'@private-email/localization': patch
'@private-email/macos': patch
'@private-email/mail-core': patch
---

On the Mac, Settings › Account & Devices lists every Trusted Device with its kind's symbol and
name: the Mac in hand reads "This Mac" with Current Device and offers no Remove, a device that
has reported reads "Last active …" with the exact time, and one that has not reads "Added …" with
a neutral symbol. VoiceOver reads each row as one element, and the group's footer says the devices
hold the keys for sync, as on iPhone and iPad. VoiceOver no longer reads the Mac's decorative SF
Symbols as images of their own. The shared palette adds `labelSecondary`, the Mac's
secondary label (#2800).
