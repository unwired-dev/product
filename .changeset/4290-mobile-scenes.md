---
'@private-email/convex': patch
'@private-email/mobile': patch
'@private-email/localization': patch
---

The Swift iPhone and iPad client keeps each window’s Inbox and composer together across size changes. Open commands, follow mail links, move messages to Spam, manage mailbox alerts and review an edited Draft before switching destinations.

Account & Devices shows when each trusted device was last active using encrypted reports from that device. You can remove another device after signing in again and confirming a new Recovery Key.

Set quiet hours for a Mail Profile on iPhone or iPad. New mail and reminder alerts pause during those hours while mail and badge counts keep updating.

The Swift storage service can measure and clear downloaded mail without deleting message lists, Pins, Drafts, the Outbox or changes waiting to sync.

Choose a default sending connection in Email Accounts or select an address for one Draft in the iPhone or iPad composer. Replies and forwards recognize aliases in To and Cc. The Swift service can verify a Microsoft or SMTP alias with a one-time code sent from the address to itself. The Outbox checks the selected alias again before sending and stops if the mailbox no longer offers it.

Changing the default sender preserves open Drafts. If another device changes the default or moves the mailbox first, the original choice cannot overwrite that change.

In the Swift iPhone and iPad client, add an iCloud Mail or other IMAP mailbox by entering its address and password. Known providers fill in their own servers.

On iPad, choose Export as PDF in the reader’s More menu to save the message to Files.

On iPhone and iPad, use Message Zoom in More to resize one formatted message or save the zoom level for this device. Settings → Reading lets you set the default zoom and choose whether wide messages fit the screen.

In the Swift iPhone and iPad composer, type `/` at the start of a paragraph to choose a block style or attach a file. Type part of a command to narrow the list.

The Swift client compares dates, times, amounts, numbers, links, addresses and quotes in a proposed rewrite with the selected Draft text on the device. Editing the Draft retires the suggestion, and accepting it registers one undoable edit.

The iPhone and iPad reader shows the meeting time, organizer, location and invited mailbox above the message. Responses use the mailbox that received the invitation.

The Swift export service can save cached mail as readable EML files with a JSON manifest. It requires confirmation that the files will be unencrypted and never requests missing mail from a server.
