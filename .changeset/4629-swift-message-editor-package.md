---
---

The Swift message editor and its document types move from `MailPresentation` and `MailDomain` into the `MessageEditor` and `MessageDocument` modules of `native/message-editor`. The `composer` modifier's `focus` closure now receives a `DocumentEditor` instead of the platform text view, and the public `ComposerTextView` alias is removed: call `editor.focus()`. Editing behaves as before.
