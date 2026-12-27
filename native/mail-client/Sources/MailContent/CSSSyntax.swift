import Foundation

/// CSS tokens as the CSS Syntax standard reads them. Values stay as source text: the sanitizer
/// decides what each property may keep.
struct CSSToken {
  enum Kind {
    case comment, space, ident, function, atKeyword, hash, string, badString, url, badURL, number,
      delim, colon, semicolon, comma, open, close, cdo, cdc
  }
  let kind: Kind
  /// The token as written.
  let source: String
  /// An identifier's, function's or keyword's decoded name, or a delimiter.
  var value = ""
  /// A string the end of the input interrupts.
  var unterminated = false

  var isTrivia: Bool { kind == .comment || kind == .space }
  /// What closes the block or function this token opens.
  var closer: String? {
    if kind == .function { return ")" }
    return switch source {
    case "(": ")"
    case "[": "]"
    case "{": "}"
    default: nil
    }
  }
}

/// The deepest blocks and functions a value or a style sheet may nest.
let cssNestingLimit = 512

func cssTokens(_ source: String) -> [CSSToken] {
  var tokenizer = CSSTokenizer(scalars: Array(source.unicodeScalars))
  var tokens: [CSSToken] = []
  while let token = tokenizer.next() { tokens.append(token) }
  return tokens
}

private struct CSSTokenizer {
  let scalars: [Unicode.Scalar]
  var position = 0

  private func scalar(_ offset: Int = 0) -> Unicode.Scalar? {
    position + offset < scalars.count ? scalars[position + offset] : nil
  }
  private static func isSpace(_ scalar: Unicode.Scalar?) -> Bool {
    scalar == " " || scalar == "\t" || isNewline(scalar)
  }
  private static func isNewline(_ scalar: Unicode.Scalar?) -> Bool {
    scalar == "\n" || scalar == "\r" || scalar == "\u{C}"
  }
  private static func isDigit(_ scalar: Unicode.Scalar?) -> Bool {
    scalar.map { ("0"..."9").contains($0) } ?? false
  }
  private static func isHex(_ scalar: Unicode.Scalar) -> Bool {
    isDigit(scalar) || ("a"..."f").contains(scalar) || ("A"..."F").contains(scalar)
  }
  private static func startsName(_ scalar: Unicode.Scalar?) -> Bool {
    guard let scalar else { return false }
    if scalar.isASCII { return scalar == "_" || scalar.properties.isAlphabetic }
    switch scalar.value {
    case 0xB7, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x37D, 0x37F...0x1FFF, 0x200C, 0x200D, 0x203F,
      0x2040, 0x2070...0x218F, 0x2C00...0x2FEF, 0x3001...0xD7FF, 0xF900...0xFDCF, 0xFDF0...0xFFFD,
      0x10000...:
      return true
    default: return false
    }
  }
  private static func continuesName(_ scalar: Unicode.Scalar?) -> Bool {
    startsName(scalar) || isDigit(scalar) || scalar == "-"
  }
  private func escapes(_ offset: Int = 0) -> Bool {
    scalar(offset) == "\\" && !Self.isNewline(scalar(offset + 1))
  }
  private func startsIdentifier() -> Bool {
    if scalar() == "-" {
      return scalar(1) == "-" || Self.startsName(scalar(1)) || escapes(1)
    }
    return Self.startsName(scalar()) || escapes()
  }
  private func startsNumber() -> Bool {
    let offset = scalar() == "+" || scalar() == "-" ? 1 : 0
    return Self.isDigit(scalar(offset)) || scalar(offset) == "." && Self.isDigit(scalar(offset + 1))
  }

  private mutating func escape() -> Unicode.Scalar {
    guard let first = scalar() else { return "\u{FFFD}" }
    position += 1
    guard Self.isHex(first) else { return first == "\0" ? "\u{FFFD}" : first }
    var digits = String(first)
    while let next = scalar(), Self.isHex(next), digits.utf8.count < 6 {
      digits.unicodeScalars.append(next)
      position += 1
    }
    if Self.isSpace(scalar()) { position += scalar() == "\r" && scalar(1) == "\n" ? 2 : 1 }
    let code = UInt32(digits, radix: 16) ?? 0
    return code == 0 ? "\u{FFFD}" : Unicode.Scalar(code) ?? "\u{FFFD}"
  }

  private mutating func identifier() -> String {
    var name = String.UnicodeScalarView()
    while let scalar = scalar() {
      if Self.continuesName(scalar) {
        name.append(scalar)
        position += 1
      } else if scalar == "\0" {
        name.append("\u{FFFD}")
        position += 1
      } else if escapes() {
        position += 1
        name.append(escape())
      } else {
        break
      }
    }
    return String(name)
  }

  mutating func next() -> CSSToken? {
    guard let first = scalar() else { return nil }
    let start = position
    func token(_ kind: CSSToken.Kind, _ value: String = "", unterminated: Bool = false) -> CSSToken
    {
      var source = String.UnicodeScalarView()
      source.append(contentsOf: scalars[start..<position])
      return CSSToken(
        kind: kind, source: String(source), value: value, unterminated: unterminated)
    }
    if first == "/", scalar(1) == "*" {
      position += 2
      while position < scalars.count, !(scalar() == "*" && scalar(1) == "/") { position += 1 }
      position = min(position + 2, scalars.count)
      return token(.comment)
    }
    if Self.isSpace(first) {
      while Self.isSpace(scalar()) { position += 1 }
      return token(.space)
    }
    if first == "\"" || first == "'" {
      position += 1
      while let next = scalar() {
        if Self.isNewline(next) { return token(.badString) }
        position += 1
        if next == first { return token(.string) }
        if next == "\\", let escaped = scalar() {
          if Self.isNewline(escaped) {
            position += escaped == "\r" && scalar(1) == "\n" ? 2 : 1
          } else {
            _ = escape()
          }
        }
      }
      return token(.string, unterminated: true)
    }
    if startsNumber() {
      if first == "+" || first == "-" { position += 1 }
      while Self.isDigit(scalar()) { position += 1 }
      if scalar() == ".", Self.isDigit(scalar(1)) {
        position += 1
        while Self.isDigit(scalar()) { position += 1 }
      }
      if scalar() == "e" || scalar() == "E" {
        let sign = scalar(1) == "+" || scalar(1) == "-" ? 1 : 0
        if Self.isDigit(scalar(1 + sign)) {
          position += 1 + sign
          while Self.isDigit(scalar()) { position += 1 }
        }
      }
      if startsIdentifier() { _ = identifier() } else if scalar() == "%" { position += 1 }
      return token(.number)
    }
    if first == "-", scalar(1) == "-", scalar(2) == ">" {
      position += 3
      return token(.cdc)
    }
    if first == "<", scalar(1) == "!", scalar(2) == "-", scalar(3) == "-" {
      position += 4
      return token(.cdo)
    }
    if startsIdentifier() {
      let name = identifier()
      guard scalar() == "(" else { return token(.ident, name) }
      position += 1
      if name.lowercased() == "url" {
        var offset = 0
        while Self.isSpace(scalar(offset)) { offset += 1 }
        if scalar(offset) != "\"", scalar(offset) != "'" { return token(url()) }
      }
      return token(.function, name)
    }
    position += 1
    switch first {
    case "#", "@":
      if first == "#" ? Self.continuesName(scalar()) || escapes() : startsIdentifier() {
        let name = identifier()
        return token(first == "#" ? .hash : .atKeyword, name)
      }
      return token(.delim, String(first))
    case ":": return token(.colon)
    case ";": return token(.semicolon)
    case ",": return token(.comma)
    case "(", "[", "{": return token(.open)
    case ")", "]", "}": return token(.close)
    default: return token(.delim, String(first))
    }
  }

  private mutating func url() -> CSSToken.Kind {
    func bad(_ tokenizer: inout Self) -> CSSToken.Kind {
      while let next = tokenizer.scalar() {
        if tokenizer.escapes() {
          tokenizer.position += 1
          _ = tokenizer.escape()
        } else {
          tokenizer.position += 1
          if next == ")" { break }
        }
      }
      return .badURL
    }
    while Self.isSpace(scalar()) { position += 1 }
    while let next = scalar() {
      if next == ")" {
        position += 1
        return .url
      }
      if Self.isSpace(next) {
        while Self.isSpace(scalar()) { position += 1 }
        if scalar() == nil { return .url }
        if scalar() == ")" {
          position += 1
          return .url
        }
        return bad(&self)
      }
      if next == "\"" || next == "'" || next == "(" || next.value < 9 || next.value == 11
        || (14...31).contains(next.value) || next.value == 127
      {
        return bad(&self)
      }
      if next == "\\" {
        guard escapes() else { return bad(&self) }
        position += 1
        _ = escape()
      } else {
        position += 1
      }
    }
    return .url
  }
}

/// A token, or a whole block or function.
struct CSSComponent {
  let range: Range<Int>
  let isBlock: Bool
  /// Whether a block ends with its own closing token rather than with the input.
  var isClosed = true
}

/// The components of a run of tokens, or nothing past the nesting limit.
func cssComponents(_ tokens: ArraySlice<CSSToken>) -> [CSSComponent]? {
  var components: [CSSComponent] = []
  var open: [String] = []
  var start = tokens.startIndex
  for index in tokens.indices {
    let token = tokens[index]
    if open.isEmpty { start = index }
    if token.kind == .close, token.source == open.last {
      open.removeLast()
      if open.isEmpty { components.append(CSSComponent(range: start..<index + 1, isBlock: true)) }
    } else if let closer = token.closer {
      open.append(closer)
      if open.count > cssNestingLimit { return nil }
    } else if open.isEmpty {
      components.append(CSSComponent(range: index..<index + 1, isBlock: false))
    }
  }
  if !open.isEmpty {
    components.append(
      CSSComponent(range: start..<tokens.endIndex, isBlock: true, isClosed: false))
  }
  return components
}

func trimmed(_ tokens: ArraySlice<CSSToken>) -> ArraySlice<CSSToken> {
  guard let start = tokens.firstIndex(where: { !$0.isTrivia }) else { return [] }
  return tokens[start...tokens.lastIndex { !$0.isTrivia }!]
}

/// Source text with comments replaced and newlines read as WebKit reads them.
func cssSource(_ tokens: ArraySlice<CSSToken>, comment: String) -> String {
  var source = tokens.reduce(into: "") { $0 += $1.kind == .comment ? comment : $1.source }
  if source.utf8.contains(where: { $0 == 13 || $0 == 12 || $0 == 0 }) {
    var result = String.UnicodeScalarView()
    var previous: Unicode.Scalar = " "
    for scalar in source.unicodeScalars {
      switch scalar {
      case "\r", "\u{C}": result.append("\n")
      case "\n": if previous != "\r" { result.append(scalar) }
      case "\0": result.append("\u{FFFD}")
      default: result.append(scalar)
      }
      previous = scalar
    }
    source = String(result)
  }
  return source
}

/// The declarations of a style, by lowercased name in cascade order. Escapes are decoded first, so
/// an escaped name cannot hide what it sets.
struct CSSDeclarations {
  var declared = CSSProperties()
  var important: Set<String> = []
  /// Values whose escapes would read differently once written out.
  var unsafe: Set<String> = []

  init(_ style: String) {
    guard !style.isEmpty else { return }
    let tokens = cssTokens(style)
    var open: [String] = []
    var start = 0
    var tooDeep = false
    for index in 0...tokens.count {
      if index == tokens.count || tokens[index].kind == .semicolon && open.isEmpty {
        if !tooDeep { read(tokens[start..<index]) }
        start = index + 1
        tooDeep = false
      } else if tokens[index].kind == .close, tokens[index].source == open.last {
        open.removeLast()
      } else if let closer = tokens[index].closer {
        open.append(closer)
        if open.count > cssNestingLimit { tooDeep = true }
      }
    }
  }

  private mutating func read(_ tokens: ArraySlice<CSSToken>) {
    let declaration = trimmed(tokens)
    guard let first = declaration.first, first.kind == .ident else { return }
    let rest = trimmed(declaration.dropFirst())
    guard rest.first?.kind == .colon,
      !declaration.contains(where: {
        $0.kind == .badString || $0.kind == .badURL || $0.unterminated
      })
    else { return }
    let name = first.value.lowercased()
    var value = trimmed(rest.dropFirst())
    var isImportant = false
    if let last = value.last, last.kind == .ident, last.value.lowercased() == "important" {
      let before = trimmed(value.dropLast())
      // Inside an unclosed block the marker belongs to the value.
      if let bang = before.last, bang.kind == .delim, bang.value == "!",
        cssComponents(value)?.last?.isBlock == false
      {
        value = trimmed(before.dropLast())
        isImportant = true
      }
    }
    // A stray `!` could be written out as an importance the reader never checked.
    guard !value.contains(where: { $0.kind == .delim && $0.value == "!" }) else { return }
    let raw = cssSource(value, comment: "  ")
    var decoded = raw
    if raw.utf8.contains(UInt8(ascii: "\\")) {
      guard let identifier = plainIdentifier(raw) else { return }
      decoded = identifier
    }
    if name == "opacity",
      ["calc(", "min(", "max(", "clamp("].contains(where: decoded.lowercased().hasPrefix),
      cssOpacity(cssSource(value, comment: "/**/")) == nil
    {
      return
    }
    guard acceptsDeclaration(name, decoded), isImportant || !important.contains(name) else {
      return
    }
    if isImportant { important.insert(name) }
    let escaped = declaration.contains {
      $0.kind != .comment && $0.source.utf8.contains(UInt8(ascii: "\\"))
    }
    if escaped,
      decoded.unicodeScalars.contains(where: { ";:\"'\\\n\r\u{C}".unicodeScalars.contains($0) })
    {
      unsafe.insert(name)
    } else {
      unsafe.remove(name)
    }
    declared.append(name, decoded)
  }

  /// An escaped identifier's decoded spelling, when it needs no escapes.
  private func plainIdentifier(_ raw: String) -> String? {
    let tokens = cssTokens(raw)
    guard tokens.count == 1, tokens[0].kind == .ident else { return nil }
    let scalars = Array(tokens[0].value.unicodeScalars)
    func starts(_ scalar: Unicode.Scalar) -> Bool {
      scalar == "_" || scalar.value >= 0x80 || scalar.properties.isAlphabetic
    }
    let start = scalars.first == "-" ? 1 : 0
    guard scalars.count > start, starts(scalars[start]) || start == 1 && scalars[1] == "-",
      scalars.allSatisfy({ starts($0) || $0 == "-" || ("0"..."9").contains($0) })
    else { return nil }
    return tokens[0].value
  }
}

/// Properties in cascade order: setting one again keeps its place, appending moves it last.
struct CSSProperties: Equatable {
  private(set) var entries: [(name: String, value: String)] = []

  static func == (a: Self, b: Self) -> Bool { a.entries.elementsEqual(b.entries, by: ==) }

  subscript(name: String) -> String? {
    get { entries.first { $0.name == name }?.value }
    set {
      if let index = entries.firstIndex(where: { $0.name == name }) {
        if let newValue { entries[index].value = newValue } else { entries.remove(at: index) }
      } else if let newValue {
        entries.append((name, newValue))
      }
    }
  }
  mutating func append(_ name: String, _ value: String) {
    self[name] = nil
    entries.append((name, value))
  }
  var css: String { entries.map { "\($0.name): \($0.value)" }.joined(separator: "; ") }
}

/// A constant opacity, including calc(), min(), max() and clamp(), or nothing when it is invalid.
/// Malformed arithmetic never hides or shows text.
func cssOpacity(_ raw: String) -> Double? {
  if let number = CSSNumber(raw), number.unit.isEmpty || number.unit == "%" {
    return number.unit == "%" ? number.amount / 100 : number.amount
  }
  var parser = OpacityParser(text: Array(raw.lowercased().utf8))
  guard parser.isFunction, let result = parser.value() else { return nil }
  _ = parser.skipSpaces()
  guard parser.position == parser.text.count, result.power == 0 || result.power == 1 else {
    return nil
  }
  return result.power == 1 ? result.amount / 100 : result.amount
}

private struct OpacityParser {
  struct Scalar {
    var amount: Double
    var power: Int
  }
  let text: [UInt8]
  var position = 0
  var work = 0

  init(text: [UInt8]) { self.text = text }

  private func has(_ prefix: String) -> Bool { text[position...].starts(with: prefix.utf8) }
  private var name: String? {
    ["calc", "min", "max", "clamp"].first { has($0 + "(") }
  }
  var isFunction: Bool { name != nil }

  mutating func skipSpaces() -> Bool {
    var spaced = false
    while position < text.count {
      if [9, 10, 12, 13, 32].contains(text[position]) {
        spaced = true
        position += 1
      } else if has("/*") {
        position += 2
        while position < text.count, !has("*/") { position += 1 }
        position = min(position + 2, text.count)
      } else {
        break
      }
    }
    return spaced
  }
  private mutating func take(_ byte: UInt8) -> Bool {
    _ = skipSpaces()
    guard position < text.count, text[position] == byte else { return false }
    position += 1
    return true
  }
  private mutating func word(_ word: String) -> Bool {
    guard has(word) else { return false }
    let end = position + word.utf8.count
    if end < text.count,
      text[end] == 95 || (48...57).contains(text[end])
        || (97...122).contains(text[end])
    {
      return false
    }
    position = end
    return true
  }

  mutating func value() -> Scalar? {
    _ = skipSpaces()
    work += 1
    guard work <= 64 else { return nil }
    if let (amount, length) = CSSNumber.leading(text[position...]) {
      position += length
      let percent = position < text.count && text[position] == UInt8(ascii: "%")
      if percent { position += 1 }
      return Scalar(amount: amount, power: percent ? 1 : 0)
    }
    for (name, amount) in [
      ("infinity", Double.infinity), ("-infinity", -.infinity), ("nan", .nan), ("pi", .pi),
      ("e", M_E),
    ] where word(name) {
      return Scalar(amount: amount, power: 0)
    }
    if take(UInt8(ascii: "(")) {
      let inner = sum()
      return take(UInt8(ascii: ")")) ? inner : nil
    }
    guard let name else { return nil }
    position += name.utf8.count + 1
    var arguments: [Scalar?] = []
    repeat {
      if name == "clamp", arguments.count >= 3 { return nil }
      _ = skipSpaces()
      if name == "clamp", word("none") {
        arguments.append(nil)
      } else {
        guard let argument = sum() else { return nil }
        arguments.append(argument)
      }
    } while take(UInt8(ascii: ","))
    guard take(UInt8(ascii: ")")) else { return nil }
    let given = arguments.compactMap { $0 }
    guard let first = name == "clamp" ? (arguments.count == 3 ? arguments[1] : nil) : given.first,
      given.allSatisfy({ $0.power == first.power })
    else { return nil }
    // NaN wins, as in CSS.
    func least(_ a: Double, _ b: Double) -> Double { a.isNaN || b.isNaN ? .nan : min(a, b) }
    func most(_ a: Double, _ b: Double) -> Double { a.isNaN || b.isNaN ? .nan : max(a, b) }
    let amounts = given.map(\.amount)
    let amount: Double
    switch name {
    case "calc":
      guard arguments.count == 1 else { return nil }
      amount = first.amount
    case "clamp":
      amount = most(
        arguments[0]?.amount ?? -.infinity, least(first.amount, arguments[2]?.amount ?? .infinity))
    case "min": amount = amounts.dropFirst().reduce(amounts[0], least)
    default: amount = amounts.dropFirst().reduce(amounts[0], most)
    }
    return Scalar(amount: amount, power: first.power)
  }

  private mutating func product() -> Scalar? {
    guard var left = value() else { return nil }
    while true {
      let before = position
      _ = skipSpaces()
      guard position < text.count, text[position] == 42 || text[position] == 47 else {
        position = before
        return left
      }
      let multiplies = text[position] == 42
      position += 1
      guard let right = value() else { return nil }
      left.amount = multiplies ? left.amount * right.amount : left.amount / right.amount
      left.power += multiplies ? right.power : -right.power
    }
  }

  private mutating func sum() -> Scalar? {
    guard var left = product() else { return nil }
    while true {
      let spaced = skipSpaces()
      guard position < text.count, text[position] == 43 || text[position] == 45 else { return left }
      let adds = text[position] == 43
      position += 1
      // A sum needs space on both sides of its operator.
      guard spaced, skipSpaces(), let right = product(), right.power == left.power else {
        return nil
      }
      left.amount += adds ? right.amount : -right.amount
    }
  }
}

/// A number and its lowercased unit, when they are the whole value.
struct CSSNumber {
  let amount: Double
  let unit: String
  let signed: Bool

  init?(_ value: String) {
    var text = value
    self.init(utf8: text.withUTF8 { Array($0) })
  }

  private init?(utf8 text: [UInt8]) {
    guard let (amount, length) = Self.leading(text[...]) else { return nil }
    var unit = ""
    for byte in text[length...] {
      let lower = (65...90).contains(byte) ? byte | 32 : byte
      guard (97...122).contains(lower) || lower == UInt8(ascii: "%") else { return nil }
      unit.unicodeScalars.append(Unicode.Scalar(lower))
    }
    self.amount = amount
    self.unit = unit
    signed = text[0] == 43 || text[0] == 45
  }

  /// The number a value starts with and its length.
  static func leading(_ text: ArraySlice<UInt8>) -> (Double, Int)? {
    var index = text.startIndex
    func digits() -> Int { text[index...].prefix { (48...57).contains($0) }.count }
    if let first = text.first, first == 43 || first == 45 { index += 1 }
    let whole = digits()
    index += whole
    if index < text.endIndex, text[index] == 46 {
      index += 1
      let fraction = digits()
      if fraction == 0 { index -= 1 } else { index += fraction }
      guard whole > 0 || fraction > 0 else { return nil }
    } else if whole == 0 {
      return nil
    }
    if index < text.endIndex, text[index] | 32 == 101 {
      let before = index
      index += 1
      if index < text.endIndex, text[index] == 43 || text[index] == 45 { index += 1 }
      let exponent = digits()
      if exponent == 0 { index = before } else { index += exponent }
    }
    let source = String(decoding: text[text.startIndex..<index], as: UTF8.self)
    return Double(source).map { ($0, index - text.startIndex) }
  }
}
