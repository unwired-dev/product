---
'@private-email/mobile': patch
'@private-email/localization': patch
---

In the Swift iPhone and iPad client, replace your Recovery Key from Settings → Account & Devices. After you sign in again, the app shows a new key, and your previous one keeps working until you enter the last four characters of the new one. If the request gets no answer, the same new key stays on screen and Try Again finishes the replacement. You can replace only a Recovery Key you have confirmed. The Swift client cannot confirm an account's first key yet, so an account created there cannot replace it until #4420 adds that step.
