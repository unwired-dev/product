---
'@private-email/mobile': patch
'@private-email/macos': patch
'@private-email/draft-editor': patch
---

Draft editor page: Close, Save Draft, Expand and Send wait at most 5 seconds for the page to
confirm its last edits. A page that never answers, or no page view at all, now fails the
finish with Try Again and resumes editing, instead of leaving the editor saving and a pending
navigation, window close or Quit waiting for good (#3461).
