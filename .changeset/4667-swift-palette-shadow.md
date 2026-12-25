---
'@private-email/apple': patch
'@private-email/mail-core': patch
---

In the Swift clients, the Command Palette draws the approved frames' shadow on the Mac, iPad and iPhone, at every panel height, in Light and Dark (#4667). The shared theme's `macPaletteShadow` and `ipadPaletteShadow` are gone; the Mac and iPad palettes use `macMenuGlassShadow`.
