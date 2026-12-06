---
'@private-email/macos': patch
'@private-email/draft-editor': patch
---

On the Mac the Draft editor page draws its body as the current composer's: 32pt in, in Reading Body's 22pt lines at 15pt, in the primary text colour, with no space between paragraphs beyond their lines. On every host a bullet is the body font's `•`, about 4pt across, and a list follows a paragraph 4pt below it, as the #1679 frames draw them (#3266).
