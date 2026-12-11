---
'@private-email/macos': patch
'@private-email/draft-editor': patch
---

On the Mac, Escape in the Draft editor page body now stops a running Writing tools request and closes its card, as **Cancel** does and as the current composer does. It applies only while no menu shows. The body losing focus stops nothing: the page marks the Escape it posts as it loses focus as `left` (#3903).
