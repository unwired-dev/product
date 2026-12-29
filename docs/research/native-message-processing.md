---
status: research
---

# Message processing in a Swift-native Apple client

**2026-12-14 · Proposal, not qualification.** Reuse parsers for HTML and CSS
syntax. Keep the decisions about what people can see, open, edit and send in one
Swift module shared by iPhone, iPad and Mac.

## HTML and CSS

> **Decided in #4749 (2026-12-27):** the Swift reader uses its own port of the
> maintained parser and rules and adds no dependency. See
> [Styled mail](#styled-mail-4749). The Lexbor notes below are the earlier record.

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

### Cached Gmail pilot decision (#4271)

Keep Lexbor out of the pilot package. The [v3.0.0 source][lexbor]
(`2ae88a1c6b52`) carries an [Apache 2.0 licence with BSD-2-Clause terms for
numeric conversions][licence] and a [NOTICE][notice]. Retain both for any
distribution review. The trial used `perl single.pl --port=posix html css`
in a disposable build. Xcode 27.2 linked the C harness for arm64 macOS,
iOS Simulator and iOS device targets with minimum OS 27. Only the Mac ran it.

Under Address Sanitizer the HTML parser processed 270 reader inputs and the
CSS tokenizer covered all 584 [oracle][css] styles in contiguous source spans
with comments enabled (57 comment tokens). Another 1,500 malformed HTML and
1,500 nested CSS mutations completed without a sanitizer report. Token coverage
does not establish the cascade, link visibility or resource policy. Keep
adoption pending a bounded integration, full parity, memory and device
qualification and approval. No trial code or binary ships.

Until #4749 [MailContent][content] used the Apple SDK's HTML parser through a
bounded adapter. The caller supplies the selected decoded HTML and
text from the [cached body][cache]. Each alternative is limited to 256 KiB of
UTF-8. Before projecting Swift values the adapter disables network access and
ignores encoding hints. It caps the copied tree at 10,000 nodes and depth 64.
The pilot replaces the reader portion of [HTML sanitization][reader] and
[presentation][presentation] with one passive tag allowlist. It emits escaped
text and app markers, with up to 200 inspectable links and blocked HTTPS image
occurrences stored separately. It supplies no image bytes or navigation URLs to
WebKit. Consent, fetching, link opening and the isolated view stay outside this
module. [Body display][display] styles authored semantic documents and remains
with composition. Its styles and the reader's CSS helpers never run on the
pilot host.

An unsupported tree, CSS or limit failure discards the entire rich result,
including its references. The retained readable text wins even after a later
rendering failure. Without it, accepted HTML supplies derived text and refused
HTML leaves an empty fallback. This restricts the pilot to simple cached mail.
It cannot replace the maintained reader.

**Comparison with maintained main at `679c5cc53`.** Deduplicate the HTML
arguments to `sanitizeHtml` from [reader][first], [reader regressions][rich]
and [remote content][remote]. Replay each through `presentation` and
`readerBody` without image bytes, then with a plain alternative. For the CSS
probe put each oracle style on a paragraph containing text, a link and an HTTPS
image. Compare rich availability, ordered link labels and destinations, blocked
image occurrences and fallback text. Swift ran under Address Sanitizer.

| Input            | Both rich | Maintained rich only | Neither rich | Different link lists | Different image lists |
| ---------------- | --------: | -------------------: | -----------: | -------------------: | --------------------: |
| 270 reader cases |        59 |                  186 |           25 |                  111 |                    10 |
| 584 style probes |         0 |                  400 |          184 |                  371 |                   400 |

Swift never offered rich output alone. The 186 reader differences included
174 styled inputs, six deep trees, five complex anchors and one CID-only
message. On the 59 shared rich cases every link matched. One image list
differed because Swift rejected a repeated `:443:443` port. Without plain text,
191 reader and 371 CSS fallbacks differed when joining maintained spans with
spaces, including 30 shared rich cases with text or whitespace differences.
Swift preserved the supplied plain alternative throughout. No Swift document
had a source or destination attribute. [Regression tests][tests] cover this
boundary. Live WebKit isolation and signed device checks belong to #4273.
Full responsive CSS, CID and remote policy parity remain prerequisites for
replacement under #4278 and #4293. Keep the existing Expo and Mac consumers,
parsers, CSS helpers and fixtures through comparison and rollback. #4295
owns removal after #4294 and #4300 and the last consumer moves.

### Reader parity estimate

The [approved port](https://github.com/unwired-dev/product/issues/4318#issuecomment-7733505143)
includes an estimated **9–13 engineer-weeks** for reader parity. The estimate
assumes Lexbor for syntax and a restricted cascade and resource policy in
MailContent. Dependency and licence review remain open.

| Work                                                                                                                                           | Engineer-weeks | Exit evidence                                                                                                                                               |
| ---------------------------------------------------------------------------------------------------------------------------------------------- | -------------: | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Review the pinned source, licence, NOTICE and numeric conversion terms. Bound the C adapter and preserve token spans, comments and whitespace. |            1–2 | Distribution review and reproducible builds on all three platforms. Stop adoption if either fails.                                                          |
| Implement the restricted cascade, including selector precedence, inheritance, arithmetic, media rules, contrast, fitting and wrapping.         |            4–5 | Replay all 584 CSS probes. Match the 400 rich and 184 fallback decisions and compare computed output at narrow and wide widths in both appearances.         |
| Port passive tree conversion, links, blocked images, CID and plain fallback.                                                                   |            2–3 | Replay all 270 cases, including the 174 styled, six deep, five complex-anchor and one CID gap. Compare the 245 rich and 25 fallback decisions.              |
| Qualify isolation and costs.                                                                                                                   |            2–3 | Run mutation and sanitizer checks, measure peak memory and cached opens on the reference devices, and verify isolated WebKit never loads a sender resource. |

Compare ordered labels, destinations, image occurrences and fallback text with
and without a plain alternative across both corpora. Investigate every difference,
including the repeated port. Keep a safer rejection only with a recorded decision.
Retain the maintained reader if the adapter cannot meet the limits or isolation
rules. This estimate excludes live image transport and the Draft editor.

### Styled mail (#4749)

Lexbor needs a distribution review and the owner's approval, so the port does
without it. [MailContent][content] builds the tree by the HTML standard's
construction rules ([HTMLParser][adapter]), tokenizes CSS by CSS Syntax
([CSSSyntax][syntax]) and applies the maintained sanitization rules
([HTMLSanitizer][sanitizer]). All of it is Swift, so malformed mail cannot
corrupt memory. The cost is that this repository owns the parser. A change of
the rules in [html-sanitizer.ts][reader] must be ported while both readers ship.

[A recorded corpus][parity] holds 892 inputs with the Swift reader's output,
which a test requires to stay the same: reader cases, the 584 CSS probes and
underline cases. It records whether the message shows formatted, its text,
markup, media rules, ordered links and remote images.

On 2026-12-28 both readers ran on 907 inputs: those 892 and 15 reader cases
too long to record. They include every input that the reader, reader regression
and remote content tests pass to `sanitizeHtml`, today and at `679c5cc53`, so
the 270 cases above are among them. Markup, media rules, links and remote
images were compared, ignoring how each app marks blocked images and names its
link attributes. The probes give the same 400 formatted and 184 fallback
decisions. One probe writes a font size as `1e-09px` instead of `1e-9px`.
Compare again before recording new output. Swift differs in these cases:

- HTML over 256 KiB, 40,000 nodes or 2,000 open elements is refused whole. The
  maintained reader accepts deeper nesting and cuts it at WebKit's depth of 512.
- A message whose only content is inline images that did not arrive stays plain
  text instead of a page of empty boxes. This applies to 23 inputs.
- A layout over the work limits, such as a table with a million columns in a
  fixed-width box, shows as the message's visible text, without links.
  When the limit is reached while finding collapsed columns, text in the
  collapsed columns not yet checked shows too, so the message is not lost.
- A `mailto:` link without a recipient, such as `mailto:?subject=News`, shows as
  plain text, as it did before #4749.
- A link or image whose host is invalid, such as `:443:443`, is dropped, and so
  is an inline image whose Content-ID contains spaces or markup.
- A missing inline image's description has a space on each side, so it stays
  apart from the text around it.
- A blocked remote image keeps room for its declared height, up to 2,000 pixels,
  so the text stays in place when it loads. The maintained reader leaves out a
  height of 320 pixels or more.
- A missing inline image without a description leaves nothing behind. The
  maintained reader draws a placeholder in its place.
- Outside a link, line breaks and rules stay when text uses the sender's font at
  its normal line height, as Outlook mail does. The maintained reader drops them
  and joins the words around them.
- The plain text joins repeated spaces and leaves out a paragraph that holds only
  a zero-width space. This applies to two inputs.
- A message whose `<html>` or `<body>` has the `hidden` attribute, a hiding
  style or a zero font size stays hidden. The maintained reader starts at the
  children of `<body>` and shows it.
- A paragraph that holds a table, which happens without a doctype, becomes a
  `<div>`, so its styles still apply to the table. In the maintained reader the
  table leaves the paragraph, also when the paragraph is hidden.
- A table cell that a `max-width` rule shows as a block stacks below its
  neighbour in a reader that narrow. It then fills its line, whatever its declared
  width, and its declared height is a minimum. The app writes it as `flow-root`, so
  it holds floating tables as a cell does. The maintained reader keeps the cells
  side by side ([#4852](https://github.com/unwired-dev/product/issues/4852)).
- Text in a column box, `<noframes>` or `<noembed>`, or hidden by the size in a
  `font` shorthand, stays hidden. The maintained reader shows it.

An inline image without a description that the shared image budget withholds can
leave its sender's padded box behind. The link label is the same either way.

Cases that both readers get wrong, such as `content-visibility:hidden`, are in
[#4832](https://github.com/unwired-dev/product/issues/4832).

A link with unencoded characters after the host, such as a space or `|`, is kept
with those characters encoded. Links do not open in the Swift reader yet; see
[#4825](https://github.com/unwired-dev/product/issues/4825).

[licence]: https://github.com/lexbor/lexbor/blob/v3.0.0/LICENSE
[notice]: https://github.com/lexbor/lexbor/blob/v3.0.0/NOTICE
[content]: ../../native/mail-client/Sources/MailContent/MailContent.swift
[adapter]: ../../native/mail-client/Sources/MailContent/HTMLParser.swift
[syntax]: ../../native/mail-client/Sources/MailContent/CSSSyntax.swift
[sanitizer]: ../../native/mail-client/Sources/MailContent/HTMLSanitizer.swift
[parity]: ../../native/mail-client/Tests/Fixtures/reader-parity.json
[cache]: ../../packages/mail-core/src/body-document.ts
[presentation]: ../../packages/mail-core/src/message-presentation.ts
[display]: ../../packages/mail-core/src/body-display.ts
[first]: ../../packages/mail-core/test/rich-reader.test.ts
[remote]: ../../packages/mail-core/test/remote-content.test.ts
[css]: ../../packages/mail-core/test/webkit-css.json
[tests]: ../../native/mail-client/Tests/MailClientTests/ReaderTests.swift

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
