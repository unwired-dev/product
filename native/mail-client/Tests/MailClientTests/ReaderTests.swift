import MailContent
import MailDomain
import SwiftUI
import Testing

@testable import MailPresentation

@Test func cachedReaderKeepsDestinationsOutsideTheDocument() throws {
  let body = readerBody(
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
  #expect(rich.document.contains(#"<a data-link="0"><b>Bank</b> suffix</a>"#))
  #expect(rich.document.contains(#"<span data-remote="0">Photo</span>"#))
  #expect(
    rich.document.contains(#"<span data-remote="1" data-width="600" data-height="180"></span>"#))
  for forbidden in ["<img", "href=", "src=", "example", "secret", "bad()", "42"] {
    #expect(!rich.document.contains(forbidden))
  }
}

@Test func markupIsEscapedBeforeACombiningMark() throws {
  let mark = "\u{301}"
  let image = ReaderImage(source: "data:image/png;base64,AA==", width: 1, height: 1, bytes: 1)
  let body = readerBody(
    html:
      "<p>&lt;\(mark)b&gt;\(mark)&amp;\(mark)</p><img src='cid:a' alt='&quot;\(mark) onload=x'>",
    text: nil, inline: { _ in image })
  let document = try #require(body.rich).document
  #expect(document.contains("&lt;\(mark)b&gt;\(mark)&amp;\(mark)"))
  #expect(document.unicodeScalars.contains("&quot;\(mark) onload=x".unicodeScalars))
}

@Test func spacersResetOnlyForVisibleContent() throws {
  let body = readerBody(
    html: "<div>A<br><hr><br><br>&#8203;<span hidden>B</span><br><hr>C<br>D</div>", text: nil)
  let rich = try #require(body.rich)
  #expect(rich.document.contains("A<br><hr><br><br>\u{200B}C<br>D"))
  #expect(body.plainText == "A\n\n\n\n\u{200B}C\nD")
}

@Test func htmlOnlyFallbackKeepsTextBeyondTheLinkBudget() throws {
  let body = readerBody(
    html: (0...200).map { "<p><a href='https://example.org/\($0)'>Label \($0)</a></p>" }.joined(),
    text: nil)
  let rich = try #require(body.rich)
  #expect(rich.links.count == 200)
  #expect(rich.document.contains("<p>Label 200</p>"))
  #expect(body.plainText.hasSuffix("Label 199\nLabel 200"))
}

@Test func unsupportedOrExcessiveHTMLDiscardsTheWholePresentation() {
  let prefix = "<a href='https://example.org'>Start</a><img src='https://example.org/image'>"
  for suffix in [
    "<div></a>", "<svg onload='bad()'></svg>", "<style>p{display:none}</style>",
    "<p style='opacity:calc(1/**/-/**/1)'>Hidden?</p>", "\u{0}",
    String(repeating: "<div>", count: 65), String(repeating: "<br>", count: 10_000),
    String(repeating: "č", count: 131_072),
  ] {
    let body = readerBody(html: prefix + suffix, text: "<img src='plain'>")
    #expect(body.rich == nil)
    #expect(body.plainText == "<img src='plain'>")
  }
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
