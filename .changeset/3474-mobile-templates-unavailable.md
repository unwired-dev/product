---
'@private-email/mobile': patch
'@private-email/mail-core': patch
---

The iPhone and iPad composer's template menu no longer looks empty when the Draft's Profile's templates cannot be read: it keeps the Profile's last list, or says Templates unavailable and offers Try Again, as on Mac (#3474). Its Insert Template and Templates unavailable headings are now the system menu's section titles, which a `MenuSection` can now carry.
