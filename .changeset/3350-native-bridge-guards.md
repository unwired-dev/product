---
'@private-email/mobile': patch
'@private-email/macos': patch
---

Native menus, alerts and Mail Profile monograms no longer crash the app when a title, letter, color or item id is missing or an alert's button index is out of range. A native label missing from every catalog shows its key instead of crashing, a locale without a language takes the interface language, and looking up the Mac's menu labels no longer resets the system time zone, which only a settings read refreshes (#3350).
