import Foundation

package enum MIMEFailure: Error {
  case malformed, limit
}

/// Keep occurrences in wire order. A later inline declaration cannot undo an attachment.
package struct MIMEHeaders {
  /// Returns `nil` for a malformed comment or quoted string, whose text must never become a
  /// destination or threading ID.
  package static func unfolded(_ value: String) -> String? {
    try? Field.withoutComments(joined(value))
  }

  /// Keeps a malformed value readable, for text a person sees.
  package static func displayed(_ value: String) -> String {
    unfolded(value) ?? joined(value)
  }

  /// Joins folded lines. Matches scalars: "\r\n" is one character.
  static func joined(_ value: String) -> String {
    value.replacing(#/\r?\n[ \t]+/#.matchingSemantics(.unicodeScalar), with: " ")
  }

  // A malformed filename parameter cannot turn a forwarded message into a file.
  static func declaresMessage(_ value: String) -> Bool {
    var rest = value[...]
    guard let token = try? Field.withoutComments(&rest, until: ";") else { return true }
    return token.lowercased().prefixMatch(of: #/\s*message/rfc822(?:\s|$)/#) != nil
  }

  let type, encoding: String
  let charset, boundary, filename, contentID: String?
  /// Whether the media type's parameters are all readable and none repeats.
  let exactType: Bool
  let attached, inline: Bool
  let sender: String?
  let actions: ActionHeaders

  init(_ fields: [String: [String]], filename suppliedName: String? = nil) throws {
    actions = ActionHeaders(fields)
    // A group, a list, a repeated From or an ambiguous display name cannot grant consent.
    if let from = fields["from"], from.count == 1, from[0].utf8.count <= 998,
      let match = from[0].wholeMatch(
        of: #/(?:[^<>,@]*<([^<>@,\s]+@[^<>@,\s]+)>|([^<>@,\s]+@[^<>@,\s]+))/#)
    {
      sender = (match.1 ?? match.2).map(String.init)
    } else {
      sender = nil
    }
    let types = try (fields["content-type"] ?? ["text/plain"]).map(Field.init)
    let dispositions = try (fields["content-disposition"] ?? []).map(Field.init)
    let first = types[0]
    guard first.token.utf8.count <= 255,
      first.token.wholeMatch(of: #/[a-z0-9!#$%&'*+.^_`|~-]+\/[a-z0-9!#$%&'*+.^_`|~-]+/#) != nil,
      types.allSatisfy({
        $0.token == first.token && $0.parameters["boundary"] == first.parameters["boundary"]
      })
    else { throw MIMEFailure.malformed }
    type = first.token
    boundary = first.parameters["boundary"]
    exactType = types.allSatisfy(\.exact)
    charset = first.parameters["charset"]
    filename =
      suppliedName ?? dispositions.lazy.compactMap { $0.name("filename") }.first
      ?? types.lazy.compactMap { $0.name("name") }.first
      // On a malformed header, a name still marks a file when it belongs on the other header.
      ?? (dispositions + types).lazy.filter(\.malformed)
      .compactMap { $0.name("filename") ?? $0.name("name") }.first
    attached = dispositions.contains { $0.token != "inline" }
    inline = !dispositions.isEmpty && !attached
    let transfers = (fields["content-transfer-encoding"] ?? ["7bit"]).map { $0.lowercased() }
    guard transfers.allSatisfy({ $0 == transfers[0] }),
      ["7bit", "8bit", "binary", "quoted-printable", "base64"].contains(transfers[0])
    else { throw MIMEFailure.malformed }
    encoding = transfers[0]
    let ids = try (fields["content-id"] ?? []).map { value in
      guard value.utf16.count <= 998 else { throw MIMEFailure.limit }
      var id = try Field.withoutComments(value).trimmingCharacters(in: .whitespaces)
      if id.first == "<", id.last == ">" { id = String(id.dropFirst().dropLast()) }
      return id
    }
    if let id = ids.first, !id.isEmpty, !id.contains(where: \.isWhitespace),
      ids.allSatisfy({ $0 == id })
    {
      contentID = id
    } else {
      contentID = nil
    }
  }

  private struct Field {
    let token: String
    var parameters: [String: String] = [:]
    /// Whether every parameter could be read and none repeats.
    var exact = true
    /// Whether a parameter could not be read.
    var malformed = false
    /// The names, `name` or `filename`, that a malformed parameter mentions.
    var declared: Set<String> = []

    // A name, even in an extended, continued or malformed parameter, excludes a body candidate.
    func name(_ key: String) -> String? {
      if let value = parameters[key + "*"], let tail = value.range(of: "''") {
        return String(value[tail.upperBound...]).removingPercentEncoding ?? "attachment"
      }
      return parameters[key]
        ?? (declared.contains(key) || parameters.keys.contains { $0.hasPrefix(key + "*") }
          ? "attachment" : nil)
    }

    // A malformed parameter costs only itself, and the first of a repeated name wins. The token
    // stays strict: a type or disposition that cannot be read must not select a body.
    init(_ raw: String) throws {
      var rest = raw[...]
      token = try Self.withoutComments(&rest, until: ";")
        .trimmingCharacters(in: .whitespaces).lowercased()
      // Built once per field: a hostile header can hold 100,000 parameters.
      let parameter =
        #/[ \t]*([a-zA-Z0-9!#$%&'*+.^_`{|}~-]+)[ \t]*=[ \t]*(?:"((?:[^"\\]|\\.)*)"|([^; \t"]+))[ \t]*/#
      let escape = #/\\(.)/#
      let mention = #/(?:^|[^a-z0-9_-])((?:file)?name)(?![a-z0-9_-])/#
        .ignoresCase().matchingSemantics(.unicodeScalar)
      let named =
        #/(?:^|[^a-z0-9_-])((?:file)?name(?:\*[0-9]*\*?)?)(?:[ \t]|\([^()]*\))*=([^;]*)/#
        .ignoresCase().matchingSemantics(.unicodeScalar)
      while !rest.isEmpty {
        let unread = rest
        let text = try? Self.withoutComments(&rest, until: ";")
        if let text, text.allSatisfy(\.isWhitespace) { continue }
        if let match = text?.wholeMatch(of: parameter) {
          let key = match.1.lowercased()
          if parameters[key] != nil { exact = false }
          // As in mail-core, only a charset before any malformed parameter selects the encoding.
          guard parameters[key] == nil, key != "charset" || !malformed else { continue }
          parameters[key] =
            match.2.map { String($0).replacing(escape) { String($0.1) } } ?? String(match.3 ?? "")
          continue
        }
        malformed = true
        exact = false
        // Unclosed text hides whatever follows it, so look for a name in all of it.
        let segment = unread[..<rest.startIndex]
        let names = (text ?? String(segment)).matches(of: mention).map { $0.1.lowercased() }
        guard !names.isEmpty else { continue }
        declared.formUnion(names)
        // An unquoted file name keeps its spaces and parentheses.
        if let match = segment.firstMatch(of: named) {
          let key = match.1.lowercased()
          let name = match.2.trimmingCharacters(in: CharacterSet(charactersIn: " \t\""))
          if parameters[key] == nil, !name.isEmpty { parameters[key] = name }
        }
      }
    }

    static func withoutComments(_ value: String) throws -> String {
      var rest = value[...]
      return try withoutComments(&rest, until: nil)
    }

    /// Reads up to a top-level `stop` and leaves `rest` after it, or empty when text is unclosed.
    static func withoutComments(_ rest: inout Substring, until stop: Unicode.Scalar?) throws
      -> String
    {
      var unread = rest.unicodeScalars
      defer { rest = Substring(unread) }
      var result = ""
      var depth = 0
      var quoted = false
      var escaped = false
      while let scalar = unread.popFirst() {
        if scalar == stop, depth == 0, !quoted { break }
        if escaped {
          escaped = false
        } else if scalar == "\\", quoted || depth > 0 {
          escaped = true
        } else if scalar == "\"", depth == 0 {
          quoted.toggle()
        } else if !quoted, scalar == "(" {
          if depth == 0 { result.append(" ") }
          depth += 1
        } else if depth > 0, scalar == ")" {
          depth -= 1
          continue
        }
        if depth == 0 { result.unicodeScalars.append(scalar) }
      }
      guard depth == 0, !quoted, !escaped else { throw MIMEFailure.malformed }
      return result
    }
  }
}

struct MIMEParser {
  let bytes: Data
  var parts = 0
  var headers = 0
  var units = 0

  mutating func parse(_ range: Range<Int>, locator: String = "0", depth: Int = 0) throws -> MIMEPart
  {
    try Task.checkCancellation()
    parts += 1
    guard depth <= 32, parts <= 10_000 else { throw MIMEFailure.limit }
    var start = range.lowerBound
    let fields = try readHeaders(&start, end: range.upperBound)
    let body = bytes[start..<range.upperBound]
    var children: [MIMEPart] = []
    if fields.type.hasPrefix("multipart/") {
      guard let boundary = fields.boundary, (1...70).contains(boundary.utf8.count),
        boundary.utf8.allSatisfy({ (32...126).contains($0) }),
        ["7bit", "8bit", "binary"].contains(fields.encoding)
      else { throw MIMEFailure.malformed }
      let marker = Data(("--" + boundary).utf8)
      var cursor = start
      var child: Int?
      while let delimiter = bytes.range(of: marker, in: cursor..<range.upperBound) {
        cursor = delimiter.upperBound
        guard delimiter.lowerBound == start || bytes[delimiter.lowerBound - 1] == 10 else {
          continue
        }
        let closing = bytes[cursor..<range.upperBound].starts(with: [45, 45])
        if closing { cursor += 2 }
        while cursor < range.upperBound && (bytes[cursor] == 32 || bytes[cursor] == 9) {
          cursor += 1
        }
        if cursor < range.upperBound && bytes[cursor] == 13 { cursor += 1 }
        guard cursor == range.upperBound || bytes[cursor] == 10 else { continue }
        if let child {
          var end = delimiter.lowerBound - 1
          if end > child && bytes[end - 1] == 13 { end -= 1 }
          guard end >= child else { throw MIMEFailure.malformed }
          children.append(
            try parse(child..<end, locator: "\(locator).\(children.count)", depth: depth + 1))
        }
        if closing {
          child = nil
          break
        }
        guard cursor < range.upperBound else { throw MIMEFailure.malformed }
        cursor += 1
        child = cursor
      }
      // Like the maintained reader, tolerate a missing closing delimiter.
      if let child {
        children.append(
          try parse(
            child..<range.upperBound, locator: "\(locator).\(children.count)", depth: depth + 1))
      }
      guard !children.isEmpty else { throw MIMEFailure.malformed }
    }
    return MIMEPart(fields: fields, locator: locator, body: body, children: children)
  }

  private mutating func readHeaders(_ cursor: inout Int, end: Int) throws -> MIMEHeaders {
    let start = cursor
    let limit = min(end, start + 256 * 1024 + 4)
    var fields: [String: [String]] = [:]
    var name: String?
    var value = Data()
    func finish() throws {
      guard let name else { return }
      let text =
        (String(data: value, encoding: .utf8)
        ?? String(decoding: value.map(UInt16.init), as: UTF16.self))
        .trimmingCharacters(in: .whitespaces)
      units += name.utf16.count + text.utf16.count
      guard units <= 4_194_304 else { throw MIMEFailure.limit }
      if [
        "from", "reply-to", "to", "cc", "date", "message-id", "in-reply-to", "references",
        "list-id", "list-unsubscribe", "list-unsubscribe-post", "content-type",
        "content-disposition",
        "content-id", "content-transfer-encoding",
      ]
      .contains(name) {
        fields[name, default: []].append(text)
      }
    }
    while cursor < limit {
      guard let lf = bytes[cursor..<limit].firstIndex(of: 10) else {
        throw limit < end ? MIMEFailure.limit : MIMEFailure.malformed
      }
      let stop = lf > cursor && bytes[lf - 1] == 13 ? lf - 1 : lf
      let line = bytes[cursor..<stop]
      cursor = lf + 1
      guard stop - start <= 256 * 1024 + (line.isEmpty ? 2 : 0) else { throw MIMEFailure.limit }
      if line.isEmpty {
        try finish()
        return try MIMEHeaders(fields)
      }
      guard !line.contains(0), !line.contains(13) else { throw MIMEFailure.malformed }
      if line.first == 32 || line.first == 9 {
        guard name != nil else { throw MIMEFailure.malformed }
        value.append(line)
      } else {
        try finish()
        headers += 1
        guard headers <= 100_000 else { throw MIMEFailure.limit }
        guard let colon = line.firstIndex(of: 58), (1...998).contains(colon - line.startIndex),
          line[..<colon].allSatisfy({ (33...126).contains($0) })
        else { throw MIMEFailure.malformed }
        name = String(decoding: line[..<colon], as: UTF8.self).lowercased()
        value = Data(line[(colon + 1)...])
      }
    }
    throw MIMEFailure.malformed
  }
}
