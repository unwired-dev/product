import CoreGraphics
import CryptoKit
import Foundation
import MailDomain

/// The synthetic Inbox has no registration, real submission or access to personal files.
@MainActor public final class ScenarioDrafts: DraftOperations {
  public init() {}
  public let accountID = "pilot-archive-v1"
  private var document: String?
  private var revision = 0
  private var journals = [Draft.ID: DraftJournal]()

  /// The mailboxes that can send. None can until a fixture has an Outbox.
  public var senders = [any MailboxStore]()
  private var files = [String: (digest: String, data: Data)]()

  /// A one-page synthetic PDF. Keep the fixture size without committing a binary or accessing Files.
  public func leaseDraft(tablet: Bool) throws -> Draft {
    let output = NSMutableData()
    let info = [kCGPDFContextKeywords: String(repeating: " ", count: 290_000)] as CFDictionary
    guard let consumer = CGDataConsumer(data: output),
      let context = CGContext(consumer: consumer, mediaBox: nil, info)
    else { throw DraftFailure.unavailable }
    context.beginPDFPage(nil)
    context.endPDFPage()
    context.closePDF()
    let bytes = output as Data
    var file = DraftAsset(name: "Smlouva_Vinohrady_v3_podpis.pdf", type: "application/pdf")
    file.size = bytes.count
    file.digest = keep(bytes, as: file.id)
    file.state = .complete
    var draft = Draft(
      connection: .init(stringLiteral: MobileMailbox.gmail.rawValue),
      from: MobileMailbox.gmail.address, updatedAt: Date.now.timeIntervalSince1970 * 1000)
    draft.to = [.init("tomas.dvorak@seznam.cz", name: nil)]
    draft.subject = "Signing the lease on Thursday"
    let extra = tablet ? " and will bring my ID and the payment confirmation" : ""
    draft.body = Draft.paragraphs(
      """
      Hi Tomáš,

      Thank you for the revised lease. Thursday at 6 pm works for me. I have attached the signed copy\(extra).

      Best,
      Mara
      """)
    draft.attachments = [file]
    return draft
  }

  public func profile(_ connection: MailboxScope.Connection.ID) throws -> String { "personal" }
  public func isConnected(_ connection: MailboxScope.Connection.ID) throws -> Bool { true }
  public func read() async throws -> (revision: Int, document: String?) { (revision, document) }
  public func commit(
    _ document: String, expected: Int, keep: [String], consuming: String?,
    closingEmpty: EmptyDraftClose?
  ) async throws -> Int {
    guard revision == expected else { throw DraftFailure.stale }
    if let close = closingEmpty, let current = journals[close.id],
      !close.tokens.contains(current.token)
    {
      return expected
    }
    if let consuming { journals = journals.filter { $0.value.token != consuming } }
    self.document = document
    revision += 1
    return revision
  }

  public func recoveries() async throws -> [DraftJournal] { Array(journals.values) }
  public func journal(id: Draft.ID, document: String, assets: [String]) async throws -> String {
    let token = UUID().uuidString
    journals[id] = (id, document, token)
    return token
  }
  public func forget(id: Draft.ID, token: String) async throws {
    if journals[id]?.token == token { journals[id] = nil }
  }

  public func pull(known: [Draft.ID]) async throws -> (
    records: [DraftRecordValue], unreadable: [Draft.ID]
  ) {
    throw DraftFailure.unavailable
  }
  public func push(id: Draft.ID, version: Int, draft: String?, expected: Double?) async throws
    -> Double?
  {
    throw DraftFailure.unavailable
  }
  public func pickedBytes(_ url: URL) async throws -> Data { throw DraftFailure.unavailable }
  public func store(id: String, bytes: Data) async throws -> String { keep(bytes, as: id) }
  private func keep(_ data: Data, as id: String) -> String {
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    files[id] = (digest, data)
    return digest
  }
  public func bytes(id: String, digest: String) async throws -> Data {
    guard let file = files[id], file.digest == digest else { throw DraftFailure.missingAsset }
    return file.data
  }
  public func download(id: String, digest: String, size: Int) async throws -> Data {
    throw DraftFailure.missingAsset
  }
  public func upload(id: String, digest: String, size: Int) async throws {
    throw DraftFailure.missingAsset
  }
}
