#if os(macOS)
  import CryptoKit
  import Foundation
  import MailDomain
  @testable import MailEngine
  import Testing

  // Only the storage and transport boundaries are substituted. Each reader decodes its own v1 format.
  private struct EncryptedInbox: GraphTransport, IMAPTransport {
    let scope: MailboxScope
    let isMicrosoft, isIMAP: Bool
    let imapChoices = [String: String]()
    let file: URL
    let key = SymmetricKey(size: .bits256)

    init(_ index: Int, directory: URL) throws {
      isMicrosoft = index == 2 || index == 3
      isIMAP = index == 4
      scope = .init(
        account: "fixture", connection: .init(stringLiteral: "box\(index)"), epoch: "1",
        generation: "session")
      file = directory.appending(path: scope.connection.id.rawValue)
      let now = Date(timeIntervalSince1970: 1_758_000_000)
      let messages = (1...50).map { number in
        InboxMessage(
          id: "m\(number)", thread: .init(stringLiteral: "t\(number)"), sender: "Sender \(number)",
          address: "sender@example.org", subject: "Update \(number)", preview: "Synthetic message",
          receivedAt: now.addingTimeInterval(-Double(number * 5 + index)).ISO8601Format(),
          labels: ["INBOX", "UNREAD"], recipients: nil, attachment: nil, list: nil)
      }
      let source: Data
      if isIMAP {
        let rows = messages.enumerated().map { offset, item in
          IMAPState.Message(
            id: "1.\(offset + 1).INBOX", folder: "INBOX", uidValidity: 1, uid: UInt32(offset + 1),
            sender: item.sender, address: item.address, subject: item.subject,
            preview: item.preview,
            receivedAt: item.receivedAt, unread: true)
        }
        let cache = IMAPState.Cache(
          uidValidity: 1, uidNext: 51, messages: rows, whole: true, synchronizedAt: nil)
        let state = IMAPState(
          folders: [.init(name: "INBOX", roles: [], selectable: true, delimiter: nil)],
          mailboxes: [.init(name: "INBOX", cache: cache)],
          history: [
            .init(
              folder: "INBOX", uidValidity: 1, top: 51, above: 1, below: 1, total: 50,
              complete: true)
          ])
        source = try JSONEncoder().encode(state)
      } else {
        let history = GmailHistory(total: 50, current: .init(complete: true))
        let state =
          isMicrosoft
          ? InboxState(
            messages: messages, checkpoint: .init(kind: "graph-listing"),
            graphHistory: GraphHistory(folders: [.init(folder: "INBOX", history: history)]))
          : InboxState(messages: messages, checkpoint: .init(historyId: "1"), history: history)
        source = try JSONEncoder().encode(state)
      }
      try #require(AES.GCM.seal(source, using: key).combined).write(to: file)
    }

    func read() throws(MailboxFailure) -> MailboxDocument {
      do {
        let bytes = try AES.GCM.open(.init(combined: Data(contentsOf: file)), using: key)
        return .init(
          revision: .init(scope: scope, number: 1),
          document: String(decoding: bytes, as: UTF8.self),
          cacheOnly: true)
      } catch { throw .unavailable }
    }
    func commit(document: String, expectedRevision: MailboxRevision) throws(MailboxFailure)
      -> MailboxRevision
    {
      throw .unavailable
    }
    func graph(_ request: GraphRequest) throws(MailboxFailure) -> GmailReply { throw .unavailable }
    func save(name: String, bytes: Data, message: String, protecting files: Set<String>)
      throws(MailboxFailure)
      -> String
    { throw .unavailable }
    func discard(_ file: String) throws(MailboxFailure) { throw .unavailable }
    func imap(_ request: IMAPRequest, session: IMAPSession.ID?) throws -> Data {
      throw MailboxFailure.unavailable
    }
    func closeIMAP(_ session: IMAPSession.ID) {}
  }

  @Test func unifiedInbox250Threads() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let workers = try (0..<5).map {
      MailboxWorker(mailbox: try EncryptedInbox($0, directory: directory), profile: "personal")
    }
    let window = try SearchCoordinator(
      account: workers[0].scope.account, profile: "personal", workers: workers)
    let warm = try await window.project(.inboxes)
    #expect(warm.threads.count == 250 && warm.unread == 250)
    #expect(warm.coverage.allSatisfy { $0.complete })
    #expect(
      warm.rows.prefix(5).map(\.id.thread.scope.connection.id) == [
        "box0", "box1", "box2", "box3", "box4",
      ])
    #if !DEBUG
      let probe = Task { @MainActor in
        var last = ContinuousClock.now
        var longest = Duration.zero
        while !Task.isCancelled {
          // The sampling interval. Anything longer between two samples blocked the main actor.
          try? await Task.sleep(for: .milliseconds(1))
          let now = ContinuousClock.now
          longest = max(longest, now - last)
          last = now
        }
        return longest
      }
      defer { probe.cancel() }
      var samples = [Duration]()
      for _ in 0..<50 {
        let start = ContinuousClock.now
        let result = try await window.project(.inboxes)
        let labels = result.threads.mapValues { $0.first?.message.subject }
        samples.append(ContinuousClock.now - start)
        #expect(labels.count == 250)
      }
      probe.cancel()
      print(
        "Unified Inbox 250 Threads, n=50, p95 \(samples.sorted()[47]), longest main actor interval \(await probe.value)"
      )
    #endif
    await window.close()
  }
#endif
