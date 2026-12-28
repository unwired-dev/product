/// A parsed document as the HTML standard builds it, so WebKit reads the sanitized output the same
/// way. Nodes live in one array: a deep tree needs no recursion to build or release.
struct HTMLTree {
  enum Kind { case document, element, text, comment }
  enum Namespace { case html, svg, math }

  struct Node {
    var kind: Kind
    var name = ""
    var namespace = Namespace.html
    var attributes: [(name: String, value: String)] = []
    var text = ""
    var children: [Int] = []
    var parent = -1
    fileprivate var traits: Traits = []
    fileprivate var integration = false

    func attribute(_ name: String) -> String? {
      attributes.first { $0.name == name }?.value
    }
  }

  private(set) var nodes = [Node(kind: .document)]
  subscript(id: Int) -> Node { nodes[id] }

  /// The deepest element WebKit's own parser nests, with `html` at 1.
  static let depthLimit = 512

  /// Untrusted input stays small enough to walk several times.
  static let sourceLimit = 256 * 1024
  fileprivate static let nodeLimit = 40_000
  /// Every tag can search all open elements, so hostile nesting would take minutes.
  fileprivate static let openLimit = 2000

  struct Refused: Error {}

  init(_ source: String) throws(Refused) {
    guard !source.isEmpty, source.utf8.count <= Self.sourceLimit else { throw Refused() }
    var builder = TreeBuilder(source)
    try builder.run()
    nodes = builder.nodes
    prune()
  }

  var body: Int? {
    nodes[0].children.first { nodes[$0].kind == .element }.flatMap { root in
      nodes[root].children.first { nodes[$0].kind == .element && nodes[$0].name == "body" }
    }
  }

  /// An element past the depth limit becomes a space, so the words around it stay apart.
  private mutating func prune() {
    var pending = nodes[0].children.filter { nodes[$0].kind == .element }.map { ($0, 1) }
    while let (element, depth) = pending.popLast() {
      let children = nodes[element].children
      for (index, child) in children.enumerated() where nodes[child].kind == .element {
        if depth == Self.depthLimit {
          nodes.append(Node(kind: .text, text: " ", parent: element))
          nodes[element].children[index] = nodes.count - 1
        } else {
          pending.append((child, depth + 1))
        }
      }
    }
  }
}

/// What the tree construction rules ask about an element's name.
private struct Traits: OptionSet {
  let rawValue: UInt16
  static let special = Traits(rawValue: 1)
  static let scope = Traits(rawValue: 2)
  static let listScope = Traits(rawValue: 4)
  static let buttonScope = Traits(rawValue: 8)
  static let tableScope = Traits(rawValue: 16)
  static let implied = Traits(rawValue: 32)
  static let impliedThorough = Traits(rawValue: 64)
  static let heading = Traits(rawValue: 128)

  static let html: [String: Traits] = {
    var traits: [String: Traits] = [:]
    func add(_ names: String, _ value: Traits) {
      for name in names.split(separator: " ") { traits[String(name), default: []].formUnion(value) }
    }
    add(
      """
      address applet area article aside base basefont bgsound blockquote body br button caption \
      center col colgroup dd details dir div dl dt embed fieldset figcaption figure footer form \
      frame frameset h1 h2 h3 h4 h5 h6 head header hgroup hr html iframe img input li link listing \
      main marquee menu meta nav noembed noframes noscript object ol p param plaintext pre script \
      section select source style summary table tbody td template textarea tfoot th thead title tr \
      track ul wbr xmp
      """, .special)
    add("applet caption html table td th marquee object template", .scope)
    add("ol ul", .listScope)
    add("button", .buttonScope)
    add("html table template", .tableScope)
    add("dd dt li optgroup option p rb rp rt rtc", [.implied, .impliedThorough])
    add("caption colgroup tbody td tfoot th thead tr", .impliedThorough)
    add("h1 h2 h3 h4 h5 h6", .heading)
    return traits
  }()
}

private struct Tag {
  var name: String
  var attributes: [(name: String, value: String)] = []
  var selfClosing = false
}

private enum Token {
  case space(String)
  case text(String)
  case null
  case start(Tag)
  case end(String)
  case comment
  case doctype(quirks: Bool)
  case eof
}

private struct TreeBuilder {
  private enum Mode {
    case initial, beforeHTML, beforeHead, inHead, afterHead, inBody, text, inTable, inTableText,
      inCaption, inColumnGroup, inTableBody, inRow, inCell, inSelect, inSelectInTable, inTemplate,
      afterBody, inFrameset, afterFrameset, afterAfterBody, afterAfterFrameset
  }
  private enum Content { case data, rcdata, rawtext, script, plaintext }
  private enum Formatting {
    case marker
    case element(Int)
  }

  private let bytes: [UInt8]
  private var position = 0
  private var content = Content.data
  private var contentTag = ""
  /// Where the current raw text ends, found once however many tokens it makes.
  private var contentLimit: Int?

  private(set) var nodes = [HTMLTree.Node(kind: .document)]
  private var mode = Mode.initial
  private var original = Mode.initial
  private var templates: [Mode] = []
  private var open: [Int] = []
  private var formatting: [Formatting] = []
  private var head = -1
  private var form = -1
  private var framesetOK = true
  private var quirks = false
  private var fostering = false
  private var skipNewline = false
  private var pending: [Token] = []
  private var stopped = false

  init(_ source: String) {
    // Newlines are normalized before tokenizing.
    var bytes: [UInt8] = []
    bytes.reserveCapacity(source.utf8.count)
    var previous: UInt8 = 0
    for byte in source.utf8 {
      if byte == 13 {
        bytes.append(10)
      } else if byte != 10 || previous != 13 {
        bytes.append(byte)
      }
      previous = byte
    }
    self.bytes = bytes
  }

  mutating func run() throws(HTMLTree.Refused) {
    while !stopped {
      guard nodes.count <= HTMLTree.nodeLimit,
        max(open.count, formatting.count) <= HTMLTree.openLimit
      else { throw HTMLTree.Refused() }
      let token = next()
      if skipNewline {
        skipNewline = false
        if case .space(let value) = token, value.hasPrefix("\n") {
          if value.utf8.count > 1 { process(.space(String(value.dropFirst()))) }
          continue
        }
      }
      process(token)
    }
  }
}

// MARK: - Tokenizer

private func isSpace(_ byte: UInt8) -> Bool { byte == 32 || byte == 10 || byte == 9 || byte == 12 }
private func isLetter(_ byte: UInt8) -> Bool { (97...122).contains(byte | 32) }
private func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }

extension TreeBuilder {
  private func byte(_ offset: Int = 0) -> UInt8? {
    position + offset < bytes.count ? bytes[position + offset] : nil
  }

  private func starts(_ text: StaticString, at index: Int) -> Bool {
    guard index + text.utf8CodeUnitCount <= bytes.count else { return false }
    return (0..<text.utf8CodeUnitCount).allSatisfy {
      let byte = bytes[index + $0]
      return text.utf8Start[$0] == ((65...90).contains(byte) ? byte | 32 : byte)
    }
  }

  private mutating func next() -> Token {
    while true {
      if let token = scan() { return token }
    }
  }

  /// The next token, or nothing after input that makes none.
  private mutating func scan() -> Token? {
    if position >= bytes.count { return .eof }
    if content != .data, content != .plaintext {
      let end = contentLimit ?? contentEnd()
      contentLimit = end
      if end > position {
        if content == .rcdata {
          // References decode, so a run can end early at one.
          return characters(until: end)
        }
        defer { position = end }
        return .text(decoded(position..<end).replacing(scalar: "\0", with: "\u{FFFD}"))
      }
      content = .data
      contentLimit = nil
      if position >= bytes.count { return .eof }
    }
    if content == .plaintext {
      defer { position = bytes.count }
      return .text(
        decoded(position..<bytes.count).replacing(scalar: "\0", with: "\u{FFFD}"))
    }
    guard bytes[position] == UInt8(ascii: "<"), let following = byte(1) else {
      return characters(until: bytes.count)
    }
    if isLetter(following) {
      position += 1
      return tag().map { .start($0) } ?? .eof
    }
    if following == UInt8(ascii: "!") {
      position += 2
      return declaration()
    }
    if following == UInt8(ascii: "?") {
      position += 1
      return bogusComment()
    }
    guard following == UInt8(ascii: "/"), let third = byte(2) else {
      return characters(until: bytes.count)
    }
    position += 2
    if isLetter(third) { return tag().map { .end($0.name) } ?? .eof }
    if third == UInt8(ascii: ">") {
      position += 1
      return nil
    }
    return bogusComment()
  }

  private func decoded(_ range: Range<Int>) -> String {
    String(decoding: bytes[range], as: UTF8.self)
  }

  /// One run of spaces or of other characters, with its references decoded.
  private mutating func characters(until end: Int) -> Token {
    if bytes[position] == 0 {
      position += 1
      return content == .rcdata ? .text("\u{FFFD}") : .null
    }
    var spaces: Bool?
    var text = ""
    var start = position
    while position < end {
      let byte = bytes[position]
      if position > start || !text.isEmpty, byte == 0 { break }
      if byte == UInt8(ascii: "<"), content == .data, let next = self.byte(1),
        isLetter(next) || next == UInt8(ascii: "!") || next == UInt8(ascii: "?")
          || next == UInt8(ascii: "/") && self.byte(2) != nil
      {
        break
      }
      if byte == UInt8(ascii: "&"),
        let (value, length) = reference(at: position, inAttribute: false)
      {
        let space = value.utf8.count == 1 && isSpace(value.utf8.first!)
        guard spaces == nil || spaces == space else { break }
        spaces = space
        text += decoded(start..<position) + value
        position += length
        start = position
        continue
      }
      let space = isSpace(byte)
      guard spaces == nil || spaces == space else { break }
      spaces = space
      position += 1
    }
    text += decoded(start..<position)
    return spaces == true ? .space(text) : .text(text)
  }

  /// A character reference and how many bytes it takes.
  private func reference(at start: Int, inAttribute: Bool) -> (String, Int)? {
    var index = start + 1
    guard index < bytes.count else { return nil }
    if bytes[index] == UInt8(ascii: "#") {
      index += 1
      let hex = index < bytes.count && bytes[index] | 32 == UInt8(ascii: "x")
      if hex { index += 1 }
      let digits = index
      var code: UInt32 = 0
      while index < bytes.count {
        let byte = bytes[index]
        let digit: UInt32
        if isDigit(byte) {
          digit = UInt32(byte - 48)
        } else if hex, (97...102).contains(byte | 32) {
          digit = UInt32((byte | 32) - 87)
        } else {
          break
        }
        code = min(code * (hex ? 16 : 10) + digit, 0x110000)
        index += 1
      }
      guard index > digits else { return nil }
      if index < bytes.count, bytes[index] == UInt8(ascii: ";") { index += 1 }
      let mapped =
        (0x80...0x9F).contains(code) ? Self.windows1252[Int(code) - 0x80] ?? code : code
      let scalar = mapped == 0 ? nil : Unicode.Scalar(mapped)
      return (String(scalar ?? "\u{FFFD}"), index - start)
    }
    while index < bytes.count, index - start <= 32, isLetter(bytes[index]) || isDigit(bytes[index])
    {
      index += 1
    }
    guard index > start + 1 else { return nil }
    if index < bytes.count, bytes[index] == UInt8(ascii: ";"),
      let value = htmlEntities[decoded(start + 1..<index + 1)]
    {
      return (value, index + 1 - start)
    }
    // The longest name that stands without a semicolon.
    for end in stride(from: min(index, start + 7), to: start + 2, by: -1) {
      guard let value = htmlEntities[decoded(start + 1..<end)] else { continue }
      if inAttribute, end < bytes.count,
        bytes[end] == UInt8(ascii: "=") || isLetter(bytes[end]) || isDigit(bytes[end])
      {
        return nil
      }
      return (value, end - start)
    }
    return nil
  }

  private static let windows1252: [UInt32?] = [
    0x20AC, nil, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039,
    0x0152, nil, 0x017D, nil, nil, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC,
    0x2122, 0x0161, 0x203A, 0x0153, nil, 0x017E, 0x0178,
  ]

  /// A tag from its name on, or nothing when the input ends inside it.
  private mutating func tag() -> Tag? {
    var tag = Tag(name: name { isSpace($0) || $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: ">") })
    var names: Set<String> = []
    while let byte = byte() {
      if isSpace(byte) {
        position += 1
      } else if byte == UInt8(ascii: ">") {
        position += 1
        return tag
      } else if byte == UInt8(ascii: "/") {
        position += 1
        if self.byte() == UInt8(ascii: ">") { tag.selfClosing = true }
      } else {
        // A leading `=` belongs to the name.
        var isFirst = true
        let name = name {
          defer { isFirst = false }
          return isSpace($0) || $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: ">")
            || $0 == UInt8(ascii: "=") && !isFirst
        }
        while let byte = self.byte(), isSpace(byte) { position += 1 }
        var value = ""
        if self.byte() == UInt8(ascii: "=") {
          position += 1
          while let byte = self.byte(), isSpace(byte) { position += 1 }
          value = attributeValue()
        }
        if names.insert(name).inserted {
          tag.attributes.append((name, value))
        }
      }
    }
    return nil
  }

  private mutating func name(until stop: (UInt8) -> Bool) -> String {
    var name: [UInt8] = []
    while position < bytes.count {
      let byte = bytes[position]
      // The first byte after `<` or before a value always belongs to the name.
      if stop(byte) { break }
      name.append((65...90).contains(byte) ? byte | 32 : byte)
      position += 1
    }
    return String(decoding: name, as: UTF8.self).replacing(scalar: "\0", with: "\u{FFFD}")
  }

  private mutating func attributeValue() -> String {
    guard let first = byte(), first != UInt8(ascii: ">") else { return "" }
    let quote = first == UInt8(ascii: "\"") || first == UInt8(ascii: "'") ? first : nil
    if quote != nil { position += 1 }
    var value = ""
    var start = position
    while let byte = byte() {
      if quote.map({ byte == $0 }) ?? (isSpace(byte) || byte == UInt8(ascii: ">")) { break }
      if byte == UInt8(ascii: "&"), let (text, length) = reference(at: position, inAttribute: true)
      {
        value += decoded(start..<position) + text
        position += length
        start = position
      } else {
        position += 1
      }
    }
    value += decoded(start..<position)
    if quote != nil, position < bytes.count { position += 1 }
    return value.replacing(scalar: "\0", with: "\u{FFFD}")
  }

  private mutating func bogusComment() -> Token {
    position = (bytes[position...].firstIndex(of: UInt8(ascii: ">")) ?? bytes.count - 1) + 1
    return .comment
  }

  /// After `<!`: a comment, a doctype, or character data in foreign content.
  private mutating func declaration() -> Token? {
    if starts("--", at: position) {
      position += 2
      if byte() == UInt8(ascii: ">") {
        position += 1
      } else if starts("->", at: position) {
        position += 2
      } else {
        while position < bytes.count {
          if bytes[position] == UInt8(ascii: "-") {
            if starts("-->", at: position) {
              position += 3
              return .comment
            }
            if starts("--!>", at: position) {
              position += 4
              return .comment
            }
          }
          position += 1
        }
      }
      return .comment
    }
    if starts("doctype", at: position) {
      position += 7
      return doctype()
    }
    let upper = Array("[CDATA[".utf8)
    if let current = open.last, nodes[current].namespace != .html,
      bytes[position...].starts(with: upper)
    {
      position += upper.count
      let start = position
      while position < bytes.count, !starts("]]>", at: position) { position += 1 }
      let text = decoded(start..<position)
      position = min(position + 3, bytes.count)
      return text.isEmpty ? nil : .text(text)
    }
    return bogusComment()
  }

  private mutating func doctype() -> Token {
    func skipSpaces(_ builder: inout TreeBuilder) {
      while let byte = builder.byte(), isSpace(byte) { builder.position += 1 }
    }
    // A quoted identifier, or nothing when it is missing or cut short.
    func identifier(_ builder: inout TreeBuilder) -> String? {
      skipSpaces(&builder)
      guard let quote = builder.byte(), quote == 34 || quote == 39 else { return nil }
      let start = builder.position + 1
      guard
        let end = builder.bytes[start...].firstIndex(where: { $0 == quote || $0 == 62 }),
        builder.bytes[end] == quote
      else { return nil }
      builder.position = end + 1
      return builder.decoded(start..<end).lowercased()
    }
    func finish(_ builder: inout TreeBuilder, _ quirks: Bool) -> Token {
      _ = builder.bogusComment()
      return .doctype(quirks: quirks)
    }
    guard position < bytes.count else { return .doctype(quirks: true) }
    skipSpaces(&self)
    let name = name { isSpace($0) || $0 == UInt8(ascii: ">") }
    skipSpaces(&self)
    guard name == "html", position < bytes.count else {
      return position < bytes.count ? finish(&self, true) : .doctype(quirks: true)
    }
    var publicID: String?
    var systemID: String?
    if starts("public", at: position) {
      position += 6
      publicID = identifier(&self)
      guard publicID != nil else { return finish(&self, true) }
      systemID = identifier(&self)
      skipSpaces(&self)
      if systemID == nil, byte() != UInt8(ascii: ">") { return finish(&self, true) }
    } else if starts("system", at: position) {
      position += 6
      systemID = identifier(&self)
      guard systemID != nil else { return finish(&self, true) }
    } else if byte() != UInt8(ascii: ">") {
      return finish(&self, true)
    }
    guard bytes[position...].contains(UInt8(ascii: ">")) else {
      position = bytes.count
      return .doctype(quirks: true)
    }
    return finish(&self, Self.quirks(publicID: publicID, systemID: systemID))
  }

  private static func quirks(publicID: String?, systemID: String?) -> Bool {
    if systemID == "http://www.ibm.com/data/dtd/v11/ibmxhtml1-transitional.dtd" { return true }
    guard let publicID else { return false }
    if ["-//w3o//dtd w3 html strict 3.0//en//", "-/w3c/dtd html 4.0 transitional/en", "html"]
      .contains(publicID)
    {
      return true
    }
    return quirksPrefixes.contains { publicID.hasPrefix($0) }
      || systemID == nil
        && ["-//w3c//dtd html 4.01 frameset//", "-//w3c//dtd html 4.01 transitional//"]
          .contains { publicID.hasPrefix($0) }
  }

  private static let quirksPrefixes = [
    "+//silmaril//dtd html pro v0r11 19970101//",
    "-//as//dtd html 3.0 aswedit + extensions//",
    "-//advasoft ltd//dtd html 3.0 aswedit + extensions//",
    "-//ietf//dtd html 2.0 level 1//", "-//ietf//dtd html 2.0 level 2//",
    "-//ietf//dtd html 2.0 strict level 1//", "-//ietf//dtd html 2.0 strict level 2//",
    "-//ietf//dtd html 2.0 strict//", "-//ietf//dtd html 2.0//", "-//ietf//dtd html 2.1e//",
    "-//ietf//dtd html 3.0//", "-//ietf//dtd html 3.2 final//", "-//ietf//dtd html 3.2//",
    "-//ietf//dtd html 3//", "-//ietf//dtd html level 0//", "-//ietf//dtd html level 1//",
    "-//ietf//dtd html level 2//", "-//ietf//dtd html level 3//",
    "-//ietf//dtd html strict level 0//", "-//ietf//dtd html strict level 1//",
    "-//ietf//dtd html strict level 2//", "-//ietf//dtd html strict level 3//",
    "-//ietf//dtd html strict//", "-//ietf//dtd html//",
    "-//metrius//dtd metrius presentational//",
    "-//microsoft//dtd internet explorer 2.0 html strict//",
    "-//microsoft//dtd internet explorer 2.0 html//",
    "-//microsoft//dtd internet explorer 2.0 tables//",
    "-//microsoft//dtd internet explorer 3.0 html strict//",
    "-//microsoft//dtd internet explorer 3.0 html//",
    "-//microsoft//dtd internet explorer 3.0 tables//",
    "-//netscape comm. corp.//dtd html//", "-//netscape comm. corp.//dtd strict html//",
    "-//o'reilly and associates//dtd html 2.0//",
    "-//o'reilly and associates//dtd html extended 1.0//",
    "-//o'reilly and associates//dtd html extended relaxed 1.0//",
    "-//sq//dtd html 2.0 hotmetal + extensions//",
    "-//softquad software//dtd hotmetal pro 6.0::19990601::extensions to html 4.0//",
    "-//softquad//dtd hotmetal pro 4.0::19971010::extensions to html 4.0//",
    "-//spyglass//dtd html 2.0 extended//", "-//sun microsystems corp.//dtd hotjava html//",
    "-//sun microsystems corp.//dtd hotjava strict html//", "-//w3c//dtd html 3 1995-03-24//",
    "-//w3c//dtd html 3.2 draft//", "-//w3c//dtd html 3.2 final//", "-//w3c//dtd html 3.2//",
    "-//w3c//dtd html 3.2s draft//", "-//w3c//dtd html 4.0 frameset//",
    "-//w3c//dtd html 4.0 transitional//", "-//w3c//dtd html experimental 19960712//",
    "-//w3c//dtd html experimental 970421//", "-//w3c//dtd w3 html//",
    "-//w3o//dtd w3 html 3.0//", "-//webtechs//dtd mozilla html 2.0//",
    "-//webtechs//dtd mozilla html//",
  ]

  /// Where the text of a style, script or similar element ends.
  private func contentEnd() -> Int {
    func names(_ name: String, at index: Int) -> Bool {
      let end = index + name.utf8.count
      guard end < bytes.count, isSpace(bytes[end]) || bytes[end] == 47 || bytes[end] == 62 else {
        return false
      }
      return zip(name.utf8, bytes[index..<end]).allSatisfy { $0 == $1 | 32 || $0 == $1 }
    }
    // Inside a script's comment a nested script does not end it.
    var escaped = false
    var nested = false
    var index = position
    while index < bytes.count {
      let byte = bytes[index]
      if byte == UInt8(ascii: "<") {
        if starts("</", at: index), names(contentTag, at: index + 2) {
          if !nested { return index }
          nested = false
        } else if content == .script {
          if !escaped, starts("<!--", at: index) {
            escaped = true
            index += 2
            continue
          }
          if escaped, !nested, names("script", at: index + 1) { nested = true }
        }
      } else if escaped, starts("-->", at: index) {
        escaped = false
        nested = false
      }
      index += 1
    }
    return bytes.count
  }
}

// MARK: - Tree construction

extension TreeBuilder {
  private var current: Int { open.last ?? 0 }

  private func isHTML(_ id: Int, _ name: String) -> Bool {
    nodes[id].name == name && nodes[id].namespace == .html
  }
  private func currentIs(_ names: String...) -> Bool {
    nodes[current].namespace == .html && names.contains(nodes[current].name)
  }

  private func make(_ tag: Tag, in namespace: HTMLTree.Namespace = .html) -> HTMLTree.Node {
    var node = HTMLTree.Node(
      kind: .element, name: tag.name, namespace: namespace, attributes: tag.attributes)
    switch namespace {
    case .html: node.traits = Traits.html[tag.name] ?? []
    case .svg:
      if ["foreignobject", "desc", "title"].contains(tag.name) {
        node.traits = [.special, .scope]
        node.integration = true
      }
    case .math:
      if ["mi", "mo", "mn", "ms", "mtext", "annotation-xml"].contains(tag.name) {
        node.traits = [.special, .scope]
      }
      node.integration =
        tag.name == "annotation-xml"
        && ["text/html", "application/xhtml+xml"].contains(
          node.attribute("encoding")?.lowercased() ?? "")
    }
    return node
  }

  /// Where a node goes: the current node, or beside a table that cannot hold it.
  private func place() -> (parent: Int, before: Int?) {
    let target = current
    guard fostering, nodes[target].namespace == .html,
      ["table", "tbody", "tfoot", "thead", "tr"].contains(nodes[target].name)
    else { return (target, nil) }
    return fosterPlace()
  }
  private func fosterPlace() -> (parent: Int, before: Int?) {
    for index in open.indices.reversed() {
      if isHTML(open[index], "template") { return (open[index], nil) }
      if isHTML(open[index], "table") {
        let table = open[index]
        return nodes[table].parent >= 0 ? (nodes[table].parent, table) : (open[index - 1], nil)
      }
    }
    return (open[0], nil)
  }

  private mutating func attach(_ id: Int, _ place: (parent: Int, before: Int?)) {
    nodes[id].parent = place.parent
    if let before = place.before, let index = nodes[place.parent].children.lastIndex(of: before) {
      nodes[place.parent].children.insert(id, at: index)
    } else {
      nodes[place.parent].children.append(id)
    }
  }
  private mutating func detach(_ id: Int) {
    let parent = nodes[id].parent
    guard parent >= 0, let index = nodes[parent].children.lastIndex(of: id) else { return }
    nodes[parent].children.remove(at: index)
    nodes[id].parent = -1
  }

  private mutating func insert(_ text: String) {
    let place = place()
    let siblings = nodes[place.parent].children
    let previous =
      place.before.flatMap { siblings.lastIndex(of: $0) }.map { $0 > 0 ? siblings[$0 - 1] : -1 }
      ?? siblings.last ?? -1
    if previous >= 0, nodes[previous].kind == .text {
      nodes[previous].text += text
    } else {
      nodes.append(HTMLTree.Node(kind: .text, text: text))
      attach(nodes.count - 1, place)
    }
  }

  @discardableResult private mutating func insert(
    _ tag: Tag, in namespace: HTMLTree.Namespace = .html, keep: Bool = true
  ) -> Int {
    nodes.append(make(tag, in: namespace))
    let id = nodes.count - 1
    attach(id, place())
    if keep { open.append(id) }
    return id
  }

  private mutating func insertText(_ tag: Tag, _ content: Content) {
    insert(tag)
    self.content = content
    contentTag = tag.name
    original = mode
    mode = .text
  }

  private func inScope(_ extra: Traits = [], _ matches: (Int) -> Bool) -> Bool {
    for id in open.reversed() {
      if matches(id) { return true }
      if !nodes[id].traits.isDisjoint(with: extra.union(.scope)) { return false }
    }
    return false
  }
  private func inScope(_ name: String, _ extra: Traits = []) -> Bool {
    inScope(extra) { isHTML($0, name) }
  }
  private func inTableScope(_ names: String...) -> Bool {
    for id in open.reversed() where nodes[id].namespace == .html {
      if names.contains(nodes[id].name) { return true }
      if nodes[id].traits.contains(.tableScope) { return false }
    }
    return false
  }

  private mutating func popImplied(except name: String = "", thorough: Bool = false) {
    while nodes[current].traits.contains(thorough ? .impliedThorough : .implied),
      nodes[current].name != name
    {
      open.removeLast()
    }
  }
  private mutating func pop(through name: String) {
    while let id = open.popLast() { if isHTML(id, name) { return } }
  }
  private mutating func close(_ name: String) {
    popImplied(except: name)
    pop(through: name)
  }
  private mutating func closeParagraph() {
    if inScope("p", .buttonScope) { close("p") }
  }
  private mutating func clear(to names: String...) {
    while nodes[current].namespace != .html || !names.contains(nodes[current].name), open.count > 1
    {
      open.removeLast()
    }
  }

  private mutating func clearFormatting() {
    while let last = formatting.popLast() { if case .marker = last { return } }
  }

  /// Remembers an element that reopens after misnested tags, at most three alike.
  private mutating func remember(_ id: Int) {
    var alike: [Int] = []
    for index in formatting.indices.reversed() {
      guard case .element(let other) = formatting[index] else { break }
      let (a, b) = (nodes[id], nodes[other])
      if a.name == b.name, a.attributes.count == b.attributes.count,
        a.attributes.allSatisfy({ b.attribute($0.name) == $0.value })
      {
        alike.append(index)
      }
    }
    if alike.count >= 3 { formatting.remove(at: alike.last!) }
    formatting.append(.element(id))
  }

  private mutating func reconstruct() {
    var index = formatting.count
    while index > 0, case .element(let id) = formatting[index - 1], !open.contains(id) {
      index -= 1
    }
    while index < formatting.count, nodes.count <= HTMLTree.nodeLimit {
      guard case .element(let id) = formatting[index] else { return }
      formatting[index] = .element(
        insert(Tag(name: nodes[id].name, attributes: nodes[id].attributes)))
      index += 1
    }
  }

  private func formattingIndex(of id: Int) -> Int? {
    formatting.lastIndex { if case .element(id) = $0 { true } else { false } }
  }

  /// The standard's adoption agency: an end tag of a misnested formatting element.
  private mutating func adopt(_ name: String) {
    if isHTML(current, name), formattingIndex(of: current) == nil {
      open.removeLast()
      return
    }
    for _ in 0..<8 {
      var entry: (index: Int, id: Int)?
      for index in formatting.indices.reversed() {
        guard case .element(let id) = formatting[index] else { break }
        if nodes[id].name == name {
          entry = (index, id)
          break
        }
      }
      guard let entry else {
        closeOther(name)
        return
      }
      guard let position = open.lastIndex(of: entry.id) else {
        formatting.remove(at: entry.index)
        return
      }
      guard inScope([], { $0 == entry.id }) else { return }
      guard
        let furthest = open[(position + 1)...].firstIndex(where: {
          nodes[$0].traits.contains(.special)
        })
      else {
        open.removeSubrange(position...)
        formatting.remove(at: entry.index)
        return
      }
      let block = open[furthest]
      let ancestor = open[position - 1]
      var bookmark: Int?
      var last = block
      var index = furthest
      var inner = 0
      while true {
        inner += 1
        index -= 1
        let node = open[index]
        if node == entry.id { break }
        let listed = formattingIndex(of: node)
        if inner > 3, let listed { formatting.remove(at: listed) }
        guard inner <= 3, let listed else {
          open.remove(at: index)
          continue
        }
        nodes.append(make(Tag(name: nodes[node].name, attributes: nodes[node].attributes)))
        let copy = nodes.count - 1
        formatting[listed] = .element(copy)
        open[index] = copy
        if last == block { bookmark = copy }
        detach(last)
        attach(last, (copy, nil))
        last = copy
      }
      detach(last)
      let fosters =
        nodes[ancestor].namespace == .html
        && ["table", "tbody", "tfoot", "thead", "tr"].contains(nodes[ancestor].name)
      attach(last, fosters ? fosterPlace() : (ancestor, nil))
      nodes.append(
        make(Tag(name: nodes[entry.id].name, attributes: nodes[entry.id].attributes)))
      let copy = nodes.count - 1
      nodes[copy].children = nodes[block].children
      for child in nodes[copy].children { nodes[child].parent = copy }
      nodes[block].children = []
      attach(copy, (block, nil))
      // The copy takes the original's place, or the one after the last node that reopened.
      if let bookmark, let after = formattingIndex(of: bookmark) {
        formatting.insert(.element(copy), at: after + 1)
        formatting.remove(at: formattingIndex(of: entry.id)!)
      } else {
        formatting[formattingIndex(of: entry.id)!] = .element(copy)
      }
      open.remove(at: open.lastIndex(of: entry.id)!)
      open.insert(copy, at: open.lastIndex(of: block)! + 1)
    }
  }

  private mutating func closeOther(_ name: String) {
    for index in open.indices.reversed() {
      if isHTML(open[index], name) {
        popImplied(except: name)
        if open.count > index { open.removeSubrange(index...) }
        return
      }
      if nodes[open[index]].traits.contains(.special) { return }
    }
  }

  private mutating func resetMode() {
    for index in open.indices.reversed() {
      let id = open[index]
      guard nodes[id].namespace == .html else {
        if index == 0 { mode = .inBody }
        continue
      }
      switch nodes[id].name {
      case "select":
        mode = .inSelect
        for ancestor in open[..<index].reversed() {
          if isHTML(ancestor, "template") { break }
          if isHTML(ancestor, "table") {
            mode = .inSelectInTable
            break
          }
        }
      case "td", "th": if index > 0 { mode = .inCell } else { mode = .inBody }
      case "tr": mode = .inRow
      case "tbody", "thead", "tfoot": mode = .inTableBody
      case "caption": mode = .inCaption
      case "colgroup": mode = .inColumnGroup
      case "table": mode = .inTable
      case "template": mode = templates.last ?? .inBody
      case "head": if index > 0 { mode = .inHead } else { mode = .inBody }
      case "body": mode = .inBody
      case "frameset": mode = .inFrameset
      case "html": mode = head < 0 ? .beforeHead : .afterHead
      default:
        if index == 0 { mode = .inBody }
        continue
      }
      return
    }
  }

  private mutating func process(_ token: Token) {
    let node = nodes[current]
    if open.isEmpty || node.namespace == .html || !foreignRules(token, node) {
      process(token, as: mode)
    } else {
      foreign(token)
    }
  }

  private func foreignRules(_ token: Token, _ node: HTMLTree.Node) -> Bool {
    switch token {
    case .eof: return false
    case .start(let tag):
      if node.integration { return false }
      if node.namespace == .math {
        if ["mi", "mo", "mn", "ms", "mtext"].contains(node.name),
          tag.name != "mglyph", tag.name != "malignmark"
        {
          return false
        }
        if node.name == "annotation-xml", tag.name == "svg" { return false }
      }
      return true
    case .space, .text, .null:
      return !node.integration
        && !(node.namespace == .math && ["mi", "mo", "mn", "ms", "mtext"].contains(node.name))
    default: return true
    }
  }

  private static let breakout: Set<String> = [
    "b", "big", "blockquote", "body", "br", "center", "code", "dd", "div", "dl", "dt", "em",
    "embed", "h1", "h2", "h3", "h4", "h5", "h6", "head", "hr", "i", "img", "li", "listing", "menu",
    "meta", "nobr", "ol", "p", "pre", "ruby", "s", "small", "span", "strong", "strike", "sub",
    "sup", "table", "tt", "u", "ul", "var",
  ]

  private mutating func leaveForeign() {
    while open.count > 1, nodes[current].namespace != .html, !nodes[current].integration,
      !(nodes[current].namespace == .math
        && ["mi", "mo", "mn", "ms", "mtext"].contains(nodes[current].name))
    {
      open.removeLast()
    }
  }

  private mutating func foreign(_ token: Token) {
    switch token {
    case .null: insert("\u{FFFD}")
    case .space(let text): insert(text)
    case .text(let text):
      insert(text)
      framesetOK = false
    case .start(let tag):
      if Self.breakout.contains(tag.name)
        || tag.name == "font"
          && tag.attributes.contains(where: { ["color", "face", "size"].contains($0.name) })
      {
        leaveForeign()
        process(token, as: mode)
        return
      }
      insert(tag, in: nodes[current].namespace, keep: !tag.selfClosing)
    case .end(let name):
      if name == "br" || name == "p" {
        leaveForeign()
        process(token, as: mode)
        return
      }
      for index in open.indices.reversed() {
        if index == 0 || nodes[open[index]].namespace == .html {
          process(token, as: mode)
          return
        }
        if nodes[open[index]].name == name {
          open.removeSubrange(index...)
          return
        }
      }
    case .comment, .doctype, .eof: break
    }
  }

  private mutating func comment() {
    // Kept only because it separates two runs of text.
    let place = place()
    nodes.append(HTMLTree.Node(kind: .comment))
    attach(nodes.count - 1, place)
  }

  private mutating func process(_ token: Token, as mode: Mode) {
    switch mode {
    case .initial:
      switch token {
      case .space, .comment: return
      case .doctype(let quirks):
        self.quirks = quirks
        self.mode = .beforeHTML
      default:
        quirks = true
        self.mode = .beforeHTML
        process(token)
      }
    case .beforeHTML:
      switch token {
      case .space, .comment, .doctype: return
      case .start(let tag) where tag.name == "html":
        insert(tag)
        self.mode = .beforeHead
      case .end(let name) where !["head", "body", "html", "br"].contains(name): return
      default:
        insert(Tag(name: "html"))
        self.mode = .beforeHead
        process(token)
      }
    case .beforeHead:
      switch token {
      case .space, .doctype: return
      case .comment: comment()
      case .start(let tag) where tag.name == "html": inBody(token)
      case .start(let tag) where tag.name == "head":
        head = insert(tag)
        self.mode = .inHead
      case .end(let name) where !["head", "body", "html", "br"].contains(name): return
      default:
        head = insert(Tag(name: "head"))
        self.mode = .inHead
        process(token)
      }
    case .inHead: inHead(token)
    case .afterHead:
      switch token {
      case .space(let text): insert(text)
      case .comment: comment()
      case .doctype: return
      case .start(let tag):
        switch tag.name {
        case "html": inBody(token)
        case "body":
          insert(tag)
          framesetOK = false
          self.mode = .inBody
        case "frameset":
          insert(tag)
          self.mode = .inFrameset
        case "base", "basefont", "bgsound", "link", "meta", "noframes", "script", "style",
          "template", "title":
          open.append(head)
          inHead(token)
          if let index = open.lastIndex(of: head) { open.remove(at: index) }
        case "head": return
        default: implyBody(token)
        }
      case .end(let name):
        if name == "template" {
          inHead(token)
        } else if ["body", "html", "br"].contains(name) {
          implyBody(token)
        }
      default: implyBody(token)
      }
    case .inBody: inBody(token)
    case .text:
      switch token {
      case .space(let text), .text(let text): insert(text)
      case .end:
        open.removeLast()
        self.mode = original
      case .eof:
        open.removeLast()
        self.mode = original
        process(token)
      default: return
      }
    case .inTable: inTable(token)
    case .inTableText:
      switch token {
      case .null: return
      case .space, .text: pending.append(token)
      default:
        let blank = pending.allSatisfy { if case .space = $0 { true } else { false } }
        for item in pending {
          if blank, case .space(let text) = item {
            insert(text)
          } else {
            foster(item)
          }
        }
        pending = []
        self.mode = original
        process(token)
      }
    case .inCaption:
      switch token {
      case .start(let tag)
      where ["caption", "col", "colgroup", "tbody", "td", "tfoot", "th", "thead", "tr"]
        .contains(tag.name):
        if closeCaption() { process(token) }
      case .end("caption"): _ = closeCaption()
      case .end("table"): if closeCaption() { process(token) }
      case .end(let name)
      where ["body", "col", "colgroup", "html", "tbody", "td", "tfoot", "th", "thead", "tr"]
        .contains(name):
        return
      default: inBody(token)
      }
    case .inColumnGroup:
      switch token {
      case .space(let text): insert(text)
      case .comment: comment()
      case .doctype: return
      case .start(let tag) where tag.name == "html": inBody(token)
      case .start(let tag) where tag.name == "col": insert(tag, keep: false)
      case .start(let tag) where tag.name == "template": inHead(token)
      case .end("template"): inHead(token)
      case .end("col"): return
      case .eof: inBody(token)
      default:
        guard currentIs("colgroup") else { return }
        open.removeLast()
        self.mode = .inTable
        if case .end("colgroup") = token { return }
        process(token)
      }
    case .inTableBody:
      switch token {
      case .start(let tag) where tag.name == "tr":
        clear(to: "tbody", "tfoot", "thead", "template", "html")
        insert(tag)
        self.mode = .inRow
      case .start(let tag) where tag.name == "th" || tag.name == "td":
        clear(to: "tbody", "tfoot", "thead", "template", "html")
        insert(Tag(name: "tr"))
        self.mode = .inRow
        process(token)
      case .start(let tag)
      where ["caption", "col", "colgroup", "tbody", "tfoot", "thead"].contains(tag.name):
        leaveTableBody(token)
      case .end(let name) where ["tbody", "tfoot", "thead"].contains(name):
        guard inTableScope(name) else { return }
        clear(to: "tbody", "tfoot", "thead", "template", "html")
        open.removeLast()
        self.mode = .inTable
      case .end("table"): leaveTableBody(token)
      case .end(let name)
      where ["body", "caption", "col", "colgroup", "html", "td", "th", "tr"].contains(name):
        return
      default: inTable(token)
      }
    case .inRow:
      switch token {
      case .start(let tag) where tag.name == "th" || tag.name == "td":
        clear(to: "tr", "template", "html")
        insert(tag)
        self.mode = .inCell
        formatting.append(.marker)
      case .start(let tag)
      where ["caption", "col", "colgroup", "tbody", "tfoot", "thead", "tr"].contains(tag.name):
        if closeRow() { process(token) }
      case .end("tr"): _ = closeRow()
      case .end("table"): if closeRow() { process(token) }
      case .end(let name) where ["tbody", "tfoot", "thead"].contains(name):
        if inTableScope(name), closeRow() { process(token) }
      case .end(let name)
      where ["body", "caption", "col", "colgroup", "html", "td", "th"].contains(name):
        return
      default: inTable(token)
      }
    case .inCell:
      switch token {
      case .end(let name) where name == "td" || name == "th":
        guard inTableScope(name) else { return }
        close(name)
        clearFormatting()
        self.mode = .inRow
      case .start(let tag)
      where ["caption", "col", "colgroup", "tbody", "td", "tfoot", "th", "thead", "tr"]
        .contains(tag.name):
        if closeCell() { process(token) }
      case .end(let name) where ["body", "caption", "col", "colgroup", "html"].contains(name):
        return
      case .end(let name) where ["table", "tbody", "tfoot", "thead", "tr"].contains(name):
        if inTableScope(name), closeCell() { process(token) }
      default: inBody(token)
      }
    case .inSelect, .inSelectInTable:
      let tables = ["caption", "table", "tbody", "tfoot", "thead", "tr", "td", "th"]
      if mode == .inSelectInTable {
        if case .start(let tag) = token, tables.contains(tag.name) {
          pop(through: "select")
          resetMode()
          process(token)
          return
        }
        if case .end(let name) = token, tables.contains(name) {
          guard inTableScope(name) else { return }
          pop(through: "select")
          resetMode()
          process(token)
          return
        }
      }
      inSelect(token)
    case .inTemplate:
      switch token {
      case .space, .text, .null, .comment, .doctype: inBody(token)
      case .start(let tag):
        let next: Mode
        switch tag.name {
        case "base", "basefont", "bgsound", "link", "meta", "noframes", "script", "style",
          "template", "title":
          inHead(token)
          return
        case "caption", "colgroup", "tbody", "tfoot", "thead": next = .inTable
        case "col": next = .inColumnGroup
        case "tr": next = .inTableBody
        case "td", "th": next = .inRow
        default: next = .inBody
        }
        if !templates.isEmpty { templates[templates.count - 1] = next }
        self.mode = next
        process(token)
      case .end(let name): if name == "template" { inHead(token) }
      case .eof: endTemplates(token)
      }
    case .afterBody, .afterAfterBody:
      switch token {
      case .space: inBody(token)
      case .comment, .doctype: return
      case .start(let tag) where tag.name == "html": inBody(token)
      case .end("html") where mode == .afterBody: self.mode = .afterAfterBody
      case .eof: stopped = true
      default:
        self.mode = .inBody
        process(token)
      }
    case .inFrameset, .afterFrameset, .afterAfterFrameset:
      // A frameset replaces the body, so nothing here can be shown.
      if case .eof = token { stopped = true }
    }
  }

  private mutating func implyBody(_ token: Token) {
    insert(Tag(name: "body"))
    mode = .inBody
    process(token)
  }

  private mutating func inHead(_ token: Token) {
    switch token {
    case .space(let text):
      insert(text)
      return
    case .comment:
      comment()
      return
    case .doctype: return
    case .start(let tag):
      switch tag.name {
      case "html":
        inBody(token)
        return
      case "base", "basefont", "bgsound", "link", "meta":
        insert(tag, keep: false)
        return
      case "title":
        insertText(tag, .rcdata)
        return
      case "noscript", "noframes", "style":
        insertText(tag, .rawtext)
        return
      case "script":
        insertText(tag, .script)
        return
      case "template":
        insert(tag)
        formatting.append(.marker)
        framesetOK = false
        mode = .inTemplate
        templates.append(.inTemplate)
        return
      case "head": return
      default: break
      }
    case .end(let name):
      if name == "head" {
        open.removeLast()
        mode = .afterHead
        return
      }
      if name == "template" {
        guard open.contains(where: { isHTML($0, "template") }) else { return }
        popImplied(thorough: true)
        pop(through: "template")
        clearFormatting()
        _ = templates.popLast()
        resetMode()
        return
      }
      guard ["body", "html", "br"].contains(name) else { return }
    default: break
    }
    open.removeLast()
    mode = .afterHead
    process(token)
  }

  private mutating func endTemplates(_ token: Token) {
    guard open.contains(where: { isHTML($0, "template") }) else {
      stopped = true
      return
    }
    pop(through: "template")
    clearFormatting()
    _ = templates.popLast()
    resetMode()
    process(token)
  }

  private mutating func closeCaption() -> Bool {
    guard inTableScope("caption") else { return false }
    close("caption")
    clearFormatting()
    mode = .inTable
    return true
  }
  private mutating func closeRow() -> Bool {
    guard inTableScope("tr") else { return false }
    clear(to: "tr", "template", "html")
    open.removeLast()
    mode = .inTableBody
    return true
  }
  private mutating func closeCell() -> Bool {
    guard inTableScope("td", "th") else { return false }
    popImplied()
    while let id = open.popLast() { if isHTML(id, "td") || isHTML(id, "th") { break } }
    clearFormatting()
    mode = .inRow
    return true
  }
  private mutating func leaveTableBody(_ token: Token) {
    guard inTableScope("tbody", "tfoot", "thead") else { return }
    clear(to: "tbody", "tfoot", "thead", "template", "html")
    open.removeLast()
    mode = .inTable
    process(token)
  }

  private mutating func foster(_ token: Token) {
    fostering = true
    inBody(token)
    fostering = false
  }

  private mutating func inTable(_ token: Token) {
    switch token {
    case .space, .text, .null:
      guard currentIs("table", "tbody", "tfoot", "thead", "tr") else {
        foster(token)
        return
      }
      pending = []
      original = mode
      mode = .inTableText
      process(token)
    case .comment: comment()
    case .doctype: return
    case .start(let tag):
      switch tag.name {
      case "caption":
        clear(to: "table", "template", "html")
        formatting.append(.marker)
        insert(tag)
        mode = .inCaption
      case "colgroup":
        clear(to: "table", "template", "html")
        insert(tag)
        mode = .inColumnGroup
      case "col":
        clear(to: "table", "template", "html")
        insert(Tag(name: "colgroup"))
        mode = .inColumnGroup
        process(token)
      case "tbody", "tfoot", "thead":
        clear(to: "table", "template", "html")
        insert(tag)
        mode = .inTableBody
      case "td", "th", "tr":
        clear(to: "table", "template", "html")
        insert(Tag(name: "tbody"))
        mode = .inTableBody
        process(token)
      case "table":
        guard inTableScope("table") else { return }
        pop(through: "table")
        resetMode()
        process(token)
      case "style", "script", "template": inHead(token)
      case "input"
      where tag.attributes.contains(where: {
        $0.name == "type" && $0.value.lowercased() == "hidden"
      }):
        insert(tag, keep: false)
      case "form":
        guard form < 0, !open.contains(where: { isHTML($0, "template") }) else { return }
        form = insert(tag, keep: false)
      default: foster(token)
      }
    case .end(let name):
      switch name {
      case "table":
        guard inTableScope("table") else { return }
        pop(through: "table")
        resetMode()
      case "body", "caption", "col", "colgroup", "html", "tbody", "td", "tfoot", "th", "thead",
        "tr":
        return
      case "template": inHead(token)
      default: foster(token)
      }
    case .eof: inBody(token)
    }
  }

  private mutating func inSelect(_ token: Token) {
    switch token {
    case .space(let text), .text(let text): insert(text)
    case .comment: comment()
    case .null, .doctype: return
    case .start(let tag):
      switch tag.name {
      case "html": inBody(token)
      case "option":
        if currentIs("option") { open.removeLast() }
        insert(tag)
      case "optgroup", "hr":
        if currentIs("option") { open.removeLast() }
        if currentIs("optgroup") { open.removeLast() }
        insert(tag, keep: tag.name != "hr")
      case "select":
        pop(through: "select")
        resetMode()
      case "input", "keygen", "textarea":
        guard open.contains(where: { isHTML($0, "select") }) else { return }
        pop(through: "select")
        resetMode()
        process(token)
      case "script", "template": inHead(token)
      default: return
      }
    case .end(let name):
      switch name {
      case "optgroup":
        if currentIs("option"), open.count > 1, isHTML(open[open.count - 2], "optgroup") {
          open.removeLast()
        }
        if currentIs("optgroup") { open.removeLast() }
      case "option": if currentIs("option") { open.removeLast() }
      case "select":
        guard open.contains(where: { isHTML($0, "select") }) else { return }
        pop(through: "select")
        resetMode()
      case "template": inHead(token)
      default: return
      }
    case .eof: inBody(token)
    }
  }

  private mutating func inBody(_ token: Token) {
    switch token {
    case .null, .doctype: return
    case .comment: comment()
    case .space(let text):
      reconstruct()
      insert(text)
    case .text(let text):
      reconstruct()
      insert(text)
      framesetOK = false
    case .start(let tag): startInBody(tag, token)
    case .end(let name): endInBody(name, token)
    case .eof: if templates.isEmpty { stopped = true } else { endTemplates(token) }
    }
  }

  private mutating func startInBody(_ tag: Tag, _ token: Token) {
    switch tag.name {
    case "html", "body":
      let index = tag.name == "html" ? 0 : 1
      guard templates.isEmpty, open.count > index, isHTML(open[index], tag.name) else { return }
      // A later tag adds what the first left out. Only what can hide the message matters here.
      for name in ["class", "hidden", "style"] where nodes[open[index]].attribute(name) == nil {
        nodes[open[index]].attributes += tag.attributes.filter { $0.name == name }
      }
      if index == 1 { framesetOK = false }
    case "base", "basefont", "bgsound", "link", "meta", "noframes", "script", "style", "template",
      "title":
      inHead(token)
    case "frameset":
      guard framesetOK, open.count > 1, isHTML(open[1], "body") else { return }
      detach(open[1])
      open.removeSubrange(1...)
      insert(tag)
      mode = .inFrameset
    case "address", "article", "aside", "blockquote", "center", "details", "dialog", "dir", "div",
      "dl", "fieldset", "figcaption", "figure", "footer", "header", "hgroup", "main", "menu", "nav",
      "ol", "p", "search", "section", "summary", "ul":
      closeParagraph()
      insert(tag)
    case "h1", "h2", "h3", "h4", "h5", "h6":
      closeParagraph()
      if nodes[current].traits.contains(.heading) { open.removeLast() }
      insert(tag)
    case "pre", "listing":
      closeParagraph()
      insert(tag)
      skipNewline = true
      framesetOK = false
    case "form":
      let template = open.contains { isHTML($0, "template") }
      guard form < 0 || template else { return }
      closeParagraph()
      let id = insert(tag)
      if !template { form = id }
    case "li", "dd", "dt":
      framesetOK = false
      let alike = tag.name == "li" ? ["li"] : ["dd", "dt"]
      for id in open.reversed() {
        let node = nodes[id]
        if node.namespace == .html, alike.contains(node.name) {
          close(node.name)
          break
        }
        if node.traits.contains(.special),
          node.namespace != .html || !["address", "div", "p"].contains(node.name)
        {
          break
        }
      }
      closeParagraph()
      insert(tag)
    case "plaintext":
      closeParagraph()
      insert(tag)
      content = .plaintext
    case "button":
      if inScope("button") { close("button") }
      reconstruct()
      insert(tag)
      framesetOK = false
    case "a":
      for entry in formatting.reversed() {
        guard case .element(let id) = entry else { break }
        guard nodes[id].name == "a" else { continue }
        adopt("a")
        if let index = formattingIndex(of: id) { formatting.remove(at: index) }
        if let index = open.lastIndex(of: id) { open.remove(at: index) }
        break
      }
      reconstruct()
      remember(insert(tag))
    case "b", "big", "code", "em", "font", "i", "s", "small", "strike", "strong", "tt", "u":
      reconstruct()
      remember(insert(tag))
    case "nobr":
      reconstruct()
      if inScope("nobr") {
        adopt("nobr")
        reconstruct()
      }
      remember(insert(tag))
    case "applet", "marquee", "object":
      reconstruct()
      insert(tag)
      formatting.append(.marker)
      framesetOK = false
    case "table":
      if !quirks { closeParagraph() }
      insert(tag)
      framesetOK = false
      mode = .inTable
    case "area", "br", "embed", "img", "image", "keygen", "wbr", "input":
      reconstruct()
      var tag = tag
      if tag.name == "image" { tag.name = "img" }
      insert(tag, keep: false)
      if tag.name != "input"
        || tag.attributes.first(where: { $0.name == "type" })?.value.lowercased() != "hidden"
      {
        framesetOK = false
      }
    case "param", "source", "track": insert(tag, keep: false)
    case "hr":
      closeParagraph()
      insert(tag, keep: false)
      framesetOK = false
    case "textarea":
      insertText(tag, .rcdata)
      skipNewline = true
      framesetOK = false
    case "xmp":
      closeParagraph()
      reconstruct()
      framesetOK = false
      insertText(tag, .rawtext)
    case "iframe":
      framesetOK = false
      insertText(tag, .rawtext)
    case "noembed", "noscript": insertText(tag, .rawtext)
    case "select":
      reconstruct()
      insert(tag)
      framesetOK = false
      switch mode {
      case .inTable, .inCaption, .inTableBody, .inRow, .inCell: mode = .inSelectInTable
      default: mode = .inSelect
      }
    case "optgroup", "option":
      if currentIs("option") { open.removeLast() }
      reconstruct()
      insert(tag)
    case "rb", "rtc", "rp", "rt":
      if inScope("ruby") {
        popImplied(except: tag.name == "rp" || tag.name == "rt" ? "rtc" : "")
      }
      insert(tag)
    case "math", "svg":
      reconstruct()
      insert(tag, in: tag.name == "svg" ? .svg : .math, keep: !tag.selfClosing)
    case "caption", "col", "colgroup", "frame", "head", "tbody", "td", "tfoot", "th", "thead", "tr":
      return
    default:
      reconstruct()
      insert(tag)
    }
  }

  private mutating func endInBody(_ name: String, _ token: Token) {
    switch name {
    case "template": inHead(token)
    case "body", "html":
      guard inScope("body") else { return }
      mode = .afterBody
      if name == "html" { process(token) }
    case "address", "article", "aside", "blockquote", "button", "center", "details", "dialog",
      "dir", "div", "dl", "fieldset", "figcaption", "figure", "footer", "header", "hgroup",
      "listing", "main", "menu", "nav", "ol", "pre", "search", "section", "summary", "ul":
      if inScope(name) { close(name) }
    case "form":
      if open.contains(where: { isHTML($0, "template") }) {
        if inScope("form") { close("form") }
        return
      }
      let node = form
      form = -1
      guard node >= 0, inScope([], { $0 == node }) else { return }
      popImplied()
      if let index = open.lastIndex(of: node) { open.remove(at: index) }
    case "p":
      if !inScope("p", .buttonScope) { insert(Tag(name: "p")) }
      close("p")
    case "li": if inScope("li", .listScope) { close("li") }
    case "dd", "dt": if inScope(name) { close(name) }
    case "h1", "h2", "h3", "h4", "h5", "h6":
      guard inScope([], { nodes[$0].traits.contains(.heading) }) else { return }
      popImplied()
      while let id = open.popLast() { if nodes[id].traits.contains(.heading) { return } }
    case "a", "b", "big", "code", "em", "font", "i", "nobr", "s", "small", "strike", "strong", "tt",
      "u":
      adopt(name)
    case "applet", "marquee", "object":
      guard inScope(name) else { return }
      close(name)
      clearFormatting()
    case "br":
      reconstruct()
      insert(Tag(name: "br"), keep: false)
      framesetOK = false
    default: closeOther(name)
    }
  }
}
