---
'@private-email/mail-core': minor
---

Add `@private-email/mail-core/saved-searches` and the host's `savedSearches`: each Mail Profile's Saved Searches (name, query as typed and the view searched) are stored encrypted on this device for the Product Account. `searches(profile)` lists a Profile's own, `save` adds or replaces one by id and `remove` removes one; a blank name or query and another Profile's id are refused. `MailViewSchema` is exported from `profile-windows` (#3865, part of #847).
