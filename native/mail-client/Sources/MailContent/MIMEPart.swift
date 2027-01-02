import Foundation
import MailDomain

/// Data slices share the input. Counting a transfer for a descriptor never materializes it.
struct MIMEPart {
  let fields: MIMEHeaders
  let locator: String
  let body: Data
  let children: [MIMEPart]

  var content: ArraySlice<MIMEPart> {
    guard !fields.attached, fields.filename == nil else { return [] }
    switch fields.type {
    case "multipart/mixed", "multipart/related", "multipart/alternative": return children[...]
    case "multipart/report", "multipart/signed": return children.prefix(1)
    default: return []
    }
  }

  func readable(_ type: String) -> [MIMEPart]? {
    if fields.type == type && !fields.attached && fields.filename == nil { return [self] }
    for child in content {
      if let path = child.readable(type) { return [self] + path }
    }
    return nil
  }

  func collectImages(in parent: String, into found: inout [String: MIMEPart]) {
    guard !fields.attached, !["multipart/alternative", "multipart/related"].contains(fields.type)
    else { return }
    if fields.type.hasPrefix("image/"), let id = fields.contentID,
      fields.filename == nil || fields.inline || parent == "multipart/related", found[id] == nil
    {
      found[id] = self
    }
    for child in content { child.collectImages(in: fields.type, into: &found) }
  }

  func leaves(_ visit: (MIMEPart) throws -> Void) rethrows {
    guard fields.type != "message/rfc822" else { return }
    if children.isEmpty { try visit(self) }
    for child in children { try child.leaves(visit) }
  }

  func descriptor() throws -> ReceivedAttachment {
    try ReceivedAttachment(
      locator: locator, name: safeFilename(fields.filename ?? ""), mimeType: fields.type,
      size: transfer(limit: nil).count)
  }

  func decoded(limit: Int) throws -> Data { try transfer(limit: limit).bytes }

  func text() throws -> String {
    let bytes = try decoded(limit: 256 * 1024)
    if let label = fields.charset?.lowercased() {
      let encoding = CFStringConvertIANACharSetNameToEncoding(label as CFString)
      if encoding != kCFStringEncodingInvalidId,
        CFStringGetMaximumSizeForEncoding(1, encoding) == 1,
        let text = String(
          data: bytes,
          encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding)))
      {
        return text
      }
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  private func transfer(limit: Int?) throws -> (count: Int, bytes: Data) {
    try Task.checkCancellation()
    var output = Data()
    switch fields.encoding {
    case "base64":
      var length = 0
      var padding = 0
      for byte in body {
        if length.isMultiple(of: 65536) { try Task.checkCancellation() }
        switch byte {
        case 9, 10, 13, 32: continue
        case 61: padding += 1
        case 65...90, 97...122, 48...57, 43, 47:
          guard padding == 0 else { throw MIMEFailure.malformed }
          length += 1
          if let limit {
            guard length * 3 / 4 <= limit else { throw MIMEFailure.limit }
            output.append(byte)
          }
        default: throw MIMEFailure.malformed
        }
      }
      let needed = (4 - length % 4) % 4
      guard needed != 3, padding == 0 || padding == needed else { throw MIMEFailure.malformed }
      let size = length * 3 / 4
      guard limit != nil else { return (size, Data()) }
      output.append(contentsOf: repeatElement(61, count: needed))
      guard let data = Data(base64Encoded: output), data.count == size else {
        throw MIMEFailure.malformed
      }
      return (size, data)
    case "quoted-printable":
      var count = 0
      var cursor = body.startIndex
      while cursor < body.endIndex {
        if count.isMultiple(of: 65536) { try Task.checkCancellation() }
        var byte = body[cursor]
        cursor += 1
        if byte == 61 {
          if body[cursor...].starts(with: [13, 10]) {
            cursor += 2
            continue
          }
          if body[cursor...].first == 10 {
            cursor += 1
            continue
          }
          guard cursor + 2 <= body.endIndex, let high = hex(body[cursor]),
            let low = hex(body[cursor + 1])
          else { throw MIMEFailure.malformed }
          byte = high * 16 + low
          cursor += 2
        }
        count += 1
        if let limit {
          guard count <= limit else { throw MIMEFailure.limit }
          output.append(byte)
        }
      }
      return (count, output)
    default:
      guard let limit else { return (body.count, Data()) }
      guard body.count <= limit else { throw MIMEFailure.limit }
      return (body.count, Data(body))
    }
  }
}

private func hex(_ byte: UInt8) -> UInt8? {
  switch byte {
  case 48...57: byte - 48
  case 65...70: byte - 55
  case 97...102: byte - 87
  default: nil
  }
}

package func safeFilename(_ value: String) -> String {
  var name = ""
  for scalar in value.precomposedStringWithCanonicalMapping.unicodeScalars {
    switch scalar.properties.generalCategory {
    case .control, .format, .lineSeparator, .paragraphSeparator: continue
    default: break
    }
    if "/\\:".unicodeScalars.contains(scalar) {
      name += "_"
    } else if scalar.properties.isWhitespace {
      if !name.hasSuffix(" ") { name += " " }
    } else {
      name.unicodeScalars.append(scalar)
    }
  }
  name = name.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
  if name.isEmpty { return "attachment" }
  if name.unicodeScalars.count <= 120 && name.utf8.count <= 255 { return name }
  let ending = name.firstMatch(of: #/\.[^.\s]{1,16}$/#).map { String($0.output) } ?? ""
  let suffix = ending.unicodeScalars.count <= 17 ? ending : ""
  var result = ""
  var count = suffix.unicodeScalars.count
  var bytes = suffix.utf8.count
  for scalar in name.dropLast(suffix.count).unicodeScalars {
    count += 1
    bytes += scalar.utf8.count
    guard count <= 120, bytes <= 255 else { break }
    result.unicodeScalars.append(scalar == "." && suffix.isEmpty ? "_" : scalar)
  }
  // The cut can leave a space at the end, which a saved name must not have.
  if suffix.isEmpty, result.hasSuffix(" ") { result.removeLast() }
  return result + suffix
}
