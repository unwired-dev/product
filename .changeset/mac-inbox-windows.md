---
'@private-email/macos': patch
'@private-email/localization': patch
---

The Swift Mac client keeps each Inbox window’s Profile and selection separate.
It shares delivery across windows and checks for unsaved edits before closing a Draft or quitting.
Search keeps keyboard focus as results load. Gmail’s Move picker identifies the current Inbox and offers Archive.
The Profile menu lists Profiles directly. More and Keyboard Shortcuts show every supported command, and the composer covers the Search bar.
