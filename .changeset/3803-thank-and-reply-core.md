---
'@private-email/mail-core': minor
'@private-email/localization': patch
---

`@private-email/mail-core/introductions` finds who made an introduction in a received message (`introductionOf`) and plans Thank and Reply on its reply Draft (`thankAndReply`): the introducer moves to Bcc, the introduced person to To, and a thank-you line opens the body (#3803).
