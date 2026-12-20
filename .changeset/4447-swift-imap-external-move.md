---
'@private-email/mobile': patch
---

On iPhone and iPad, the Swift client can open an IMAP message from a notification or message link after another app moves it out of the Inbox. If the device cannot identify a single saved copy, it opens nothing (#4447).
