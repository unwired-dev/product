---
'@private-email/localization': patch
'@private-email/mail-core': patch
'@private-email/mobile': patch
---

On iPhone and iPad, Settings › Accounts names each account's color in words beside its dot, and a row opens its Color page: No color, Blue, Indigo, Purple, Teal or Green, with a check on the saved one. A chosen color syncs to the other devices and colors that account's unread dots in the message list. A save that fails keeps the last color and offers Try Again in a toast (#3997).

`@private-email/mail-core/registration` exports `connectionColorName`, `connectionColorFailure` and `connectionFill`, which the Mac and mobile clients share for a connection's Color name, its failed-save message and its unread-dot fill. A connection's Color chosen, or retried, during foreground verification is now stored once verification finishes, as a signature and an account order already are, on the Mac as well as iPhone and iPad.
