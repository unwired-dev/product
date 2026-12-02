---
'@private-email/mail-core': patch
---

The Inbox store's `changeOutlookCategory()` creates, recolours or deletes a category in a Microsoft connection's Outlook category list, and `outlookCategories()` now answers each category's ID. A 403 for the missing `MailboxSettings.ReadWrite` grant is unavailable with the reason `permission` and does not ask for mail access again (#3292).
