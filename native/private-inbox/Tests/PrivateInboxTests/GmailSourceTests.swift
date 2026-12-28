import Foundation
import Testing

@testable import PrivateInbox

// Streams a `format=raw` answer whose source has as many bytes as the URL's last component names.
private final class GmailSourceHTTP: URLProtocol, @unchecked Sendable {
  static let piece = Data((0..<(3 * 64 * 1024)).map { UInt8(truncatingIfNeeded: $0 * 7) })
  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    guard let url = request.url, let size = Int(url.lastPathComponent),
      let response = HTTPURLResponse(
        url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)
    else { return }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(#"{"id":"42","raw":""#.utf8))
    let encoded = Data(encode(Self.piece).utf8)
    let (pieces, rest) = size.quotientAndRemainder(dividingBy: Self.piece.count)
    for _ in 0..<pieces { client?.urlProtocol(self, didLoad: encoded) }
    client?.urlProtocol(self, didLoad: Data(encode(Self.piece.prefix(rest)).utf8))
    client?.urlProtocol(self, didLoad: Data(#""}"#.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

private func encode(_ bytes: Data) -> String {
  bytes.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_")
}

@Suite struct GmailSourceTests {
  // Gives `answer` to a source in parts of `size` bytes.
  private func decode(_ answer: String, size: Int = .max) -> Data? {
    let source = GmailSource()
    var rest = Data(answer.utf8)
    while !rest.isEmpty {
      guard source.receive(rest.prefix(size)) else { return nil }
      rest = rest.dropFirst(size)
    }
    return source.bytes(id: "42")
  }

  @Test(arguments: [1, 2, 3, 5, 7, 1024]) func aSourceIsDecodedHoweverItsAnswerIsSplit(
    size: Int
  ) {
    for count in 0...5 {
      let bytes = Data((0..<count).map { UInt8(0xfb + $0) })
      let raw = encode(bytes)
      for text in [
        raw, raw.replacing("=", with: ""), raw.replacing("=", with: #"\u003d"#),
      ] {
        // Only the outer object's own `raw` is the source.
        let answer = #"""
          {"id": "42", "snippet": "a \"raw\": \\", "labelIds": ["raw"], "raw" : "\#(text)",
           "payload": {"raw": "eA"}, "sizeEstimate": 5}
          """#
        #expect(decode(answer, size: size) == bytes)
      }
    }
  }

  @Test(arguments: [
    // Cut short: inside the source, after it, and before it.
    #"{"id":"42","raw":"YWJj"#, #"{"id":"42","raw":"YWJj""#, #"{"id":"42""#, "",
    // Malformed base64url.
    #"{"id":"42","raw":"YWJj!A=="}"#, #"{"id":"42","raw":"YWJjY"}"#,
    #"{"id":"42","raw":"YWJj\nYWJj"}"#,
    #"{"id":"42","raw":"YQ==YWJj"}"#, #"{"id":"42","raw":"YWJj\"YWJj"}"#, #"{"id":"42","raw":"é"}"#,
    #"{"id":"42","raw":"YQ="}"#, #"{"id":"42","raw":"YWJj="}"#, #"{"id":"42","raw":"YWJj++++"}"#,
    #"{"id":"42","raw":"YWJj////"}"#, #"{"id":"42","raw":"YW\/j"}"#,
    #"{"id":"42","raw":"YWJj===="}"#, #"{"id":"42","raw":"===="}"#, #"{"id":"42","raw":"Y==="}"#,
    #"{"id":"42","raw":"Y=Q="}"#, #"{"id":"42","raw":"YQ==="}"#, #"{"id":"42","raw":"="}"#,
    // Not one source of the message asked for.
    #"{"id":"43","raw":"YWJj"}"#, #"{"id":"42"}"#, #"{"id":"42","raw":null}"#,
    #"{"id":"42","raw":"YWJj","raw":"YWJj"}"#, #"{"id":"42","payload":{"raw":"YWJj"}}"#,
    #"{"id":"42","raw":"YWJj"}{"#, #"[{"id":"42","raw":"YWJj"}]"#,
  ]) func anIncompleteOrMalformedAnswerIsNeverAMessage(answer: String) {
    for size in [1, 3, 1024] { #expect(decode(answer, size: size) == nil) }
  }

  @Test func textBesideTheSourceIsBounded() {
    let snippet = String(repeating: "x", count: 1024 * 1024)
    #expect(decode(#"{"id":"42","raw":"YWJj","snippet":"\#(snippet)"}"#) == nil)
  }

  // The largest source is a third larger as base64url, above the limit of any other answer.
  @Test @MainActor func aSourceOfUpTo40MiBArrivesAndALargerOneIsRefused() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [GmailSourceHTTP.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    func read(_ size: Int) async throws -> Data? {
      let source = GmailSource()
      let url = try #require(URL(string: "https://gmail.googleapis.com/\(size)"))
      let (status, body) = try await GmailTransport.$source.withValue(source) {
        try await GmailTransport.send(token: "synthetic", url: url, body: nil, session: session)
      }
      #expect(status == 200 && body.isEmpty)
      return source.bytes(id: "42")
    }
    let limit = 40 * 1024 * 1024
    let bytes = try #require(try await read(limit))
    #expect(bytes.count == limit)
    let piece = GmailSourceHTTP.piece
    #expect(
      stride(from: 0, to: limit, by: piece.count).allSatisfy {
        bytes[$0..<min($0 + piece.count, limit)] == piece.prefix(limit - $0)
      })
    await #expect(throws: GmailRequestInterrupted.self) { _ = try await read(limit + 1) }
  }
}
