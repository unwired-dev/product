---
'@private-email/mobile': patch
---

iPhone and iPad no longer freeze for good when a sheet opens while React Native measures text. A text storage edited off the main thread no longer waits for UIKit's leftover search field observer on the main queue (#3239).
