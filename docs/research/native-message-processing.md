---
status: research
---

# Message processing in a Swift-native Apple client

**2026-12-14 · Proposal, not qualification.** Reuse parsers for HTML and CSS
syntax. Keep the decisions about what people can see, open, edit and send in one
Swift module shared by iPhone, iPad and Mac.

## HTML and CSS

The [reader][reader] uses `parse5` for the HTML tree and `@csstools/css-tokenizer`
and `@csstools/css-parser-algorithms` for CSS tokens and component values.
[Draft import][draft] shares the HTML parser and declaration logic but has a
different failure contract: it reports formatting the Semantic Message Document
cannot represent rather than silently discarding it.

Evaluate [Lexbor] first. One C dependency supplies an HTML parser and a
[CSS tokenizer][tokens] that can retain comments. Require a small Swift adapter
that preserves source spelling and whitespace: a comment between CSS tokens
does not supply the space required by arithmetic. [SwiftSoup] is a pure Swift
HTML alternative, but its CSS selectors do not replace declaration parsing.

Port the [sanitization rules][contract], not a library's generic cleaning preset.
[ADR 0029][isolation] and [ADR 0077][responsive] require isolated WebKit rendering
of app-generated HTML, a restricted responsive cascade, visible link labels for
inspection and remote images blocked by default. Never load sender HTML into
WebKit to discover what to remove.

## MIME and delivery

[Gmail parts][body] and [Graph's decoded body and metadata][graph] already give
the reader structure. Only parse raw bytes when needed: [IMAP][imap] supplies
message source; [Graph calendar extraction][calendar] decodes just calendar
leaves. The [in-house parser][mime] uses `@exodus/bytes` and Effect codecs;
`postal-mime` is a [test dependency][deps], not the production parser.

Keep [SwiftMail 1.18.0][pin] for transport. Its [multipart parser][parts] retains
section paths but reads each child's [headers into a dictionary][headers]. A
second `Content-Disposition` can overwrite the first before the reader checks
both. Port the bounded byte parser unless upstream exposes ordered repeated
headers, selective decoding and limits during traversal. Keep [outgoing MIME][out]
under app control: freeze [Outbox segments][freeze] from the semantic document,
not editor HTML.

## Qualification gates

- Build on all three platforms. Replay [reader regressions][rich] and the
  [WebKit oracle][oracle]. Require no unexplained CSS differences, no unauthorized
  requests, matching visible links and plain-text fallback after WebKit failure.
- Fuzz malformed HTML, nested CSS and repeated MIME headers under Address
  Sanitizer. Measure peak memory with a large attachment beside a small calendar
  part. Fail if calendar extraction decodes the attachment or copies its payload
  into the Swift part tree.
- Replay [MIME][bytes] and [body][cases] fixtures. Verify exact binary bytes,
  legacy Czech text, branch-scoped Content-IDs and attachment exclusion. Reject
  depth above 32, over 10,000 parts or headers above 256 KiB per entity.
- Round-trip [Draft formatting and tables][roundtrip]. Independently decode
  [sent messages][sent] and verify [SMTP][smtp] keeps Bcc recipients in the
  envelope and Sent copy but omits the header from submitted bytes.

[reader]: ../../packages/mail-core/src/html-sanitizer.ts
[draft]: ../../packages/mail-core/src/draft-html.ts
[lexbor]: https://github.com/lexbor/lexbor/tree/v3.0.0
[tokens]: https://github.com/lexbor/lexbor/blob/v3.0.0/source/lexbor/css/syntax/tokenizer.h
[swiftsoup]: https://github.com/scinfu/SwiftSoup
[contract]: ../gmail-inbox.md#sanitization-contract
[isolation]: ../adr/0029-sanitize-html-before-webkit-rendering.md
[responsive]: ../adr/0077-remove-friction-that-privacy-does-not-require.md
[body]: ../../packages/mail-core/src/message-body.ts
[graph]: ../../packages/mail-core/src/microsoft-graph.ts
[imap]: ../../packages/mail-core/src/imap-inbox.ts
[calendar]: ../../packages/mail-core/src/graph-reader.ts
[mime]: ../../packages/mail-core/src/mime.ts
[deps]: ../../packages/mail-core/package.json
[pin]: ../../native/private-inbox/Package.swift
[parts]: https://github.com/Cocoanetics/SwiftMail/blob/3b09f6e7de8273c19fb5c8f296cd2bdecc55c99e/Sources/SwiftMail/MIME/EMLParser%2BMultipart.swift#L219-L224
[headers]: https://github.com/Cocoanetics/SwiftMail/blob/3b09f6e7de8273c19fb5c8f296cd2bdecc55c99e/Sources/SwiftMail/MIME/EMLParser%2BHeaders.swift#L102-L134
[out]: ../../packages/mail-core/src/outgoing-message.ts
[freeze]: ../architecture/outbox.md
[rich]: ../../packages/mail-core/test/rich-reader-r2.test.ts
[oracle]: ../../packages/mail-core/test/webkit-css.test.ts
[bytes]: ../../packages/mail-core/test/mime.test.ts
[cases]: ../../packages/mail-core/test/message-body.test.ts
[roundtrip]: ../../packages/mail-core/test/draft-html.test.ts
[sent]: ../../packages/mail-core/test/outgoing-message.test.ts
[smtp]: ../../packages/mail-core/test/imap-send.test.ts
