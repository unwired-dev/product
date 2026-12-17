import AppleAdapters
import Foundation
import MailEngine
import MailPresentation
import Testing

@testable import PrivateInbox

#if os(macOS)
  @Test @MainActor func shippedCatalogAndRegionalFallback() throws {
    let source = URL(filePath: #filePath).deletingLastPathComponent()
      .appending(path: "../../../../packages/localization").standardizedFileURL
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let fixture = FileManager.default.temporaryDirectory.appending(path: suite)
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: fixture)
    }
    let shipped = source.appending(path: "catalogs.bundle")
    let english = InterfaceCatalog(directory: shipped, defaults: defaults, preferred: { ["fr-CA"] })
    #expect(english.language == "en")
    #expect(
      english.text("search.subtitleRegular", count: 0, values: ["scope": "A"]) == "No results · A")
    #expect(
      english.text("inbox.row", values: ["sender": "{{subject}}", "subject": "Hello"])
        == "{{subject}}. Hello")
    try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
    for name in ["languages", "de", "en"] {
      let parent = name == "en" ? shipped : source.appending(path: "src/testing")
      try FileManager.default.copyItem(
        at: parent.appending(path: name + ".json"),
        to: fixture.appending(path: name + ".json"))
    }
    let german = InterfaceCatalog(directory: fixture, defaults: defaults, preferred: { ["de-AT"] })
    #expect(german.text("inbox.updatedMinutes", count: 1) == "Vor 1 Minute aktualisiert")
    #expect(german.text("inbox.updatedMinutes", count: 2) == "Vor 2 Minuten aktualisiert")
    #expect(german.text("gmailSync.limited", count: 12, ordinal: true).contains("12th"))
    #expect(german.text("gmailSync.limited", count: 22, ordinal: true).contains("22nd"))
    #expect(german.text("missing") == "missing")
    german.override = "en"
    let reopened = InterfaceCatalog(directory: fixture, defaults: defaults, preferred: { ["de"] })
    #expect(reopened.text("inbox.title") == "Inbox")
    reopened.override = nil
    #expect(german.text("inbox.title") == "Posteingang")
  }
#endif

@MainActor private final class Collector: ReportingCollector {
  var active = false
  var deliver: (() -> Void)?
  func start(
    generation: Int, receive: @escaping @MainActor @Sendable (Int, ReportingReport) -> Void
  ) {
    active = true
    deliver = {
      receive(
        generation,
        ReportingReport(
          id: UUID().uuidString,
          createdAt: (Date().timeIntervalSince1970 * 1000).rounded(.down), code: "native-crash",
          name: "NativeCrash", frames: [], causes: [], breadcrumbs: []))
    }
  }
  func stop() { active = false }
}

private final class Receiver: URLProtocol, @unchecked Sendable {
  static let captured = AsyncStream<Void>.makeStream()
  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    guard let url = request.url else { return }
    if url.lastPathComponent == "capture" {
      Self.captured.continuation.yield()
      return  // Hold until the consent change cancels this request.
    }
    let status = url.lastPathComponent == "enable" ? "enabled" : "complete"
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("{\"status\":\"\(status)\"}".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

@Test(.timeLimit(.minutes(1))) @MainActor func withdrawalCancelsAndPurgesBeforeReopening()
  async throws
{
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let collector = Collector()
  var data: Data?
  func open() -> ReportingPolicy {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [Receiver.self]
    let store = ErrorReportingStore(
      persistence: ReportingPersistence(read: { data }, write: { data = $0 }),
      directory: directory, base: URL(string: "https://synthetic.convex.cloud"),
      available: true, nativeQualified: true,
      metadata: ReportingMetadata(
        appNamespace: "dev.unwired.mail", platform: "macos",
        appVersion: "1", build: "1", osVersion: "27", channel: "qualification"),
      collector: collector, session: URLSession(configuration: config))
    return ReportingPolicy(AppleReporting(ReportingVault(store)))
  }
  let policy = open()
  let initial = try policy.state()
  #expect(!initial.enabled && !collector.active)
  try policy.setEnabled(true, observed: initial)
  let enabled = try policy.state()
  #expect(collector.active)
  collector.deliver?()
  let sending = Task { try await policy.flush() }
  var events = Receiver.captured.stream.makeAsyncIterator()
  _ = await events.next()
  let cache = directory.appending(path: "collector")
  try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
  try Data("raw".utf8).write(to: cache.appending(path: "event"))
  try policy.setEnabled(false, observed: enabled)
  #expect(!collector.active && !FileManager.default.fileExists(atPath: cache.path))
  collector.deliver?()
  await #expect(throws: (any Error).self) { try await sending.value }
  #expect(throws: (any Error).self) { try policy.setEnabled(true, observed: initial) }
  let restarted = open()
  #expect(try !restarted.state().enabled)
  #expect(!String(decoding: try #require(data), as: UTF8.self).contains("NativeCrash"))
  try await restarted.deleteReports()
  let deleted = try restarted.state()
  #expect(deleted.deletion == .complete && !deleted.enabled)
  try restarted.setEnabled(true, observed: deleted)
  #expect(try restarted.state().deletion == .idle)
}
