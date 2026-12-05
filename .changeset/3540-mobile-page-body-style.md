---
'@private-email/mobile': patch
'@private-email/draft-editor': patch
---

On iPhone and iPad the Draft editor page draws its body as the #2071 frames do: a paragraph adds no space beyond its lines, so a greeting, an empty line and the caret sit on three consecutive lines, and the caret takes the accent fill. On iPad the body starts 36.8pt in and 23pt below the format bar, in 25pt lines of the primary text colour, as the current composer's. iPad recipient tokens in both composers are their name alone, 23.6pt tall in the list's body type, as on iPhone. The Mac page keeps its body styling (#3540).
