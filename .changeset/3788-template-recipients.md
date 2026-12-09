---
'@private-email/mail-core': minor
---

A Mail Template can now propose To, Cc and Bcc recipients (`to`, `cc` and `bcc`, each refused unless its address is sendable), stored and synchronized with the rest of the template. `applyTemplate` takes the Draft's `cc` and `bcc` too and returns `recipients`, each proposed address once with the field it adds to or the Draft field that already `held` it, and the Draft's `to`, `cc` and `bcc` with only the new ones added. `sameContent` compares recipients as well (#3788).
