---
'@private-email/localization': patch
'@private-email/contracts': patch
'@private-email/draft-editor': patch
---

New entry points for code that used to reach into these packages by path:
`@private-email/localization/languages.json` (the shipped languages),
`@private-email/contracts/fixtures/productSync.payloadChanged.error.json` and
`@private-email/draft-editor/build` (the editor page build used by the apps'
Metro configs).
