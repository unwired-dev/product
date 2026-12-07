---
'@private-email/mobile': patch
---

The iPhone and iPad Inbox list reports its scroll position at most every 50 ms
instead of every frame, and still reads where scrolling stopped: at the top new
mail appears above, below it the visible row stays in place, and at the end
older mail loads.
