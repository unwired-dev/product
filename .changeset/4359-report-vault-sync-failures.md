---
'@private-email/mobile': patch
'@private-email/macos': patch
---

A mailbox or sync store that cannot be read is no longer mistaken for an empty, deleted or disabled one. Saving a synced Draft reports a failed check instead of treating the Draft as deleted, and adding a mailbox stops when the saved sync keys cannot be read. A mailbox whose sign-in was refused asks for it again even when the first attempt to save that request fails. In the Swift client, background delivery retries a failed Outbox read, a locked device pauses Mail Assistance without losing its settings, an open Draft moves to its conflict copy only once the move succeeds, and unreadable notification rules post nothing. With error reporting on, the Swift client records a fixed code for these failures and no mail content.
