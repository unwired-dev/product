---
'@private-email/mobile': patch
---

On iPhone and iPad, the shared push button (**Retry**, **Allow Access**, **Enter the Password…**, the setup and trust-step buttons, **Choose Folders…**, Remind Me to Send's **Change** and **Remove Reminder**, and the composer's close alerts) is a system button, so VoiceOver reads it as one button and the system draws its press feedback (#3202). A downward swipe released early from a system button in the composer, such as **Change**, no longer presses it.
