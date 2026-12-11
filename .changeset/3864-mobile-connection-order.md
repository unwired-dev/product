---
'@private-email/mobile': minor
'@private-email/localization': patch
'@private-email/mail-core': patch
---

iPhone and iPad Settings › Accounts lists each Mail Profile's Mailbox Connections in their order (#3864, part of #2821). **Edit** lets a connection be dragged within its Profile, **Use Standard Order** returns every Profile to the order its connections were added, and a change that cannot be saved keeps the last order and offers **Try Again**.

`@private-email/mail-core/settings-destinations` exports the Settings destinations and sidebar groups both clients show.
