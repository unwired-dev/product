---
'@private-email/macos': patch
---

On Mac, returning to the app verifies registration before reloading the mailboxes whenever an
open window can refresh through the account, even when the Settings window opened first, and
the Draft, Mail Template and Send Reminder sync runs the open windows' current callbacks rather
than those of the window that opened first.
