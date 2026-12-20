---
'@private-email/macos': patch
---

Opening a Gmail label or Microsoft folder in a Swift Mac window now saves its view and reads it from the provider while the connection is online, as the React Native client does, so the sidebar counts the label's unread mail. Later synchronizations keep the eight most recently opened views current. A view Gmail cannot read marks only its folder, keeps its saved rows readable and no longer stops the Inbox synchronization.
