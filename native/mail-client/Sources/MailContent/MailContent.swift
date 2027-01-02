import CryptoKit
import Foundation
import MailDomain

/// Only references surviving the entire sanitizer may resolve an image. Throws only when cancelled.
package nonisolated(nonsending) func readerBody(
  html: String?, text: String?, inline: (String) -> ReaderImage? = { _ in nil }
) async throws -> ReaderBody {
  let plain = text.flatMap { $0.utf8.count <= 256 * 1024 && hasVisibleText($0) ? $0 : nil }
  var sanitized: (SanitizedHTML, [Int: ReaderImage])?
  if let html {
    sanitized = try? await sanitize(html) { references in
      var images: [Int: ReaderImage] = [:]
      var resolved: [String: ReaderImage] = [:]
      var attempted = Set<String>()
      var display = ImageBudget()
      for (index, id) in references.enumerated() where !Task.isCancelled {
        if attempted.count < 20, attempted.insert(id).inserted { resolved[id] = inline(id) }
        if let image = resolved[id], display.reserve(image) { images[index] = image }
      }
      return images
    }
  }
  try Task.checkCancellation()
  guard let (content, images) = sanitized,
    content.hasText || !content.remoteImages.isEmpty || !images.isEmpty
  else {
    // A refused layout, such as a very wide table, still leaves its text.
    if plain == nil, let html, let readable = try await readableText(html: html) {
      var body = ReaderBody(plainText: readable.text, rich: nil)
      body.onlyDescribes = readable.describes
      body.isFlattened = true
      return body
    }
    return ReaderBody(plainText: plain ?? "", rich: nil)
  }
  let style = """
    :root{color-scheme:light dark}body{margin:0;font:15px/22px -apple-system;color:#262626;overflow-wrap:break-word;-webkit-text-size-adjust:100%}
    @media(prefers-color-scheme:dark){body{background:#1e1e1e;color:#ddd}}
    p,.paragraph{margin:0 0 14px}
    @supports(-webkit-touch-callout:none){body{font:-apple-system-body;line-height:1.47}p,.paragraph{margin-bottom:16px}}
    @media(max-device-width:600px){body{line-height:1.294}p,.paragraph{margin-bottom:10px}}
    @media screen{
    [data-remote]:not(img){display:inline-flex;flex-direction:column;align-items:center;justify-content:center;gap:6px;box-sizing:border-box;max-width:100%;overflow:clip;vertical-align:top;padding:2px 6px;border-radius:10px;background:rgba(0,0,0,.05);color:#4f4f54;font:11px/14px -apple-system;text-align:center}
    a [data-remote]:not(img){text-decoration:underline}
    [data-remote]:empty:not([data-small])::after{content:var(--image-label)}
    [data-remote][data-large]:not(img)::before{content:"";flex:0 1 21px;width:27px;background:currentColor;-webkit-mask:var(--image-icon) center/contain no-repeat}
    @media(prefers-color-scheme:dark){[data-remote]:not(img){background:rgba(255,255,255,.06);color:#b0b0b5}}
    @supports(-webkit-touch-callout:none){
    [data-remote]:not(img){font:-apple-system-footnote}
    [data-remote][data-large]:not(img)::before{-webkit-mask-size:auto 117%}
    @media(max-device-width:600px){[data-remote]:not(img){line-height:1.08}[data-remote][data-large]:not(img)::before{flex-basis:18px;width:23px}}
    @media(min-device-width:601px){[data-remote]:not(img){border-radius:11.5px}}
    }}
    @media print{@supports not (-webkit-touch-callout:none){[data-remote]:not(:empty)::before,[data-remote]:not(:empty)::after{content:" "}}}
    *{text-decoration-color:currentColor!important;text-decoration-thickness:auto!important}
    a{color:#3a3d44;text-decoration-line:underline}.link-underline{text-decoration:underline}.link-cell a{color:inherit}
    @media(prefers-color-scheme:dark){a{color:#c8cbd2}}
    img{max-width:100%;height:auto}table{max-width:100%}pre{white-space:pre-wrap}
    \(content.media)
    .link-cell{text-indent:0!important;letter-spacing:normal!important;line-height:normal!important;max-width:none!important;max-height:none!important}
    .link-cell *{margin:0!important;text-indent:0!important;vertical-align:baseline!important;letter-spacing:normal!important;line-height:normal!important;width:auto!important;height:auto!important;max-width:none!important;max-height:none!important}
    """
  let digest = Data(SHA256.hash(data: Data(style.utf8))).base64EncodedString()
  let document = """
    <!doctype html><html><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; base-uri 'none'; form-action 'none'; style-src 'sha256-\(digest)'; style-src-attr 'unsafe-inline'">
    <meta name="referrer" content="no-referrer">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <style>\(style)</style>
    </head><body>\(content.markup)</body></html>
    """
  var body = ReaderBody(
    plainText: plain ?? content.paragraphs.joined(separator: "\n"),
    rich: .init(
      document: document, links: content.links, remoteImages: content.remoteImages,
      inlineImages: images, text: content.words, hasText: content.hasText)
  )
  body.isFlattened = plain == nil
  return body
}

func escaped(_ text: String) -> String {
  text.replacing(scalar: "&", with: "&amp;").replacing(scalar: "<", with: "&lt;")
    .replacing(scalar: ">", with: "&gt;")
}

func remoteImage(_ src: String) -> String? {
  guard src.utf8.allSatisfy({ (33...126).contains($0) }), var url = destination(src),
    url.scheme?.lowercased() == "https", url.user == nil, url.password == nil
  else { return nil }
  url.scheme = "https"
  url.encodedHost = url.encodedHost?.lowercased()
  if url.port == 443 { url.port = nil }
  if url.percentEncodedPath.isEmpty { url.path = "/" }
  url.fragment = nil
  return url.string
}

func destination(_ raw: String) -> URLComponents? {
  guard !raw.utf8.contains(UInt8(ascii: "\\")),
    let url = URLComponents(string: raw, encodingInvalidCharacters: false) ?? repaired(raw)
  else { return nil }
  switch url.scheme?.lowercased() {
  case "mailto", "tel":
    guard !url.path.isEmpty else { return nil }
  case "https", "http":
    guard let host = url.encodedHost, !host.isEmpty, !host.contains("%"),
      url.rangeOfPort == nil || (1...65535).contains(url.port ?? 0)
    else { return nil }
  default:
    return nil
  }
  return url
}

/// Senders leave spaces, `|`, stray `%` and accents unencoded. This encodes them after the host and
/// writes an international host in Punycode; Foundation would also encode the valid escapes again.
private func repaired(_ raw: String) -> URLComponents? {
  guard
    let parts = raw.wholeMatch(
      of: #/([a-zA-Z]+:(?:\/\/[^\/?#]*)?)([^#]*)(#.*)?/#.dotMatchesNewlines())
  else { return nil }
  let legal = CharacterSet(charactersIn: "!"..."~")
    .subtracting(CharacterSet(charactersIn: "\"<>[]\\^`{|}#"))
  func encoded(_ text: Substring) -> String {
    text.replacing(#/%(?![0-9A-Fa-f]{2})/#, with: "%25")
      .addingPercentEncoding(withAllowedCharacters: legal) ?? ""
  }
  let fragment = parts.3.map { "#" + encoded($0.dropFirst()) } ?? ""
  return URLComponents(
    string: parts.1 + encoded(parts.2) + fragment, encodingInvalidCharacters: true
  )?.string.flatMap { URLComponents(string: $0, encodingInvalidCharacters: false) }
}

package func printedMessage(_ message: InboxMessage, body: ReaderBody) -> String {
  let heading = """
    <header><h1>\(escaped(message.subject))</h1>
    <p>\(escaped(message.sender)) &lt;\(escaped(message.address))&gt;<br>\(escaped(message.receivedAt))</p></header>
    """
  // Paper has no placeholder for a remote image, so the plain text prints where nothing else would.
  if let rich = body.rich,
    rich.hasText || !rich.inlineImages.isEmpty || !hasVisibleText(body.plainText),
    let tag = rich.document.range(of: "<body>")
  {
    return rich.document[..<tag.upperBound] + heading + rich.document[tag.upperBound...]
  }
  return "<!doctype html><meta charset=\"utf-8\">" + heading + "<pre>" + escaped(body.plainText)
    + "</pre>"
}
