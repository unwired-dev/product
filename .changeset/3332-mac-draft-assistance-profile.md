---
'@private-email/macos': patch
---

A Mac composer keeps answering to the Mail Assistance consent of the Mail Profile that owns the sender it opened with when its Draft is removed on another device or in another window, as on iPhone and iPad, instead of falling back to the Default Profile's consent; opening another Draft follows that Draft's sender (#3332).
