---
'@private-email/mobile': patch
---

On iPad, the expanded composer keeps its body, Subject and To laid out through software keyboard show and hide transitions, including ones made while the Link Editor is open. Before this fix, a keyboard reported with no height could make the composer's keyboard padding grow without limit, so the body left the screen until the composer closed (#2885).
