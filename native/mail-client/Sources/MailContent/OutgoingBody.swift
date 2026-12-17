import Foundation
import MailDomain

private func attribute(_ value: String) -> String {
  escaped(value).replacingOccurrences(of: "\"", with: "&quot;", options: .literal)
}

private func html(_ span: Draft.Span) -> String {
  var text = escaped(span.text)
  if let image = span.image {
    let width = span.width.map { " width=\"\($0)\"" } ?? ""
    text = "<img src=\"cid:\(image.id)@unwired.invalid\" alt=\"\(attribute(image.name))\"\(width)>"
  }
  for mark in (span.marks ?? []).reversed() {
    let tag =
      switch mark {
      case .bold: "strong"
      case .italic: "em"
      case .underline: "u"
      case .strikethrough: "s"
      case .code: "code"
      }
    let style = mark == .code && span.font != nil ? " style=\"font-family:inherit\"" : ""
    text = "<\(tag)\(style)>\(text)</\(tag)>"
  }
  let styles = [
    span.color.map { "color:" + $0 }, span.background.map { "background-color:" + $0 },
    span.font.map { "font-family:" + $0 }, span.size.map { "font-size:\($0)px" },
  ].compactMap(\.self).joined(separator: ";")
  return styles.isEmpty ? text : "<span style=\"\(attribute(styles))\">\(text)</span>"
}

private func render(_ spans: [Draft.Span]) -> (plain: String, markup: String) {
  var plain = "", markup = ""
  var rest = spans[...]
  while let first = rest.first {
    let run = rest.prefix { $0.link == first.link }
    let shown = run.map { $0.image.map { "[\($0.name)]" } ?? $0.text }.joined()
    let inner = run.map(html).joined()
    plain += shown
    if let link = first.link {
      if shown != link { plain += " <\(link)>" }
      markup += "<a href=\"\(attribute(link))\">\(inner)</a>"
    } else {
      markup += inner
    }
    rest = rest.dropFirst(run.count)
  }
  return (plain, markup)
}

private func render(_ blocks: [Draft.Block]) -> (plain: String, markup: String) {
  var lines = [String](), markup = ""
  var lists = [(indent: Int, tag: String, count: Int)]()
  func close(to depth: Int) {
    while lists.count > depth {
      let list = lists.removeLast()
      if list.count > 0 { markup += "</li>" }
      markup += "</\(list.tag)>"
    }
  }
  for (index, block) in blocks.enumerated() {
    let (text, inner) = render(block.spans ?? [])
    let style = block.align.map { " style=\"text-align:\($0.rawValue)\"" } ?? ""
    if block.kind == .bulleted || block.kind == .numbered {
      // Only earlier, less indented items can be parents. Keep the source
      // level so equally indented siblings stay together after a skipped level.
      let indent = block.indent ?? 0
      let depth = lists.prefix { $0.indent < indent }.count
      let tag = block.kind == .numbered ? "ol" : "ul"
      let sibling = depth < lists.count && lists[depth].indent == indent && lists[depth].tag == tag
      close(to: sibling ? depth + 1 : depth)
      if lists.count == depth {
        lists.append((indent, tag, 0))
        markup += "<\(tag)>"
      }
      if lists[depth].count > 0 { markup += "</li>" }
      lists[depth].count += 1
      markup += "<li\(style)>\(inner)"
      let prefix = tag == "ol" ? "\(lists[depth].count). " : "- "
      lines.append(String(repeating: "  ", count: depth) + prefix + text)
      continue
    }
    close(to: 0)
    if let rows = block.rows {
      markup += "<table><tbody>"
      for row in rows {
        markup += "<tr>"
        var cells = [String]()
        for cell in row {
          let body = render(cell.blocks)
          let tag = cell.header == true ? "th" : "td"
          let style = cell.header == true ? " style=\"font-weight:normal;text-align:left\"" : ""
          let columns = cell.columns.map { " colspan=\"\($0)\"" } ?? ""
          let rows = cell.rows.map { " rowspan=\"\($0)\"" } ?? ""
          markup += "<\(tag)\(style)\(columns)\(rows)>\(body.markup)</\(tag)>"
          cells.append(body.plain)
        }
        lines.append(cells.joined(separator: "\t"))
        markup += "</tr>"
      }
      markup += "</tbody></table>"
      continue
    }
    lines.append(block.kind == .quote ? "> " + text : text)
    let opens = index == 0 || blocks[index - 1].kind != block.kind
    let ends = index + 1 == blocks.count || blocks[index + 1].kind != block.kind
    if block.kind == .code {
      markup += (opens ? "<pre><code>" : "\n") + inner
      if ends { markup += "</code></pre>" }
    } else {
      if block.kind == .quote && opens { markup += "<blockquote>" }
      let tag =
        switch block.kind {
        case .heading1: "h1"
        case .heading2: "h2"
        case .heading3: "h3"
        default: "p"
        }
      markup += "<\(tag)\(style)>\(inner.isEmpty && tag == "p" ? "<br>" : inner)</\(tag)>"
      if block.kind == .quote && ends { markup += "</blockquote>" }
    }
  }
  close(to: 0)
  return (lines.joined(separator: "\r\n"), markup)
}

func outgoingBody(_ draft: Draft) -> (plain: String, markup: String) {
  let quote = draft.quoted ?? []
  let parts = draft.signature.map { [draft.body, $0 + quote] } ?? [draft.body + quote]
  let bodies = parts.map(render)
  let plain = bodies.map(\.plain).joined(separator: "\r\n")
  if draft.response != nil, draft.response?.kind != .forward, !quote.isEmpty {
    return (
      plain,
      render(draft.body).markup + render(draft.signature ?? []).markup
        + "<div class=\"gmail_quote\">" + render(quote).markup + "</div>"
    )
  }
  return (plain, bodies.map(\.markup).joined())
}
