---
'@private-email/macos': patch
'@private-email/draft-editor': patch
---

On the Mac, the Draft editor page composer shows Thank and Reply's **Review these changes**; **Apply Changes** adds the thank-you line as one page edit and moves the recipients once the page reports it, and the **Recipients changed** toast's **Undo**, or the page's Command-Z, puts them back. The page's `undo` command takes an optional body revision and does nothing once the body has moved past it (#3948).
