import CryptoKit
import Foundation
import MailDomain

/// The caller selects the cached Gmail alternatives and owns consent and presentation.
package func readerBody(html: String?, text: String?) -> ReaderBody {
  let plain = text.flatMap { $0.utf8.count <= 256 * 1024 && visible($0) ? $0 : nil }
  var reader = Reader()
  guard let html, let nodes = try? HTML.parse(html),
    (try? reader.render(nodes)) != nil, visible(reader.text) || !reader.images.isEmpty
  else { return ReaderBody(plainText: plain ?? "", rich: nil) }

  let style = """
    :root{color-scheme:light dark}body{margin:0;font:15px/22px -apple-system;color:#262626;overflow-wrap:anywhere}
    @media(prefers-color-scheme:dark){body{background:#1e1e1e;color:#ddd}}
    p{margin:0 0 14px}
    @supports(-webkit-touch-callout:none){body{font:-apple-system-body;line-height:1.47}p{margin-bottom:16px}}
    @media(max-device-width:600px){body{line-height:1.294}p{margin-bottom:10px}}
    """
  let digest = Data(SHA256.hash(data: Data(style.utf8))).base64EncodedString()
  let document = """
    <!doctype html><html><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; base-uri 'none'; form-action 'none'; style-src 'sha256-\(digest)'">
    <meta name="referrer" content="no-referrer">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <style>\(style)</style>
    </head><body>\(reader.markup.joined())</body></html>
    """
  return ReaderBody(
    plainText: plain ?? reader.text.trimmingCharacters(in: .whitespacesAndNewlines),
    rich: .init(document: document, links: reader.links, remoteImages: reader.images))
}

private func visible(_ text: String) -> Bool {
  text.unicodeScalars.contains {
    !$0.properties.isWhitespace && $0.properties.generalCategory != .format
      && $0.properties.generalCategory != .nonspacingMark
      && $0.properties.generalCategory != .control
  }
}

private func escaped(_ text: String) -> String {
  text.replacingOccurrences(of: "&", with: "&amp;", options: .literal)
    .replacingOccurrences(of: "<", with: "&lt;", options: .literal)
    .replacingOccurrences(of: ">", with: "&gt;", options: .literal)
}

private let htmlWhitespace = CharacterSet(charactersIn: " \t\n\r\u{C}")

private struct Reader {
  var breaks = 0
  var text = ""
  var markup: [String] = []
  var links: [(text: String, href: String)] = []
  var images: [String] = []

  mutating func appendText(_ value: String) {
    if visible(value) { breaks = 0 }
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
          let start = text.utf8.count
          let position = markup.endIndex
          markup.append("")
          try render(children, inLink: true)
          let label = String(decoding: text.utf8.dropFirst(start), as: UTF8.self)
          if links.count < 200, visible(label),
            let href = attributes["href"]?.trimmingCharacters(in: htmlWhitespace),
            destination(href) != nil
          {
            markup[position] = "<a data-link=\"\(links.count)\">"
            markup.append("</a>")
            links.append((label.split(whereSeparator: \.isWhitespace).joined(separator: " "), href))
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
      let src = attributes["src"]?.trimmingCharacters(in: htmlWhitespace),
      let reference = remoteImage(src)
    else {
      appendText(alt)
      return
    }
    markup.append("<span data-remote=\"\(images.count)\">")
    appendText(alt)
    markup.append("</span>")
    images.append(reference)
  }
}

private func remoteImage(_ src: String) -> String? {
  guard var url = destination(src),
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
