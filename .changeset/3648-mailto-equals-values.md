---
'@private-email/mail-core': patch
---

A `mailto:` unsubscribe request keeps every `=` in its subject and body, such as a
token's base64 padding, instead of cutting the value at the second `=` (#3648).
