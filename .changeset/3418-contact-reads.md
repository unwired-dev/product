---
'@private-email/mobile': patch
'@private-email/macos': patch
---

On Mac, a Contacts read for the body's @ suggestions or Block Domain that a newer read
replaced no longer overwrites it when it finishes late, and the addresses read are dropped
once the suggestions close, as on iPhone and iPad. Reading Contacts without asking no longer
counts as having asked for access on either host (#3418).
