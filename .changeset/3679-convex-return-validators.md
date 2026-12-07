---
'@private-email/convex': patch
---

Every Convex function now declares its return validator. The last eight are the Error Reporting control, delivery-release, deletion-state and deletion-polling functions, the backend service-health capture, and the Apple revocation resume. Convex checks what each one returns, and callers get the same values as before (#3679).
