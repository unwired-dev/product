import Foundation
import MailContent
import MailDomain

private struct CachedBody: Decodable {
  let version: Int
  let id: String
  let text, html: String?
  let excluded: Bool?
}

extension MailboxWorker {
  public func reader(_ row: Row, in inbox: Inbox) async throws -> ReaderBody {
    try validate(row, in: inbox)
    guard let store = mailbox as? any CachedBodyStore,
      let source = try await reads.body(store, id: row.message.id),
      let body = try? JSONDecoder().decode(CachedBody.self, from: Data(source.utf8)),
      body.version == 2, body.id == row.message.id, body.excluded != true
    else { throw MailboxFailure.unavailable }
    try Task.checkCancellation()
    try validate(row, in: inbox)
    return readerBody(html: body.html, text: body.text)
  }
}
