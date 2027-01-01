import Foundation
import MailDomain

/// The tree lives only while selecting or extracting parts. No descriptor holds a body slice.
package struct MIMEMessage {
  let root: MIMEPart
  package var headers: ActionHeaders { root.fields.actions }
  package var sender: String? { root.fields.actions.sender }
  let html: MIMEPart?
  let images: [String: MIMEPart]

  package init(_ input: MIMEInput) throws {
    try self.init(bytes: input.bytes)
  }

  package init(bytes: Data) throws {
    guard bytes.count <= 40 * 1024 * 1024 else { throw MIMEFailure.limit }
    var parser = MIMEParser(bytes: bytes)
    try self.init(root: parser.parse(bytes.indices))
  }

  init(root: MIMEPart) {
    self.root = root
    let path = root.readable("text/html") ?? []
    html = path.last
    var found: [String: MIMEPart] = [:]
    // Walk outward from the selected branch. Do not visit a discarded alternative.
    for (parent, selected) in zip(path, path.dropFirst()).reversed() {
      if parent.fields.type == "multipart/alternative" { continue }
      for child in parent.content where child.locator != selected.locator {
        child.collectImages(in: parent.fields.type, into: &found)
      }
    }
    images = found
  }

  /// The text that a reader can show, without what is over the size limit.
  package func alternatives() throws -> (html: String?, text: String?, exceeded: Bool) {
    var exceeded = false
    func alternative(_ part: MIMEPart?) throws -> String? {
      do { return try part?.text() } catch MIMEFailure.limit {
        exceeded = true
        return nil
      }
    }
    let html = try alternative(html)
    return (html, try alternative(root.readable("text/plain")?.last), exceeded)
  }

  package nonisolated(nonsending) func presentation(
    of parts: (html: String?, text: String?, exceeded: Bool)? = nil,
    resolved: (String, (image: ReaderImage, mimeType: String, data: Data)?) -> Void = { _, _ in }
  ) async throws -> ReaderBody {
    let (html, text, exceeded) = try parts ?? alternatives()
    var budget = ImageBudget()
    let body = try await readerBody(html: html, text: text) { id in
      guard !Task.isCancelled, let part = images[id],
        let data = try? part.decoded(limit: 5 * 1024 * 1024),
        let image = budget.admit(data, declared: part.fields.type)
      else {
        resolved(id, nil)
        return nil
      }
      resolved(id, (image, part.fields.type, data))
      return image
    }
    try Task.checkCancellation()
    if exceeded, body.rich == nil, body.plainText.isEmpty { throw MIMEFailure.limit }
    return body
  }

  var attachmentParts: [MIMEPart] {
    let inline = Set(images.values.map(\.locator))
    var result: [MIMEPart] = []
    root.leaves { part in
      if !inline.contains(part.locator), part.fields.filename != nil || part.fields.attached {
        result.append(part)
      }
    }
    return result
  }

  package func attachments() throws -> [ReceivedAttachment] {
    try attachmentParts.map { try $0.descriptor() }
  }

  package func download(_ descriptor: ReceivedAttachment) throws -> Data {
    guard descriptor.downloadable, try attachments().contains(descriptor) else {
      throw MIMEFailure.malformed
    }
    var data: Data?
    try root.leaves { part in
      if part.locator == descriptor.locator { data = try part.decoded(limit: descriptor.size) }
    }
    guard let data, data.count == descriptor.size else { throw MIMEFailure.malformed }
    return data
  }

  var calendarPart: MIMEPart? {
    var calendar: MIMEPart?
    var file: MIMEPart?
    root.leaves { part in
      if part.fields.type == "text/calendar", calendar == nil { calendar = part }
      if part.fields.type == "application/ics", file == nil { file = part }
    }
    return calendar ?? file
  }

  package func calendar() throws -> String? {
    try calendarPart?.text()
  }
}
