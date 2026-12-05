---
'@private-email/mobile': patch
'@private-email/localization': patch
'@private-email/mail-core': patch
---

On iPad, beside the reader, the Inbox's command row has Select. While selecting, Done replaces it, the title row offers Select All and its status line counts the selection ("2 of 12 selected"), each message row shows a selection circle that a tap toggles, and the reader's place shows the selection: its count, the selected senders, Mark as Read or Mark as Unread and a hint, with Archive and Delete in its toolbar. A change asks each connection once and shows one toast, with one Undo when every connection offers one.

On iPhone and iPad, a selected message that a filter hides leaves the selection instead of returning selected.
