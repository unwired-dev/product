import libxml2

/// Keep the SDK parser's pointers inside the lifetime of a single, bounded document.
enum HTML {
  case text(String)
  case element(String, [String: String], [HTML])

  static func parse(_ source: String, textOnly: Bool = false) throws -> [HTML] {
    guard !source.isEmpty, source.utf8.count <= 256 * 1024, !source.utf8.contains(0),
      let context = htmlNewParserCtxt()
    else { throw Refused() }
    defer { htmlFreeParserCtxt(context) }

    let options =
      HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue
      | HTML_PARSE_NOWARNING.rawValue | HTML_PARSE_IGNORE_ENC.rawValue
      | HTML_PARSE_NODEFDTD.rawValue
    guard
      let document = htmlCtxtReadMemory(
        context, source, Int32(source.utf8.count), nil, "UTF-8", Int32(options))
    else { throw Refused() }
    defer { xmlFreeDoc(document) }
    // Outlook's Office tags (e.g. <o:p>) can mark the document malformed.
    // Only the plain text fallback may use the recovered tree.
    guard textOnly || context.pointee.wellFormed != 0 else { throw Refused() }

    var remaining = 10_000
    func copy(_ first: xmlNodePtr?, depth: Int) throws -> [HTML] {
      var result: [HTML] = []
      var next = first
      while let node = next?.pointee {
        guard depth <= 64, remaining > 0 else { throw Refused() }
        remaining -= 1
        next = node.next
        switch node.type {
        case XML_TEXT_NODE:
          if let content = node.content { result.append(.text(String(cString: content))) }
        case XML_ELEMENT_NODE:
          let tag = String(cString: node.name)
          if textOnly
            && [
              "head", "script", "style", "title", "iframe", "object", "form", "template",
              "svg", "math", "img",
            ].contains(tag)
          {
            continue
          }
          var attributes: [String: String] = [:]
          var attribute = node.properties
          while let property = attribute?.pointee {
            let name = String(cString: property.name)
            let value = property.children?.pointee
            guard value?.next == nil else { throw Refused() }
            attributes[name] = value?.content.map { String(cString: $0) } ?? ""
            attribute = property.next
          }
          result.append(.element(tag, attributes, try copy(node.children, depth: depth + 1)))
        case XML_COMMENT_NODE, XML_DTD_NODE:
          continue
        default:
          throw Refused()
        }
      }
      return result
    }
    return try copy(document.pointee.children, depth: 0)
  }

  struct Refused: Error {}
}
