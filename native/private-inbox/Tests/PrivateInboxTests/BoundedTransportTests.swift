import Foundation
import Synchronization
import Testing

@testable import PrivateInbox

// Answers by bearer token, or by path without one: a reply, a redirect to another host, or a reply larger than the caller allows,
// declared up front or streamed. Records every URL that reaches it.
private final class BoundedTransportHTTP: URLProtocol, @unchecked Sendable {
  static let seen = Mutex<[URL]>([])
  static let oversized = BackendHTTP.limit + 1
  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let url = request.url!
    Self.seen.withLock { $0.append(url) }
    func respond(_ status: Int, _ headers: [String: String] = [:]) {
      let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }
    let token = request.value(forHTTPHeaderField: "Authorization")?.dropFirst("Bearer ".count)
    switch token.map(String.init) ?? url.lastPathComponent {
    case "redirect":
      var elsewhere = request
      elsewhere.url = URL(string: "https://elsewhere.invalid/collect")!
      let response = HTTPURLResponse(
        url: url, statusCode: 307, httpVersion: "HTTP/1.1",
        headerFields: ["Location": "https://elsewhere.invalid/collect"])!
      client?.urlProtocol(self, wasRedirectedTo: elsewhere, redirectResponse: response)
      respond(307)
    case "declared":
      respond(200, ["Content-Length": String(Self.oversized)])
      client?.urlProtocol(self, didLoad: Data([1]))
    case "streamed":
      respond(200)
      let chunk = Data(count: 1024 * 1024)
      for _ in 0...(Self.oversized / chunk.count) { client?.urlProtocol(self, didLoad: chunk) }
    default:
      respond(200)
      client?.urlProtocol(self, didLoad: Data(#"{"emailAddress":"person@example.com"}"#.utf8))
    }
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

@Suite(.serialized) struct BoundedTransportTests {
  private func session(_ configuration: URLSessionConfiguration) -> URLSession {
    configuration.protocolClasses = [BoundedTransportHTTP.self]
    return URLSession(configuration: configuration)
  }

  // Credentialed backend calls keep no cache or cookies, never follow a redirect with their
  // credential-carrying body, and fail closed on an oversized reply.
  @Test func backendRequestsAreEphemeralUnredirectedAndBounded() async throws {
    let production = BackendHTTP.session.configuration
    #expect(production.urlCache == nil)
    #expect(production.httpCookieStorage == nil)
    #expect(production.httpShouldSetCookies == false)
    let session = session(BackendHTTP.configuration())
    defer { session.invalidateAndCancel() }
    func post(_ path: String) async throws -> (Int, Data) {
      var request = URLRequest(url: URL(string: "https://synthetic.convex.cloud/api/" + path)!)
      request.httpMethod = "POST"
      request.httpBody = Data(#"{"recoveryProof":"synthetic"}"#.utf8)
      return try await BackendHTTP.send(request, session: session)
    }
    #expect(try await post("mutation").0 == 200)
    BoundedTransportHTTP.seen.withLock { $0 = [] }
    #expect(try await post("redirect").0 == 307)
    #expect(BoundedTransportHTTP.seen.withLock { $0.map(\.host) } == ["synthetic.convex.cloud"])
    for path in ["declared", "streamed"] {
      await #expect(throws: RegistrationError.unavailable) { _ = try await post(path) }
    }
  }

  // Gmail verification reads the profile through the same redirect-refusing, bounded transport as
  // every other Gmail read.
  @Test func gmailVerificationIsUnredirectedAndBounded() async throws {
    let session = session(.ephemeral)
    defer { session.invalidateAndCancel() }
    #expect(
      try await GmailTransport.profileAddress(token: "synthetic-access", session: session)
        == "person@example.com")
    func probe(_ token: String) async throws {
      _ = try await GmailTransport.profileAddress(token: token, session: session)
    }
    BoundedTransportHTTP.seen.withLock { $0 = [] }
    await #expect(throws: RegistrationError.gmailUnavailable) { try await probe("redirect") }
    #expect(BoundedTransportHTTP.seen.withLock { $0.map(\.host) } == ["gmail.googleapis.com"])
    for path in ["declared", "streamed"] {
      await #expect(throws: RegistrationError.unavailable) { try await probe(path) }
    }
  }
}
