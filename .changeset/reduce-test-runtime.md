---
'@private-email/draft-editor': patch
'@private-email/mail-core': patch
---

Export `mountEditor` internally from `packages/draft-editor/src/editor.ts` so tests can remount the editor without reloading the module, fast-path UTC recurrence expansion and lift nullable registration schema decoding in `@private-email/mail-core`, and cache synthetic mailbox test harnesses to cut workspace test runtime by over 60%.
