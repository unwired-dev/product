import Foundation
import MailDomain
import SwiftUI
import Testing

@testable import MailContent
@testable import MailEngine
@testable import MailPresentation

@Test func cachedReaderKeepsDestinationsOutsideTheDocument() async throws {
  let body = try await readerBody(
    html: """
      <p onclick="bad()">Čau &amp; &lt;script&gt;</p>
      <a href=" https://example.org/a?x=1&amp;y=2&#9;"><b>Bank</b><small><small> suffix</small></small><span hidden>secret</span></a>
      <a href="javascript:bad()">Text</a><a href="https://example.org/empty">&#8203;</a>
      <img src="&#10;HTTPS://IMAGES.EXAMPLE:443/a%2Fb#one " srcset="secret" alt="Photo" data-remote="42">
      <img src="https://images.example/caf%E9.jpg" width="600" height="180">
      <img src="https://tracker.example/" width="1" height="1" alt="secret">
      <img src="http://images.example/plain"><img src="https://user@images.example/auth">
      """, text: "Plain alternative")
  let rich = try #require(body.rich)
  #expect(body.plainText == "Plain alternative")
  #expect(rich.links.map(\.text) == ["Bank suffix"])
  #expect(rich.links.map(\.href) == ["https://example.org/a?x=1&y=2"])
  #expect(
    rich.remoteImages == ["https://images.example/a%2Fb", "https://images.example/caf%E9.jpg"])
  #expect(rich.document.contains("default-src 'none'"))
  #expect(rich.document.contains("Čau &amp; &lt;script&gt;"))
  #expect(rich.document.contains(#"<a data-link="0"><b>Bank</b><small"#))
  #expect(rich.document.contains(#"<span data-remote="0">Photo</span>"#))
  #expect(
    rich.document.contains(
      #"<span data-remote="1" data-width="600" data-height="180" data-style="width: 600px"></span>"#
    ))
  for forbidden in ["<img", "href=", "src=", "example", "secret", "bad()", "42"] {
    #expect(!rich.document.contains(forbidden))
  }
}

@Test func markupIsEscapedBeforeACombiningMark() async throws {
  let mark = "\u{301}"
  let image = ReaderImage(source: "data:image/png;base64,AA==", width: 1, height: 1, bytes: 1)
  let body = try await readerBody(
    html:
      "<p>&lt;\(mark)b&gt;\(mark)&amp;\(mark)</p><img src='cid:a' alt='&quot;\(mark) onload=x'>",
    text: nil, inline: { _ in image })
  let document = try #require(body.rich).document
  #expect(document.contains("&lt;\(mark)b&gt;\(mark)&amp;\(mark)"))
  #expect(document.unicodeScalars.contains("&quot;\(mark) onload=x".unicodeScalars))
}

@Test func spacersResetOnlyForVisibleContent() async throws {
  let body = try await readerBody(
    html: "<div>A<br><hr><br><br>&#8203;<span hidden>B</span><br><hr>C<br>D</div>", text: nil)
  let rich = try #require(body.rich)
  #expect(rich.document.contains("<br><br>\u{200B}C<br>D"))
  #expect(rich.document.ranges(of: "<br>").count == 4)
  #expect(body.plainText.hasSuffix("C\nD"))
}

@Test(arguments: [
  ("https://a.example/100%?q=a b|c%20d&é", "https://a.example/100%25?q=a%20b%7Cc%20d&%C3%A9"),
  ("https://bücher.example/", "https://xn--bcher-kva.example/"),
  ("https://xn--bcher-kva.example/", "https://xn--bcher-kva.example/"),
  ("https://a.example/?to=https%3A%2F%2Fb<c", "https://a.example/?to=https%3A%2F%2Fb%3Cc"),
  ("mailto:a@b.example?subject=Hi there", "mailto:a@b.example?subject=Hi%20there"),
  ("https://a.example/a%2Fb?x=%7E#c", "https://a.example/a%2Fb?x=%7E#c"),
  ("https://a b.example/", nil), ("https://a%.example/", nil), ("https://a.example<b>/", nil),
])
func linksKeepWorkingWithUnencodedCharacters(href: String, opened: String?) async throws {
  let body = try await readerBody(html: "<a href='\(href)'>Link</a>", text: nil)
  #expect(try #require(body.rich).links.map(\.href) == (opened.map { [$0] } ?? []))
}

// Foundation gives no host for these, although the reader offers the links.
@Test(
  arguments: [
    ("https://xn--99999999.example/", "bank.example", [.text, .international]),
    ("https://user@xn--99999999.example/", "Open", [.credentials, .international]),
    (
      "https://xn--99999999.example/?u=https%3A%2F%2Fbank.example%2F", "Open",
      [.forwards, .international]
    ),
  ] as [(String, String, Set<LinkInspection.Warning>)])
func aLinkToAHostThatDoesNotDecodeIsStillChecked(
  href: String, label: String, warnings: Set<LinkInspection.Warning>
) async throws {
  let body = try await readerBody(html: "<a href='\(href)'>\(label)</a>", text: nil)
  let link = try #require(body.rich?.links.first)
  #expect(link.href == href)
  #expect(inspect(link).warnings == warnings)
}

@Test func htmlOnlyFallbackKeepsTextBeyondTheLinkBudget() async throws {
  let body = try await readerBody(
    html: (0...200).map { "<p><a href='https://example.org/\($0)'>Label \($0)</a></p>" }.joined(),
    text: nil)
  let rich = try #require(body.rich)
  #expect(rich.links.count == 200)
  #expect(rich.document.contains("<p>Label 200</p>"))
  #expect(body.plainText.hasSuffix("Label 199\nLabel 200"))
}

@Test func excessiveHTMLDiscardsTheWholePresentation() async throws {
  let prefix = "<a href='https://example.org'>Start</a><img src='https://example.org/image'>"
  for suffix in [
    String(repeating: "<div>", count: 2001), String(repeating: "<br>", count: 40_000),
    "<table><col style=visibility:collapse>"
      + String(repeating: "<tr><td colspan=1000>x", count: 2000),
    String(repeating: "č", count: 131_072),
  ] {
    let body = try await readerBody(html: prefix + suffix, text: "<img src='plain'>")
    #expect(body.rich == nil)
    #expect(body.plainText == "<img src='plain'>")
  }
}

@Test func styledMailKeepsItsLayoutAndNothingHiddenOrRemote() async throws {
  let body = try await readerBody(
    html: """
      <!doctype html><html><head><style>
      @import url(https://tracker.example/a.css);
      .hero{color:red}
      @media only screen and (max-width: 480px){.hero{width:100% !important;padding:8px !important}}
      </style></head><body style="background:url(https://tracker.example/b.png)">
      <div style="display:none;max-height:0">Preheader</div>
      <table width="600" cellpadding="0"><tr><td class="hero" style="width:600px;padding:24px;\
      color:#fff;background:#000;font-size:18px;position:fixed;margin-top:-90px">Big sale</td></tr>
      <tr><td style="background-color:#3a3d44;padding:8px"><a href="https://shop.example/">Shop</a></td></tr></table>
      <img src="https://images.example/hero.png" alt="Shoes" style="display:block;width:50%">
      <svg onload="bad()"><script>bad()</script></svg></body></html>
      """, text: "Plain alternative")
  let rich = try #require(body.rich)
  let markup = try #require(rich.document.split(separator: "<body>").last)
  #expect(markup.contains("font-size: 18px"))
  #expect(markup.contains(#"style="padding: 8px; background-color: #3a3d44; color: #FFFFFF""#))
  #expect(markup.contains(#"data-style="display: block; width: 50%">Shoes</span>"#))
  #expect(rich.document.contains("@media (max-width:480px){.responsive-"))
  #expect(rich.remoteImages == ["https://images.example/hero.png"])
  #expect(rich.links.map(\.href) == ["https://shop.example/"])
  for forbidden in ["Preheader", "tracker", "url(", "bad()", "fixed", "-90px", "#fff;", "<svg"] {
    #expect(!markup.contains(forbidden), "\(forbidden)")
  }
}

// Only a table cell takes its display from a narrower reader, and only to stack.
@Test(arguments: [
  ("<td class=a>Text</td>", ".a{display:block}", "display:flow-root"),
  ("<td class=a>Text</td>", ".a{display:none!important}", ""),
  ("<td class=a>Text</td>", ".a{display:block}td.a{display:table-cell}", ""),
  ("<td class=a>Text</td>", ".a{display:block}.a{display:flex}", ""),
  ("<td class=a style='display:none'>Secret</td><td>Text</td>", ".a{display:block!important}", ""),
  ("<td class=a style='opacity:0'>Secret</td><td>Text</td>", ".a{display:block!important}", ""),
  ("<td><span class=a>Text</span></td>", ".a{display:block}", ""),
  // The rule has to win over the inline style, and an inline block never stacks.
  ("<td class=a style='display:inline-block'>Text</td>", ".a{display:block}", ""),
  (
    "<td class=a style='display:inline-block'>Text</td>", ".a{display:block!important}",
    "display:flow-root"
  ),
  ("<td class=a style='display:block'>Text</td>", ".a{display:none}", ""),
])
func aNarrowerReaderOnlyStacksCells(cell: String, rules: String, kept: String) async throws {
  let html = "<style>@media(max-width:480px){\(rules)}</style><table><tr>\(cell)</tr></table>"
  let (content, _) = try await sanitize(html) { _ in [:] }
  #expect(content.paragraphs == ["Text"])
  #expect(!content.markup.contains("Secret"))
  #expect(kept.isEmpty ? content.media.isEmpty : content.media.contains(kept), "\(content.media)")
}

/// Recorded Swift output, compared with the maintained sanitizer as described in
/// docs/research/native-message-processing.md. Compare again before recording new output.
@Test func sanitizedMarkupStaysAsComparedWithTheMaintainedReader() async throws {
  struct Case: Decodable {
    let html, text, markup, media: String
    let isRich: Bool
    let links: [[String]]
    let images: [String]
  }
  let file = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../Fixtures/reader-parity.json")
  let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: file))
  #expect(cases.count == 892)
  for expected in cases {
    let (content, _) = try await sanitize(expected.html) { _ in [:] }
    #expect(content.markup == expected.markup, "\(expected.html)")
    #expect(content.media == expected.media, "\(expected.html)")
    let body = try await readerBody(html: expected.html, text: nil)
    #expect((body.rich != nil) == expected.isRich, "\(expected.html)")
    #expect(body.plainText == expected.text, "\(expected.html)")
    #expect(content.remoteImages == expected.images, "\(expected.html)")
    let links = body.rich?.links.map { [$0.text, $0.href] } ?? []
    #expect(links == expected.links, "\(expected.html)")
  }
}

/// packages/mail-core/test/rich-reader.test.ts reads the same cases, so both clients keep one rule.
@Test func linkLabelsAreComparedAsInTheMaintainedReader() throws {
  struct Case: Decodable {
    let href, label: String
    let differs: Bool
  }
  let file = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../Fixtures/link-labels.json")
  let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: file))
  #expect(!cases.isEmpty)
  for link in cases {
    let flagged = inspect((text: link.label, href: link.href)).warnings.contains(.text)
    #expect(flagged == link.differs, "\(link.label) → \(link.href)")
  }
}

@Test func aRefusedLayoutKeepsItsVisibleText() async throws {
  let row = "<tr><td colspan=1000>Total<td colspan=1000>42 EUR<td hidden>secret</tr>"
  let body = try await readerBody(
    html: "<div style=width:600px><table>" + String(repeating: row, count: 200) + "</table></div>",
    text: nil)
  #expect(body.rich == nil)
  #expect(body.plainText.hasPrefix("Total 42 EUR\nTotal"))
  #expect(!body.plainText.contains("secret"))

  let collapsed = try await readerBody(
    html: "<p>Before</p><table><col style=visibility:collapse><tr><td>secret"
      + String(repeating: "<td colspan=1000>X", count: 40) + "</table><p>After</p>",
    text: nil)
  #expect(collapsed.rich == nil)
  #expect(collapsed.plainText.hasPrefix("Before\nX X") && collapsed.plainText.hasSuffix("After"))
  #expect(!collapsed.plainText.contains("secret"))
}

@Test func aTinyFontInANarrowBoxStaysReadable() async throws {
  let html = "<div style='width:300px'><p style='font-size:1e-300px'>Tiny</p>Text</div>"
  #expect(try await readerBody(html: html, text: nil).plainText == "Text")
}

@Test(.hangLimit)
func rawTextAndEmptyTagsReadInLinearTime() async throws {
  let title = "<title>" + String(repeating: "a ", count: 60_000) + "</title><p>Text</p>"
  #expect(try await readerBody(html: title, text: nil).plainText == "Text")
  let empty = String(repeating: "</>", count: 80_000) + "<p>Text</p>"
  #expect(try await readerBody(html: empty, text: nil).plainText == "Text")
}

// Without a doctype a table stays inside its paragraph. WebKit reads the output with one.
@Test func aTableStaysInsideItsHiddenParagraph() async throws {
  let html = "Hi<p style='visibility:hidden'><table><tr><td>Secret</td></tr></table>Secret</p>"
  #expect(
    try await sanitize(html) { _ in [:] }.0.markup
      == #"Hi<div class="paragraph" style="visibility: hidden"><table><tbody><tr><td>Secret</td>"#
      + "</tr></tbody></table>Secret</div>")
}

@Test(arguments: [("shop", "Book shop .example"), ("&#8205;", "Book.example")])
func aMissingImagesDescriptionReadsAsItsLinkLabel(alt: String, text: String) async throws {
  let html = #"<a href="https://shop.example/">Book<img src="cid:a" alt="\#(alt)">.example</a>"#
  let rich = try #require(await readerBody(html: html, text: nil).rich)
  #expect(rich.document.contains(">\(text)</a>"))
  #expect(rich.links.map(\.text) == [text])
}

@Test func aMissingImageWithoutADescriptionLeavesNoBox() async throws {
  func markup(_ image: String) async throws -> String {
    let box = "<span style='display:block;padding:70px'>\(image)</span>"
    return try await sanitize("<a href='https://shop.example/'>Line\(box)two</a>") { _ in [:] }.0
      .markup
  }
  #expect(try await markup("<img src='cid:a'>") == markup(""))
}

@Test(arguments: [
  "<body hidden><p>Secret</p>", "<body style='display:none'><p>Secret</p>",
  "<html hidden><body><p>Secret</p>", "<body style='visibility:hidden'><p>Secret</p>",
  "<body style='font-size:0'>Secret<p>Secret</p>", "<html style='font-size:0'><p>Secret</p>",
  "<div></div><body style='font-size:0'>Secret", "<p></p><html hidden>Secret",
  "<body style='font:0/0 a'>Secret", "<noframes>Secret</noframes><noembed>Secret</noembed>",
  "<span style='display:table-column'>Secret</span>",
  "<div style='font-size:0;font:16px'>Secret</div>",
  "<div style='font-size:0;font:16px/x Arial'>Secret</div>",
  "<div style='font:0 Arial;font:16px'>Secret</div>",
  "<div style='font-size:0;font:16px 123'>Secret</div>",
  "<div style='font-size:0;font:16px Arial,'>Secret</div>",
  "<div style='font-size:0;font:16px inherit'>Secret</div>",
  "<div style='font-size:0;font:16pxArial'>Secret</div>",
  "<div style='font-size:0;font:italic italic 16px Arial'>Secret</div>",
  "<div style='font-size:0;font:0x1p8 16px Arial'>Secret</div>",
  "<div style='font-size:0;font:16px&#11;Arial'>Secret</div>",
  "<div style='font-size:0;font:16px&nbsp;Arial'>Secret</div>",
  "<div style='font-size:0;font:bold&nbsp;16px Arial'>Secret</div>",
  "<div style='font-size:0;font:16px &quot;A\nB&quot;'>Secret</div>",
])
func aHiddenMessageStaysHidden(html: String) async throws {
  let body = try await readerBody(html: html, text: nil)
  #expect(body.rich == nil)
  #expect(body.plainText.isEmpty)
}

@Test(arguments: [
  ("visibility:hidden", "visibility:visible", "visibility: hidden"),
  ("font-size:0", "font-size:16px", "font-size: 0px"),
  ("font:0px Arial", "font-size:0;font:16px Arial", "font-size: 0px"),
  ("font:0px Arial", "font:bold 16px/1.5 Arial", "font-size: 0px"),
  ("font:0px Arial", "font:italic 700 16px / 1.5 &quot;A B&quot;,\n serif", "font-size: 0px"),
  ("font:0px A&nbsp;B", "font:16px A&nbsp;B", "font-size: 0px"),
  ("font:0px Arial", "font:initial", "font-size: 0px"),
])
func aHiddenBodyShowsWhatTheSenderShowsAgain(hiding: String, shown: String, box: String)
  async throws
{
  let html = "<body style='\(hiding)'>Secret<p style='\(shown)'>Shown</p>"
  let body = try await readerBody(html: html, text: nil)
  #expect(body.plainText == "Shown")
  #expect(try #require(body.rich).document.contains(#"<div style="\#(box)">Secret<p"#))
}

@Test func aBulletAloneGivesWayToThePlainText() async throws {
  let body = try await readerBody(html: "<ul><li><img src='cid:a'></li></ul>", text: "Plain")
  #expect(body.rich == nil)
  #expect(body.plainText == "Plain")
}

@Test func aClosedMessageStopsBeforeItsImages() async throws {
  let image = ReaderImage(source: "data:image/png;base64,AA==", width: 9, height: 9, bytes: 1)
  let resolved = await Task {
    var resolved = [String]()
    await #expect(throws: CancellationError.self) {
      try await readerBody(html: "<img src='cid:a'><img src='cid:b'>", text: "Plain") { id in
        resolved.append(id)
        withUnsafeCurrentTask { $0?.cancel() }
        return image
      }
    }
    return resolved
  }.value
  #expect(resolved == ["a"])
}

@Test func aListOfImagesLeavesNoTextOfItsOwn() async throws {
  let image = "<ul><li><img src='https://images.example/a'></li></ul>"
  let body = try await readerBody(html: image, text: nil)
  #expect(body.rich != nil && body.plainText.isEmpty)
  #expect(try await readableText(html: image) == nil)
}

@Test func aSendersBulletIsText() async throws {
  let html = "<a href='https://example.org/'>•</a>"
  #expect(try #require(await readerBody(html: html, text: "Plain").rich).links.map(\.text) == ["•"])
}

@Test(arguments: [
  ("width='50%'", "width: 50%"), ("width='50%' style='width:80px'", "width: 80px"),
  ("style='max-width:200px'", "max-width: 200px"),
  ("width='40' style='max-width:200px'", "max-width: 200px; width: 40px"),
  ("width='1' height='100' style='max-width:200px'", "max-width: 200px; width: 1px"),
])
func aRemoteImageKeepsItsOwnWidth(attributes: String, css: String) async throws {
  let html = "<img \(attributes) src='https://example.org/a'>"
  let rich = try #require(await readerBody(html: html, text: nil).rich)
  #expect(rich.document.contains(#"data-style="\#(css)""#))
}

@Test(arguments: [
  ("style='max-width:300px;max-height:1200px'", ""),
  ("width='600' height='90' style='width:25%;height:auto'", #" data-width="25%""#),
  ("width='600' style='width:80px'", #" data-width="80""#),
  ("width='600' style='width:125%'", #" data-width="100%""#),
  ("width='50%' height='90'", #" data-width="50%" data-height="90""#),
  ("width='1' height='80'", #" data-width="1" data-height="80""#),
  ("width='600' style='height:.4px'", #" data-width="600" data-height="1""#),
])
func aPlaceholderTakesItsImagesOwnSize(attributes: String, size: String) async throws {
  let html = "<img \(attributes) src='https://example.org/a'>"
  let rich = try #require(await readerBody(html: html, text: nil).rich)
  #expect(rich.document.contains(#"data-remote="0"\#(size) data-style="#))
}

@Test func aRemoteImagesSpacingFollowsItsOwnFont() async throws {
  let html = """
    <img src='https://example.org/a' alt='A' style='display:block;font-size:32px;margin-top:12em'>
    """
  let rich = try #require(await readerBody(html: html, text: nil).rich)
  #expect(rich.document.contains("font-size: 32px; margin-top: 0\""))
}

@Test func aBlockedImageShowsWhatItsLinkLabelSays() async throws {
  let body = try await readerBody(
    html: """
      <a href="https://bank.example/"><span style="visibility:hidden">\
      <img src="cid:a" style="visibility:visible" alt="Logo"></span> store.example</a>
      """, text: nil)
  let rich = try #require(body.rich)
  #expect(rich.links.map(\.text) == ["Logo store.example"])
  #expect(rich.document.contains(#"<span style="visibility: visible"> Logo </span>"#))
}

@Test func linksAreInspectedAndCountedAsTheScreenShowsThem() async throws {
  let image = ReaderImage(source: "data:image/png;base64,AA==", width: 4096, height: 4096, bytes: 1)
  let budget = SharedImageBudget()
  while budget.reserve(image) {}
  struct NoImages: RemoteImages {
    func image(_ url: URL) async throws(MailboxFailure) -> Data? { nil }
  }
  func reader(_ html: String) async throws -> (MessageReader, withheld: ReaderBody.Rich?) {
    let body = try await readerBody(html: html, text: nil, inline: { _ in image })
    let reader = MessageReader(
      body: body, sender: nil, transfer: { NoImages() }, validate: {})
    return (reader, budget.admit(body, holding: []).rich)
  }

  let (shop, shopWithheld) = try await reader(
    #"<a href="https://shop.example/">Open <img src="cid:a" alt="bank.example"></a>"#
      + #"<a href="https://shop.example/"><img src="cid:a" alt="bank.example"></a>"#)
  #expect(shopWithheld?.links.map(\.text) == ["Open bank.example", "bank.example"])
  #expect(
    try await shop.inspectLink(at: 0, in: shopWithheld).destination == "https://shop.example/")
  #expect(try await shop.inspectLink(at: 1, in: shopWithheld).warnings == [.text])
  // The description that takes the image's place can bring its own reason to ask.
  let (turned, turnedWithheld) = try await reader(
    #"<a href="https://shop.example/">Open <img src="cid:a" alt="&#x202E;knab"></a>"#)
  #expect(try await turned.inspectLink(at: 0).warnings.isEmpty)
  #expect(try await turned.inspectLink(at: 0, in: turnedWithheld).warnings == [.direction])

  // Only links that show something take one of the 200 places.
  let (many, manyWithheld) = try await reader(
    #"<a href="https://a.example/"><img src="cid:a"></a>"#
      + #"<a href="https://a.example/" style="font-size:0"><img src="cid:a" alt="Hidden"></a>"#
      + (1...201).map { "<a href='https://a.example/\($0)'>Label \($0)</a>" }.joined())
  #expect(
    try await many.inspectLink(at: 201, in: manyWithheld).destination == "https://a.example/200")
  for index in 0...1 {
    await #expect(throws: MailboxFailure.unavailable) {
      _ = try await many.inspectLink(at: index, in: manyWithheld)
    }
  }
  #expect(try await many.inspectLink(at: 0).destination == "https://a.example/")
  await #expect(throws: MailboxFailure.unavailable) { _ = try await many.inspectLink(at: 200) }
}

@Test func aLaterInlineImageLeavesABlockedImagesLabelReadable() async throws {
  let html = #"<img src="https://a.example/b.png" style="font-size:0" alt="Sale"><img src="cid:a">"#
  let image = ReaderImage(source: "data:image/png;base64,AA==", width: 9, height: 9, bytes: 1)
  let blocked = try await sanitize(html) { _ in [:] }.0.markup
  let shown = try await sanitize(html) { _ in [0: image] }.0.markup
  #expect(shown.hasPrefix(blocked))
}

@Test func inlineImagesKeepTheirStylesUntilTheSharedBudgetEnds() async throws {
  let image = ReaderImage(source: "data:image/png;base64,AA==", width: 4096, height: 4096, bytes: 1)
  let body = try await readerBody(
    html: #"<p><img src="cid:a" alt="A &gt; &quot;B&quot;" width="40" style="margin:4px">End</p>"#,
    text: nil, inline: { _ in image })
  let styled =
    #"alt="A &gt; &quot;B&quot;" width="40" style="margin: 4px">End</p>"#
  #expect(try #require(body.rich).document.contains(styled))
  let budget = SharedImageBudget()
  while budget.reserve(image) {}
  let admitted = budget.admit(body, holding: [])
  #expect(try #require(admitted.rich).document.contains("<p> A &gt; &quot;B&quot; End</p>"))
  // The list shows the text alone, whether the image is shown or not.
  #expect(body.preview == "End" && admitted.preview == "End")

  // The sender's font hides nothing: a withheld image shows its description, and so does the label.
  let hidden = try await readerBody(
    html: """
      <div style="visibility:hidden"><a href="https://bank.example/">\
      <img src="cid:a" style="font-size:0;visibility:visible" alt="store.example"></a></div>
      """, text: nil, inline: { _ in image })
  let withheld = try #require(budget.admit(hidden, holding: []).rich)
  let shown = #"<span style="visibility: visible"> store.example </span></a>"#
  #expect(withheld.document.contains(shown))
  #expect(withheld.links.map(\.text) == ["store.example"])

  // A withheld image without a description leaves the text around it as the label reads it.
  let bare = try await readerBody(
    html: #"<a href="https://shop.example/">Book<img src="cid:a" alt="">.example</a>"#,
    text: nil, inline: { _ in image })
  let joined = try #require(budget.admit(bare, holding: []).rich)
  #expect(joined.document.contains(">Book.example</a>"))
  #expect(joined.links.map(\.text) == ["Book.example"])

  // Without its images nothing of this message shows, so its plain alternative does.
  let picture = try await readerBody(
    html: #"<ul><li><img src="cid:a"></li></ul>"#, text: "Plain", inline: { _ in image })
  #expect(picture.rich != nil)
  #expect(budget.admit(picture, holding: []).rich == nil)

  // The reader marks a remote image that is not loaded, so the message keeps its document.
  let banner = try await readerBody(
    html: #"<img src="https://images.example/a">"#, text: "Sale ends today")
  #expect(budget.admit(banner, holding: []).rich != nil)
  // The list does not show text that the reader leaves out.
  #expect(banner.preview.isEmpty)
  let promotion = try await readerBody(
    html: #"Big<img src="https://images.example/a" alt="Promotion">sale"#, text: nil)
  #expect(promotion.preview == "Big sale")
}

@Test(arguments: [
  #"Big<img src="https://images.example/a">sale"#,
  "<span style='display:block'>Big</span><a style='display:block'>sale</a>",
  "<b>Bi</b>g <span>sa</span>le",
  "<div>Big</div>sa<div style='display:inline'>le</div>",
  "Big<span style='visibility:hidden'>separator</span>sa<span style='display:none'>x</span>le",
  "<a href='https://shop.example/'><div>Big</div>sa<div><p></p></div>le</a>",
  "<a href='https://shop.example/'>Big sa<table><tr><td></td></tr></table>le</a>",
  "Big<br style='visibility:hidden'>sale", "Big<hr style='display:inline'>sale",
]) func previewPartsWordsWhereTheReaderDoes(html: String) async throws {
  #expect(try await readerBody(html: html, text: nil).preview == "Big sale")
}

@Test(arguments: ["", "style='display:block'"])
func anImageThatShowsNothingPartsNoWords(style: String) async throws {
  let html = "In<img \(style) src='cid:missing'>voice"
  #expect(try await readerBody(html: html, text: nil).preview == "Invoice")
}

@Test func invisiblePaddingLeavesRoomForThePreview() {
  let padding = String(repeating: "\u{200B} ", count: 300)
  #expect(ReaderBody(plainText: padding + "Big  sale", rich: nil).preview == "Big sale")
  let joined = String(repeating: "\u{200B}", count: 300)
  #expect(ReaderBody(plainText: joined + "Big\(joined) sale", rich: nil).preview == "Big sale")
  // The joiners inside an emoji stay.
  #expect(ReaderBody(plainText: "👩‍💻 at work", rich: nil).preview == "👩‍💻 at work")
}

@Test(arguments: [
  ("a\nb\n\nc", ["\n"]), ("a\r\n\r\nb", ["\r\n"]), ("a\n\n\nb", ["\n\n"]), ("a\n", []),
])
func plainMessagesTightenOnlyBlankLines(plain: String, blanks: [String]) {
  let text = paragraphed(plain)
  #expect(String(text.characters) == plain)
  let tightened = text.runs.filter { $0.lineHeight != nil }
  #expect(tightened.map { String(text.characters[$0.range]) } == blanks)
}

@Test(arguments: [
  ("<div style=\"font-family:Arial;line-height:normal\">Order 12<br>34 Main St</div>", 1),
  ("<div style=\"font-family:Arial;line-height:normal\">Order 12<br><br>34 Main St</div>", 2),
  ("<div style=\"font-family:Arial;font-size:150px\">Order 12<br>34 Main St</div>", 1),
  ("<pre style=\"font-family:Arial;line-height:normal\">Order 12\n34 Main St</pre>", 0),
])
func aSenderFontKeepsItsLineBreaks(html: String, breaks: Int) async throws {
  let body = try await readerBody(html: html, text: nil)
  #expect(body.plainText.split(whereSeparator: \.isNewline) == ["Order 12", "34 Main St"])
  #expect(try #require(body.rich).document.components(separatedBy: "<br").count == breaks + 1)
}
