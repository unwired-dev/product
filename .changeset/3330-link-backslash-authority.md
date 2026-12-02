---
'@private-email/mail-core': patch
---

Link inspection reads a web address's authority as WebKit does, ending it at a
backslash. Received links whose authority holds a backslash, whose host is empty
or whose IPv6 bracket never closes stay text without a link, a redirect target
with a backslash in its authority warns as another site, and remote image sources
with a backslash in their authority or an unclosed IPv6 bracket stay placeholders (#3330).
