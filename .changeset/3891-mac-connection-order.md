---
'@private-email/macos': patch
'@private-email/localization': patch
'@private-email/mail-core': patch
'@private-email/mobile': patch
---

Settings › Accounts on the Mac now arranges each Mail Profile's connections: drag a connection within its Profile, move a focused one with Command-Option-Up and Down or VoiceOver's Move Up and Move Down, or choose Use Standard Order to return every Profile to the order its connections were added. An order that cannot be saved keeps the previous one and offers Try Again (#3891). `@private-email/mail-core/registration` adds `orderedProfiles` and `refusedOrders`, which the Mac and iPhone and iPad share.
