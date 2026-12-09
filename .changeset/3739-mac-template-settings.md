---
'@private-email/macos': patch
'@private-email/mail-core': patch
---

Mac Settings has a Templates page after Signatures: one group per Mail Profile, an editor for each template's subject and formatted body with Insert Variable and Add Link, New Template, and a save prompt before leaving unsaved changes. Mail Templates' `save` takes the version an edit started from and refuses to replace a template another device changed or removed since; `sameContent`, `randomId` and `templateVariables` are exported for the editor (#3739).
