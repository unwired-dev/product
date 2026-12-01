---
'@private-email/macos': patch
'@private-email/mobile': patch
---

Every build that runs the on-device model now asks it whether a text can be edited without guessing before Rewrite, Expand Text, Shorten Text, Make More Friendly and Make More Neutral, adding a median of 0.6 s to an edit. Text the model flags as contradicting itself or unreadable shows the clarification card instead of a rewrite. One German contradiction the check misses is an accepted known limitation and is edited as before (#2849).
