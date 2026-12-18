import CryptoKit
import Foundation
import MailDomain

private func hidesText(_ style: String) -> Bool {
  let css = style.lowercased().replacing(#/\/\*[\s\S]*?\*\//#, with: "")
  for declaration in css.split(separator: ";") {
    if declaration.prefixMatch(
      of: #/\s*(display\s*:\s*none|visibility\s*:\s*(hidden|collapse)|mso-hide\s*:\s*all)/#) != nil
    {
      return true
    }
    guard let property = declaration.prefixMatch(of: #/\s*(?:font-size|opacity)\s*:\s*/#) else {
      continue
    }
    let value = declaration[property.range.upperBound...]
    // Units and percentages preserve the sign. Never evaluate CSS functions.
    if value.contains("(") || value.contains("\\") { return true }
    if let number = value.prefixMatch(
      of: #/[+-]?(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)(?:e[+-]?[0-9]+)?/#),
      let amount = Double(number.output), amount <= 0
    {
      return true
    }
  }
  return false
}

/// Graph can supply only HTML. Keep ordinary styled text when rich rendering
/// refuses it, without admitting links, images or markup from that alternative.
package func plainHTMLText(_ html: String) -> String? {
  guard let nodes = try? HTML.parse(html, textOnly: true) else { return nil }
  var reader = Reader()
  func visit(_ nodes: [HTML]) {
    for node in nodes {
      switch node {
      case .text(let value): reader.appendText(value)
      case .element(let tag, let attributes, let children):
        guard attributes["hidden"] == nil else { continue }
        if let style = attributes["style"], hidesText(style) { continue }
        let block = ["br", "hr", "p", "div", "li", "tr", "td", "blockquote", "h1", "h2", "h3"]
          .contains(tag)
        if block { reader.appendBreak() }
        visit(children)
        if block { reader.appendBreak() }
      }
    }
  }
  visit(nodes)
  let text = reader.text.trimmingCharacters(in: .whitespacesAndNewlines)
  return hasVisibleText(text) ? text : nil
}

/// Only references surviving the entire sanitizer may resolve an image.
package func readerBody(
  html: String?, text: String?, inline: (String) -> ReaderImage? = { _ in nil }
) -> ReaderBody {
  let plain = text.flatMap { $0.utf8.count <= 256 * 1024 && hasVisibleText($0) ? $0 : nil }
  var reader = Reader()
  guard let html, let nodes = try? HTML.parse(html),
    (try? reader.render(nodes)) != nil
  else { return ReaderBody(plainText: plain ?? "", rich: nil) }

  var images: [Int: ReaderImage] = [:]
  var resolved: [String: ReaderImage] = [:]
  var attempted = Set<String>()
  var display = ImageBudget()
  for (index, slot) in reader.inline.enumerated() {
    if attempted.count < 20, attempted.insert(slot.id).inserted {
      resolved[slot.id] = inline(slot.id)
    }
    if let image = resolved[slot.id], display.reserve(image) {
      images[index] = image
      reader.markup[slot.position] = "<img src=\"\(image.source)\" alt=\"\(slot.alt)\">"
    }
  }
  guard hasVisibleText(reader.text) || !reader.images.isEmpty || !images.isEmpty else {
    return ReaderBody(plainText: plain ?? "", rich: nil)
  }
  let style = """
    :root{color-scheme:light dark}body{margin:0;font:15px/22px -apple-system;color:#262626;overflow-wrap:anywhere}
    @media(prefers-color-scheme:dark){body{background:#1e1e1e;color:#ddd}}
    p{margin:0 0 14px}
    @supports(-webkit-touch-callout:none){body{font:-apple-system-body;line-height:1.47}p{margin-bottom:16px}}
    @media(max-device-width:600px){body{line-height:1.294}p{margin-bottom:10px}}
    @media screen{@supports(-webkit-touch-callout:none){
    [data-remote]:not(:has(img)){display:inline-flex;flex-direction:column;align-items:center;justify-content:center;gap:6px;box-sizing:border-box;max-width:100%;overflow:clip;vertical-align:top;padding:2px 6px;border-radius:10px;background:rgba(0,0,0,.05);color:#4f4f54;font:-apple-system-footnote;text-align:center}
    [data-remote]:empty:not([data-small])::after{content:var(--image-label)}
    [data-remote][data-large]:not(:has(img))::before{content:"";flex:0 1 18px;width:23px;background:currentColor;-webkit-mask:var(--image-icon) center/auto 117% no-repeat}
    @media(max-device-width:600px){[data-remote]:not(:has(img)){line-height:1.08}}
    @media(min-device-width:601px){[data-remote]:not(:has(img)){border-radius:11.5px}[data-remote][data-large]:not(:has(img))::before{flex-basis:21px;width:27px}}
    @media(prefers-color-scheme:dark){[data-remote]:not(:has(img)){background:rgba(255,255,255,.06);color:#b0b0b5}}
    }}
    """
  let digest = Data(SHA256.hash(data: Data(style.utf8))).base64EncodedString()
  let document = """
    <!doctype html><html><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; base-uri 'none'; form-action 'none'; style-src 'sha256-\(digest)'">
    <meta name="referrer" content="no-referrer">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <style>\(style)</style>
    </head><body>\(reader.markup.joined())</body></html>
    """
  return ReaderBody(
    plainText: plain ?? reader.text.trimmingCharacters(in: .whitespacesAndNewlines),
    rich: .init(
      document: document, links: reader.links, remoteImages: reader.images, inlineImages: images)
  )
}

func escaped(_ text: String) -> String {
  text.replacingOccurrences(of: "&", with: "&amp;", options: .literal)
    .replacingOccurrences(of: "<", with: "&lt;", options: .literal)
    .replacingOccurrences(of: ">", with: "&gt;", options: .literal)
}

private let htmlWhitespace = CharacterSet(charactersIn: " \t\n\r\u{C}")

private struct Reader {
  var breaks = 0
  var text = ""
  var markup: [String] = []
  typealias Run = ReaderBody.Rich.Run
  var runs: [Run]?
  var links: [(runs: [Run], href: String)] = []
  var images: [String] = []
  var inline: [(id: String, position: Int, alt: String)] = []

  mutating func appendText(_ value: String, remote: Int? = nil) {
    runs?.append((nil, remote, value))
    if hasVisibleText(value) { breaks = 0 }
    text += value.components(separatedBy: .newlines).joined(separator: " ")
    markup.append(escaped(value))
  }

  mutating func appendBreak(_ tag: String? = nil) {
    guard breaks < 4 else { return }
    if let tag {
      markup.append("<\(tag)>")
    } else if text.isEmpty || text.hasSuffix("\n") {
      return
    }
    breaks += 1
    text += "\n"
  }

  mutating func render(_ nodes: [HTML], inLink: Bool = false) throws {
    for node in nodes {
      switch node {
      case .text(let value):
        appendText(value)
      case .element(let name, let attributes, let children):
        if attributes["hidden"] != nil { continue }
        // Never guess a label or a tracking pixel's visibility from unqualified CSS.
        guard attributes["style"] == nil else { throw HTML.Refused() }
        switch name {
        case "script", "title", "meta", "base", "link", "iframe", "object", "form":
          continue
        case "html", "head", "body", "small":
          try render(children, inLink: inLink)
        case "b", "strong", "em", "i", "u", "s", "span", "code":
          markup.append("<\(name)>")
          try render(children, inLink: inLink)
          markup.append("</\(name)>")
        case "p", "div", "blockquote", "ul", "ol", "li", "table", "thead", "tbody", "tfoot",
          "tr", "th", "td", "h1", "h2", "h3", "h4", "h5", "h6":
          guard !inLink else { throw HTML.Refused() }
          appendBreak()
          markup.append("<\(name)>")
          try render(children, inLink: inLink)
          markup.append("</\(name)>")
          appendBreak()
        case "br", "hr":
          guard !inLink else { throw HTML.Refused() }
          appendBreak(name)
        case "a":
          guard !inLink else { throw HTML.Refused() }
          runs = []
          let position = markup.endIndex
          markup.append("")
          try render(children, inLink: true)
          let label = runs ?? []
          runs = nil
          if links.count < 200, label.contains(where: { hasVisibleText($0.text) }),
            let href = attributes["href"]?.trimmingCharacters(in: htmlWhitespace),
            destination(href) != nil
          {
            markup[position] = "<a data-link=\"\(links.count)\">"
            markup.append("</a>")
            links.append((label, href))
          }
        case "img":
          image(attributes)
        default:
          throw HTML.Refused()
        }
      }
    }
  }

  mutating func image(_ attributes: [String: String]) {
    let alt = attributes["alt"] ?? ""
    let dimensions = [attributes["width"], attributes["height"]].compactMap { $0 }
    let pixels = dimensions.compactMap { Int($0) }
    guard !pixels.contains(where: { $0 <= 1 }) else { return }
    guard pixels.count == dimensions.count,
      let src = attributes["src"]?.trimmingCharacters(in: htmlWhitespace)
    else {
      appendText(alt)
      return
    }
    if src.prefix(4).lowercased() == "cid:",
      let id = String(src.dropFirst(4)).removingPercentEncoding,
      !id.isEmpty, id.utf16.count <= 998, !id.contains(where: \.isWhitespace)
    {
      let label = escaped(alt).replacingOccurrences(of: "\"", with: "&quot;", options: .literal)
      runs?.append((inline.count, nil, alt))
      inline.append((id, markup.count, label))
      markup.append(escaped(alt))
      text += alt
      return
    } else if let reference = remoteImage(src) {
      let size = ["width", "height"].compactMap { name in
        attributes[name].flatMap { Int($0) }.map { " data-\(name)=\"\($0)\"" }
      }
      markup.append("<span data-remote=\"\(images.count)\"\(size.joined())>")
      images.append(reference)
    } else {
      appendText(alt)
      return
    }
    appendText(alt, remote: images.count - 1)
    markup.append("</span>")
  }
}

private func remoteImage(_ src: String) -> String? {
  guard src.utf8.allSatisfy({ (33...126).contains($0) }), var url = destination(src),
    url.scheme?.lowercased() == "https", url.user == nil, url.password == nil
  else { return nil }
  url.scheme = "https"
  url.percentEncodedHost = url.percentEncodedHost?.lowercased()
  if url.port == 443 { url.port = nil }
  if url.percentEncodedPath.isEmpty { url.path = "/" }
  url.fragment = nil
  return url.string
}

private func destination(_ raw: String) -> URLComponents? {
  guard !raw.utf8.contains(UInt8(ascii: "\\")),
    let url = URLComponents(string: raw, encodingInvalidCharacters: false)
  else { return nil }
  switch url.scheme?.lowercased() {
  case "mailto", "tel":
    guard !url.path.isEmpty else { return nil }
  case "https", "http":
    guard let host = url.percentEncodedHost, !host.isEmpty, !host.contains("%"),
      url.rangeOfPort == nil || (1...65535).contains(url.port ?? 0)
    else { return nil }
  default:
    return nil
  }
  return url
}

package func printedMessage(_ message: InboxMessage, body: ReaderBody) -> String {
  let heading = """
    <header><h1>\(escaped(message.subject))</h1>
    <p>\(escaped(message.sender)) &lt;\(escaped(message.address))&gt;<br>\(escaped(message.receivedAt))</p></header>
    """
  if let rich = body.rich, let tag = rich.document.range(of: "<body>") {
    return rich.document[..<tag.upperBound] + heading + rich.document[tag.upperBound...]
  }
  return "<!doctype html><meta charset=\"utf-8\">" + heading + "<pre>" + escaped(body.plainText)
    + "</pre>"
}
