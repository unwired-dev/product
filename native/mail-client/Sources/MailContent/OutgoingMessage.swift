import Foundation
import MailDomain

private let crlf = "\r\n"

private func clean(_ value: String) -> String {
  // Match scalars: "\r\n" is one character, and no line break may start a header.
  value.replacing(
    #/[\p{Cc}\u{2028}\u{2029}]+/#.matchingSemantics(.unicodeScalar), with: " "
  )
  .trimmingCharacters(in: .whitespacesAndNewlines)
}

private func words(_ text: String) -> [String] {
  var result = [String](), bytes = Data()
  func flush() {
    result.append("=?UTF-8?B?" + bytes.base64EncodedString() + "?=")
    bytes.removeAll(keepingCapacity: true)
  }
  for scalar in text.unicodeScalars {
    if bytes.count + scalar.utf8.count > 45 { flush() }
    bytes.append(contentsOf: scalar.utf8)
  }
  if !bytes.isEmpty { flush() }
  return result
}

private func header(_ name: String, _ items: [String]) -> String {
  guard !items.isEmpty else { return "" }
  var result = "", line = name + ":"
  for item in items {
    if line.utf8.count + 1 + item.utf8.count > 76 {
      result += line + crlf
      line = ""
    }
    line += " " + item
  }
  return result + line + crlf
}

private func quoted(_ value: String) -> String? {
  guard value.utf8.count <= 60, value.utf8.allSatisfy({ (32...126).contains($0) }) else {
    return nil
  }
  return "\""
    + value.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
}

private func addresses(_ name: String, _ recipients: [Draft.Recipient]) -> String {
  var items = [String]()
  for (index, recipient) in recipients.enumerated() {
    let label = clean(recipient.name ?? "")
    if !label.isEmpty {
      if let display = quoted(label), !label.contains("=?") {
        items.append(display)
      } else {
        items += words(label)
      }
    }
    let address = label.isEmpty ? recipient.address : "<" + recipient.address + ">"
    items.append(address + (index + 1 == recipients.count ? "" : ","))
  }
  return header(name, items)
}

private func parameter(_ key: String, _ name: String) -> String {
  let text = clean(name)
  if let value = quoted(text) { return key + "=" + value }
  var chunks = ["UTF-8''"]
  for byte in text.utf8 {
    let literal =
      (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
      || [45, 46, 95, 126].contains(byte)
    let token = literal ? String(UnicodeScalar(byte)) : String(format: "%%%02X", byte)
    if chunks[chunks.count - 1].count + token.count > 60 { chunks.append("") }
    chunks[chunks.count - 1] += token
  }
  if chunks.count == 1 { return key + "*=" + chunks[0] }
  return chunks.enumerated().map { "\(key)*\($0)*=\($1)" }.joined(separator: ";" + crlf + " ")
}

func sendable(_ address: String) -> Bool {
  guard address.utf8.count <= 320 else { return false }
  let halves = address.split(separator: "@", omittingEmptySubsequences: false)
  return halves.count == 2
    && halves.allSatisfy {
      $0.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
        $0.wholeMatch(of: #/[a-zA-Z0-9!#$%&'*+\-\/=?^_\x60{|}~]+/#) != nil
      }
    }
}

private func headers(_ draft: Draft, date: Date, messageId: String?) throws -> String {
  let recipients = draft.to + draft.cc + draft.bcc
  guard !recipients.isEmpty, sendable(draft.from), recipients.allSatisfy({ sendable($0.address) }),
    draft.entries?.to == nil, draft.entries?.cc == nil, draft.entries?.bcc == nil
  else { throw DraftFailure.invalid }
  var result = "From: " + draft.from + crlf + addresses("To", draft.to)
  result += addresses("Cc", draft.cc) + addresses("Bcc", draft.bcc)
  result += subjectAndDate(draft.subject, date)
  if let messageId { result += "Message-ID: <\(messageId)>" + crlf }
  if let reply = draft.response, reply.kind != .forward {
    func ids(_ values: [String]) -> [String] {
      values.map(clean).filter { !$0.isEmpty && $0.utf8.allSatisfy { (33...126).contains($0) } }
    }
    result += header("In-Reply-To", ids([reply.inReplyTo ?? ""]))
    result += header("References", ids(reply.references ?? []))
  }
  return result + "MIME-Version: 1.0" + crlf
}

private func subjectAndDate(_ value: String, _ date: Date) -> String {
  let formatter = DateFormatter()
  formatter.locale = Locale(identifier: "en_US_POSIX")
  formatter.timeZone = TimeZone(secondsFromGMT: 0)
  formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
  let subject = clean(value)
  let tokens = subject.components(separatedBy: " ")
  let simple =
    !subject.contains("  ") && !subject.contains("=?") && tokens.allSatisfy { quoted($0) != nil }
  return header("Subject", simple ? tokens : words(subject)) + "Date: "
    + formatter.string(from: date) + crlf
}

// Reconstruct only fields in the saved message. No provider headers, routing
// metadata, raw HTML, links to remote images or account credentials.
package func savedMessage(
  _ message: InboxMessage, plainText: String?, to: [Draft.Recipient], cc: [Draft.Recipient]
) throws -> Data {
  let date = try Date.ISO8601FormatStyle().parse(message.receivedAt)
  let from = sendable(message.address) ? message.address : "unknown@invalid.invalid"
  var output = Writer()
  output.literal = header("From", words(clean(message.sender)) + ["<\(from)>"])
  output.literal += addresses("To", to.filter { sendable($0.address) })
  output.literal += addresses("Cc", cc.filter { sendable($0.address) })
  output.literal += subjectAndDate(message.subject, date)
  output.literal += "MIME-Version: 1.0" + crlf
  if plainText == nil { output.literal += "X-Unwired-Preview-Only: yes" + crlf }
  output.text("plain", plainText ?? message.preview)
  return Data((output.literal + crlf).utf8)
}

/// The saved message between its mbox separator and blank line (RFC 4155). Its
/// body is Base64 and its header lines start with a field name or a space, so
/// no line of it can read as a separator.
package func mboxEntry(_ bytes: Data, of message: InboxMessage) throws -> Data {
  let formatter = DateFormatter()
  formatter.locale = Locale(identifier: "en_US_POSIX")
  formatter.timeZone = .gmt
  formatter.dateFormat = "EEE MMM dd HH:mm:ss yyyy"
  // The separator pads the day with a space, which no date pattern does.
  let received = formatter.string(from: try Date.ISO8601FormatStyle().parse(message.receivedAt))
    .replacing(#/^(.{7}) 0/#) { $0.1 + "  " }
  let sender = sendable(message.address) ? message.address : "MAILER-DAEMON"
  let text = String(decoding: bytes, as: UTF8.self).replacing("\r\n", with: "\n")
  return Data("From \(sender) \(received)\n\(text)\n".utf8)
}

private func contentType(_ asset: DraftAsset) -> String {
  let valid = asset.type.wholeMatch(of: #/[A-Za-z0-9_.+\-]+\/[A-Za-z0-9_.+\-]+/#) != nil
  return valid ? asset.type.lowercased() : "application/octet-stream"
}

private func inlineImages(_ draft: Draft) -> [DraftAsset] {
  var seen = Set<String>()
  return draft.assets.dropFirst(draft.attachments?.count ?? 0).filter {
    seen.insert($0.id).inserted
  }
}

package func graphFiles(_ draft: Draft) throws -> [GraphDraftFile] {
  func file(_ asset: DraftAsset, inline: Bool) throws -> GraphDraftFile {
    guard asset.state == .complete, let digest = asset.digest else {
      throw DraftFailure.missingAsset
    }
    return GraphDraftFile(
      id: asset.id, digest: digest, name: clean(asset.name), type: contentType(asset),
      contentId: inline ? asset.id + "@unwired.invalid" : nil)
  }
  return try inlineImages(draft).map { try file($0, inline: true) }
    + (draft.attachments ?? []).map { try file($0, inline: false) }
}

private struct Writer {
  var segments = [FrozenMessage.Segment]()
  var literal = ""
  var size = 0

  mutating func flush() {
    segments.append(.init(literal))
    size += literal.utf8.count
    literal = ""
  }

  mutating func text(_ type: String, _ value: String) {
    literal +=
      "Content-Type: text/\(type); charset=UTF-8\r\nContent-Transfer-Encoding: base64\r\n\r\n"
    literal += Data(value.utf8).base64EncodedString(options: [
      .lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed,
    ])
  }

  mutating func file(_ asset: DraftAsset, inline: Bool) throws {
    guard asset.state == .complete, let digest = asset.digest, let bytes = asset.size else {
      throw DraftFailure.missingAsset
    }
    let type = contentType(asset)
    literal += "Content-Type: \(type); " + parameter("name", asset.name) + crlf
    literal +=
      "Content-Disposition: " + (inline ? "inline" : "attachment") + "; "
      + parameter("filename", asset.name) + crlf
    if inline { literal += "Content-ID: <\(asset.id)@unwired.invalid>" + crlf }
    literal += "Content-Transfer-Encoding: base64\r\n\r\n"
    flush()
    segments.append(.init(id: asset.id, digest: digest))
    let encoded = 4 * ((bytes + 2) / 3)
    size += encoded + 2 * max(0, (encoded + 75) / 76 - 1)
  }
}

@concurrent package func freezeMessage(
  _ draft: Draft, at date: Date, provider: DeliveryProvider,
  calendar: String? = nil, token: String? = nil
) async throws -> FrozenMessage {
  try draft.validate()
  let boundary = token ?? UUID().uuidString.lowercased()
  var messageId: String?
  if provider != .gmail {
    guard let domain = draft.from.split(separator: "@").last,
      domain.wholeMatch(of: #/[a-zA-Z0-9_.-]{1,200}/#) != nil
    else { throw DraftFailure.invalid }
    messageId = boundary + "@" + domain
  }
  let head = try headers(draft, date: date, messageId: messageId)
  let files = draft.attachments ?? []
  let images = inlineImages(draft)
  let prefix = "=_" + boundary
  let mixed = prefix + "_m", related = prefix + "_r", alternative = prefix + "_a"
  func begin(_ type: String, _ boundary: String) -> String {
    "Content-Type: multipart/\(type); boundary=\"\(boundary)\"\r\n\r\n--\(boundary)\r\n"
  }
  var writer = Writer()
  let body = outgoingBody(draft)
  writer.literal += begin("alternative", alternative)
  writer.text("plain", body.plain)
  writer.literal += "\r\n--\(alternative)\r\n"
  writer.text("html", "<!DOCTYPE html><html><body>\(body.markup)</body></html>")
  if let calendar {
    writer.literal += "\r\n--\(alternative)\r\n"
    writer.text("calendar; method=REPLY", calendar)
  }
  writer.literal += "\r\n--\(alternative)--"
  // Graph keeps this exact alternative (including cid: references) when
  // its request limit requires attaching the files to an Outlook draft.
  let alternativePart = writer.literal
  var outer = head
  if !files.isEmpty { outer += begin("mixed", mixed) }
  if !images.isEmpty { outer += begin("related", related) }
  writer.literal = outer + alternativePart
  for image in images {
    writer.literal += "\r\n--\(related)\r\n"
    try writer.file(image, inline: true)
  }
  if !images.isEmpty { writer.literal += "\r\n--\(related)--" }
  for file in files {
    writer.literal += "\r\n--\(mixed)\r\n"
    try writer.file(file, inline: false)
  }
  if !files.isEmpty { writer.literal += "\r\n--\(mixed)--" }
  writer.flush()
  if provider == .microsoft && writer.size > FrozenMessage.graphMessageLimit {
    guard writer.size <= 150 * 1024 * 1024,
      head.utf8.count + alternativePart.utf8.count <= FrozenMessage.graphMessageLimit,
      !images.isEmpty || !files.isEmpty
    else { throw DeliveryFailure.tooLarge }
    writer.segments = [.init(head + alternativePart)]
  } else if writer.size > 35 * 1024 * 1024 {
    throw DeliveryFailure.tooLarge
  }
  let thread = draft.response?.thread
  let id = provider != .imap && thread?.connection == draft.connection ? thread?.id : nil
  guard
    provider == .microsoft || id == nil
      || id?.rawValue.wholeMatch(of: #/[0-9A-Za-z]{1,100}/#) != nil
  else { throw DraftFailure.invalid }
  return FrozenMessage(segments: writer.segments, size: writer.size, threadId: id)
}

/// The boundary that identifies a sent message, or `nil` when another reader could see another one.
package func multipartBoundary(_ value: String) throws -> String? {
  let headers = try MIMEHeaders(["content-type": [value]])
  return headers.type.hasPrefix("multipart/") && headers.exactType ? headers.boundary : nil
}
