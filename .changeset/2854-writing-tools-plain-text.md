---
'@private-email/mail-core': patch
'@private-email/macos': patch
'@private-email/mobile': patch
---

Writing tools ask the on-device model for plain prose that keeps who asks whom, so Shorten and Make More Neutral no longer wrap a long note in JSON and Make More Friendly no longer turns a request into an offer. A Draft assistance result that is a JSON object now fails like a malformed result and leaves the Draft unchanged. The assistance qualification corpus (version 6) adds a long note under Rewrite, Shorten and Make More Neutral and fails a Make More Friendly request that comes back reversed (#2854).
