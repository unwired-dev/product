import Foundation

// Which sender styles the reader keeps, and what they become. The rules are ADR 0029's; the
// maintained reader's are in packages/mail-core/src/html-sanitizer.ts.

/// Reader geometry in CSS pixels. Fonts below the minimum count as unreadable.
enum ReaderMetrics {
  static let bodyFont = 13.0
  static let narrowest = 320.0
  static let minimumText = 4.0
}

private func set(_ names: String) -> Set<String> {
  Set(names.split(separator: " ").map(String.init))
}

private let wide: Set<String> = ["inherit", "initial", "unset", "revert", "revert-layer"]
func isWideKeyword(_ value: String) -> Bool { wide.contains(value.lowercased()) }

private let keptProperties = set(
  """
  border border-bottom border-bottom-style border-bottom-width border-collapse border-left \
  border-left-style border-left-width border-right border-right-style border-right-width \
  border-spacing border-style border-top border-top-style border-top-width border-width display \
  font-family font-size font-style font-weight height letter-spacing line-height margin \
  margin-bottom margin-left margin-right margin-top max-height max-width min-height min-width \
  overflow-wrap padding padding-bottom padding-left padding-right padding-top text-align \
  text-decoration text-indent text-transform vertical-align visibility white-space width \
  word-break word-wrap
  """)

private let dimensionProperties = set("width height max-width max-height min-width min-height")
private let offsetTokens = [
  "margin": 4, "margin-top": 1, "margin-right": 1, "margin-bottom": 1, "margin-left": 1,
  "text-indent": 1,
]
private let fontKeywords = set(
  """
  xx-small x-small small medium large x-large xx-large xxx-large larger smaller inherit initial \
  unset revert revert-layer
  """)
private let boxKeywords = set("min-content max-content fit-content stretch")
private let boxUnits = set("% px em rem ex ch vw vh vmin vmax cm mm in pt pc")
private let textUnits = set("% px em rem cm mm q in pt pc")
private let sourceUnits: Set<String> = {
  var units = set("% px cm mm q in pt pc")
  for unit in ["em", "ex", "cap", "ch", "ic", "lh"] { units.formUnion([unit, "r" + unit]) }
  for suffix in ["w", "h", "i", "b", "min", "max"] {
    units.formUnion(["v", "sv", "lv", "dv", "cq"].map { $0 + suffix })
  }
  return units
}()

private let displays = set(
  """
  block inline inline-block list-item table table-row table-cell table-row-group \
  table-header-group table-footer-group table-column table-column-group table-caption
  """)
private let sourceDisplays = set(
  """
  none contents list-item inline-block inline-table inline-flex inline-grid -webkit-box \
  -webkit-inline-box -webkit-flex -webkit-inline-flex table-row-group table-header-group \
  table-footer-group table-row table-cell table-column-group table-column table-caption block \
  inline flow flow-root table flex grid
  """)

private let cssSpaces = CharacterSet(charactersIn: " \t\n\r\u{C}")

/// Words as a browser or a script separates them.
func cssWords(_ value: String) -> [String] {
  value.unicodeScalars.split { $0.properties.isWhitespace || $0 == "\u{FEFF}" }.map(String.init)
}

/// Whether WebKit would accept a declaration. An invalid one never replaces a valid one.
func acceptsDeclaration(_ name: String, _ value: String) -> Bool {
  guard !value.isEmpty else { return false }
  if name == "font" { return shorthandSize(value) != nil }
  let sized = dimensionProperties.contains(name) || name == "font-size" || name == "line-height"
  let grammar =
    sized || offsetTokens[name] != nil || ["display", "visibility", "opacity"].contains(name)
  guard grammar else { return true }
  guard value.utf8.allSatisfy({ $0 < 0x80 }) else { return false }
  let value = value.lowercased()
  if wide.contains(value) { return true }
  switch name {
  case "opacity": return cssOpacity(value) != nil
  case "visibility": return ["visible", "hidden", "collapse"].contains(value)
  case "display":
    let parts = value.components(separatedBy: cssSpaces).filter { !$0.isEmpty }
    if parts.count == 1 { return sourceDisplays.contains(parts[0]) }
    let outside = ["block", "inline"]
    let inside = ["flow", "flow-root", "table", "flex", "grid"]
    return parts.count == 2
      && (outside.contains(parts[0]) && inside.contains(parts[1])
        || inside.contains(parts[0]) && outside.contains(parts[1]))
  case _ where sized:
    if let size = CSSNumber(value), size.unit.isEmpty || sourceUnits.contains(size.unit) {
      return size.amount.isFinite && size.amount >= 0
        && (name == "line-height" || !size.unit.isEmpty || size.amount == 0)
    }
    if name == "font-size" { return fontKeywords.contains(value) }
    if name == "line-height" { return value == "normal" }
    return boxKeywords.contains(value) || value == (name.hasPrefix("max-") ? "none" : "auto")
  default: return isOffset(name, value) && !value.utf8.contains(11)
  }
}

/// CSS-wide keywords stand alone, `auto` belongs only to margins, and a length needs its unit.
private func isOffset(_ name: String, _ value: String) -> Bool {
  if isWideKeyword(value) { return true }
  let tokens = cssWords(value)
  return tokens.count <= offsetTokens[name] ?? 0
    && tokens.allSatisfy { token in
      if name != "text-indent", token.lowercased() == "auto" { return true }
      guard let number = CSSNumber(token) else { return false }
      return number.unit.isEmpty ? number.amount == 0 : boxUnits.contains(number.unit)
    }
}

/// Plain color functions carry no geometry. Each becomes a space.
private func withoutColors(_ value: String) -> String {
  guard value.utf8.contains(UInt8(ascii: "(")) else { return value }
  let text = Array(value.utf8)
  var result: [UInt8] = []
  var index = 0
  func isWord(_ byte: UInt8) -> Bool {
    byte == 95 || (48...57).contains(byte) || (97...122).contains(byte | 32)
  }
  scan: while index < text.count {
    if index == 0 || !isWord(text[index - 1]) {
      for name in ["rgba(", "rgb(", "hsla(", "hsl("] {
        let end = index + name.utf8.count
        guard end <= text.count,
          zip(name.utf8, text[index..<end]).allSatisfy({ $0 == $1 | 32 || $0 == $1 }),
          let close = text[end...].firstIndex(where: { $0 == 40 || $0 == 41 }), text[close] == 41
        else { continue }
        result.append(32)
        index = close + 1
        continue scan
      }
    }
    result.append(text[index])
    index += 1
  }
  return String(decoding: result, as: UTF8.self)
}

/// Values that could load, run, reference or leave their declaration.
private func isSafe(_ value: String) -> Bool {
  let text = value.utf8
  if text.contains(where: { "@\\<>{}".utf8.contains($0) }) { return false }
  guard text.contains(where: { "(:/-".utf8.contains($0) }) else { return true }
  let lower = value.lowercased()
  if ["image-set", "javascript:", "/*"].contains(where: lower.contains) { return false }
  guard text.contains(UInt8(ascii: "(")) else { return true }
  let packed = String(
    String.UnicodeScalarView(lower.unicodeScalars.filter { !$0.properties.isWhitespace }))
  if ["url(", "expression(", "var(", "attr(", "env("].contains(where: packed.contains) {
    return false
  }
  // Outside quotes, a function's geometry has no bound the reader knows.
  var quote: Unicode.Scalar?
  var unquoted = String.UnicodeScalarView()
  let scalars = Array(lower.unicodeScalars)
  for (index, scalar) in scalars.enumerated() {
    if let open = quote {
      if scalar == open { quote = nil }
    } else if scalar == "\"" || scalar == "'", scalars[(index + 1)...].contains(scalar) {
      quote = scalar
    } else {
      unquoted.append(scalar)
    }
  }
  return !withoutColors(String(unquoted)).utf8.contains(UInt8(ascii: "("))
}

private func keeps(_ name: String, _ value: String) -> Bool {
  guard keptProperties.contains(name), !value.isEmpty, isSafe(value) else { return false }
  let lower = value.lowercased()
  switch name {
  case "display": return displays.contains(lower)
  case "visibility":
    return ["visible", "hidden", "collapse"].contains(lower) || wide.contains(lower)
  case "font-size", "line-height":
    if let size = CSSNumber(lower), size.unit.isEmpty || textUnits.contains(size.unit) {
      return size.amount.isFinite && size.amount >= 0
        && (name == "line-height" || !size.unit.isEmpty || size.amount == 0)
    }
    return name == "font-size"
      ? fontKeywords.contains(lower) : lower == "normal" || wide.contains(lower)
  case _ where dimensionProperties.contains(name):
    if let size = CSSNumber(lower) {
      return !lower.hasPrefix("-")
        && (size.unit.isEmpty ? size.amount == 0 : boxUnits.contains(size.unit))
    }
    return lower == "auto" || boxKeywords.contains(lower) || wide.contains(lower)
  case _ where offsetTokens[name] != nil: return isOffset(name, value)
  default: return true
  }
}

/// Sender CSS cannot pull content over other content: negative offsets become zero, and text wraps
/// inside its box instead of overflowing onto a neighbour.
private func withoutOverlap(_ name: String, _ value: String) -> String? {
  if offsetTokens[name] != nil {
    return cssWords(value).map { $0.hasPrefix("-") ? "0" : $0 }.joined(separator: " ")
  }
  let lower = value.lowercased()
  switch name {
  case "white-space":
    let wraps = lower == "nowrap" ? "normal" : lower == "pre" ? "pre-wrap" : lower
    return ["normal", "pre-wrap", "pre-line", "break-spaces", "inherit", "initial", "unset"]
      .contains(wraps) ? wraps : nil
  case "overflow-wrap", "word-wrap":
    return ["break-word", "anywhere", "inherit", "unset"].contains(lower) ? lower : nil
  default: return value
  }
}

/// Native table parts keep their role, which the column grid relies on.
let tableDisplays = [
  "table": "table", "col": "table-column", "colgroup": "table-column-group",
  "thead": "table-header-group", "tbody": "table-row-group", "tfoot": "table-footer-group",
  "tr": "table-row", "td": "table-cell", "th": "table-cell",
]

/// The words before a `font` shorthand's size. Each group is named once, `normal` more often.
private let fontPrefixes = [
  ["italic", "oblique"], ["small-caps"], ["bold", "bolder", "lighter"],
  [
    "ultra-condensed", "extra-condensed", "condensed", "semi-condensed", "semi-expanded",
    "expanded", "extra-expanded", "ultra-expanded",
  ],
]
private let systemFonts: Set = [
  "caption", "icon", "menu", "message-box", "small-caption", "status-bar",
]

// Literals inside a function would be parsed again for every declaration. `\s` would also take the
// spaces that CSS reads as part of a word.

/// Nothing changes it, and matching only reads it.
nonisolated(unsafe) private let selectorPattern =
  #/([A-Za-z][0-9A-Za-z]*)?((?:\.-?[_A-Za-z][0-9A-Za-z_\-]*)*)/#
/// Nothing changes it, and matching only reads it.
nonisolated(unsafe) private let fontWord =
  #/([a-z0-9.+-]+)[ \t\n\r\f]+/#.matchingSemantics(.unicodeScalar)
/// Nothing changes it, and matching only reads it.
nonisolated(unsafe) private let sizeAndFamily =
  #/([^ \t\n\r\f\/"',]+)(?:[ \t\n\r\f]*\/[ \t\n\r\f]*([^ \t\n\r\f\/"',]+))?(?:[ \t\n\r\f]+|(?=["']))(.+)/#
  .matchingSemantics(.unicodeScalar).dotMatchesNewlines()
/// Nothing changes it, and matching only reads it.
nonisolated(unsafe) private let fontFamilyName =
  #/[ \t\n\r\f]*(?:"[^"\n\r\f]*"|'[^'\n\r\f]*'|(-?[a-z_\u{80}-\u{10FFFF}][-a-z0-9_\u{80}-\u{10FFFF}]*(?:[ \t\n\r\f]+-?[a-z_\u{80}-\u{10FFFF}][-a-z0-9_\u{80}-\u{10FFFF}]*)*))[ \t\n\r\f]*/#
  .matchingSemantics(.unicodeScalar)

/// The size in a `font` shorthand WebKit accepts. A doubtful one counts as invalid, so it cannot
/// show text again that another declaration hides.
private func shorthandSize(_ font: String) -> String? {
  let lower = font.lowercased().trimmingCharacters(in: cssSpaces)
  if isWideKeyword(lower) { return lower }
  if systemFonts.contains(lower) { return "medium" }
  var rest = lower[...]
  var groups = Set<Int>()
  var prefixes = 0
  while let match = rest.prefixMatch(of: fontWord) {
    let word = String(match.1)
    let isWeight =
      CSSNumber(word).map { $0.unit.isEmpty && (1...1000).contains($0.amount) } ?? false
    if word != "normal" {
      guard let group = isWeight ? 2 : fontPrefixes.firstIndex(where: { $0.contains(word) }) else {
        break
      }
      guard groups.insert(group).inserted else { return nil }
    }
    prefixes += 1
    rest = rest[match.range.upperBound...]
  }
  guard prefixes <= 4, let match = rest.wholeMatch(of: sizeAndFamily) else { return nil }
  let size = String(match.1)
  let line = match.2.map(String.init)
  guard !isWideKeyword(size), keeps("font-size", size),
    line.map({ !isWideKeyword($0) && keeps("line-height", $0) }) ?? true,
    isFontFamily(match.3)
  else { return nil }
  return size
}

/// Names in quotes, or as words that start like a name, between commas.
private func isFontFamily(_ value: Substring) -> Bool {
  var rest = value
  while let match = rest.prefixMatch(of: fontFamilyName) {
    if let words = match.1, isWideKeyword(String(words)) || words == "default" { return false }
    rest = rest[match.range.upperBound...]
    if rest.isEmpty { return true }
    guard rest.first == "," else { return false }
    rest = rest.dropFirst()
  }
  return false
}

/// An element's style: what the sender declared, and what WebKit receives.
struct ReaderStyle {
  var declared = CSSProperties()
  var retained = CSSProperties()
  var hidden = false
  /// The size a `font` shorthand sets. The reader drops the shorthand itself.
  private var shorthandFont: String?

  init() {}
  init(_ source: CSSDeclarations, tag: String) {
    declared = source.declared
    for (name, value) in declared.entries
    where !source.unsafe.contains(name) && keeps(name, value) {
      if let value = withoutOverlap(name, value) { retained.append(name, value) }
    }
    if let display = tableDisplays[tag], retained["display"]?.lowercased() != display {
      retained["display"] = nil
    }
    let opacity = declared["opacity"].flatMap(cssOpacity)
    hidden =
      declared["display"]?.lowercased() == "none" || opacity.map { $0.isNaN || $0 <= 0 } ?? false
      // A column box shows none of its content.
      || !["col", "colgroup", "img"].contains(tag)
        && ["table-column", "table-column-group"].contains(declared["display"]?.lowercased())
    let fonts = declared.entries.filter { $0.name == "font" || $0.name == "font-size" }
    let font = fonts.last { source.important.contains($0.name) } ?? fonts.last
    if let font, font.name == "font", !source.unsafe.contains("font") {
      shorthandFont = shorthandSize(font.value)
    }
  }

  /// Applies a shorthand's size where it hides text, or shows text again.
  mutating func applyShorthandFont(parent: Double) {
    guard let shorthandFont else { return }
    var style = ReaderStyle()
    style.retained["font-size"] = shorthandFont
    let sizes = [parent, fontSize(style, "", parent: parent), fontSize(self, "", parent: parent)]
    guard sizes.contains(where: { $0 < ReaderMetrics.minimumText }) else { return }
    retained.append("font-size", shorthandFont)
  }

  /// Overrides follow the sender's shorthands.
  mutating func override(_ entries: [(String, String)]) {
    for (name, value) in entries { retained.append(name, value) }
  }
}

/// A signed length in pixels, given what `em` and percentages refer to.
func pixels(_ value: String?, font: Double, percent: Double) -> Double? {
  guard let value, let number = CSSNumber(value.trimmingCharacters(in: .whitespacesAndNewlines))
  else { return nil }
  if number.amount == 0 { return 0 }
  let scale: Double
  switch number.unit {
  case "px": scale = 1
  case "em": scale = font
  case "ex", "ch": scale = font / 2
  case "%": scale = percent / 100
  case "pt": scale = 96 / 72
  case "pc", "rem": scale = 16
  case "in": scale = 96
  case "cm": scale = 96 / 2.54
  case "mm": scale = 96 / 25.4
  case "q": scale = 96 / 101.6
  case "vw", "vh", "vmin", "vmax": scale = ReaderMetrics.narrowest / 100
  default: return nil
  }
  return number.amount * scale
}

/// A length or percentage, as opposed to a keyword or an emitted expression.
func isDefinite(_ value: String?) -> Bool { pixels(value, font: 1, percent: 1) != nil }

/// Spacing this large pushes content out of the narrowest reader.
func isFar(_ value: String?, font: Double) -> Bool {
  pixels(value, font: font, percent: ReaderMetrics.narrowest) ?? 0 >= ReaderMetrics.narrowest
}

/// A number as CSS writes it.
func css(_ value: Double) -> String {
  value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
}

// MARK: - Fonts and lines

private let defaultFonts = [
  "h1": "2em", "h2": "1.5em", "h3": "1.17em", "h5": "0.83em", "h6": "0.67em", "small": "smaller",
  "sub": "smaller", "sup": "smaller",
]
private let keywordFonts = [
  "xx-small": 9.0, "x-small": 10, "small": 13, "medium": 16, "initial": 16, "large": 18,
  "x-large": 24, "xx-large": 32, "xxx-large": 48,
]
private func fontValue(_ style: ReaderStyle, _ tag: String) -> String? {
  let value = style.retained["font-size"]?.lowercased()
  return value == nil || value == "revert" || value == "revert-layer" ? defaultFonts[tag] : value
}

func fontSize(_ style: ReaderStyle, _ tag: String, parent: Double) -> Double {
  guard let value = fontValue(style, tag) else { return parent }
  if let keyword = keywordFonts[value] { return keyword }
  if value == "larger" { return parent * 1.2 }
  if value == "smaller" { return parent / 1.2 }
  let size = pixels(value, font: parent, percent: parent) ?? parent
  return size < 0 ? parent : size
}

/// Text sizes keep to the model: tiny ones are pinned, relative ones get a readable floor.
func normalizeFont(_ style: inout ReaderStyle, _ tag: String, font: Double) {
  guard var value = fontValue(style, tag) else { return }
  if value == "larger" { value = "120%" }
  if value == "smaller" { value = "\(css(100 / 1.2))%" }
  if font < ReaderMetrics.minimumText {
    value = "\(css(font))px"
  } else if value.hasSuffix("em") || value.hasSuffix("%") {
    value = "max(4px, \(value))"
  }
  style.retained["font-size"] = value
}

/// An inherited line height: a factor, a length, or the font's own metrics.
enum LineHeight {
  case factor(Double)
  case pixels(Double)
  case normal

  init(_ value: String?, parent: LineHeight, font: Double) {
    guard let value = value?.lowercased(), value != "inherit", value != "unset" else {
      self = parent
      return
    }
    if value == "normal" || isWideKeyword(value) {
      self = .normal
    } else if let number = CSSNumber(value), number.unit.isEmpty, number.amount.isFinite,
      number.amount >= 0
    {
      self = .factor(number.amount)
    } else if let height = MailContent.pixels(value, font: font, percent: font), height >= 0 {
      self = .pixels(height)
    } else {
      self = parent
    }
  }

  /// The font's own metrics are never shorter than the font.
  func height(font: Double) -> Double {
    switch self {
    case .factor(let factor): factor * font
    case .pixels(let pixels): pixels
    case .normal: .infinity
    }
  }
}

// MARK: - Boxes

private let spacing = set(
  """
  padding padding-top padding-bottom padding-left padding-right border border-top border-bottom \
  border-left border-right border-width border-top-width border-bottom-width border-left-width \
  border-right-width border-spacing
  """)

/// Drops or bounds spacing that would push text out of the reader.
func normalizeSpacing(_ style: inout ReaderStyle, font: Double) {
  if isFar(style.retained["text-indent"], font: font) { style.retained["text-indent"] = "0" }
  for name in ["vertical-align", "letter-spacing"]
  where abs(pixels(style.retained[name], font: font, percent: font) ?? 0)
    >= ReaderMetrics.narrowest
  {
    style.retained[name] = "0"
  }
  if let value = style.retained["line-height"],
    let height = pixels(value, font: font, percent: font)
      ?? CSSNumber(value).flatMap({ $0.unit.isEmpty ? $0.amount * font : nil }),
    height >= ReaderMetrics.narrowest
  {
    style.retained["line-height"] = "normal"
  }
  // Desktop widths stay, bounded by what holds them.
  for name in ["width", "min-width"] {
    if let value = style.retained[name], isFar(value, font: font) {
      style.retained[name] = "min(100%, \(value))"
    }
  }
  for name in ["height", "min-height"] where isFar(style.retained[name], font: font) {
    style.retained[name] = nil
  }
  for (name, value) in style.retained.entries
  where spacing.contains(name)
    && cssWords(withoutColors(value)).contains(where: { isFar($0, font: font) })
  {
    style.retained[name] = nil
  }
}

/// The physical margins a style sets, including shorthand resets.
func marginEdges(_ style: ReaderStyle, inherited: [String: String]) -> [String: String] {
  var edges: [String: String] = [:]
  func assign(_ edge: String, _ value: String) {
    let lower = value.lowercased()
    edges[edge] =
      lower == "inherit" ? inherited[edge] ?? "0" : isWideKeyword(lower) ? "0" : value
  }
  for (name, value) in style.retained.entries {
    if name == "margin" {
      let sides = Sides(value)
      assign("top", sides.top)
      assign("right", sides.right)
      assign("bottom", sides.bottom)
      assign("left", sides.left)
    } else if name.hasPrefix("margin-") {
      assign(String(name.dropFirst(7)), value)
    }
  }
  return edges
}

private struct Sides {
  let top, right, bottom, left: String
  init(_ value: String) {
    let parts = cssWords(value)
    top = parts.first ?? "0"
    right = parts.count > 1 ? parts[1] : top
    bottom = parts.count > 2 ? parts[2] : top
    left = parts.count > 3 ? parts[3] : right
  }
}

/// Table boxes grow to their content by themselves.
func isTableBox(_ display: String) -> Bool {
  display.hasPrefix("table") && display != "table-caption"
}

private let borderStyles = set(
  "none hidden dotted dashed solid double groove ridge inset outset")
private let borderWidths = ["thin": "1px", "medium": "3px", "thick": "5px"]

/// A box's left and right margins, borders and paddings as nonzero lengths.
func horizontalOffsets(_ entries: [(name: String, value: String)], defaults: [(String, String)])
  -> [String]
{
  var edges = Dictionary(defaults, uniquingKeysWith: { $1 })
  for (name, value) in entries {
    let parts = name.split(separator: "-").map(String.init)
    guard let box = parts.first, ["margin", "padding", "border"].contains(box) else { continue }
    let plain = cssWords(withoutColors(value))
    // A negative padding or border is invalid.
    if box != "margin", plain.contains(where: { $0.hasPrefix("-") }) { continue }
    var rest = parts.dropFirst()
    let side = rest.first.flatMap { ["left", "right"].contains($0) ? $0 : nil }
    if side != nil { rest = rest.dropFirst() }
    let part = rest.first
    guard rest.count <= 1, part == nil || part == "width" || part == "style" else { continue }
    for edge in side.map({ [$0] }) ?? ["left", "right"] {
      let sides = Sides(value)
      let own =
        side == nil && name != "border" ? (edge == "left" ? sides.left : sides.right) : value
      if box == "border", part == nil {
        edges["border-\(edge)-style"] =
          plain.first { borderStyles.contains($0.lowercased()) } ?? "none"
        edges["border-\(edge)-width"] =
          plain.first { borderWidths[$0.lowercased()] != nil || isDefinite($0) } ?? "medium"
      } else {
        edges["\(box)-\(edge)" + (part.map { "-" + $0 } ?? "")] = own
      }
    }
  }
  return ["left", "right"].flatMap { side -> [String?] in
    let style = edges["border-\(side)-style"]?.lowercased() ?? ""
    return [
      edges["margin-\(side)"], edges["padding-\(side)"],
      ["", "none", "hidden"].contains(style) ? nil : edges["border-\(side)-width"] ?? "medium",
    ]
  }.compactMap { value in
    guard let value = value.map({ borderWidths[$0.lowercased()] ?? $0 }),
      value.lowercased() != "auto", !value.hasPrefix("-"),
      pixels(value, font: 1, percent: 1) != 0
    else { return nil }
    return value
  }
}

/// Viewport lengths grow past the narrowest reader, so here they have no bound.
func offsetPixels(_ value: String, font: Double, percent: Double) -> Double {
  let unit = CSSNumber(value)?.unit ?? ""
  if ["vw", "vh", "vmin", "vmax"].contains(unit) { return .infinity }
  return pixels(value, font: font, percent: percent) ?? .infinity
}

/// A width as the sender set it, before it was bounded.
func senderWidth(_ value: String) -> String {
  guard value.hasPrefix("min(100%,"), value.hasSuffix(")") else { return value }
  return value.dropFirst(9).dropLast().trimmingCharacters(in: .whitespaces)
}

/// What a box's offsets leave of the box around it.
func widthLeft(_ offsets: [String]) -> String {
  offsets.isEmpty ? "100%" : "calc(100% - \(offsets.joined(separator: " - ")))"
}

/// Sender boxes keep their text inside them: fixed heights become minimums, and inside a box of
/// sender width no width exceeds what that box leaves.
func containBox(_ style: inout ReaderStyle, display: String, offsets: [String]?) {
  let height = style.retained["height"]
  let minimum = style.retained["min-height"]
  var retained = CSSProperties()
  for (name, value) in style.retained.entries {
    switch name {
    case "max-height": continue
    case "min-height": if !isDefinite(height) { retained[name] = value }
    case "height":
      guard isDefinite(value) else { continue }
      // A percentage of an automatic height is zero, even inside max().
      if let minimum, isDefinite(minimum) {
        let mixed = value.hasSuffix("%") != minimum.hasSuffix("%")
        retained["min-height"] =
          mixed
          ? (value.hasSuffix("%") ? minimum : value) : "max(\(value), \(minimum))"
      } else {
        retained["min-height"] = value
      }
    case "width", "min-width", "max-width":
      guard let offsets else {
        retained[name] = value
        continue
      }
      let width = senderWidth(value)
      let lower = width.lowercased()
      if isDefinite(width) {
        retained[name] = "min(\(widthLeft(offsets)), \(width))"
      } else if name == "width", lower == "inherit" {
        retained[name] = widthLeft(offsets)
      } else if !["content", "stretch", "inherit"].contains(where: lower.contains) {
        retained[name] = width
      }
    default: retained[name] = value
    }
  }
  style.retained = retained
  if let offsets, display == "inline-block",
    !["width", "max-width"].contains(where: {
      let value = retained[$0]
      return isDefinite(value) || value?.hasPrefix("min(") == true
    })
  {
    style.retained["max-width"] = widthLeft(offsets)
  }
}

/// Spacing with its percentages in pixels, also where no space parts them.
func withoutPercentages(_ value: String, font: Double, of width: Double?) -> String {
  cssWords(value.replacing("%", with: "% ")).map { word in
    guard word.hasSuffix("%") else { return word }
    let length = pixels(word, font: font, percent: width ?? ReaderMetrics.narrowest)
    return length.map { css($0) + "px" } ?? "0"
  }.joined(separator: " ")
}

/// A stacked cell can be as narrow as its text. There a share of the width leaves room for the
/// box's own offsets, and no width is less than the text needs.
func containStackedBox(
  _ style: inout ReaderStyle, isTable: Bool, width: String?, offsets: [String]
) {
  if isTable, style.retained["width"] == nil, let width, width.contains("%") {
    style.retained["width"] = width.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  for name in ["width", "min-width"] where !offsets.isEmpty {
    guard let value = style.retained[name] else { continue }
    if value.lowercased() == "inherit" {
      style.retained[name] = name == "width" ? widthLeft(offsets) : "0"
    } else if value.contains("%"), !value.hasPrefix("min(calc") {
      style.retained[name] = "min(\(widthLeft(offsets)), \(senderWidth(value)))"
    }
  }
  guard !isTable, style.retained["width"] ?? style.retained["max-width"] != nil else { return }
  if style.retained["min-width"].map({ $0.contains("%") || !isDefinite($0) }) ?? true {
    style.retained["min-width"] = "min-content"
  } else if style.retained["width"]?.contains("%") == true {
    style.retained["width"] = "auto"
  }
}

/// The width a box leaves its text in the narrowest reader, inside boxes of sender width.
func roomIn(_ style: ReaderStyle, display: String, parent: Double?, used: Double, font: Double)
  -> Double?
{
  if isTableBox(display) { return parent.map { $0 - used } }
  let percent = (parent ?? ReaderMetrics.narrowest) - used
  let own =
    display == "inline"
    ? .infinity
    : ["width", "max-width"].map { name -> Double in
      let value = senderWidth(style.retained[name] ?? "")
      return value.lowercased() == "inherit"
        ? percent : pixels(value, font: font, percent: percent) ?? .infinity
    }.min()!
  return own == .infinity && parent == nil ? nil : min(own, percent)
}

// MARK: - Responsive rules

/// A `max-width` media rule whose selectors are only elements and classes.
struct ResponsiveRule {
  let breakpoint: Double
  let selectors: [(tag: String?, classes: [String])]
  var normal: [(name: String, value: String)] = []
  var important: [(name: String, value: String)] = []

  /// How specifically the rule matches an element, if it does.
  func specificity(tag: String, classes: Set<String>) -> Int? {
    selectors.filter { ($0.tag == nil || $0.tag == tag) && $0.classes.allSatisfy(classes.contains) }
      .map { $0.classes.count * 2 + ($0.tag == nil ? 0 : 1) }.max()
  }
}

/// Visibility and decoration never depend on the reader's width. Neither does display, except where
/// a narrower reader stacks a table's cells.
func isRestated(_ name: String) -> Bool {
  !["display", "visibility", "text-decoration"].contains(name)
}

func responsiveRules(_ sheets: [String]) -> [ResponsiveRule] {
  var rules: [ResponsiveRule] = []
  for sheet in sheets {
    let tokens = cssTokens(sheet)
    guard let blocks = blocks(tokens[...]) else { return [] }
    for (prelude, block) in blocks {
      guard prelude.first?.kind == .atKeyword, prelude.first?.value.lowercased() == "media" else {
        continue
      }
      let breakpoint =
        cssSource(prelude.dropFirst(), comment: " ").lowercased()
        .split(separator: ",").map { mediaWidth(String($0)) }.max() ?? 0
      guard breakpoint > 0 else { continue }
      for (prelude, block) in MailContent.blocks(block) ?? [] {
        let selectors = selectors(cssSource(prelude, comment: " "))
        guard !selectors.isEmpty else { continue }
        let source = CSSDeclarations(cssSource(block, comment: " "))
        let kept = source.declared.entries.filter {
          (isRestated($0.name) || $0.name == "display") && !source.unsafe.contains($0.name)
            && keeps($0.name, $0.value)
        }
        rules.append(
          ResponsiveRule(
            breakpoint: breakpoint, selectors: selectors,
            normal: kept.filter { !source.important.contains($0.name) },
            important: kept.filter { source.important.contains($0.name) }))
      }
    }
  }
  // Bound the matching work one message can cause.
  var count = 0
  return rules.prefix(256).filter {
    count += $0.selectors.count
    return count <= 512
  }
}

/// Each `{}` block and what comes before it, or nothing past the nesting limit.
private func blocks(_ tokens: ArraySlice<CSSToken>)
  -> [(prelude: ArraySlice<CSSToken>, block: ArraySlice<CSSToken>)]?
{
  guard let components = cssComponents(tokens) else { return nil }
  var blocks: [(ArraySlice<CSSToken>, ArraySlice<CSSToken>)] = []
  var prelude: [CSSToken] = []
  for component in components {
    let first = tokens[component.range.lowerBound]
    if component.isBlock, first.source == "{" {
      let end = component.range.upperBound - (component.isClosed ? 1 : 0)
      blocks.append((trimmed(prelude[...]), tokens[component.range.lowerBound + 1..<end]))
      prelude = []
    } else if first.kind == .semicolon {
      prelude = []
    } else if first.kind != .cdo, first.kind != .cdc {
      prelude += tokens[component.range]
    }
  }
  return blocks
}

/// The width of `[only] screen|all and (max-width: Npx)`, or 0 for another query.
private func mediaWidth(_ query: String) -> Double {
  guard
    let match = query.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(
      of:
        #/(?:(?:only\s+)?(?:screen|all)\s+and\s+)?\(\s*max-width\s*:\s*([0-9]{1,4}(?:\.[0-9]+)?)px\s*\)/#
    )
  else { return 0 }
  return Double(match.1) ?? 0
}

/// A list of element and class selectors, or none when any selector is of another kind.
private func selectors(_ source: String) -> [(tag: String?, classes: [String])] {
  var selectors: [(tag: String?, classes: [String])] = []
  for part in source.split(separator: ",", omittingEmptySubsequences: false) {
    let selector = part.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !selector.isEmpty,
      let match = selector.wholeMatch(of: selectorPattern)
    else { return [] }
    selectors.append(
      (match.1.map { $0.lowercased() }, match.2.split(separator: ".").map(String.init)))
  }
  return selectors
}

// MARK: - Buttons

/// An opaque `#rrggbb` fill and the ink that contrasts with it.
func buttonColors(_ values: [String?]) -> (fill: String, ink: String)? {
  for value in values {
    let hex = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard hex.hasPrefix("#"), hex.utf8.count == 4 || hex.utf8.count == 7,
      let code = UInt32(hex.dropFirst(), radix: 16), !hex.contains("+")
    else { continue }
    let digits = hex.dropFirst()
    let fill = hex.utf8.count == 4 ? "#" + digits.map { "\($0)\($0)" }.joined() : hex
    let rgb = hex.utf8.count == 4 ? UInt32(fill.dropFirst(), radix: 16)! : code
    func channel(_ shift: UInt32) -> Double {
      let value = Double(rgb >> shift & 255) / 255
      return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    let luminance = 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    let white = 1.05 / (luminance + 0.05) >= (luminance + 0.05) / 0.05
    return (fill, white ? "#FFFFFF" : "#000000")
  }
  return nil
}
