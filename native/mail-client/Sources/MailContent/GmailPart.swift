import Foundation
import MailDomain

/// Gmail supplies a MIME tree with transfer encoding already removed. Keep payloads
/// separate from the shared selection tree so listing a file never fetches its bytes.
package struct GmailPart: Decodable, Sendable {
  package struct Body: Decodable, Sendable {
    let size: Int
    let data, attachmentId: String?

    func bytes(limit: Int, fetch: Fetch) async throws -> Data {
      try Task.checkCancellation()
      guard (0...limit).contains(size) else { throw MIMEFailure.limit }
      let loaded: Body
      if let attachmentId { loaded = try await fetch(attachmentId) } else { loaded = self }
      guard let data = loaded.data, loaded.size == size, data.utf8.count <= 4 * ((size + 2) / 3)
      else { throw MailboxFailure.unavailable }
      guard let bytes = Data(base64URLEncoded: data), bytes.count == size else {
        throw MailboxFailure.unavailable
      }
      return bytes
    }
  }

  package typealias Fetch = @Sendable (String) async throws -> Body
  private struct Header: Decodable { let name, value: String }
  private enum Key: CodingKey { case mimeType, filename, headers, body, parts }
  private let message: MIMEMessage
  private let bodies: [String: Body]

  package init(from decoder: any Decoder) throws {
    var parts = 0, headers = 0, units = 0
    var bodies = [String: Body]()
    func read(_ decoder: any Decoder, locator: String, depth: Int) throws -> MIMEPart {
      try Task.checkCancellation()
      parts += 1
      guard depth <= 32, parts <= 10_000 else { throw MIMEFailure.limit }
      let input = try decoder.container(keyedBy: Key.self)
      let type = try input.decodeIfPresent(String.self, forKey: .mimeType)
      let name = try input.decodeIfPresent(String.self, forKey: .filename) ?? ""
      guard (type?.utf8.count ?? 0) <= 255 else { throw MIMEFailure.limit }
      var fields = [String: [String]]()
      if input.contains(.headers) {
        var list = try input.nestedUnkeyedContainer(forKey: .headers)
        while !list.isAtEnd {
          let header = try list.decode(Header.self)
          headers += 1
          units += header.name.utf16.count + header.value.utf16.count
          guard headers <= 100_000, units <= 4_194_304, header.name.utf16.count <= 998,
            header.value.utf16.count <= 256 * 1024
          else { throw MIMEFailure.limit }
          let key = header.name.lowercased()
          guard key != "content-id" || header.value.utf16.count <= 998 else {
            throw MIMEFailure.limit
          }
          if ["content-type", "content-disposition", "content-id"].contains(key) {
            fields[key, default: []].append(MIMEHeaders.joined(header.value))
          } else if depth == 0, key != "content-transfer-encoding" {
            fields[key, default: []].append(header.value)
          }
        }
      }
      if fields["content-type"] == nil {
        fields["content-type"] = [type ?? "application/octet-stream"]
      }
      if let body = try input.decodeIfPresent(Body.self, forKey: .body) {
        guard body.size >= 0 else { throw MIMEFailure.malformed }
        bodies[locator] = body
      }
      var children = [MIMEPart]()
      if input.contains(.parts) {
        var list = try input.nestedUnkeyedContainer(forKey: .parts)
        while !list.isAtEnd {
          children.append(
            try read(list.superDecoder(), locator: "\(locator).\(children.count)", depth: depth + 1)
          )
        }
      }
      if let parsed = try? MIMEHeaders(fields, filename: name.isEmpty ? nil : name),
        type == nil || parsed.type == type?.lowercased(),
        children.isEmpty || parsed.type.hasPrefix("multipart/") || parsed.type == "message/rfc822"
      {
        return MIMEPart(fields: parsed, locator: locator, body: Data(), children: children)
      }
      // Count the whole subtree, but never traverse an ambiguous container or
      // promote a later child into the first position of a signed message.
      let declarations = (fields["content-type"] ?? []) + [type ?? ""]
      let attachedMessage = declarations.contains(where: MIMEHeaders.declaresMessage)
      var neutral = ["content-type": ["application/octet-stream"]]
      let ordinary = children.isEmpty && !attachedMessage
      if ordinary, let disposition = fields["content-disposition"],
        disposition.contains(where: {
          MIMEHeaders.unfolded($0)?.lowercased().hasPrefix("attachment") == true
        })
      {
        neutral["content-disposition"] = ["attachment"]
      }
      let file = try MIMEHeaders(neutral, filename: ordinary && !name.isEmpty ? name : nil)
      return MIMEPart(fields: file, locator: locator, body: Data(), children: [])
    }
    message = try MIMEMessage(root: read(decoder, locator: "0", depth: 0))
    self.bodies = bodies
  }

  package var headers: ActionHeaders { message.headers }

  private func attachmentParts() throws -> [MIMEPart] {
    let parts = message.attachmentParts
    guard parts.count <= 500 else { throw MIMEFailure.limit }
    return parts
  }

  private func attachment(_ part: MIMEPart) throws -> (file: ReceivedAttachment, body: Body) {
    guard let body = bodies[part.locator] else { throw MailboxFailure.unavailable }
    let file = ReceivedAttachment(
      locator: part.locator, name: safeFilename(part.fields.filename ?? ""),
      mimeType: part.fields.type, size: body.size)
    return (file, body)
  }

  package func attachments() throws -> [ReceivedAttachment] {
    try attachmentParts().map { try attachment($0).file }
  }

  private static let textLimit = 256 * 1024

  /// Whether `text` leaves out text of this type because of its size.
  package func omitsText(_ type: String) -> Bool {
    let body = message.root.readable(type)?.last.flatMap { bodies[$0.locator] }
    return (body?.size ?? 0) > Self.textLimit
  }

  package func text(_ type: String, fetch: Fetch) async throws -> String? {
    let part = type == "text/calendar" ? message.calendarPart : message.root.readable(type)?.last
    guard let part else { return nil }
    guard let body = bodies[part.locator] else {
      // An invitation that Gmail names without its body is not loaded, rather than absent.
      if type == "text/calendar" { throw MailboxFailure.unavailable }
      return nil
    }
    guard body.size <= Self.textLimit else { return nil }
    let bytes = try await body.bytes(limit: Self.textLimit, fetch: fetch)
    return try MIMEPart(fields: part.fields, locator: part.locator, body: bytes, children: [])
      .text()
  }

  package func image(_ id: String, remaining: inout Int, fetch: Fetch) async throws -> (
    String, Data
  )? {
    guard let part = message.images[id], let body = bodies[part.locator],
      body.size <= min(remaining, 5 * 1024 * 1024),
      ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(part.fields.type)
    else { return nil }
    remaining -= body.size
    return try await (part.fields.type, body.bytes(limit: 5 * 1024 * 1024, fetch: fetch))
  }

  package func download(_ file: ReceivedAttachment, fetch: Fetch) async throws -> Data {
    guard file.downloadable,
      let part = try attachmentParts().first(where: { $0.locator == file.locator })
    else { throw MailboxFailure.unavailable }
    let (current, body) = try attachment(part)
    guard current == file else { throw MailboxFailure.unavailable }
    return try await body.bytes(limit: file.size, fetch: fetch)
  }
}
