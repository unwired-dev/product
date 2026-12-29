import Foundation
import MailContent
import MailDomain

extension GraphReader {
  struct Body: Decodable {
    struct Content: Decodable { let contentType, content: String }
    let id: String
    let body: Content
    struct Header: Decodable { let name, value: String }
    let hasAttachments, isDraft: Bool?
    let type, internetMessageId: String?
    let internetMessageHeaders: [Header]?
    enum CodingKeys: String, CodingKey {
      case id, body, hasAttachments, isDraft, internetMessageId, internetMessageHeaders
      case type = "@odata.type"
    }
  }

  private struct File: Decodable {
    let id: String
    let type, name, contentType, contentId: String?
    let isInline: Bool?
    let size: Int
    enum CodingKeys: String, CodingKey {
      case id, type = "@odata.type", name, contentType, contentId, isInline, size
    }

    func descriptor(_ index: Int) -> ReceivedAttachment {
      let mime = contentType?.lowercased().prefixMatch(of: #/[\w.+-]+\/[\w.+-]+/#)
      return ReceivedAttachment(
        locator: "0.\(index + 1)", providerID: id, name: safeFilename(name ?? ""),
        mimeType: mime.map { String($0.output) } ?? "application/octet-stream", size: size)
    }
  }

  private func files(_ id: String) async throws -> [File] {
    let path = "messages/\(id)/attachments"
    var url =
      Self.root + path
      + "?$select=id,name,contentType,size,isInline,microsoft.graph.fileAttachment/contentId"
    var files = [File](), seen = Set<String>()
    for _ in 0..<200 {
      let page: Page<File> = try decode(await request(.read(url)))
      try Self.check(page.next, path: path)
      guard seen.count + page.value.count <= 500 else { throw MailboxFailure.unavailable }
      for file in page.value {
        guard Self.valid(file.id), seen.insert(file.id).inserted, file.size >= 0,
          (file.name?.utf8.count ?? 0) <= 8192, (file.contentId?.utf8.count ?? 0) <= 8192,
          (file.contentType?.utf8.count ?? 0) <= 8192
        else { throw MailboxFailure.unavailable }
        if file.type == nil || file.type == "#microsoft.graph.fileAttachment" { files.append(file) }
      }
      guard let next = page.next else { return files }
      url = next
    }
    throw MailboxFailure.unavailable
  }

  private func bytes(_ id: String, file: File, limit: Int) async throws -> Data {
    struct Payload: Decodable { let id, contentId: String?; let contentBytes: String }
    let url = Self.root + "messages/\(id)/attachments/\(file.id)"
    let payload: Payload = try decode(await request(.read(url)))
    guard payload.id == nil || payload.id == file.id,
      payload.contentId == nil || payload.contentId == file.contentId,
      payload.contentBytes.utf8.count <= 4 * ((limit + 2) / 3),
      let bytes = Data(base64Encoded: payload.contentBytes), bytes.count <= limit
    else { throw MailboxFailure.unavailable }
    return bytes
  }

  func download(_ descriptor: ReceivedAttachment, message: String) async throws -> Data {
    // Both graphPayload's mixed-part path and the provider ID must still
    // identify this file, even if a lookalike took its place.
    let files = try await files(message).filter { $0.isInline != true }
    guard let index = files.indices.first(where: { files[$0].descriptor($0) == descriptor }),
      descriptor.downloadable
    else { throw MailboxFailure.invalidated }
    let file = files[index]
    return try await bytes(message, file: file, limit: 25 * 1024 * 1024)
  }

  typealias Received = (Body, ActionHeaders)

  /// Microsoft asked to wait.
  struct Throttled: Error {}

  func message(
    _ id: String, throttled: any Error = MailboxFailure.unavailable
  ) async throws -> Received {
    let url =
      Self.root
      + "messages/\(id)?$select=id,body,hasAttachments,isDraft,internetMessageId,internetMessageHeaders"
    let reply = try await request(.read(url))
    if reply.status == 429 { throw throttled }
    let message: Body = try decode(reply)
    guard message.id == id, ["html", "text"].contains(message.body.contentType) else {
      throw MailboxFailure.unavailable
    }
    var headers = ActionHeaders(
      Dictionary(grouping: message.internetMessageHeaders ?? []) {
        $0.name.lowercased()
      }.mapValues { $0.map(\.value) })
    if let id = message.internetMessageId, id.utf8.count <= 998 { headers.messageId = id }
    return (message, headers)
  }

  /// The text of a message nobody opened. An open then reads the attachment list, the invitation
  /// and the Inline Images.
  func text(_ id: String) async throws -> (CachedBody, Received) {
    let read = try await message(id, throttled: Throttled())
    let (message, headers) = read
    let html = message.body.contentType == "html"
    let partial =
      message.hasAttachments == true
      || message.type?.hasPrefix("#microsoft.graph.eventMessage") == true
    let body = CachedBody(
      version: 2, id: id, text: html ? nil : message.body.content,
      html: html ? message.body.content : nil, excluded: nil, images: nil,
      attachments: partial ? nil : [], calendar: nil, headers: headers, draft: message.isDraft)
    return (body, read)
  }

  func body(
    _ read: Received, admission: BodyAdmission?, preserveCompleteBody: Bool
  ) async throws -> ReaderContent {
    let (message, headers) = read, id = message.id
    let html = message.body.contentType == "html" ? message.body.content : nil
    let text = html == nil ? message.body.content : nil
    var references = [String]()
    let fallback = try await readerBody(html: html, text: text) { cid in
      references.append(cid); return nil
    }
    var metadata = [File]()
    var failure: MailboxFailure?
    if message.hasAttachments == true || !references.isEmpty {
      do { metadata = try await files(id) } catch MailboxFailure.unavailable {
        failure = .unavailable
      } catch MailboxFailure.authorizationRequired { failure = .authorizationRequired }
    }
    var calendar: String?
    var calendarFailed = false
    if failure == nil {
      do {
        let limit = 4 * 1024 * 1024
        if ["#microsoft.graph.eventMessageRequest", "#microsoft.graph.eventMessage"].contains(
          message.type)
        {
          if metadata.reduce(0, { $0 + min($1.size, limit + 1) }) <= limit {
            let reply = try await request(.read(Self.root + "messages/\(id)/$value"))
            guard reply.status == 200 else { throw MailboxFailure.unavailable }
            if reply.body.utf8.count <= limit {
              calendar = try? MIMEMessage(bytes: Data(reply.body.utf8)).calendar()
            }
          }
        } else if let file = metadata.first(where: {
          $0.contentType?.lowercased() == "text/calendar"
        })
          ?? metadata.first(where: { $0.contentType?.lowercased() == "application/ics" }),
          file.size <= 256 * 1024
        {
          calendar = String(
            decoding: try await bytes(id, file: file, limit: 256 * 1024), as: UTF8.self)
        }
      } catch MailboxFailure.unavailable { calendarFailed = true } catch MailboxFailure
        .authorizationRequired
      { calendarFailed = true }
    }
    let listed = failure == nil
    var images = [String: ReaderImage]()
    var resolved = CachedBody.Images()
    var budget = ImageBudget(), remaining = 20 * 1024 * 1024
    for cid in references where listed {
      let matches = metadata.filter { $0.contentId == cid }
      guard matches.count == 1, let file = matches.first, file.isInline == true,
        file.size <= min(remaining, 5 * 1024 * 1024),
        let mime = file.contentType?.lowercased(), mime.hasPrefix("image/")
      else {
        resolved.refused.append(cid)
        continue
      }
      do {
        let data = try await bytes(id, file: file, limit: min(remaining, 5 * 1024 * 1024))
        remaining -= data.count
        guard let image = budget.admit(data, declared: mime) else {
          resolved.refused.append(cid); continue
        }
        images[cid] = image
        resolved.admitted.append(
          .init(
            contentId: cid, mimeType: mime, data: data.base64EncodedString(),
            width: image.width, height: image.height))
      } catch MailboxFailure.unavailable { failure = failure ?? .unavailable } catch MailboxFailure
        .authorizationRequired
      { failure = .authorizationRequired }
    }
    // A header refresh must not replace a complete offline copy with a partial read.
    if preserveCompleteBody, let failure { throw failure }
    var rendered =
      images.isEmpty
      ? fallback : try await readerBody(html: html, text: text) { images[$0] }
    rendered.isDraft = message.isDraft
    let attachments = metadata.filter { $0.isInline != true }.enumerated().map { $1.descriptor($0) }
    guard !rendered.plainText.isEmpty || rendered.rich != nil || !attachments.isEmpty else {
      throw failure ?? MailboxFailure.unavailable
    }
    if let admission, let store = transport as? any WritableBodyStore {
      // Another window can finish at the same mailbox revision. Only publish complete reads, and
      // the text that was sent over that of its draft. A late read of the draft replaces neither.
      let whole = failure == nil && !calendarFailed
      let saved = try await CachedBody.read(store, id: id, readOnly: true)
      let sent = message.isDraft == false
      if whole
        ? sent || saved?.draft != false
        : sent && saved.map({ $0.draft != false && !$0.holds(message.body) }) == true
      {
        let cached = CachedBody(
          version: 2, id: id, text: text, html: html, excluded: nil,
          images: resolved, attachments: whole ? attachments : nil, calendar: calendar,
          headers: headers, draft: message.isDraft)
        try await admission.save(cached, in: store)
      }
    }
    return (rendered, attachments, failure, calendar, headers)
  }
}

extension CachedBody {
  func holds(_ content: GraphReader.Body.Content) -> Bool { (html ?? text) == content.content }
}
