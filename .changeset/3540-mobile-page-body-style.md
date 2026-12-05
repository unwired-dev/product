---
'@private-email/mobile': patch
'@private-email/draft-editor': patch
'@private-email/mail-core': patch
---

On iPhone and iPad the Draft editor page draws its body as the #2071 frames do: a paragraph adds no space beyond its lines, so a greeting, an empty line and the caret sit on three consecutive lines, and the caret takes the accent fill. On iPhone a short body ends its last line where the frames' body box does, so its first line moves up as lines are added until it reaches the top. In the regular iPad layout the body starts 36.8pt in and 24pt below the format bar, in 25pt lines of the primary text colour, as the current composer's; a compact window and a resize follow the layout. Regular-width iPad recipient tokens in both composers are their name alone, 23.6pt tall in the list's body type, as on iPhone, and the new message card sits 30pt below the status bar and 36pt above the screen edge or keyboard, with the frames' 1.15× Mac Sheet corners, stroke and shadow (`cardShadow`). The Mac page keeps its body styling (#3540).
