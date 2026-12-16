import Foundation
import MailContent
import MailDomain

extension GraphReader {
  struct Body: Decodable {
    struct Content: Decodable { let contentType, content: String }
    let id: String
    let body: Content
    let hasAttachments: Bool?
  }

  private struct File: Decodable {
    let id: String
    let type, name, contentType, contentId: String?
    let isInline: Bool?
    let size: Int
    enum CodingKeys: String, CodingKey {
      case id, type = "@odata.type", name, contentType, contentId, isInline, size
    }

    var descriptor: ReceivedAttachment {
      let mime = contentType?.lowercased().prefixMatch(of: #/[\w.+-]+\/[\w.+-]+/#)
      return ReceivedAttachment(locator: id, name: safeFilename(name ?? ""),
        mimeType: mime.map { String($0.output) } ?? "application/octet-stream", size: size)
    }
  }

  private func files(_ id: String) async throws -> [File] {
    let path = "messages/\(id)/attachments"
    var url = Self.root + path + "?$select=id,name,contentType,size,isInline,microsoft.graph.fileAttachment/contentId"
    var files = [File](), seen = Set<String>()
    for _ in 0..<200 {
      let page: Page<File> = try decode(await request(.read(url)))
      try Self.check(page.next, path: path)
      guard seen.count + page.value.count <= 500 else { throw MailboxFailure.unavailable }
      for file in page.value {
        guard Self.valid(file.id), seen.insert(file.id).inserted, file.size >= 0,
          (file.name?.utf8.count ?? 0) <= 8192, (file.contentId?.utf8.count ?? 0) <= 8192,
          (file.contentType?.utf8.count ?? 0) <= 8192 else { throw MailboxFailure.unavailable }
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
    let files = try await files(message)
    guard let file = files.first(where: { $0.descriptor == descriptor && $0.isInline != true }),
      descriptor.downloadable else { throw MailboxFailure.invalidated }
    return try await bytes(message, file: file, limit: 25 * 1024 * 1024)
  }

  func body(_ id: String, revision: MailboxRevision) async throws -> (ReaderBody, [ReceivedAttachment], MailboxFailure?) {
    let url = Self.root + "messages/\(id)?$select=id,body,hasAttachments"
    let message: Body = try decode(await request(.read(url)))
    guard message.id == id, ["html", "text"].contains(message.body.contentType) else {
      throw MailboxFailure.unavailable
    }
    let html = message.body.contentType == "html" ? message.body.content : nil
    let text = html == nil ? message.body.content : nil
    var references = [String]()
    let fallback = readerBody(html: html, text: text) { cid in references.append(cid); return nil }
    var metadata = [File]()
    var failure: MailboxFailure?
    if message.hasAttachments == true || !references.isEmpty {
      do { metadata = try await files(id) }
      catch MailboxFailure.unavailable { failure = .unavailable }
      catch MailboxFailure.authorizationRequired { failure = .authorizationRequired }
    }
    var images = [String: ReaderImage]()
    var budget = ImageBudget(), remaining = 20 * 1024 * 1024
    for cid in references {
      let matches = metadata.filter { $0.contentId == cid }
      guard matches.count == 1, let file = matches.first, file.isInline == true,
        file.size <= min(remaining, 5 * 1024 * 1024),
        file.descriptor.mimeType.hasPrefix("image/") else { continue }
      do {
        let data = try await bytes(id, file: file, limit: min(remaining, 5 * 1024 * 1024))
        remaining -= data.count
        images[cid] = budget.admit(data, declared: file.descriptor.mimeType)
      } catch MailboxFailure.unavailable { }
      catch MailboxFailure.authorizationRequired { failure = .authorizationRequired }
    }
    let rendered = images.isEmpty ? fallback : readerBody(html: html, text: text) { images[$0] }
    let attachments = metadata.filter { $0.isInline != true }.map(\.descriptor)
    if let store = transport as? any GraphBodyStore, !rendered.plainText.isEmpty || rendered.rich != nil {
      struct Cached: Encodable { let version = 2; let id: String; let html, text: String? }
      let data = try JSONEncoder().encode(Cached(id: id, html: html, text: text))
      do { try await store.cache(String(decoding: data, as: UTF8.self), id: id, revision: revision) }
      catch MailboxFailure.conflict { } // The worker revalidates the row before presenting these bytes.
    }
    return (rendered, attachments, failure)
  }
}
