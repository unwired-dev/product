import Foundation
import Network
import os
import Security
import Testing

@testable import PrivateInbox

extension PrivateInboxTests {
  // Only globally routable unicast destinations may receive a remote image request; NAT64 carries
  // the IPv4 destination it embeds.
  @Test func remoteContentRefusesNonPublicAddresses() {
    func admission(_ text: String) -> RemoteAddress.Admission {
      RemoteAddress.admission((IPv4Address(text).map { $0 as IPAddress } ?? IPv6Address(text))!)
    }
    for refused in [
      "0.1.2.3", "10.0.0.1", "100.64.0.1", "127.0.0.1", "169.254.169.254", "172.16.0.1",
      "192.0.0.8", "192.0.2.1", "192.168.1.1", "198.18.0.1", "198.51.100.1", "203.0.113.1",
      "224.0.0.1", "255.255.255.255", "::", "::1", "::ffff:8.8.8.8", "fc00::1", "fe80::1",
      "ff02::1", "2001:db8::1", "2001::1", "2002:0808:0808::1", "64:ff9b::7f00:1",
      "3fff::1", "3fff:fff:ffff::1",
    ] {
      #expect(admission(refused) == .refused, "\(refused)")
    }
    #expect(admission("2606:4700::1111") == .ambiguous)
    for permitted in [
      "8.8.8.8", "93.184.216.34", "2600:1f00:808:808:808:808:808:808", "64:ff9b::808:808",
    ] {
      #expect(admission(permitted) == .admitted, "\(permitted)")
    }
  }

  // Destinations are HTTPS without credentials; a literal or resolved non-public address, even
  // one answer among several, refuses the name; an answer that may embed private IPv4 is skipped
  // for a public one; the request carries no cookie or credential.
  @Test func remoteContentValidatesEveryDestination() async throws {
    let fetcher = RemoteContentFetcher(
      resolve: { host in
        switch host {
        case "images.example":
          [IPv4Address("93.184.216.34")!, IPv6Address("2600:1f00:808:808:808:808:808:808")!]
        case "rebind.example": [IPv4Address("93.184.216.34")!, IPv4Address("10.0.0.2")!]
        case "dual.example": [IPv6Address("2606:4700::1111")!, IPv4Address("93.184.216.34")!]
        case "ambiguous.example": [IPv6Address("2606:4700::1111")!]
        default: throw RemoteContentError.unavailable
        }
      },
      exchange: { _ in throw RemoteContentError.unavailable })
    for refused in [
      "http://images.example/a.png", "https://user:secret@images.example/a.png",
      "https://127.0.0.1/a.png", "https://[::1]/a.png", "https://rebind.example/a.png",
      "https://ambiguous.example/a.png", "https://bücher.example/a.png",
      "ftp://images.example/a.png",
    ] {
      await #expect(throws: RemoteContentError.refused, "\(refused)") {
        _ = try await fetcher.destination(try #require(URL(string: refused)))
      }
    }
    // A dual-stack host connects over its public IPv4 answer, never the ambiguous IPv6 one.
    let dual = try await fetcher.destination(
      try #require(URL(string: "https://dual.example/a.png")))
    #expect(dual.address as? IPv4Address == IPv4Address("93.184.216.34"))
    let publicAddress = IPv4Address("93.184.216.34")!
    let target = try #require(URL(string: "https://mixed.example/a.png"))
    // A later refused answer must still block a previously admitted one, in either answer order.
    for refused in ["10.0.0.2", "fc00::1", "2001:db8::1", "64:ff9b::a00:1"] {
      let address = (IPv4Address(refused).map { $0 as IPAddress } ?? IPv6Address(refused))!
      for answers in [[publicAddress, address], [address, publicAddress]] {
        let mixed = RemoteContentFetcher(resolve: { _ in answers })
        await #expect(throws: RemoteContentError.refused, "mixed \(refused)") {
          _ = try await mixed.destination(target)
        }
      }
    }
    for answers: [IPAddress] in [
      [publicAddress, IPv6Address("2606:4700::1111")!],
      [IPv6Address("2606:4700::1111")!, publicAddress],
    ] {
      let mixed = RemoteContentFetcher(resolve: { _ in answers })
      #expect(try await mixed.destination(target).address as? IPv4Address == publicAddress)
    }
    let empty = RemoteContentFetcher(resolve: { _ in [] })
    await #expect(throws: RemoteContentError.refused) { _ = try await empty.destination(target) }
    let destination = try await fetcher.destination(
      try #require(URL(string: "https://Images.Example:8443/p/a%20b.png?x=1#fragment")))
    #expect(destination.address as? IPv4Address == IPv4Address("93.184.216.34"))
    #expect(destination.host == "images.example")
    #expect(destination.port == 8443)
    let request = try #require(String(data: destination.request, encoding: .utf8))
    #expect(request.hasPrefix("GET /p/a%20b.png?x=1 HTTP/1.1\r\nHost: images.example:8443\r\n"))
    for header in ["cookie", "authorization", "referer", "origin", "user-agent"] {
      #expect(!request.lowercased().contains(header + ":"))
    }
  }

  // DNS64 may use an undiscoverable prefix for private IPv4. An address that reads as private IPv4
  // under any RFC 6052 layout, even with a nonzero suffix, is never connected to.
  @Test func remoteContentChecksIPv4BehindNetworkSpecificNAT64() async throws {
    let bypass = IPv6Address("2600:1f00:bbbb::a00:1")!
    for length in [32, 40, 48, 56, 64, 96] {
      var bytes = [UInt8](repeating: 8, count: 16)
      bytes[0] = 0x26
      bytes[8] = 0
      let indices = (length / 8..<16).filter { $0 != 8 }.prefix(4)
      let publicTarget = IPv6Address(Data(bytes))!
      // Only this layout's first IPv4 byte is private; the other layouts still start with 8.
      bytes[indices.first!] = 10
      let privateTarget = IPv6Address(Data(bytes))!
      let fetcher = RemoteContentFetcher(resolve: { _ in [privateTarget] })
      #expect(RemoteAddress.isPublic(publicTarget), "public /\(length)")
      #expect(RemoteAddress.admission(privateTarget) == .ambiguous, "private /\(length)")
      await #expect(throws: RemoteContentError.refused, "resolved /\(length)") {
        _ = try await fetcher.destination(
          try #require(URL(string: "https://internal.example/a.png")))
      }
      await #expect(throws: RemoteContentError.refused, "literal /\(length)") {
        _ = try await fetcher.destination(
          try #require(URL(string: "https://[\(privateTarget)]/a.png")))
      }
    }
    let fetcher = RemoteContentFetcher(
      resolve: { host in
        host == "images.example" ? [IPv4Address("93.184.216.34")!] : [bypass]
      },
      exchange: { _ in
        Data("HTTP/1.1 302 Found\r\nLocation: https://internal.example/a.png\r\n\r\n".utf8)
      })
    // An Internet translator advertised by ipv4only.arpa need not disclose this private /96.
    await #expect(throws: RemoteContentError.refused) {
      _ = try await fetcher.destination(try #require(URL(string: "https://internal.example/a.png")))
    }
    await #expect(throws: RemoteContentError.refused) {
      _ = try await fetcher.fetch(try #require(URL(string: "https://images.example/a.png")))
    }
    // An IPv6-only destination that may embed private IPv4 has nothing to connect to; with a
    // public IPv4 answer the possibly translated one is skipped.
    await #expect(throws: RemoteContentError.refused) {
      _ = try await fetcher.destination(
        try #require(URL(string: "https://[2606:4700::1111]/a.png")))
    }
    let mixed = RemoteContentFetcher(resolve: { _ in [bypass, IPv4Address("8.8.8.8")!] })
    let pinned = try await mixed.destination(
      try #require(URL(string: "https://mixed.example/a.png")))
    #expect(pinned.address as? IPv4Address == IPv4Address("8.8.8.8"))
    _ = try await fetcher.destination(try #require(URL(string: "https://[64:ff9b::808:808]/a.png")))
  }

  // Every redirect repeats the destination checks, the chain is bounded, and response framing
  // and size are enforced.
  @Test func remoteContentRechecksRedirectsAndBoundsResponses() async throws {
    let responses: [String: String] = [
      "/start": "HTTP/1.1 302 Found\r\nLocation: /next\r\n\r\n",
      "/dual": "HTTP/1.1 302 Found\r\nLocation: https://dual.example/next\r\n\r\n",
      "/next":
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n",
      "/private": "HTTP/1.1 301 Moved\r\nLocation: https://10.0.0.1/a.png\r\n\r\n",
      "/plain": "HTTP/1.1 307 Temporary\r\nLocation: http://images.example/a.png\r\n\r\n",
      "/loop": "HTTP/1.1 302 Found\r\nLocation: /loop\r\n\r\n",
      "/missing": "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n",
      "/short": "HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nabc",
      "/framing": "HTTP/1.1 200 OK\r\nContent-Length: 3\r\nContent-Length: 4\r\n\r\nabcd",
    ]
    let fetcher = RemoteContentFetcher(
      resolve: { host in
        host == "dual.example"
          ? [IPv6Address("2606:4700::1111")!, IPv4Address("93.184.216.34")!]
          : [IPv4Address("93.184.216.34")!]
      },
      exchange: { destination in
        #expect(destination.address as? IPv4Address == IPv4Address("93.184.216.34"))
        let request = String(decoding: destination.request, as: UTF8.self)
        let path = String(request.split(separator: " ")[1])
        return Data((responses[path] ?? "HTTP/1.1 500 Error\r\n\r\n").utf8)
      })
    func fetch(_ path: String) async throws -> Data {
      try await fetcher.fetch(try #require(URL(string: "https://images.example\(path)")))
    }
    #expect(try await fetch("/start") == Data("abcde".utf8))
    #expect(try await fetch("/dual") == Data("abcde".utf8))
    for refused in ["/private", "/plain", "/loop", "/missing"] {
      await #expect(throws: RemoteContentError.refused, "\(refused)") {
        _ = try await fetch(refused)
      }
    }
    for unreadable in ["/short", "/framing"] {
      await #expect(throws: RemoteContentError.unavailable, "\(unreadable)") {
        _ = try await fetch(unreadable)
      }
    }
    let oversized =
      Data("HTTP/1.1 200 OK\r\n\r\n".utf8)
      + Data(count: RemoteContentFetcher.byteLimit + 1)
    #expect(throws: RemoteContentError.refused) { _ = try RemoteContentFetcher.response(oversized) }
    // A hostile chunk size must fail as a response, never trap on indexing or integer overflow.
    for chunks in ["\r\n", ";\r\n", "7fffffffffffffff\r\na", "1\r\naXX0\r\n\r\n", "0\r\n"] {
      #expect(throws: RemoteContentError.unavailable) {
        _ = try RemoteContentFetcher.response(
          Data(("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" + chunks).utf8))
      }
    }
    #expect(throws: RemoteContentError.unavailable) {
      _ = try RemoteContentFetcher.response(
        Data(
          "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Length: 3\r\n\r\n0\r\n\r\n".utf8
        ))
    }
  }

  // A controlled HTTPS server: the request reaches the pinned address with TLS authenticating
  // the original host name, and a certificate for another name is refused.
  @Test func remoteContentAuthenticatesTheOriginalHost() async throws {
    let server = try ImageServer()
    defer { server.stop() }
    let port = try await server.start()
    let anchor = try #require(
      SecCertificateCreateWithData(nil, Data(base64Encoded: Self.fixtureCertificate)! as CFData))
    let fetcher = RemoteContentFetcher(
      resolve: { _ in [IPv4Address("127.0.0.1")!] }, admission: { _ in .admitted },
      exchange: {
        try await RemoteTransport(
          anchors: [anchor], verifyDate: Date(timeIntervalSince1970: 1_780_000_000),
          timeout: .seconds(10)
        ).exchange($0)
      })
    let bytes = try await fetcher.fetch(
      try #require(URL(string: "https://images.test:\(port)/pixel.png")))
    #expect(bytes == Data("PNGDATA".utf8))
    let request = try #require(server.requests.first)
    #expect(request.hasPrefix("GET /pixel.png HTTP/1.1\r\nHost: images.test:\(port)\r\n"))
    #expect(!request.lowercased().contains("cookie:"))
    await #expect(throws: (any Error).self) {
      _ = try await fetcher.fetch(try #require(URL(string: "https://other.test:\(port)/pixel.png")))
    }
    // One presentation meters all wire bytes across independent connections, including headers.
    let reply = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: 7\r\n\r\nPNGDATA"
    let budget = RemoteContentBudget(bytes: reply.utf8.count + 1)
    let bounded = RemoteContentFetcher(
      resolve: { _ in [IPv4Address("127.0.0.1")!] }, admission: { _ in .admitted },
      exchange: {
        try await RemoteTransport(
          anchors: [anchor], verifyDate: Date(timeIntervalSince1970: 1_780_000_000),
          timeout: .seconds(10), budget: budget
        ).exchange($0)
      }, budget: budget)
    let target = try #require(URL(string: "https://images.test:\(port)/pixel.png"))
    #expect(try await bounded.fetch(target) == Data("PNGDATA".utf8))
    await #expect(throws: RemoteContentError.refused) { _ = try await bounded.fetch(target) }
    let expired = RemoteContentFetcher(budget: RemoteContentBudget(timeout: .zero))
    await #expect(throws: RemoteContentError.unavailable) { _ = try await expired.fetch(target) }
  }

  // A one-click unsubscribe sends only the RFC 8058 POST, repeats it only for 307 and 308 after
  // checking the new destination, and reports uncertain whenever the request may have arrived.
  @Test func oneClickUnsubscribeReportsWhatTheServerAnswered() async throws {
    let responses: [String: String] = [
      "/ok": "HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\n\r\n",
      "/moved": "HTTP/1.1 307 Temporary\r\nLocation: /ok\r\n\r\n",
      "/private": "HTTP/1.1 308 Permanent\r\nLocation: https://10.0.0.1/ok\r\n\r\n",
      "/loop": "HTTP/1.1 307 Temporary\r\nLocation: /loop\r\n\r\n",
      "/page": "HTTP/1.1 303 See Other\r\nLocation: /done\r\n\r\n",
      "/missing": "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n",
      "/garbled": "HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nabc",
      "/hints":
        "HTTP/1.1 103 Early Hints\r\nLink: </a.css>\r\n\r\n"
        + "HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\n\r\n",
      "/interim": "HTTP/1.1 100 Continue\r\n\r\n",
    ]
    let requests = OSAllocatedUnfairLock(initialState: [String]())
    let unsubscribe = OneClickUnsubscribe(
      fetcher: RemoteContentFetcher(
        resolve: { _ in [IPv4Address("93.184.216.34")!] },
        exchange: { destination in
          let request = String(decoding: destination.request, as: UTF8.self)
          requests.withLock { $0.append(request) }
          let path = String(request.split(separator: " ")[1].prefix { $0 != "?" })
          switch path {
          case "/lost": throw RemoteContentError.unanswered
          case "/down": throw RemoteContentError.unavailable
          default: return Data((responses[path] ?? "HTTP/1.1 500 Error\r\n\r\n").utf8)
          }
        }))
    func send(_ url: String) async throws -> OneClickUnsubscribe.Outcome {
      await unsubscribe.send(try #require(URL(string: url)))
    }
    #expect(try await send("https://lists.example/ok?u=1") == .sent)
    let request = try #require(requests.withLock { $0.last })
    #expect(
      request
        == "POST /ok?u=1 HTTP/1.1\r\nHost: lists.example\r\n"
        + "Content-Type: application/x-www-form-urlencoded\r\nContent-Length: 26\r\n"
        + "Connection: close\r\n\r\nList-Unsubscribe=One-Click")
    requests.withLock { $0.removeAll() }
    #expect(try await send("https://lists.example/moved") == .sent)
    #expect(requests.withLock { $0.map { $0.prefix(10) } } == ["POST /move", "POST /ok H"])
    for (path, outcome) in [
      ("/private", OneClickUnsubscribe.Outcome.failed), ("/loop", .failed), ("/missing", .failed),
      ("/down", .failed), ("/page", .uncertain), ("/lost", .uncertain), ("/garbled", .uncertain),
      ("/hints", .sent), ("/interim", .uncertain),
    ] {
      #expect(try await send("https://lists.example\(path)") == outcome, "\(path)")
    }
    requests.withLock { $0.removeAll() }
    for refused in [
      "http://lists.example/ok", "https://user@lists.example/ok", "https://127.0.0.1/ok",
    ] {
      #expect(try await send(refused) == .failed, "\(refused)")
    }
    let expired = OneClickUnsubscribe(
      fetcher: RemoteContentFetcher(
        resolve: { _ in [IPv4Address("93.184.216.34")!] },
        exchange: { _ in Data("HTTP/1.1 200 OK\r\n\r\n".utf8) },
        budget: RemoteContentBudget(timeout: .zero)))
    #expect(await expired.send(try #require(URL(string: "https://lists.example/ok"))) == .failed)
    #expect(requests.withLock { $0.isEmpty })
  }

  // Over real TLS, the POST reaches the pinned address; a server that takes the request and never
  // answers leaves the outcome uncertain.
  @Test func oneClickUnsubscribeOverTheTransport() async throws {
    let anchor = try #require(
      SecCertificateCreateWithData(nil, Data(base64Encoded: Self.fixtureCertificate)! as CFData))
    func unsubscribe(_ server: ImageServer) async throws -> OneClickUnsubscribe.Outcome {
      let port = try await server.start()
      // As in production, the request's budget sets the deadline the transport waits for.
      let budget = RemoteContentBudget(bytes: 1024 * 1024, timeout: .seconds(2))
      return await OneClickUnsubscribe(
        fetcher: RemoteContentFetcher(
          resolve: { _ in [IPv4Address("127.0.0.1")!] }, admission: { _ in .admitted },
          exchange: {
            try await RemoteTransport(
              anchors: [anchor], verifyDate: Date(timeIntervalSince1970: 1_780_000_000),
              budget: budget
            ).exchange($0)
          }, budget: budget)
      ).send(try #require(URL(string: "https://images.test:\(port)/unsubscribe")))
    }
    let server = try ImageServer()
    defer { server.stop() }
    #expect(try await unsubscribe(server) == .sent)
    let request = try #require(server.requests.first)
    #expect(request.hasPrefix("POST /unsubscribe HTTP/1.1\r\n"))
    #expect(request.hasSuffix("\r\n\r\nList-Unsubscribe=One-Click"))
    let silent = try ImageServer(answers: false)
    defer { silent.stop() }
    #expect(try await unsubscribe(silent) == .uncertain)
    #expect(silent.requests.count == 1)
  }

  // An exchange cancelled before its connection starts still settles, sending nothing.
  @Test(.timeLimit(.minutes(1))) func remoteContentExchangeCancelledBeforeStartupSettles()
    async throws
  {
    let server = try ImageServer(answers: false)
    defer { server.stop() }
    let destination = Self.loopbackDestination(port: try await server.start())
    let exchange = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await RemoteTransport(timeout: .seconds(30)).exchange(destination)
    }
    await #expect(throws: CancellationError.self) { try await exchange.value }
    #expect(server.requests.isEmpty)
  }

  // Trust evaluation that stalls delays neither the exchange's timeout nor its cancellation.
  @Test func remoteContentExchangeStopsWhileTrustEvaluationStalls() async throws {
    let server = try ImageServer()
    defer { server.stop() }
    let destination = Self.loopbackDestination(port: try await server.start())
    let release = DispatchSemaphore(value: 0)
    defer { for _ in 0..<2 { release.signal() } }
    // An exchange whose trust evaluation stalls for 10 s, and whether that evaluation began.
    func stalled(timeout: Duration) -> (Task<Data, any Error>, AsyncStream<Void>) {
      let (evaluating, entered) = AsyncStream.makeStream(of: Void.self)
      let exchange = Task {
        defer { entered.finish() }
        return try await RemoteTransport(
          timeout: timeout,
          evaluateTrust: { _ in
            entered.yield()
            _ = release.wait(timeout: .now() + 10)
            return false
          }
        ).exchange(destination)
      }
      return (exchange, evaluating)
    }
    let clock = ContinuousClock()
    var started = clock.now
    let (timedOut, timedOutEvaluation) = stalled(timeout: .seconds(1))
    await #expect(throws: RemoteContentError.unavailable) { try await timedOut.value }
    #expect(started.duration(to: clock.now) < .seconds(5))
    #expect(await timedOutEvaluation.contains { _ in true })
    let (cancelled, cancelledEvaluation) = stalled(timeout: .seconds(30))
    #expect(await cancelledEvaluation.contains { _ in true })
    started = clock.now
    cancelled.cancel()
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    #expect(started.duration(to: clock.now) < .seconds(5))
  }

  // Lookups block their thread, so more of them than the Swift concurrency pool has threads can
  // all wait at once.
  @Test func remoteContentResolvesConcurrently() async throws {
    let count = ProcessInfo.processInfo.activeProcessorCount + 2
    let arrivals = OSAllocatedUnfairLock(initialState: 0)
    let lookup: @Sendable (String) throws -> [IPAddress] = { _ in
      arrivals.withLock { $0 += 1 }
      let deadline = ContinuousClock.now.advanced(by: .seconds(5))
      while arrivals.withLock({ $0 }) < count {
        guard ContinuousClock.now < deadline else { throw RemoteContentError.unavailable }
        usleep(1000)
      }
      return [IPv4Address("8.8.8.8")!]
    }
    try await withThrowingTaskGroup(of: [IPAddress].self) { group in
      for _ in 0..<count {
        group.addTask { try await RemoteAddress.resolve("images.test", with: lookup) }
      }
      for try await addresses in group { #expect(addresses.count == 1) }
    }
  }

  static func loopbackDestination(port: UInt16) -> RemoteContentFetcher.Destination {
    RemoteContentFetcher.Destination(
      address: IPv4Address("127.0.0.1")!, host: "images.test", port: port,
      request: Data(
        RemoteContentFetcher.imageRequest(target: "/pixel.png", authority: "images.test").utf8))
  }

  // Entries are sealed to their account, mailbox, message and destination; least recently shown
  // entries go first, displayed resources stay, and clearing or removing the mailbox deletes them.
  @Test @MainActor func authorizedRemoteContentCacheIsScopedAndBounded() async throws {
    let service = "dev.unwired.registration.tests.\(UUID().uuidString)"
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let keys = DeviceKeychain(service: service)
    defer {
      try? keys.remove("registration")
      try? DeviceKeychain(service: service + ".database").remove("encryption-key")
      try? FileManager.default.removeItem(at: directory)
    }
    let google = SyntheticGoogleRegistrationProvider()
    google.scopes = [RegistrationStore.gmailScope]
    let cache = PrivateInboxStore(
      directory: directory, service: service, protectedDataAvailable: { true })
    let store = google.store(keys: keys, mailCache: cache, deviceRevoked: { _ in false })
    let connection = MailboxConnection.id(subject: google.subject)
    _ = try await store.signIn()
    _ = try await store.authorizeGmail()
    let generation = store.generation(google.subject)
    let account = try #require((try store.load())?.product?.productAccountId)
    // Remote content follows an opened mailbox, whose first commit creates the store key.
    _ = try await store.commitMailbox(
      connection: connection, address: google.address, expectedRevision: 0, document: "{}",
      generation: generation)
    let image = Data("remote image bytes".utf8)

    let committed = try await store.commitRemoteContent(
      connection: connection, address: google.address, generation: generation, id: "m1",
      url: "https://images.example/a.png",
      admission: [
        "data": image.base64EncodedString(),
        "protected": [[connection, "m1", "https://images.example/a.png"]],
      ])
    #expect(committed["admitted"] as? Bool == true)
    func open(_ id: String, _ url: String, address: String? = nil) async throws -> Any? {
      try await store.openRemoteContent(
        connection: connection, address: address ?? google.address, generation: generation,
        id: id, url: url)["data"]
    }
    #expect(
      try await open("m1", "https://images.example/a.png") as? String == image.base64EncodedString()
    )
    #expect(try await open("m2", "https://images.example/a.png") is NSNull)
    #expect(try await open("m1", "https://images.example/b.png") is NSNull)
    await #expect(throws: PrivateInboxError.mailboxInvalidated) {
      _ = try await open("m1", "https://images.example/a.png", address: "other@example.com")
    }

    // A small budget: the least recently shown entry goes, a displayed one stays.
    let small = PrivateInboxStore(
      directory: directory, service: service, protectedDataAvailable: { true }, remoteLimit: 200)
    let bytes = Data(repeating: 7, count: 60)
    func admit(_ url: String, protecting: [String] = []) throws -> Bool {
      try small.commitRemoteContent(
        account: account, connection: connection, address: google.address, subject: google.subject,
        id: "m1", url: url,
        data: bytes,
        protected: protecting.map {
          (
            connection: connection, address: google.address, subject: google.subject, id: "m1",
            url: $0
          )
        })
    }
    func stored(_ url: String) throws -> Bool {
      try small.openRemoteContent(
        account: account, connection: connection, address: google.address, subject: google.subject,
        id: "m1", url: url)
        != nil
    }
    try small.clearRemoteContent()
    #expect(try admit("https://a.example/1"))
    #expect(try admit("https://a.example/2"))
    // Showing 1 makes it recent; merely opening 2 afterwards, as an undisplayed cache probe does,
    // does not, so 2 is evicted first.
    try small.touchRemoteContent(
      account: account, connection: connection, address: google.address, subject: google.subject,
      id: "m1",
      url: "https://a.example/1")
    #expect(try stored("https://a.example/2"))
    #expect(try admit("https://a.example/3"))
    #expect(try !stored("https://a.example/2"))
    #expect(
      try !admit("https://a.example/4", protecting: ["https://a.example/1", "https://a.example/3"]))
    #expect(try stored("https://a.example/1") && stored("https://a.example/3"))
    // A resource larger than the entire budget is refused without evicting anything.
    #expect(
      try !small.commitRemoteContent(
        account: account, connection: connection, address: google.address, subject: google.subject,
        id: "m1",
        url: "https://a.example/oversized", data: Data(count: 201), protected: []))
    #expect(try stored("https://a.example/1") && stored("https://a.example/3"))

    // Another connection cannot evict displayed resources from the first connection.
    try small.clearRemoteContent()
    #expect(try admit("https://a.example/protected"))
    let otherConnection = MailboxConnection.id(subject: "other-google-subject")
    let protected = [
      (
        connection: connection, address: google.address, subject: google.subject,
        id: "m1", url: "https://a.example/protected"
      )
    ]
    #expect(
      try small.commitRemoteContent(
        account: account, connection: otherConnection, address: google.address,
        subject: google.subject,
        id: "m1", url: "https://a.example/other", data: bytes, protected: protected))
    #expect(
      try small.commitRemoteContent(
        account: account, connection: otherConnection, address: google.address,
        subject: google.subject,
        id: "m1", url: "https://a.example/new", data: bytes, protected: protected))
    #expect(try stored("https://a.example/protected"))
    #expect(
      try small.openRemoteContent(
        account: account, connection: otherConnection, address: google.address,
        subject: google.subject,
        id: "m1", url: "https://a.example/other") == nil)

    // Replay the first connection's ciphertext at the other's actual resource file.
    let firstFolder = directory.appendingPathComponent("mailboxes/\(connection)/remote")
    let secondFolder = directory.appendingPathComponent("mailboxes/\(otherConnection)/remote")
    let original = try #require(
      try FileManager.default.contentsOfDirectory(
        at: firstFolder, includingPropertiesForKeys: nil
      ).first)
    let replacement = try #require(
      try FileManager.default.contentsOfDirectory(
        at: secondFolder, includingPropertiesForKeys: nil
      ).first)
    try Data(contentsOf: original).write(to: replacement)
    #expect(
      try small.openRemoteContent(
        account: account, connection: otherConnection, address: google.address,
        subject: google.subject,
        id: "m1", url: "https://a.example/new") == nil)
    #expect(try stored("https://a.example/protected"))
    #expect(
      try small.openRemoteContent(
        account: "another-product-account", connection: connection, address: google.address,
        subject: google.subject, id: "m1", url: "https://a.example/protected") == nil)

    // Missing key custody is an error, not permission to delete intact ciphertext.
    let database = DeviceKeychain(service: service + ".database")
    let key = try #require(try database.read("encryption-key"))
    try database.remove("encryption-key")
    #expect(throws: PrivateInboxError.unavailable) { _ = try stored("https://a.example/protected") }
    #expect(FileManager.default.fileExists(atPath: original.path))
    try database.save(key, account: "encryption-key")
    #expect(try stored("https://a.example/protected"))

    // Clear Remote Content removes every entry; removing the mailbox removes its directory.
    try small.clearRemoteContent()
    #expect(try !stored("https://a.example/1"))
    #expect(try admit("https://a.example/5"))
    try small.removeMailbox(connection: connection)
    #expect(
      !FileManager.default.fileExists(
        atPath: directory.appendingPathComponent("mailboxes/\(connection)/remote").path))
  }

  // A self-signed `images.test` certificate (P-256, valid 2026-01-01 to 2027-12-01), trusted only
  // as these tests' anchor at a fixed instant, and its PKCS #12 identity (password "fixture").
  static let fixtureCertificate =
    "MIIBmTCCAUCgAwIBAgIUAbaTMUdZdQDYUKQldyUkhotxoBEwCgYIKoZIzj0EAwIwFjEUMBIGA1UEAwwLaW1hZ2VzLnRlc3QwHhcNMjYwMTAxMDAwMDAwWhcNMjcxMjAxMDAwMDAwWjAWMRQwEgYDVQQDDAtpbWFnZXMudGVzdDBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABO+GVcu0EqQJH3sLxJP3bYmfDn5DOTIUk0kCWDLPO0eUxOyV9dPSOqKp2YOLc2nrspd+ugba7rQyHwB2LA9ryL+jbDBqMB0GA1UdDgQWBBQrS+ryB0139HB8kMrotFWPg4Hc8DAWBgNVHREEDzANggtpbWFnZXMudGVzdDATBgNVHSUEDDAKBggrBgEFBQcDATAMBgNVHRMBAf8EAjAAMA4GA1UdDwEB/wQEAwIHgDAKBggqhkjOPQQDAgNHADBEAiBtok1JYC6wbQJ36koEmsDJ8sFI/mQUhT+jClA2JbwbUwIgPoYp3BiIxesYE78EY2WRVntpQDJMXXEN9SghYV8aL90="
  static let fixtureIdentity =
    "MIIERAIBAzCCA/IGCSqGSIb3DQEHAaCCA+MEggPfMIID2zCCAooGCSqGSIb3DQEHBqCCAnswggJ3AgEAMIICcAYJKoZIhvcNAQcBMF8GCSqGSIb3DQEFDTBSMDEGCSqGSIb3DQEFDDAkBBAw0MVajieRY6Y4zbQogyr5AgIIADAMBggqhkiG9w0CCQUAMB0GCWCGSAFlAwQBKgQQAKmWWa+vrP47iCYWn4u+JoCCAgABUkd9bcsnid8c84axP2zKftOWO4hppXdi3wdE9TvFxmEvOofB9jTEG2tsF3yd8/vyDtoJjCnLEC+fa5dq2IkfFunCfwyBb3Of4AnoGhIUgKUgfCd+sH45qmXV8bfqOcP3DMugo0z3YCwVY8ocHU/Rz+PwRYyxgZTy4bFPdP8+M9r74X3w2ESVeMG6+Y+Am0HIVTKDv3LIuuc3lciwQKHSS/67bVD1ct6UnRYUpfFoQsZqfEnzM/ggeAClpdHBAg/8OMYqUt5/Gzjfqo28551OiU6fSK2wdT0fseVr2ZXHuG9ewbDoG4Bq6Yk2LUyTdmXo3qUjmXBMfnnNnspqGrjT5FHe49KjUQDSjcvWXfJaLza4V6cl+lXoQ9cinYjSUqywcqvZUYjKNYoKnawWCS7YbkFlulgfc0Dr08jENm5IQSEh8dBEink9s3Rj4qvyUZyAiiCtY844lgMa6GudWsn8Ybd6yHPmXHwQvXcUA/WcfyXM3vOTSp1aJZI24EIuqqPu+vliO1jM3X/C1JCu54knaJZDO35ey2/SNE7YQ9bwK1r1oKR0qT0qEk9Eyoy0+Reb+Q0WTmFXL40b7RxHoYzT6P5e5J2ZOqdDFEepv06AMrlcSJ5OkyZJsDkRsdRWeAZiHPwwWZ66FijFjrcMIUCi4tOtj5ZvL/pK5nCGf3g8zTCCAUkGCSqGSIb3DQEHAaCCAToEggE2MIIBMjCCAS4GCyqGSIb3DQEMCgECoIH3MIH0MF8GCSqGSIb3DQEFDTBSMDEGCSqGSIb3DQEFDDAkBBDq0AKCNtxEWNryb7u7LBk1AgIIADAMBggqhkiG9w0CCQUAMB0GCWCGSAFlAwQBKgQQlI8g9vS1f3lnWWN3hQsICwSBkE0iqfuGr80IBxgc9wQE+r+ALev8FsTYhgazUAGVgkVkaFe7XewofE08cu4d6BSJAqkh2Uzv3QFphs6Y4RD7ravqVk7MbQbEt+zf1AOl79ByA7B6glGelJXlfbFAdMn6p9M473DmeM4lvn3orwvjXOj3Zy4Ued6NcrmBV0wpmxQCmvoGnpS2peA0RgkxjslEbTElMCMGCSqGSIb3DQEJFTEWBBRhPZcxWYVtRTgTJgt3vDT5MDxuGDBJMDEwDQYJYIZIAWUDBAIBBQAEIC8sgSb9k4IvniZ214Qdy3MeIK4np8w6IcwOOQteLCzVBBBDTfkgkUFfyY8zG1yw7hEXAgIIAA=="
}

// A loopback HTTPS server presenting the fixture identity, answering every request with one image,
// or never when it does not answer, and recording the requests it received.
private final class ImageServer: @unchecked Sendable {
  private let listener: NWListener
  private let answers: Bool
  private let queue = DispatchQueue(label: "dev.unwired.remote-content.tests")
  private let lock = NSLock()
  private var received: [String] = []
  var requests: [String] { lock.withLock { received } }

  init(answers: Bool = true) throws {
    self.answers = answers
    var items: CFArray?
    let status = SecPKCS12Import(
      Data(base64Encoded: PrivateInboxTests.fixtureIdentity)! as CFData,
      [kSecImportExportPassphrase: "fixture", kSecImportToMemoryOnly: true] as CFDictionary,
      &items)
    guard status == errSecSuccess,
      let entry = (items as? [[String: Any]])?.first,
      let identity = entry[kSecImportItemIdentity as String]
    else { throw RemoteContentError.unavailable }
    let tls = NWProtocolTLS.Options()
    // SecIdentity is a CoreFoundation type: `as?` always succeeds, so the compiler rejects it.
    // swiftlint:disable:next force_cast
    let secIdentity = identity as! SecIdentity
    sec_protocol_options_set_local_identity(
      tls.securityProtocolOptions, sec_identity_create(secIdentity)!)
    let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    listener = try NWListener(using: parameters)
  }

  func start() async throws -> UInt16 {
    listener.newConnectionHandler = { [self] connection in
      connection.start(queue: queue)
      read(connection, Data())
    }
    return try await withCheckedThrowingContinuation { continuation in
      listener.stateUpdateHandler = { [listener] state in
        switch state {
        case .ready: continuation.resume(returning: listener.port?.rawValue ?? 0)
        case .failed(let error): continuation.resume(throwing: error)
        default: break
        }
      }
      listener.start(queue: queue)
    }
  }

  func stop() { listener.cancel() }

  private func read(_ connection: NWConnection, _ buffer: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) {
      [self] data, _, complete, error in
      let next = buffer + (data ?? Data())
      // A request is complete once its headers and any Content-Length body have arrived.
      let head = next.range(of: Data("\r\n\r\n".utf8))
      let length =
        head.flatMap { head in
          String(decoding: next[..<head.lowerBound], as: UTF8.self).split(separator: "\r\n")
            .first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap {
              Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces))
            }
        } ?? 0
      if let head, next.count >= head.upperBound + length {
        lock.withLock { received.append(String(decoding: next, as: UTF8.self)) }
        guard answers else { return }
        let reply = "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: 7\r\n\r\nPNGDATA"
        connection.send(
          content: Data(reply.utf8), isComplete: true,
          completion: .contentProcessed { _ in connection.cancel() })
      } else if complete || error != nil {
        connection.cancel()
      } else {
        read(connection, next)
      }
    }
  }
}
