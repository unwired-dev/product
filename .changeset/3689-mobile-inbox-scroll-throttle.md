---
'@private-email/mobile': patch
---

The iPhone and iPad Inbox list reports its scroll position at most every 50 ms
instead of every frame, and still reads where scrolling stopped, so new mail
appears above at the top and keeps the visible row in place below it.
