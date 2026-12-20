---
'@private-email/mobile': patch
'@private-email/macos': patch
---

On iPhone, iPad and Mac, the Swift client keeps an `is:unread` search result open when it marks the message read or you choose Mark as Read. The row stays in the results until you leave the message or change the search (#4445).
