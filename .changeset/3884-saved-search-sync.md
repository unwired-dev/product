---
'@private-email/mail-core': minor
---

Saved Searches synchronize through Private Sync: `createSavedSearches` takes an optional `sync` (with the new `NativeSavedSearchSync` native module), the host wires it, and `savedSearches.synchronize()` merges other Trusted Devices' changes and publishes this device's. Each listed Saved Search now carries `pending`, and an edit another device changed first stays as a `conflict` copy. Mail Template and Saved Search sync share one implementation (#3884, part of #847).
