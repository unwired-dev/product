---
'@private-email/mobile': patch
---

On iPhone and iPad, a reply sent from a notification and the background delivery task ask iOS for background time before the Outbox resumes, instead of a moment after (#3462).
