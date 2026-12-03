---
'@private-email/mobile': patch
'@private-email/macos': patch
---

Loading a remote image or sending a one-click unsubscribe request now always
stops at its timeout or when cancelled, even while the server's certificate is
still being checked. Cancelling right before the connection starts no longer
leaves the request waiting forever, and looking up the server's address no
longer holds up other work in the app.
