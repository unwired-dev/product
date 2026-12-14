import Foundation
import MailDomain

/// The caller selects the cached Gmail alternatives and owns consent and presentation.
package func readerBody(html: String?, text: String?) -> ReaderBody {
  let plain = text.flatMap { $0.utf8.count <= 256 * 1024 && visible($0) ? $0 : nil }
  var reader = Reader()
  guard let html, let nodes = try? HTML.parse(html),
    (try? reader.render(nodes)) != nil, visible(reader.text) || !reader.images.isEmpty
  else { return ReaderBody(plainText: plain ?? "", rich: nil) }

  let document = """
    <!doctype html><html><head><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; base-uri 'none'; form-action 'none'">
    <meta name="referrer" content="no-referrer">
    <meta name="viewport" content="width=device-width, initial-scale=1">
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

private struct Reader {
  static let inline: Set = ["b", "strong", "em", "i", "u", "s", "span", "code", "small"]
  var text = ""
  var markup: [String] = []
  var links: [(text: String, href: String)] = []
  var images: [String] = []

  mutating func render(_ nodes: [HTML], inLink: Bool = false) throws {
    for node in nodes {
      switch node {
      case .text(let value):
        text += value
        markup.append(escaped(value))
      case .element(let name, let attributes, let children):
        if attributes["hidden"] != nil { continue }
        // Never guess a label or a tracking pixel's visibility from unqualified CSS.
        guard attributes["style"] == nil else { throw HTML.Refused() }
        switch name {
        case "script", "title", "meta", "base", "link", "iframe", "object", "form":
          continue
        case "html", "head", "body":
          try render(children, inLink: inLink)
        case _ where Self.inline.contains(name):
          markup.append("<\(name)>")
          try render(children, inLink: inLink)
          markup.append("</\(name)>")
        case "p", "div", "blockquote", "ul", "ol", "li", "table", "thead", "tbody", "tfoot",
          "tr", "th", "td", "h1", "h2", "h3", "h4", "h5", "h6":
          guard !inLink else { throw HTML.Refused() }
          if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
          markup.append("<\(name)>")
          try render(children, inLink: inLink)
          markup.append("</\(name)>")
          if !text.hasSuffix("\n") { text += "\n" }
        case "br", "hr":
          guard !inLink else { throw HTML.Refused() }
          text += "\n"
          markup.append("<\(name)>")
        case "a":
          guard !inLink else { throw HTML.Refused() }
          let start = text.utf8.count
          let position = markup.endIndex
          markup.append("")
          try render(children, inLink: true)
          let label = String(decoding: text.utf8.dropFirst(start), as: UTF8.self)
          if links.count < 200, visible(label), let href = attributes["href"],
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
    for key in ["width", "height"] {
      if let value = attributes[key], (Int(value) ?? 0) <= 1 { return }
    }
    text += alt
    guard let src = attributes["src"], let reference = remoteImage(src) else {
      markup.append(escaped(alt))
      return
    }
    markup.append("<span data-remote=\"\(images.count)\">\(escaped(alt))</span>")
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
  if url.path.isEmpty { url.path = "/" }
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
      (1...65535).contains(url.port ?? 443)
    else { return nil }
  default:
    return nil
  }
  return url
}
