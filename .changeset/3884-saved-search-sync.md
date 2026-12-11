---
'@private-email/mail-core': minor
'@private-email/macos': patch
---

Saved Searches synchronize through Private Sync: `createSavedSearches` takes an optional `sync` (with the new `NativeSavedSearchSync` native module), the host wires it, and `savedSearches.synchronize()` merges other Trusted Devices' changes and publishes this device's, renames included. Each listed Saved Search now carries `pending`, and an edit another device changed first stays as a `conflict` copy. Mail Template and Saved Search sync share one implementation. On Mac, each window's Saved Searches section reads them again after a pass on opening and on returning to the app (#3884, part of #847).
