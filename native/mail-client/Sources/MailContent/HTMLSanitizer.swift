import Foundation
import MailDomain

/// Turns untrusted HTML into passive markup: allowlisted elements, attributes and styles, the
/// app's colors, numbered placeholders for links and remote images, and no address of either.
/// The rules are ADR 0029's.
struct SanitizedHTML {
  typealias Run = ReaderBody.Rich.Run
  typealias Link = ReaderBody.Rich.Link

  var markup = ""
  /// The sender's responsive layout, restated for the app's own classes.
  var media = ""
  /// The same content as text. Empty when only list bullets would be left.
  var paragraphs: [String] = []
  /// The sender's text alone, without the images' descriptions.
  var words = ""
  /// Up to 200 links that show something in any case, with those that only show inline images.
  var links: [Link] = []
  var remoteImages: [String] = []
  /// Each visible Content-ID image in document order.
  var inlineImages: [String] = []
  /// Whether the sender's text or a description can be read, not only a list's bullets.
  var hasText = false

  struct Refused: Error {}
}

/// `inline` receives the visible Content-ID references and returns the images that may be shown.
nonisolated(nonsending) func sanitize(
  _ html: String, inline: ([String]) -> [Int: ReaderImage]
) async throws -> (SanitizedHTML, [Int: ReaderImage]) {
  // Kept elements can nest 512 deep, more than the small stack of a cooperative thread holds.
  nonisolated(nonsending) func run(images: [Int: ReaderImage]) async throws -> SanitizedHTML {
    try await withDeepStack { try SanitizedHTML(html, images: images) }
  }
  let blocked = try await run(images: [:])
  let images = blocked.inlineImages.isEmpty ? [:] : inline(blocked.inlineImages)
  return (images.isEmpty ? blocked : try await run(images: images), images)
}

/// The message's visible text, without the passes that lay it out, and whether all of it describes
/// images.
package nonisolated(nonsending) func readableText(html: String) async throws
  -> (text: String, describes: Bool)?
{
  let content = try? await withDeepStack { try SanitizedHTML(html, images: [:], textOnly: true) }
  try Task.checkCancellation()
  let text = content?.paragraphs.joined(separator: "\n") ?? ""
  return hasVisibleText(text) ? (text, !hasVisibleText(content?.words ?? "")) : nil
}

/// The caller suspends meanwhile, so it holds no cooperative thread. No pass starts, and
/// nothing follows one, once its reader is gone.
private nonisolated(nonsending) func withDeepStack<Value: Sendable>(
  _ work: @escaping @Sendable () throws -> Value
) async throws -> Value {
  try Task.checkCancellation()
  let value = try await withCheckedThrowingContinuation { continuation in
    let thread = Thread { continuation.resume(with: Result { try work() }) }
    thread.stackSize = 16 * 1024 * 1024
    thread.qualityOfService = Thread.current.qualityOfService
    thread.start()
  }
  try Task.checkCancellation()
  return value
}

private func set(_ names: String) -> Set<String> {
  Set(names.split(separator: " ").map(String.init))
}

private let removed = set(
  """
  applet area audio base button canvas datalist dialog embed fieldset frame frameset head iframe \
  input link map math meta meter noembed noframes noscript object optgroup option output picture \
  portal progress script select slot source style svg template textarea title track video
  """)
private let admitted = set(
  """
  a b blockquote br caption center cite code col colgroup dd div dl dt em h1 h2 h3 h4 h5 h6 hr i \
  img li ol p pre q s small span strike strong sub sup table tbody td tfoot th thead tr u ul
  """)
/// Structural elements outside the admitted ones keep their content as a block.
private let structural = set(
  """
  address article aside details figcaption figure footer form header hgroup main nav section \
  summary
  """)
private let paragraphTags = structural.union(
  set("blockquote caption center dd div dl dt h1 h2 h3 h4 h5 h6 hr li ol p pre table tr ul"))
private let inlineTags = set("a b cite code em i q s small span strike strong sub sup u")
private let trackTags = set("tr thead tbody tfoot col colgroup")

private let commonAttributes = set("dir lang title")
private let elementAttributes = [
  "col": set("align span valign width"), "colgroup": set("align span valign width"),
  "img": set("height width"), "li": set("value"), "ol": set("start type"), "ul": set("type"),
  "table": set("align border cellpadding cellspacing role summary width"),
  "td": set("abbr align colspan headers height rowspan valign width"),
  "th": set("abbr align colspan headers height rowspan scope valign width"),
]

private let cssSpace = CharacterSet(charactersIn: " \t\n\r\u{C}")

private func isDigits(_ value: some StringProtocol, atMost count: Int = .max) -> Bool {
  !value.isEmpty && value.utf8.count <= count && value.utf8.allSatisfy { (48...57).contains($0) }
}

private func attributeQuoted(_ value: String) -> String {
  escaped(value).replacing(scalar: "\"", with: "&quot;")
}

/// An admitted attribute's value, or nothing when it is not valid.
private func attribute(_ name: String, _ raw: String, on tag: String) -> String? {
  let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
  let lower = value.lowercased()
  func isLength() -> Bool {
    let digits =
      lower.hasSuffix("%")
      ? lower.dropLast() : lower.hasSuffix("px") ? lower.dropLast(2) : lower[...]
    return isDigits(digits, atMost: 5)
  }
  let valid: Bool
  switch name {
  case "span", "colspan", "rowspan": return String(span(raw, name))
  case "abbr", "headers", "summary", "title":
    valid = value.utf16.count <= 1000 && !value.utf8.contains { $0 == 60 || $0 == 62 }
  case "align":
    valid = ["left", "right", "center", "justify", "middle", "top", "bottom"].contains(lower)
  case "valign": valid = ["top", "middle", "bottom", "baseline"].contains(lower)
  case "border", "cellpadding", "cellspacing", "start", "value": valid = isDigits(value, atMost: 4)
  case "dir": valid = lower == "ltr" || lower == "rtl"
  case "lang":
    let parts = lower.split(separator: "-", omittingEmptySubsequences: false)
    valid = parts.enumerated().allSatisfy { index, part in
      (1...8).contains(part.utf8.count)
        && part.utf8.allSatisfy {
          (97...122).contains($0) || index > 0 && (48...57).contains($0)
        }
    }
  case "role": valid = ["presentation", "none", "table", "grid"].contains(lower)
  case "scope": valid = ["row", "col", "rowgroup", "colgroup"].contains(lower)
  case "type":
    valid =
      tag == "ol"
      ? ["1", "a", "A", "i", "I"].contains(value) : ["disc", "circle", "square"].contains(lower)
  case "width": valid = isLength()
  case "height":
    // Removing a CSS height must not bring back an oversized cell.
    let far =
      (tag == "td" || tag == "th") && isFar(pixelLength(value), font: ReaderMetrics.bodyFont)
    valid = isLength() && !far
  default: valid = false
  }
  return valid ? value : nil
}

/// An attribute's plain number as a CSS length.
private func pixelLength(_ value: String) -> String { isDigits(value) ? value + "px" : value }

/// A column or row count as HTML table layout reads it.
private func span(_ raw: String?, _ name: String) -> Int {
  var text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)[...]
  if text.hasPrefix("+") { text = text.dropFirst() }
  let digits = text.prefix { $0.isASCII && $0.isNumber }
  let value = digits.isEmpty ? -1 : Int(digits) ?? .max
  let rows = name == "rowspan"
  return value < (rows ? 0 : 1) ? 1 : min(value, rows ? 65_534 : 1000)
}

/// What a table inside a sender box gives each column.
private struct Columns {
  var share: Double
  var spacing: Double
  /// The padding and borders the table's attributes give its cells.
  var cells: [(String, String)]
}

/// What an element inherits, which each element restores when it ends.
private struct TextState {
  var visibility = "visible"
  var direction = "ltr"
  var margins: [String: String] = [:]
  /// The width a sender box leaves its text, outside any.
  var room: Double?
  var block: Double?
  /// Whether a stacked cell is open.
  var isStacked = false
  var indent = 0.0
  var spacing = 0.0
  var columns: Columns?
  var font = ReaderMetrics.bodyFont
  /// The font before sender boxes were fitted.
  var naturalFont = ReaderMetrics.bodyFont
  var whiteSpace = "normal"
  var lineHeight = LineHeight.factor(1.5)
  var systemFont = true
  /// The tallest line of any open ancestor, which a smaller child cannot shrink.
  var ancestorLine = ReaderMetrics.bodyFont * 1.5
}

/// Markup, and whether it only styles what another pass must show alike.
private struct Piece {
  var text: String
  var isStyling = false
}

extension SanitizedHTML {
  fileprivate init(_ html: String, images: [Int: ReaderImage], textOnly: Bool = false) throws {
    let tree = try HTMLTree(html)
    let document = SourceDocument(tree, hasLayout: !textOnly)
    guard let body = tree.body else { return }

    func walk(_ breakpoint: Double?, classes: [Int: String] = [:]) throws -> Walker {
      var walker = Walker(
        document: document, images: images, breakpoint: breakpoint, classes: classes)
      try walker.message(body)
      walker.endParagraph()
      return walker
    }
    let base = try walk(nil)
    if textOnly {
      paragraphs = base.hasText ? base.paragraphs : []
      words = base.words
      return
    }
    var result = base
    // The narrower widths restate the layout, when each shows the same content.
    let breakpoints = document.breakpoints
    let narrow = try breakpoints.map { try walk($0) }
    if !narrow.isEmpty, narrow.allSatisfy({ $0.hasContent(of: base) }) {
      let (classes, media) = document.restate(
        base: base.emitted, narrow: zip(breakpoints, narrow.map(\.emitted)))
      if !classes.isEmpty { result = try walk(nil, classes: classes) }
      self.media = media
    } else if !narrow.isEmpty {
      // The passes noted narrower lines, which only the restated layout needs.
      document.lineGlyphs = [:]
      result = try walk(nil)
    }
    markup = result.pieces.map(\.text).joined()
    paragraphs = result.hasText ? result.paragraphs : []
    words = result.words
    hasText = result.hasText
    links = result.links
    remoteImages = result.remoteImages
    inlineImages = result.inlineImages
  }
}

/// The parsed message and what its passes share.
private final class SourceDocument {
  let tree: HTMLTree
  let rules: [ResponsiveRule]
  /// The narrower widths laid out, widest first.
  let breakpoints: ArraySlice<Double>
  /// Whether the output is laid out, rather than only read as text.
  let hasLayout: Bool
  private var styles: [String: ReaderStyle] = [:]
  private var declarations: [String: CSSDeclarations] = [:]
  private var images: [Int: Bool] = [:]
  private var texts: [Int: Bool] = [:]
  private var blocks: [Int: Bool] = [:]
  private var heights: [Int: Int] = [:]
  /// The fewest glyphs per line any pass gave each text, so words break at every width.
  var lineGlyphs: [Int: Int] = [:]

  init(_ tree: HTMLTree, hasLayout: Bool) {
    self.tree = tree
    self.hasLayout = hasLayout
    guard hasLayout else {
      rules = []
      breakpoints = []
      return
    }
    var sheets: [String] = []
    var pending = [0]
    while let id = pending.popLast() {
      let node = tree[id]
      if node.name == "style", node.namespace == .html {
        let media = node.attribute("media")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let type = node.attribute("type")?.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["", "all", "screen"].contains(media?.lowercased() ?? ""),
          ["", "text/css"].contains(type?.lowercased() ?? "")
        {
          sheets.append(node.children.map { tree[$0].text }.joined())
        }
      } else if node.name != "template" {
        pending += node.children.reversed()
      }
    }
    rules = responsiveRules(sheets)
    breakpoints = Set(rules.map(\.breakpoint)).sorted(by: >).prefix(3)
  }

  func elements(of parent: Int, _ names: String...) -> [Int] {
    tree[parent].children.filter { tree[$0].kind == .element && names.contains(tree[$0].name) }
  }

  func style(of id: Int) -> ReaderStyle {
    let node = tree[id]
    guard let style = node.attribute("style"), !style.isEmpty else { return ReaderStyle() }
    let key = node.name + " " + style
    if let known = styles[key] { return known }
    let result = ReaderStyle(declarations(style), tag: node.name)
    styles[key] = result
    return result
  }

  private func declarations(_ style: String) -> CSSDeclarations {
    if let known = declarations[style] { return known }
    let result = CSSDeclarations(style)
    declarations[style] = result
    return result
  }

  /// An element's style in readers at most `breakpoint` wide, as the cascade orders it: rules by
  /// specificity and order, the inline style over them, and important declarations over both.
  func style(of id: Int, at breakpoint: Double) -> ReaderStyle {
    let node = tree[id]
    let names = node.attribute("class") ?? ""
    let key = "\(breakpoint) \(node.name) \(names)\u{0}" + (node.attribute("style") ?? "")
    if let known = styles[key] { return known }
    let classes = Set(names.components(separatedBy: cssSpace).filter { !$0.isEmpty })
    let matched = rules.enumerated().compactMap { order, rule in
      rule.breakpoint < breakpoint
        ? nil : rule.specificity(tag: node.name, classes: classes).map { (rule, $0, order) }
    }.sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
    guard !matched.isEmpty else { return style(of: id) }
    var source = declarations(node.attribute("style") ?? "")
    let inline = source.declared.entries
    let important = matched.flatMap(\.important)
    source.declared = CSSProperties()
    for (name, value) in matched.flatMap(\.normal)
      + inline.filter({ !source.important.contains($0.name) }) + important
      + inline.filter({ source.important.contains($0.name) })
    {
      source.declared.append(name, value)
    }
    // The width only stacks a cell. Every other display is the inline one.
    let ownDisplay = inline.first { $0.name == "display" }?.value
    let display =
      source.important.contains("display")
      ? nil
      : important.last { $0.name == "display" }?.value
        ?? (ownDisplay == nil
          ? matched.flatMap(\.normal).last { $0.name == "display" }?.value : nil)
    source.declared["display"] = ownDisplay
    for (name, _) in important where isRestated(name) && !source.important.contains(name) {
      source.unsafe.remove(name)
    }
    var result = ReaderStyle(source, tag: node.name)
    if display?.lowercased() == "block", isCell(id), !result.hidden {
      result.override([("display", "block")])
    }
    styles[key] = result
    return result
  }

  func isCell(_ id: Int) -> Bool { tableDisplays[tree[id].name] == "table-cell" }

  /// Whether a cell takes a line of its own at this width.
  func isStacked(_ id: Int, at breakpoint: Double?) -> Bool {
    breakpoint.map { isCell(id) && style(of: id, at: $0).retained["display"] == "block" } ?? false
  }

  func holdsImage(_ id: Int) -> Bool {
    if let known = images[id] { return known }
    let holds = tree[id].children.contains {
      tree[$0].kind == .element && (tree[$0].name == "img" || holdsImage($0))
    }
    images[id] = holds
    return holds
  }

  /// The levels of elements below this one.
  func height(of id: Int) -> Int {
    if let known = heights[id] { return known }
    let height = tree[id].children.reduce(0) {
      tree[$1].kind == .element ? max($0, height(of: $1) + 1) : $0
    }
    heights[id] = height
    return height
  }

  func holdsOwnText(_ id: Int) -> Bool {
    tree[id].children.contains { tree[$0].kind == .text && hasVisibleText(tree[$0].text) }
  }
  /// Whether a paragraph holds an element that would end it when WebKit reads the output. Without a
  /// doctype a table stays inside, and the output has one.
  func holdsBlock(_ id: Int) -> Bool {
    if let known = blocks[id] { return known }
    let holds = tree[id].children.contains {
      tree[$0].kind == .element && (paragraphTags.contains(tree[$0].name) || holdsBlock($0))
    }
    blocks[id] = holds
    return holds
  }
  func holdsText(_ id: Int) -> Bool {
    if let known = texts[id] { return known }
    let holds =
      holdsOwnText(id)
      || tree[id].children.contains { tree[$0].kind == .element && holdsText($0) }
    texts[id] = holds
    return holds
  }

  /// A table cell whose only content is one link without images: a button.
  func isButton(_ id: Int) -> Bool {
    guard ["td", "th"].contains(tree[id].name) else { return false }
    let content = tree[id].children.filter {
      let node = tree[$0]
      return node.kind == .element
        || node.kind == .text
          && !node.text.unicodeScalars.allSatisfy { cssSpace.contains($0) }
    }
    return content.count == 1 && tree[content[0]].kind == .element
      && tree[content[0]].name == "a" && !holdsImage(content[0])
  }

  /// Classes and media rules for the elements that narrower passes style differently.
  func restate(
    base: [Int: CSSProperties], narrow: Zip2Sequence<ArraySlice<Double>, [[Int: CSSProperties]]>
  ) -> (classes: [Int: String], media: String) {
    var classes: [Int: String] = [:]
    var blocks = Array(repeating: "", count: narrow.underestimatedCount)
    for (id, style) in base.sorted(by: { $0.key < $1.key }) {
      let regimes = narrow.map { $0.1[id] ?? style }
      guard regimes.contains(where: { $0 != style }) else { continue }
      let name = "responsive-\(id)"
      classes[id] = name
      var names: [String] = []
      for entry in ([style] + regimes).flatMap(\.entries) where !names.contains(entry.name) {
        names.append(entry.name)
      }
      for (index, regime) in regimes.enumerated() {
        // What a narrower style lacks returns to the browser's own.
        let rules = names.filter { regime[$0] == nil }.map { ($0, "revert") } + regime.entries
        blocks[index] +=
          ".\(name){"
          + rules.filter { isRestated($0.0) || $0.0 == "display" && isCell(id) }
          .map { "\($0.0):\($0.1)!important" }
          .joined(separator: ";") + "}"
      }
    }
    guard !classes.isEmpty else { return ([:], "") }
    return (
      classes,
      zip(narrow, blocks).map { "@media (max-width:\(css($0.0.0))px){\($0.1)}" }.joined()
    )
  }
}

/// One pass over the message at one width.
private struct Walker {
  let document: SourceDocument
  let images: [Int: ReaderImage]
  let breakpoint: Double?
  let classes: [Int: String]
  var tree: HTMLTree { document.tree }

  private(set) var pieces: [Piece] = []
  private(set) var paragraphs: [String] = []
  private(set) var words = ""
  private(set) var links: [SanitizedHTML.Link] = []
  /// The links that show something without their inline images.
  private var lastingLinks = 0
  private(set) var remoteImages: [String] = []
  private(set) var inlineImages: [String] = []
  private(set) var hasText = false
  /// Each element's styles as WebKit receives them.
  private(set) var emitted: [Int: CSSProperties] = [:]

  private var paragraph = ""
  private var state = TextState()
  /// The open link's visible text, whether anything in it always shows, and its inline images
  /// without a description, which show nothing once SharedImageBudget withholds them.
  private var link: (runs: [SanitizedHTML.Run], visible: Bool, images: [Int])?
  private var visibleContent = 0
  /// Elements open in the output, with html and body.
  private var depth = 2
  /// Line breaks since the last visible content, and the height they add.
  private var breaks = 0
  private var breakHeight = 0.0
  private var collapsedCells: Set<Int> = []
  /// Bounds the table slots laid out for one message.
  private var tableWork = 1_000_000
  private var columnWork = 1_000_000

  init(
    document: SourceDocument, images: [Int: ReaderImage], breakpoint: Double?,
    classes: [Int: String]
  ) {
    self.document = document
    self.images = images
    self.breakpoint = breakpoint
    self.classes = classes
  }

  /// Whether another pass shows and inspects the same content.
  func hasContent(of other: Walker) -> Bool {
    pieces.lazy.filter { !$0.isStyling }.map(\.text)
      .joined().elementsEqual(other.pieces.lazy.filter { !$0.isStyling }.map(\.text).joined())
      && paragraphs == other.paragraphs
      && links.elementsEqual(other.links) {
        $0.href == $1.href && $0.runs.elementsEqual($1.runs, by: ==)
      }
  }

  private var isVisible: Bool { state.visibility == "visible" }
  private var isReadable: Bool { state.font >= ReaderMetrics.minimumText && isVisible }

  // MARK: Output

  private mutating func write(_ text: String, styling: Bool = false) {
    pieces.append(Piece(text: text, isStyling: styling))
  }

  /// An element's opening tag without its end, so that callers can add to it.
  private func opening(_ tag: String, _ id: Int, _ style: ReaderStyle) -> [Piece] {
    let node = tree[id]
    let allowed = elementAttributes[node.name] ?? []
    var text = "<" + tag
    for (name, raw) in node.attributes
    where commonAttributes.contains(name) || allowed.contains(name) {
      if let value = attribute(name, raw, on: node.name) {
        text += " \(name)=\"\(attributeQuoted(value))\""
      }
    }
    let names = classNames(id, style)
    if !names.isEmpty { text += " class=\"\(names)\"" }
    return [Piece(text: text)] + styling(style)
  }
  private func classNames(_ id: Int, _ style: ReaderStyle) -> String {
    // Only a button keeps a background.
    [
      style.retained["background-color"] == nil ? nil : "link-cell",
      tree[id].name == "p" && document.holdsBlock(id) ? "paragraph" : nil, classes[id],
    ]
    .compactMap { $0 }.joined(separator: " ")
  }
  private func styling(_ style: ReaderStyle) -> [Piece] {
    let css = style.retained.css
    return css.isEmpty
      ? [] : [Piece(text: " style=\"\(attributeQuoted(css))\"", isStyling: true)]
  }

  private mutating func open(_ tag: String, _ id: Int, _ style: ReaderStyle) {
    let shown = finalStyle(id, style)
    pieces += opening(tag, id, shown)
    write(">")
  }

  /// WebKit ignores a table's maximum width, so a desktop width attribute narrows like a CSS one.
  private mutating func finalStyle(_ id: Int, _ style: ReaderStyle) -> ReaderStyle {
    var style = style
    if tree[id].name == "table", style.retained["width"] == nil,
      let width = tree[id].attribute("width").map({
        pixelLength($0.trimmingCharacters(in: .whitespacesAndNewlines)).lowercased()
      }), width.hasSuffix("px"), isDigits(width.dropLast(2), atMost: 5),
      isFar(width, font: ReaderMetrics.bodyFont)
    {
      style.override([("width", "min(100%, \(width))")])
    }
    emitted[id] = style.retained
    return style
  }

  // MARK: Text

  private mutating func read(_ text: String, describing: Bool = false) {
    guard !text.isEmpty else { return }
    paragraph += text
    words += describing ? " " : text
    if !hasText { hasText = hasVisibleText(text) }
  }

  mutating func endParagraph() {
    defer { paragraph = "" }
    var text = String.UnicodeScalarView()
    // Runs of spaces become one, and none stay beside a line break.
    for scalar in paragraph.unicodeScalars {
      if scalar == " ", text.last == " " || text.last == "\n" { continue }
      if scalar == "\n", text.last == " " { text.removeLast() }
      text.append(scalar)
    }
    let trimmed = String(text).trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { paragraphs.append(trimmed) }
  }

  private mutating func noteContent() {
    visibleContent += 1
    breaks = 0
    breakHeight = 0
  }

  private var lineHeight: Double {
    // A sender font's own metrics are unknown, so its breaks are never cheap.
    if case .normal = state.lineHeight {
      return state.systemFont ? max(state.ancestorLine, 1.2 * state.font) : .infinity
    }
    return max(state.ancestorLine, state.lineHeight.height(font: state.font))
  }

  /// At most four consecutive breaks, and half the narrowest reader's width of them, so text
  /// cannot move out of view of what it belongs to. Outside a link the first break always stays,
  /// or the words around it would join, and a sender font's line counts as two of its sizes.
  private mutating func takeBreak(adding extra: Double = 0) -> Bool {
    let line = link == nil && lineHeight.isInfinite ? 2 * state.font : lineHeight
    let height = line + extra
    guard
      link == nil && breaks == 0
        || breaks < 4 && breakHeight + height <= ReaderMetrics.narrowest / 2
    else { return false }
    breaks += 1
    breakHeight += height
    return true
  }

  private mutating func text(_ id: Int) {
    // Hidden text still takes room, so a link's label leaves it out.
    guard link == nil || isReadable else { return }
    var value = tree[id].text
    let keepsLines = ["pre", "pre-wrap", "pre-line", "break-spaces"].contains(state.whiteSpace)
    let hasLines = keepsLines && value.utf8.contains(10)
    if hasLines {
      var kept: [Substring] = []
      let lines = value.split(separator: "\n", omittingEmptySubsequences: false)
      for (index, line) in lines.enumerated() {
        if index > 0, takeBreak() { kept.append("\n") }
        if isReadable, hasVisibleText(String(line)) {
          breaks = 0
          breakHeight = 0
        }
        kept.append(line)
      }
      value = kept.joined()
    }
    if isReadable {
      let readable =
        keepsLines && state.whiteSpace != "pre-line"
        ? value : collapsed(value, keepingLines: keepsLines)
      read(readable)
      link?.runs.append((nil, nil, readable))
      if hasVisibleText(readable) {
        let run = (breaks, breakHeight)
        noteContent()
        // Trailing lines of preformatted text still count.
        if hasLines { (breaks, breakHeight) = run }
      }
    } else if !isVisible, state.font >= ReaderMetrics.minimumText {
      words += " "
    }
    if isVisible, hasVisibleText(value) { link?.visible = true }
    let glyphs = min(glyphsPerLine, document.lineGlyphs[id] ?? .max)
    document.lineGlyphs[id] = glyphs
    writeBreakable(value, glyphs: glyphs)
  }

  private func collapsed(_ value: String, keepingLines: Bool) -> String {
    var result = String.UnicodeScalarView()
    var inSpace = false
    for scalar in value.unicodeScalars {
      if cssSpace.contains(scalar), !(keepingLines && scalar == "\n") {
        if !inSpace { result.append(" ") }
        inSpace = true
      } else {
        result.append(scalar)
        inSpace = false
      }
    }
    return String(result)
  }

  /// How many glyphs fit on a line of a sender box, one font size each.
  private var glyphsPerLine: Int {
    guard let room = state.room else { return .max }
    let count = (room - max(0, state.indent)) / (state.font + max(0, state.spacing))
    return count.isFinite ? max(1, Int(min(count, 1e9).rounded(.down))) : 1
  }

  /// Words longer than a line of their box may break anywhere, and long addresses after their
  /// punctuation. Other words never split.
  private mutating func writeBreakable(_ value: String, glyphs: Int) {
    let levels = [1, 2].count { depth + $0 <= HTMLTree.depthLimit }
    guard glyphs < .max || value.utf8.count > 24 else {
      write(escaped(value))
      return
    }
    let scalars = value.unicodeScalars
    var plain = ""
    var index = scalars.startIndex
    while index < scalars.endIndex {
      let end = scalars[index...].firstIndex(where: cssSpace.contains) ?? scalars.endIndex
      let next = scalars[end...].firstIndex { !cssSpace.contains($0) } ?? scalars.endIndex
      let word = String(scalars[index..<end])
      let hinted = levels > 0 ? breakableAddress(word) : escaped(word)
      if levels > (hinted.contains("<wbr>") ? 1 : 0), word.utf16.count > glyphs,
        glyphCount(word) > glyphs
      {
        write(plain)
        write("<span style=\"overflow-wrap: anywhere\">", styling: true)
        write(hinted)
        write("</span>", styling: true)
        plain = ""
      } else {
        plain += hinted
      }
      plain += String(scalars[end..<next])
      index = next
    }
    write(plain)
  }

  private func breakableAddress(_ word: String) -> String {
    guard word.utf8.count > 24 else { return escaped(word) }
    var result = ""
    var run = ""
    func isPrintable(_ scalar: Unicode.Scalar) -> Bool { (33...126).contains(scalar.value) }
    func finish() {
      defer { run = "" }
      guard run.utf8.count > 24, run.utf8.contains(where: { "/?&=".utf8.contains($0) }) else {
        result += escaped(run)
        return
      }
      var parts: [String] = []
      var part = ""
      for character in run {
        let isBreak = "/?&=.,_-".contains(character)
        if !isBreak, part.utf8.count == 24 {
          parts.append(part)
          part = ""
        }
        part.append(character)
        if isBreak {
          parts.append(part)
          part = ""
        }
      }
      if !part.isEmpty { parts.append(part) }
      result += parts.map(escaped).joined(separator: "<wbr>")
    }
    for scalar in word.unicodeScalars {
      if isPrintable(scalar) {
        run.unicodeScalars.append(scalar)
      } else {
        if !run.isEmpty { finish() }
        result.unicodeScalars.append(scalar)
      }
    }
    if !run.isEmpty { finish() }
    return result
  }

  /// Characters with the marks, modifiers and joined characters drawn with them.
  private func glyphCount(_ word: String) -> Int {
    var count = 0
    var joined = false
    var flag = false
    for scalar in word.unicodeScalars {
      let isFlag = (0x1F1E6...0x1F1FF).contains(scalar.value)
      if joined {
        joined = false
      } else if scalar == "\u{200D}", count > 0 {
        joined = true
      } else if count > 0,
        [.nonspacingMark, .spacingMark, .enclosingMark].contains(
          scalar.properties.generalCategory)
          || (0x1F3FB...0x1F3FF).contains(scalar.value)
          || (0xE0020...0xE007F).contains(scalar.value)
      {
        continue
      } else if isFlag, flag {
        flag = false
        continue
      } else {
        count += 1
      }
      flag = isFlag
    }
    return count
  }

  // MARK: Elements

  mutating func children(of parent: Int) throws {
    for id in tree[parent].children {
      switch tree[id].kind {
      case .text: text(id)
      case .element: try element(id)
      case .comment, .document: continue
      }
    }
  }

  private func visibility(_ style: ReaderStyle, _ parent: String) -> String {
    guard let value = style.retained["visibility"]?.lowercased() else { return parent }
    if value == "initial" { return "visible" }
    return isWideKeyword(value) ? parent : value
  }

  /// Elements that never reach the output. Other hidden visibility is inherited, and a
  /// descendant can end it.
  private func isDropped(_ id: Int, _ style: ReaderStyle, _ parent: String = "visible") -> Bool {
    let node = tree[id]
    return removed.contains(node.name) || node.namespace != .html
      || node.attribute("hidden") != nil || style.hidden
      || trackTags.contains(node.name) && visibility(style, parent) == "collapse"
  }

  /// The message, unless the sender hid its root elements.
  mutating func message(_ body: Int) throws {
    var font = state.font
    for id in [tree[body].parent, body] {
      var style = breakpoint.map { document.style(of: id, at: $0) } ?? document.style(of: id)
      guard !isDropped(id, style, state.visibility) else { return }
      style.applyShorthandFont(parent: font)
      state.visibility = visibility(style, state.visibility)
      font = fontSize(style, tree[id].name, parent: font)
    }
    // These elements are not written, so text they hide needs a box that hides it.
    var styles = isVisible ? [] : ["visibility: hidden"]
    if font < ReaderMetrics.minimumText {
      state.font = font
      state.naturalFont = font
      styles.append("font-size: \(css(font))px")
    }
    if !styles.isEmpty {
      depth += 1
      write("<div style=\"\(styles.joined(separator: "; "))\">")
    }
    try children(of: body)
    if !styles.isEmpty { write("</div>") }
  }

  private mutating func element(_ id: Int) throws {
    let name = tree[id].name
    var style = breakpoint.map { document.style(of: id, at: $0) } ?? document.style(of: id)
    guard !isDropped(id, style, state.visibility), !collapsedCells.contains(id),
      !isDroppedColumnGroup(id)
    else { return }
    if document.isButton(id), visibility(style, state.visibility) == "visible" {
      let background = style.declared.entries.last {
        $0.name == "background" || $0.name == "background-color"
      }?.value
      // The app inks the label for contrast, so the sender's fill can stay.
      if let colors = buttonColors([background, tree[id].attribute("bgcolor")]) {
        style.override([("background-color", colors.fill), ("color", colors.ink)])
      }
    }
    guard depth < HTMLTree.depthLimit else {
      write(" ")
      if isReadable { read(" ") }
      return
    }
    if name == "table" {
      collapsedCells.formUnion(try collapsedCells(of: id, visibility(style, state.visibility)))
    }
    let isParagraph = paragraphTags.contains(name)
    let display = style.retained["display"]?.lowercased() ?? (isParagraph ? "block" : "inline")
    // An image parts the words itself, unless it shows nothing. A rule is always a block.
    let partsWords =
      name == "hr"
      || name != "img"
        && (display == "block" || isParagraph && !["inline", "contents"].contains(display))
    if isParagraph { endParagraph() }
    let start = words.utf8.count
    if partsWords { words += "\n" }
    var isFlattened = false
    let inherited = state
    try enter(id, &style)
    switch name {
    case "img": image(id, style)
    case "a": try anchor(id, style)
    case "br": lineBreak(id, style)
    case "hr": rule(id, style)
    default: isFlattened = try container(id, style)
    }
    state = inherited
    if isParagraph { endParagraph() }
    if partsWords {
      if isFlattened {
        removeSeparator(at: start)
      } else {
        words += "\n"
      }
    }
  }

  private mutating func removeSeparator(at offset: Int) {
    words.remove(at: words.utf8.index(words.startIndex, offsetBy: offset))
  }

  private mutating func nested(_ id: Int, underlined: Bool = false) throws {
    let levels = underlined ? 2 : 1
    if underlined { write("<span class=\"link-underline\">") }
    depth += levels
    try children(of: id)
    depth -= levels
    if underlined { write("</span>") }
  }

  /// Whether an underline's own element fits around the content. Otherwise the element with the
  /// sender's decoration is underlined instead.
  private func fitsUnderline(_ id: Int, _ style: inout ReaderStyle) -> Bool {
    if depth + 2 + document.height(of: id) <= HTMLTree.depthLimit { return true }
    style.override([("text-decoration-line", "underline")])
    return false
  }

  /// Whether the element takes no room of its own.
  private mutating func container(_ id: Int, _ style: ReaderStyle) throws -> Bool {
    let name = tree[id].name
    let isBlock = structural.contains(name) || name == "p" && document.holdsBlock(id)
    let tag = isBlock ? "div" : admitted.contains(name) ? name : "span"
    let content = visibleContent
    let first = pieces.count
    var style = style
    // A link's underline does not reach into inline blocks, such as newsletter buttons.
    let underlined =
      link != nil && style.retained["display"]?.lowercased() == "inline-block"
      && fitsUnderline(id, &style)
    open(tag, id, style)
    let end = pieces.count
    let start = words.utf8.count
    let isCell = isReadable && (name == "td" || name == "th")
    if isReadable, name == "li" { paragraph += "• " }
    if isCell { read(" ") }
    try nested(id, underlined: underlined)
    let isFlattened = link != nil && visibleContent == content
    if isFlattened {
      // Empty boxes inside a link could push its label apart, so they take no room.
      style.override([("display", "contents")])
      let inside = pieces[end...]
      pieces.removeSubrange(first...)
      open(tag, id, style)
      pieces += inside
      if isCell { removeSeparator(at: start) }
    }
    write("</\(tag)>")
    return isFlattened
  }

  private mutating func anchor(_ id: Int, _ style: ReaderStyle) throws {
    let href = tree[id].attribute("href")?.trimmingCharacters(in: cssSpace)
    let target = pieces.count
    let shown = finalStyle(id, style)
    let opened = opening("", id, shown)
    guard link == nil, lastingLinks < ReaderBody.Rich.linkLimit,
      let href = href.flatMap(destination)?.string
    else {
      try wrap(opened) { try $0.nested(id) }
      return
    }
    link = ([], false, [])
    // Links stay underlined even where the sender removes it, beside the sender's own decoration.
    var linkStyle = shown
    let underlined =
      shown.retained["text-decoration"] != nil && fitsUnderline(id, &linkStyle)
    try nested(id, underlined: underlined)
    let label = link
    link = nil
    let inside = pieces[target...]
    pieces.removeSubrange(target...)
    // A link is offered only when something in it shows.
    guard let label, label.visible || !label.images.isEmpty else {
      wrap(opened) { $0.pieces += inside }
      return
    }
    write("<a data-link=\"\(links.count)\"")
    let attributes = opening("", id, linkStyle)
    pieces.append(Piece(text: String(attributes[0].text.dropFirst())))
    pieces += attributes.dropFirst()
    write(">")
    pieces += inside
    write("</a>")
    links.append((label.runs, href, label.visible ? [] : label.images))
    if label.visible { lastingLinks += 1 }
  }

  /// Text without a destination, in a span only when it has attributes to carry.
  private mutating func wrap(_ opening: [Piece], _ content: (inout Self) throws -> Void) rethrows {
    let isPlain = opening.count == 1 && opening[0].text == "<"
    if !isPlain {
      write("<span")
      pieces.append(Piece(text: String(opening[0].text.dropFirst())))
      pieces += opening.dropFirst()
      write(">")
    }
    try content(&self)
    if !isPlain { write("</span>") }
  }

  private mutating func lineBreak(_ id: Int, _ style: ReaderStyle) {
    guard takeBreak() else { return }
    // It breaks the line even when it is hidden.
    if isReadable { read("\n") } else { words += "\n" }
    open("br", id, style)
  }

  private mutating func rule(_ id: Int, _ style: ReaderStyle) {
    guard takeBreak(adding: state.font + 2) else { return }
    if isVisible { link?.visible = true }
    var style = style
    // The sender cannot give a rule height, padding or thick borders.
    style.override([
      ("display", "block"), ("height", "0"), ("min-height", "0"), ("max-height", "0"),
      ("padding-top", "0"), ("padding-bottom", "0"), ("margin-top", ".5em"),
      ("margin-bottom", ".5em"), ("border-top-width", "1px"), ("border-bottom-width", "1px"),
    ])
    open("hr", id, style)
  }

  // MARK: Images

  private mutating func image(_ id: Int, _ style: ReaderStyle) {
    let node = tree[id]
    guard !isTrackingPixel(node, style), style.declared["display"]?.lowercased() != "contents"
    else { return }
    guard isVisible else {
      // A hidden box can still part a link's label. Elsewhere it keeps its room, without a source.
      var style = style
      if link != nil { style.override([("display", "none")]) } else { words += " " }
      open("img", id, style)
      return
    }
    var alt = (node.attribute("alt") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if !hasVisibleText(alt) { alt = "" }
    let source = (node.attribute("src") ?? "").trimmingCharacters(in: cssSpace)
    let placeholder = placeholderStyle(style)
    if let reference = contentID(source) {
      let index = inlineImages.count
      inlineImages.append(reference)
      describe(alt, inline: index)
      if let image = images[index] {
        noteContent()
        words += " "
        if isReadable, !alt.isEmpty { link?.visible = true } else { link?.images.append(index) }
        let shown = finalStyle(id, style)
        write("<img src=\"\(image.source)\" alt=\"\(attributeQuoted(alt))\"")
        // SharedImageBudget.admit shows the description this way when it withholds the image.
        if !placeholder.isEmpty { write(" data-placeholder=\"\(placeholder)\"", styling: true) }
        let attributes = opening("", id, shown)
        pieces.append(Piece(text: String(attributes[0].text.dropFirst())))
        pieces += attributes.dropFirst()
        write(">")
      } else {
        writeDescription(alt, placeholder)
      }
    } else if let url = remoteImage(source) {
      noteContent()
      words += " "
      link?.visible = true
      describe(alt, remote: remoteImages.count)
      write("<span data-remote=\"\(remoteImages.count)\"")
      remoteImages.append(url)
      for name in ["width", "height"] {
        if let size = size(name, node, style) {
          write(" data-\(name)=\"\(size)\"", styling: true)
        }
      }
      // The app styles the image itself once it loads it.
      var shown = finalStyle(id, style)
      if shown.retained["width"] == nil,
        let width = node.attribute("width")?.trimmingCharacters(in: .whitespacesAndNewlines),
        let number = CSSNumber(pixelLength(width)), ["%", "px"].contains(number.unit),
        number.amount > 0, number.amount <= 99_999
      {
        shown.override([("width", css(number.amount) + number.unit)])
      }
      if !shown.retained.entries.isEmpty {
        write(" data-style=\"\(attributeQuoted(shown.retained.css))\"", styling: true)
      }
      if let name = classes[id] { write(" data-class=\"\(name)\"", styling: true) }
      if !placeholder.isEmpty { write(" style=\"\(placeholder)\"", styling: true) }
      write(">\(escaped(alt))</span>")
    } else {
      describe(alt)
      writeDescription(alt, placeholder)
    }
  }

  /// The styles that make a description as visible as its image, and as small as `describe` reads it.
  private func placeholderStyle(_ style: ReaderStyle) -> String {
    var styles: [String] = []
    if state.font < ReaderMetrics.minimumText { styles.append("font-size: \(css(state.font))px") }
    if style.retained["visibility"] != nil { styles.append("visibility: visible") }
    return styles.joined(separator: "; ")
  }

  private mutating func writeDescription(_ alt: String, _ placeholder: String) {
    guard !alt.isEmpty else { return }
    noteContent()
    if isReadable { link?.visible = true }
    if !placeholder.isEmpty { write("<span style=\"\(placeholder)\">", styling: true) }
    // Parted from its neighbors, as `describe` reads it.
    write(" \(escaped(alt)) ")
    if !placeholder.isEmpty { write("</span>", styling: true) }
  }

  private mutating func describe(_ alt: String, inline: Int? = nil, remote: Int? = nil) {
    guard isReadable, !alt.isEmpty else { return }
    read(" \(alt) ", describing: true)
    link?.runs.append((inline, remote, " \(alt) "))
  }

  /// The pixels, or the share of the width, that a placeholder holds for its image. As for the
  /// image, a style counts before the attribute.
  private func size(_ name: String, _ node: HTMLTree.Node, _ style: ReaderStyle) -> String? {
    let value =
      style.retained[name].map(senderWidth)
      ?? node.attribute(name).map {
        pixelLength($0.trimmingCharacters(in: .whitespacesAndNewlines))
      }
    guard let number = value.flatMap(CSSNumber.init) else { return nil }
    if name == "width", number.unit == "%", number.amount >= 0 {
      return css(min(number.amount, 100)) + "%"
    }
    guard number.unit == "px", number.amount > 0, number.amount <= 99_999 else { return nil }
    return css(max(1, number.amount.rounded()))
  }

  /// Images declared one pixel large or empty track the reader, so they leave nothing behind.
  private func isTrackingPixel(_ node: HTMLTree.Node, _ style: ReaderStyle) -> Bool {
    func plain(_ value: String?) -> Double? {
      guard
        let number = value.flatMap({
          CSSNumber(senderWidth($0.trimmingCharacters(in: .whitespacesAndNewlines)))
        }),
        number.amount >= 0, number.amount == 0 || number.unit.isEmpty || number.unit == "px"
      else { return nil }
      return number.amount
    }
    func size(_ name: String) -> Double? {
      let declared = plain(style.retained[name] ?? node.attribute(name))
      let maximum = plain(style.retained["max-" + name])
      let minimum = plain(style.retained["min-" + name])
      guard let bounded = maximum.map({ min(declared ?? $0, $0) }) ?? declared,
        style.retained["min-" + name] == nil || minimum != nil
      else { return nil }
      return max(bounded, minimum ?? 0)
    }
    let (width, height) = (size("width"), size("height"))
    return width == 0 || height == 0 || width ?? 2 <= 1 && height ?? 2 <= 1
  }

  // MARK: Layout

  private func displayOf(_ name: String, _ style: ReaderStyle) -> String {
    if let display = style.retained["display"]?.lowercased() ?? tableDisplays[name] {
      return display
    }
    let isInline =
      inlineTags.contains(name) || name == "br" || name == "img"
      || !admitted.contains(name) && !structural.contains(name)
    return isInline ? "inline" : "block"
  }

  /// Fits an element's style to the boxes around it and sets what its content inherits.
  private mutating func enter(_ id: Int, _ style: inout ReaderStyle) throws {
    let node = tree[id]
    let name = node.name
    let outer = state
    style.applyShorthandFont(parent: outer.font)
    let sent = style
    let isImage = name == "img"

    if let family = style.retained["font-family"]?.trimmingCharacters(in: .whitespaces)
      .lowercased(), family != "inherit", family != "unset"
    {
      state.systemFont = family == "-apple-system" || family == "system-ui"
    }
    // An image's description takes the size of the text around it. A remote image's style is for
    // the image itself, which the app loads later.
    let source = (node.attribute("src") ?? "").trimmingCharacters(in: cssSpace)
    let isBlocked =
      isImage && remoteImage(source) == nil
      && (contentID(source) == nil || images[inlineImages.count] == nil)
    func fontFrom(_ parent: Double) -> Double {
      isBlocked ? parent * 0.85 : fontSize(sent, name, parent: parent)
    }
    // Text that was readable before its box was fitted stays readable.
    func fitted(_ font: Double, natural: Double) -> Double {
      natural >= ReaderMetrics.minimumText ? max(font, ReaderMetrics.minimumText) : font
    }
    state.naturalFont = fontFrom(outer.naturalFont)
    state.font = fitted(fontFrom(outer.font), natural: state.naturalFont)
    let placeholderFont = fitted(outer.font * 0.85, natural: outer.naturalFont * 0.85)
    if !isBlocked { normalizeFont(&style, name, font: state.font) }
    if let value = node.attribute("dir")?.trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased(), value == "ltr" || value == "rtl"
    {
      state.direction = value
    }

    let isStacked = document.isStacked(id, at: breakpoint)
    if isStacked {
      // It fills its line and grows with its content. Like any cell, it has no margins.
      style.override(
        [("width", "auto"), ("max-width", "none"), ("min-width", "0")]
          + ["left", "right", "top", "bottom"].map { ("margin-" + $0, "0") })
      state.isStacked = true
    }
    if state.isStacked {
      // A table that fits its content leaves no room for a percentage, so text would leave the cell.
      for (name, value) in style.retained.entries
      where name.hasPrefix("padding") || name.hasPrefix("margin") {
        style.retained[name] =
          value.lowercased() == "inherit"
          ? "0" : withoutPercentages(value, font: state.font, of: outer.block)
      }
      let indent = style.retained["text-indent"]?.lowercased() ?? "inherit"
      if indent.contains("%")
        || isStacked && outer.indent > 0 && ["inherit", "unset"].contains(indent)
      {
        style.override([("text-indent", "0")])
      }
    }
    // Inside a sender box only a native table keeps table layout.
    var display = displayOf(name, style)
    if outer.room != nil, isTableBox(display),
      tableDisplays[name] != display || name != "table" && outer.columns == nil
    {
      display = "block"
      style.override([("display", "block")])
    }

    var margins = marginEdges(style, inherited: outer.margins)
    normalizeSpacing(&style, font: state.font)
    if breakpoint != nil, document.breakpoints.contains(where: { document.isStacked(id, at: $0) }) {
      // Stacking restates the size, which drops these attributes at every narrower width.
      for size in ["width", "height"] where style.retained[size] == nil {
        if let value = node.attribute(size).flatMap({ attribute(size, $0, on: name) }) {
          style.override([(size, pixelLength(value))])
        }
      }
    }
    let isRTL = state.direction == "rtl" || outer.direction == "rtl"
    for edge in ["left", "right", "top", "bottom"]
    where isFar(margins[edge], font: state.font)
      && (edge == "right" ? isRTL : !isTableBox(display) || display == "table")
    {
      margins[edge] = "0"
      style.override([("margin-" + edge, "0")])
    }
    state.margins = margins

    // Offsets that would leave less than one glyph of a sender box are removed.
    let isCell = document.isCell(id)
    var room = outer.room
    if isCell, let columns = outer.columns {
      let count = isStacked ? 1 : Double(span(node.attribute("colspan"), "colspan"))
      room = columns.share * count + columns.spacing * (count - 1)
    }
    var offsets: [String]?
    var used = 0.0
    if let room, !isImage, !display.hasPrefix("table-") || display == "table-cell" {
      let found = horizontalOffsets(
        style.retained.entries, defaults: defaultOffsets(id, outer.columns))
      let total = found.reduce(0) {
        $0 + offsetPixels($1, font: state.font, percent: outer.block ?? room)
      }
      if total + state.font <= room {
        offsets = found
        used = total
      } else {
        offsets = []
        style.override(
          [
            "margin-left", "margin-right", "padding-left", "padding-right", "border-left-width",
            "border-right-width",
          ].map { ($0, "0") })
      }
    }
    if name == "table", room != nil { boundTable(node, &style) }
    state.room = roomIn(style, display: display, parent: room, used: used, font: state.font)

    if name == "table", document.hasLayout, let room = state.room {
      state.columns = try columns(of: id, room: room, &style)
    } else if !isTableBox(display) || isCell {
      state.columns = nil
    }
    // A box too narrow for text widens to hold it.
    if let room = state.room, room < ReaderMetrics.minimumText, display != "inline",
      !isTableBox(display), document.holdsText(id)
    {
      style.override([
        ("box-sizing", "content-box"), ("min-width", "\(css(ReaderMetrics.minimumText))px"),
      ])
      state.room = ReaderMetrics.minimumText
    }
    state.block = display == "inline" ? outer.block : state.room
    let ownText = document.holdsOwnText(id)
    if let room = state.room, ownText {
      let fitted = max(room, ReaderMetrics.minimumText)
      if state.font > fitted {
        style.override([("font-size", "\(css(fitted))px")])
        state.font = fitted
      }
    }
    if !isImage, !isTableBox(display) { containBox(&style, display: display, offsets: offsets) }
    if state.isStacked, !isStacked, !isImage, display != "inline", !display.hasPrefix("table-") {
      let isTable = isTableBox(display)
      if isTable, style.retained["width"] == nil, node.attribute("width")?.contains("%") == true {
        // A width in CSS would drop the attribute at every narrower width, so the margins go. An
        // automatic margin takes no room.
        for edge in ["left", "right"]
        where !["auto", "0"].contains(margins[edge]?.lowercased() ?? "0") {
          style.override([("margin-" + edge, "0")])
        }
      }
      containStackedBox(
        &style, isTable: isTable,
        offsets: horizontalOffsets(
          style.retained.entries.filter { !isTable || $0.name.hasPrefix("margin") },
          defaults: isTable ? [] : defaultOffsets(id, outer.columns)))
    }
    // Its height is a minimum, and it holds its floats as a cell does.
    if isStacked { style.override([("height", "auto"), ("display", "flow-root")]) }
    // Glyphs would overflow a line shorter than their font onto the next box.
    if state.font >= ReaderMetrics.minimumText, ownText,
      LineHeight(style.retained["line-height"], parent: outer.lineHeight, font: state.font)
        .height(font: state.font) < state.font
    {
      style.override([("line-height", "1.2")])
    }
    fitOffset("text-indent", \.indent, percent: state.room ?? ReaderMetrics.narrowest, &style)
    fitOffset("letter-spacing", \.spacing, percent: state.font, &style)

    state.visibility = visibility(sent, outer.visibility)
    let whiteSpace = sent.retained["white-space"] ?? ""
    switch whiteSpace {
    case "initial": state.whiteSpace = "normal"
    case "inherit", "unset": break
    case "": if name == "pre" { state.whiteSpace = "pre-wrap" }
    default: state.whiteSpace = whiteSpace
    }
    state.lineHeight = LineHeight(
      style.retained["line-height"], parent: outer.lineHeight, font: state.font)
    state.ancestorLine = lineHeight
    // An image that shows reads as its placeholder does, which a shared budget can bring back.
    if isImage, !isBlocked { state.font = placeholderFont }
  }

  /// An indent or letter spacing, own or inherited, that leaves room for a glyph.
  private mutating func fitOffset(
    _ name: String, _ offset: WritableKeyPath<TextState, Double>, percent: Double,
    _ style: inout ReaderStyle
  ) {
    if let value = style.retained[name], value.lowercased() != "inherit" {
      state[keyPath: offset] =
        value.lowercased() == "normal"
        ? 0 : offsetPixels(value, font: state.font, percent: percent)
    }
    if let room = state.room, state[keyPath: offset] > 0,
      state[keyPath: offset] + state.font > room
    {
      style.override([(name, "0")])
      state[keyPath: offset] = 0
    }
  }

  /// The offsets an element has before its own style.
  private func defaultOffsets(_ id: Int, _ columns: Columns?) -> [(String, String)] {
    switch tree[id].name {
    case "table": borders(attributePixels(id, "border"))
    case "td", "th": columns?.cells ?? []
    case "blockquote": [("margin-left", "40px"), ("margin-right", "40px")]
    case "dd": [("margin-left", "40px")]
    case "ol", "ul": [("padding-left", "40px")]
    default: []
    }
  }
  private func attributePixels(_ id: Int, _ name: String) -> String? {
    let value = tree[id].attribute(name)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return isDigits(value) ? value + "px" : nil
  }
  private func borders(_ width: String?) -> [(String, String)] {
    guard let width, width != "0px" else { return [] }
    return ["left", "right"].flatMap {
      [("border-\($0)-style", "solid"), ("border-\($0)-width", width)]
    }
  }

  /// A table is at least as wide as its width, so a sender box bounds that.
  private func boundTable(_ node: HTMLTree.Node, _ style: inout ReaderStyle) {
    let width = senderWidth(
      style.retained["width"]
        ?? node.attribute("width").map {
          pixelLength($0.trimmingCharacters(in: .whitespacesAndNewlines))
        } ?? "")
    guard isDefinite(width) else { return }
    let margins = horizontalOffsets(
      style.retained.entries.filter { $0.name.hasPrefix("margin") }, defaults: [])
    style.override([("width", "min(\(widthLeft(margins)), \(width))")])
  }

  /// Equal shares of a sender box for a table's columns.
  private mutating func columns(of id: Int, room: Double, _ style: inout ReaderStyle) throws
    -> Columns
  {
    let count = Double(try columnCount(id, visibility(style, state.visibility)))
    let declared =
      style.retained["border-collapse"]?.lowercased() == "collapse"
      ? "0"
      : style.retained["border-spacing"].flatMap { cssWords($0).first }
        ?? attributePixels(id, "cellspacing") ?? "2px"
    let padding = attributePixels(id, "cellpadding") ?? "1px"
    let cells =
      [("padding-left", padding), ("padding-right", padding)]
      + borders(borders(attributePixels(id, "border")).isEmpty ? nil : "1px")
    let spacing = offsetPixels(declared, font: state.font, percent: state.font)
    let share = (room - spacing * (count + 1)) / count
    if share >= state.font || spacing == 0 {
      return Columns(share: share, spacing: spacing, cells: cells)
    }
    style.override([("border-spacing", "0")])
    return Columns(share: room / count, spacing: 0, cells: cells)
  }

  // MARK: Table grid

  /// The parts of a table that reach the output. A collapsed column still takes its slots.
  private func parts(of parent: Int, _ names: [String], _ visibility: String = "visible") -> [Int] {
    tree[parent].children.filter { id in
      guard tree[id].kind == .element, names.contains(tree[id].name) else { return false }
      let style = document.style(of: id)
      return tree[id].name.hasPrefix("col")
        ? tree[id].attribute("hidden") == nil && style.declared["display"]?.lowercased() != "none"
        : !isDropped(id, style, visibility)
    }
  }

  private func isDroppedColumnGroup(_ id: Int) -> Bool {
    guard tree[id].name == "colgroup" else { return false }
    let columns = document.elements(of: id, "col")
    return !columns.isEmpty && columns.allSatisfy { isDropped($0, document.style(of: $0)) }
  }

  private func spend(_ slots: Int, _ work: inout Int) throws {
    work -= slots
    if work < 0 { throw SanitizedHTML.Refused() }
  }

  /// The columns a table declares, and those it collapses.
  private func tracks(_ table: Int, _ visible: String, _ work: inout Int) throws -> (
    collapsed: Set<Int>, count: Int
  ) {
    var collapsed: Set<Int> = []
    var column = 0
    for group in parts(of: table, ["colgroup"]) {
      let groupVisibility = visibility(document.style(of: group), visible)
      let columns = parts(of: group, ["col"])
      if columns.isEmpty, !document.elements(of: group, "col").isEmpty { continue }
      let tracks =
        columns.isEmpty
        ? [(group, groupVisibility)]
        : columns.map { ($0, visibility(document.style(of: $0), groupVisibility)) }
      for (id, visibility) in tracks {
        let count = span(tree[id].attribute("span"), "span")
        try spend(count, &work)
        if visibility == "collapse" { collapsed.formUnion(column..<column + count) }
        column += count
      }
    }
    return (collapsed, column)
  }

  /// Places cells as table layout does. Returns the most columns a row group fills.
  private func place(
    _ table: Int, _ visible: String, collapsed: Set<Int>, cells: inout Set<Int>, _ work: inout Int
  ) throws -> Int {
    var most = 0
    for group in parts(of: table, ["thead", "tbody", "tfoot"], visible) {
      var occupied: [Int] = []
      for row in parts(of: group, ["tr"], visibility(document.style(of: group), visible)) {
        try spend(occupied.count, &work)
        var column = 0
        var isStack = false
        for cell in parts(of: row, ["td", "th"]) {
          let isStacked = document.isStacked(cell, at: breakpoint)
          defer { isStack = isStacked }
          // Neighbors that stack share one slot.
          if isStacked, isStack {
            if collapsed.contains(column - 1) { cells.insert(cell) }
            continue
          }
          let width = isStacked ? 1 : span(tree[cell].attribute("colspan"), "colspan")
          try spend((occupied.count + width) * 2, &work)
          while column < occupied.count, occupied[column] > 0 { column += 1 }
          let rows = isStacked ? 1 : span(tree[cell].attribute("rowspan"), "rowspan")
          let end = column + width
          if (column..<end).allSatisfy(collapsed.contains) { cells.insert(cell) }
          if end > occupied.count {
            occupied += Array(repeating: 0, count: end - occupied.count)
          }
          for index in column..<end {
            occupied[index] = max(occupied[index], rows == 0 ? .max : rows)
          }
          column = end
        }
        for index in occupied.indices where occupied[index] > 0 && occupied[index] < .max {
          occupied[index] -= 1
        }
      }
      most = max(most, occupied.count)
    }
    return most
  }

  /// Cells that lie entirely in collapsed columns. Past the limit, a layout is refused, but
  /// text keeps the cells not yet placed, so the message can still be read.
  private mutating func collapsedCells(of table: Int, _ visibility: String) throws -> Set<Int> {
    var work = tableWork
    defer { tableWork = work }
    var cells: Set<Int> = []
    do {
      let collapsed = try tracks(table, visibility, &work).collapsed
      if !collapsed.isEmpty {
        _ = try place(table, visibility, collapsed: collapsed, cells: &cells, &work)
      }
    } catch {
      if document.hasLayout { throw error }
    }
    return cells
  }

  private mutating func columnCount(_ table: Int, _ visibility: String) throws -> Int {
    var work = columnWork
    defer { columnWork = work }
    var cells: Set<Int> = []
    return max(
      1, try tracks(table, visibility, &work).count,
      try place(table, visibility, collapsed: [], cells: &cells, &work))
  }
}

/// A `cid:` reference as MIME parts name themselves.
private func contentID(_ source: String) -> String? {
  guard source.prefix(4).lowercased() == "cid:",
    var id = String(source.dropFirst(4)).removingPercentEncoding
  else { return nil }
  if id.hasPrefix("<") { id.removeFirst() }
  if id.hasSuffix(">") { id.removeLast() }
  return id.isEmpty || id.utf16.count > 998 || id.contains(where: \.isWhitespace) ? nil : id
}
