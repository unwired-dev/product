---
'@private-email/mobile': patch
'@private-email/macos': patch
'@private-email/mail-core': patch
---

On iPad, the selection pane beside the list offers Pin after Mark as Read, or Unpin when every selected message's Thread is pinned. Pin pins each selected Thread once and ends selecting; messages whose Threads this device's storage refused stay selected, and one alert explains the refusal. On iPad and Mac, the pane keeps its Pin or Unpin label and ignores another press while that change is written, and a selection's Pin or Unpin starts once the one before it is written, so it changes each Thread from what storage holds.
