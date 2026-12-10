---
'@private-email/mail-core': patch
---

Microsoft's online search reads `has:attachment`, `after:` and `before:` as the saved search does: they reach Graph as the KQL restrictions `hasAttachments:true`, `received>=` and `received<`, so mail server results narrow by attachment and day received (#3839).
