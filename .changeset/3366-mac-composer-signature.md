---
'@private-email/macos': patch
'@private-email/mail-core': patch
'@private-email/mobile': patch
---

On the Mac, a new Draft, reply or forward starts with its From identity's
signature, shown as its own text after the body. Changing From swaps an unedited
signature in the same Undo step, offers Replace, Remove or Keep Edited Signature
for an edited one, and an unreadable signature shows a warning with Try Again
(#3366). On iPhone and iPad, changing From on a Draft the Mac signed swaps its
unedited signature too, and adds none to a Draft without one.

A multiline text input on the Mac, such as the composer body and the Settings
signature editor, no longer draws its text 14pt above its top, VoiceOver reads its label on the text it focuses, and text set
from the app, such as a signature restored by Undo, is measured again at its full
height.
