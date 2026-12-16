import Foundation
import MailDomain

/// Gmail's full message already separates the MIME tree and removes transfer encoding.
/// Select the readable alternatives before requesting any separately served body part.
package struct GmailPart: Decodable, Sendable {
  package struct Body: Decodable, Sendable {
    let size: Int
    let data, attachmentId: String?
  }

  private struct Header: Decodable { let name, value: String }
  private let mimeType, filename: String?
  private let headers: [Header]?
  private let body: Body?
  private let parts: [GmailPart]?

  private func leaf(_ type: String, depth: Int) throws -> (MIMEHeaders, Body)? {
    guard depth <= 32 else { throw MIMEFailure.limit }
    guard (filename ?? "").isEmpty else { return nil }
    var fields = [String: [String]]()
    for header in headers ?? [] {
      let key = header.name.lowercased()
      if key == "content-type" || key == "content-disposition" {
        fields[key, default: []].append(MIMEHeaders.unfolded(header.value))
      }
    }
    if fields["content-type"] == nil {
      guard let mimeType else { return nil }
      fields["content-type"] = [mimeType]
    }
    guard let parsed = try? MIMEHeaders(fields), !parsed.attached, parsed.filename == nil,
      mimeType == nil || parsed.type == mimeType?.lowercased() else { return nil }
    if parsed.type == type, let body { return (parsed, body) }
    let children = parts ?? []
    let count: Int
    switch parsed.type {
    case "multipart/mixed", "multipart/alternative", "multipart/related": count = children.count
    case "multipart/report", "multipart/signed": count = 1
    default: return nil
    }
    for child in children.prefix(count) {
      if let found = try child.leaf(type, depth: depth + 1) { return found }
    }
    return nil
  }

  package func text(_ type: String, fetch: @Sendable (String) async throws -> Body) async throws -> String? {
    guard let (fields, part) = try leaf(type, depth: 0) else { return nil }
    guard (0...256 * 1024).contains(part.size) else { return nil }
    let loaded: Body
    if let id = part.attachmentId {
      try Task.checkCancellation()
      loaded = try await fetch(id)
    } else { loaded = part }
    guard let data = loaded.data, loaded.size == part.size, data.utf8.count <= 4 * ((part.size + 2) / 3)
    else { throw MailboxFailure.unavailable }
    var base64 = data.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    base64 += String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
    guard let bytes = Data(base64Encoded: base64), bytes.count == part.size else { throw MailboxFailure.unavailable }
    return try MIMEPart(fields: fields, locator: "", body: bytes, children: []).text()
  }
}
