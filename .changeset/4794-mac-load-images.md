---
'@private-email/macos': patch
'@private-email/mobile': patch
---

The Swift Mac reader offers Load Images for a message whose images are not loaded, and says what loading reveals. It follows a saved Never or Always Load choice, and shows where each image belongs until it loads. A message made only of images without descriptions now prints its plain text on iPhone, iPad and Mac instead of a blank page, and a message with a damaged attachment still shows its text (#4794).
