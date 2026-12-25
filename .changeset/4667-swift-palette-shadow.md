---
'@private-email/apple': patch
'@private-email/mail-core': patch
---

In the Swift clients, the Mac and iPad Command Palette draw the approved frames' shadow at every panel height, in Light and Dark (#4667). The shared theme's `macPaletteShadow` and `ipadPaletteShadow` are gone; both palettes use `macMenuGlassShadow`.
