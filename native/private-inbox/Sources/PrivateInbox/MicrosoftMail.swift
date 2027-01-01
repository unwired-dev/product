import CryptoKit
import Foundation

// A Microsoft authorization for reading, organizing and sending mail through Graph. The account it names is
// known only once Graph verifies it.
struct MicrosoftMailIdentity {
  // The archived tokens, which only this device's Keychain record keeps.
  let credential: Data
  let accessToken: String
  let scopes: Set<String>
}

// A mailbox settings grant a settings feature asks Microsoft for, beside the mail scopes: reading
// the category list or automatic replies, or editing them.
enum MailboxSettingsAccess: String {
  case read, write

  var scope: String { self == .read ? "MailboxSettings.Read" : "MailboxSettings.ReadWrite" }

  // Either grant reads mailbox settings; only ReadWrite edits them. Graph may name it in full.
  func granted(by scopes: Set<String>) -> Bool {
    scopes.contains {
      $0.lowercased().hasSuffix("mailboxsettings.readwrite")
        || (self == .read && $0.lowercased().hasSuffix("mailboxsettings.read"))
    }
  }
}

@MainActor protocol MicrosoftMailProvider {
  // An interactive authorization; `hint` suggests the account a connection already names, and
  // `settings` also asks for that mailbox settings grant.
  func signIn(hint: String?, settings: MailboxSettingsAccess?) async throws -> MicrosoftMailIdentity
  // The authorization with a current access token; Microsoft refusing it is gmailUnavailable.
  func refresh(_ credential: Data) async throws -> MicrosoftMailIdentity
  // The account and its mail through Graph; no Outlook mailbox or a refusal is gmailUnavailable.
  func verify(_ accessToken: String) async throws -> GmailRegistrationReceipt
  // One Graph request: a read, or with `body` of `contentType` a write by `method`. HTTP failures
  // are returned, not thrown. It can outlive the connection, so it never holds the archived tokens.
  func graph(
    _ accessToken: String, url: URL, method: String, body: Data?, contentType: String
  ) async throws -> (Int, Data)
  // One byte `range` of a file to an attachment upload session's URL, which carries its own
  // authorization, so no token is sent. HTTP failures are returned, not thrown.
  func upload(url: URL, body: Data, range: String) async throws -> (Int, Data)
  // Whether the authorization grants Graph's import of moved mail, or could ask for it without a
  // prompt: only a work or school account can hold it.
  func importGrant(_ credential: Data) -> ImportGrant
  // The authorization refreshed without a prompt to also grant the import, which Microsoft allows
  // only once an administrator consented; a refusal throws and changes nothing saved.
  func extendImport(_ credential: Data) async throws -> MicrosoftMailIdentity
}

enum ImportGrant { case granted, askable, never }

extension MicrosoftMailProvider {
  func importGrant(_ credential: Data) -> ImportGrant { .never }
  func extendImport(_ credential: Data) async throws -> MicrosoftMailIdentity {
    throw RegistrationError.unavailable
  }
}

// The tokens a Microsoft Mailbox Connection keeps as its credential.
struct MicrosoftTokens: Codable {
  let accessToken: String
  let refreshToken: String
  let expiresAt: Date
  let scopes: [String]

  // Graph's import of a moved message, which needs the administrator-granted import scope.
  var importsMail: Bool {
    scopes.contains { $0.lowercased().hasSuffix(GraphMailProvider.importScope.lowercased()) }
  }

  // A work or school account: its Graph token names an organization's tenant. A personal account's
  // token is opaque or names the consumer tenant.
  var workOrSchool: Bool {
    let parts = accessToken.split(separator: ".")
    guard parts.count == 3, let payload = Data(base64URLEncoded: String(parts[1])),
      let claims = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
      let tenant = claims["tid"] as? String
    else { return false }
    return !tenant.isEmpty && tenant.lowercased() != "9188040d-6c67-4c5b-b112-36a45d0f9da0"
  }

  var identity: MicrosoftMailIdentity {
    get throws {
      MicrosoftMailIdentity(
        credential: try JSONEncoder().encode(self), accessToken: accessToken,
        scopes: Set(scopes))
    }
  }
}

// The Microsoft identity platform's authorization code flow with PKCE for a public client, and
// Graph's account and mailbox checks. Presenting the web session is the host's.
@MainActor final class GraphMailProvider: MicrosoftMailProvider {
  // Reading, organizing and sending mail.
  static let scopes = "offline_access User.Read Mail.ReadWrite Mail.Send"
  // Importing a moved message into a folder (Graph's beta importMime). Never part of an interactive
  // sign-in: it needs an administrator's consent, and personal accounts cannot hold it.
  nonisolated static let importScope = "Mail-Advanced.ReadWrite"
  // A connection authorized before organizing or sending keeps working with its grant: a refresh
  // may ask only for scopes already granted, and authorizing again asks for all of them. A granted
  // mailbox settings scope stays, so reading automatic replies survives a refresh.
  static func refreshScopes(_ granted: [String]) -> String {
    let has = { (scope: String) in granted.contains { $0.lowercased().hasSuffix(scope) } }
    return
      (["offline_access", "User.Read", has("mail.readwrite") ? "Mail.ReadWrite" : "Mail.Read"]
      + (has("mail.send") ? ["Mail.Send"] : [])
      + (has(importScope.lowercased()) ? [importScope] : [])
      + (has("mailboxsettings.readwrite")
        ? ["MailboxSettings.ReadWrite"]
        : has("mailboxsettings.read") ? ["MailboxSettings.Read"] : []))
      .joined(separator: " ")
  }
  static let authority = URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0")!
  static let graph = "https://graph.microsoft.com/v1.0"

  let clientID: String
  let callbackScheme: String
  // Presents the authorization page and resolves the callback URL; cancelling throws cancelled.
  let authenticate: @MainActor (URL, String) async throws -> URL
  let session: URLSession
  let now: () -> Date

  init(
    clientID: String, callbackScheme: String,
    authenticate: @escaping @MainActor (URL, String) async throws -> URL,
    session: URLSession = URLSession(configuration: .ephemeral),
    now: @escaping () -> Date = Date.init
  ) {
    self.clientID = clientID
    self.callbackScheme = callbackScheme
    self.authenticate = authenticate
    self.session = session
    self.now = now
  }

  var redirectURI: String { callbackScheme + "://auth" }

  func signIn(hint: String?, settings: MailboxSettingsAccess?) async throws -> MicrosoftMailIdentity
  {
    let scopes = Self.scopes + (settings.map { " " + $0.scope } ?? "")
    let verifier = Self.randomToken()
    let state = Self.randomToken()
    var components = URLComponents(
      url: Self.authority.appending(path: "authorize"), resolvingAgainstBaseURL: false)!
    components.queryItems = [
      URLQueryItem(name: "client_id", value: clientID),
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "redirect_uri", value: redirectURI),
      URLQueryItem(name: "response_mode", value: "query"),
      URLQueryItem(name: "scope", value: scopes),
      URLQueryItem(name: "state", value: state),
      URLQueryItem(name: "code_challenge", value: Self.challenge(verifier)),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
      hint.map { URLQueryItem(name: "login_hint", value: $0) }
        ?? URLQueryItem(name: "prompt", value: "select_account"),
    ]
    guard let url = components.url else { throw RegistrationError.unavailable }
    let callback = try await authenticate(url, callbackScheme)
    let code = try Self.authorizationCode(callback, state: state, callbackScheme: callbackScheme)
    return try await exchange([
      "client_id": clientID, "grant_type": "authorization_code", "code": code,
      "redirect_uri": redirectURI, "code_verifier": verifier, "scope": scopes,
    ]).identity
  }

  func refresh(_ credential: Data) async throws -> MicrosoftMailIdentity {
    let tokens = try JSONDecoder().decode(MicrosoftTokens.self, from: credential)
    // A token valid for a few more minutes serves this request without asking Microsoft.
    if tokens.expiresAt.timeIntervalSince(now()) > 300 { return try tokens.identity }
    func renew(_ scopes: [String]) async throws -> MicrosoftMailIdentity {
      try await exchange(
        [
          "client_id": clientID, "grant_type": "refresh_token",
          "refresh_token": tokens.refreshToken, "scope": Self.refreshScopes(scopes),
        ], previous: tokens
      ).identity
    }
    do { return try await renew(tokens.scopes) } catch let error as RegistrationError
      where tokens.importsMail && [.gmailUnavailable, .unavailable].contains(error)
    {
      // An administrator can withdraw the import grant, and Microsoft then refuses the refresh
      // or its scope; the mail grant stays.
      return try await renew(
        tokens.scopes.filter { !$0.lowercased().hasSuffix("mail-advanced.readwrite") })
    }
  }

  func importGrant(_ credential: Data) -> ImportGrant {
    guard let tokens = try? JSONDecoder().decode(MicrosoftTokens.self, from: credential) else {
      return .never
    }
    // The copy's read state and its Undo write as Mail.ReadWrite does.
    guard tokens.scopes.contains(where: { $0.lowercased().hasSuffix("mail.readwrite") }) else {
      return .never
    }
    return tokens.importsMail ? .granted : tokens.workOrSchool ? .askable : .never
  }

  func extendImport(_ credential: Data) async throws -> MicrosoftMailIdentity {
    let tokens = try JSONDecoder().decode(MicrosoftTokens.self, from: credential)
    return try await exchange(
      [
        "client_id": clientID, "grant_type": "refresh_token",
        "refresh_token": tokens.refreshToken,
        "scope": Self.refreshScopes(tokens.scopes) + " " + Self.importScope,
      ], previous: tokens
    ).identity
  }

  func verify(_ accessToken: String) async throws -> GmailRegistrationReceipt {
    struct Account: Decodable {
      let id: String
      let mail: String?
      let userPrincipalName: String?
    }
    // An account without Exchange Online, or a tenant refusing Graph mail, has no Inbox here.
    _ = try await verified(accessToken, Self.graph + "/me/mailFolders/inbox?$select=id")
    // Last, so that no later failure hides from the caller that this is another account.
    let account = try JSONDecoder().decode(
      Account.self,
      from: try await verified(accessToken, Self.graph + "/me?$select=id,mail,userPrincipalName"))
    let address = [account.mail, account.userPrincipalName].compactMap { $0 }.first {
      $0.contains("@")
    }
    guard !account.id.isEmpty, let address else { throw RegistrationError.gmailUnavailable }
    return GmailRegistrationReceipt(
      subject: account.id, address: address, provider: .microsoftGraph)
  }

  func graph(
    _ accessToken: String, url: URL, method: String, body: Data?, contentType: String
  ) async throws -> (Int, Data) {
    // Immutable IDs keep a message's ID when it moves, so a moved message is still recognized.
    try await GmailTransport.send(
      token: accessToken, url: url, body: body, session: session,
      contentType: contentType, method: method,
      headers: ["Prefer": #"IdType="ImmutableId", odata.maxpagesize=50"#])
  }

  func upload(url: URL, body: Data, range: String) async throws -> (Int, Data) {
    try await GmailTransport.send(
      token: nil, url: url, body: body, session: session, limit: 1024 * 1024,
      contentType: "application/octet-stream", method: "PUT", headers: ["Content-Range": range])
  }

  // A Graph read during verification: a refusal or missing mailbox is gmailUnavailable; a busy
  // or unreachable service is a transient failure.
  private func verified(_ accessToken: String, _ value: String) async throws -> Data {
    guard let url = URL(string: value) else { throw RegistrationError.unavailable }
    let (status, data): (Int, Data)
    do {
      (status, data) = try await graph(
        accessToken, url: url, method: "GET", body: nil, contentType: "application/json")
    } catch {
      throw Self.transportFailure(error)
    }
    if status == 429 || status >= 500 { throw URLError(.cannotConnectToHost) }
    guard status == 200 else { throw RegistrationError.gmailUnavailable }
    return data
  }

  // The token endpoint's answer. Microsoft refusing the grant needs authorization again; any
  // other failure can be retried.
  private func exchange(_ form: [String: String], previous: MicrosoftTokens? = nil) async throws
    -> MicrosoftTokens
  {
    // Token forms contain credentials too: bound their replies and refuse every redirect.
    let (status, data): (Int, Data)
    do {
      (status, data) = try await GmailTransport.send(
        token: nil, url: Self.authority.appending(path: "token"),
        body: Data(Self.form(form).utf8), session: session, limit: 1024 * 1024,
        contentType: "application/x-www-form-urlencoded")
    } catch {
      throw Self.transportFailure(error)
    }
    struct Reply: Decodable {
      let accessToken: String?
      let refreshToken: String?
      let expiresIn: Double?
      let scope: String?
      let error: String?
      enum CodingKeys: String, CodingKey {
        case accessToken = "access_token", refreshToken = "refresh_token"
        case expiresIn = "expires_in", scope, error
      }
    }
    let reply = try? JSONDecoder().decode(Reply.self, from: data)
    if reply?.error == "invalid_grant" || reply?.error == "interaction_required" {
      throw RegistrationError.gmailUnavailable
    }
    if status == 429 || status >= 500 { throw URLError(.cannotConnectToHost) }
    guard status == 200, let reply, let access = reply.accessToken, !access.isEmpty,
      let refresh = reply.refreshToken ?? previous?.refreshToken, let expires = reply.expiresIn
    else { throw RegistrationError.unavailable }
    return MicrosoftTokens(
      accessToken: access, refreshToken: refresh,
      expiresAt: now().addingTimeInterval(expires),
      scopes: reply.scope.map { $0.split(separator: " ").map(String.init) } ?? previous?.scopes
        ?? [])
  }

  // A failed request is transient, so the flow opens the saved Inbox offline instead of asking for
  // authorization: the transport reports a request that never left this device as unavailable,
  // and one interrupted later as GmailRequestInterrupted.
  static func transportFailure(_ error: any Error) -> any Error {
    switch error {
    case RegistrationError.unavailable: URLError(.notConnectedToInternet)
    case is GmailRequestInterrupted: URLError(.networkConnectionLost)
    default: error
    }
  }

  // The code from the authorization callback for this request. A refused or cancelled consent is
  // declined; a tenant or account Microsoft does not admit is gmailUnavailable. Microsoft returns
  // the redirect URI with a trailing slash.
  static func authorizationCode(_ callback: URL, state: String, callbackScheme: String) throws
    -> String
  {
    let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let value = { (name: String) in items.first { $0.name == name }?.value }
    guard callback.scheme == callbackScheme, callback.host == "auth",
      ["", "/"].contains(callback.path(percentEncoded: true)),
      callback.port == nil, callback.user == nil, callback.password == nil,
      callback.fragment == nil,
      items.filter({ $0.name == "state" }).count == 1, value("state") == state
    else { throw RegistrationError.unavailable }
    if let error = value("error") {
      switch error {
      case "access_denied": throw RegistrationError.declined
      case "invalid_request", "server_error", "temporarily_unavailable":
        throw RegistrationError.unavailable
      default: throw RegistrationError.gmailUnavailable
      }
    }
    guard items.filter({ $0.name == "code" }).count == 1, let code = value("code"), !code.isEmpty
    else {
      throw RegistrationError.unavailable
    }
    return code
  }

  static func form(_ fields: [String: String]) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return fields.sorted { $0.key < $1.key }.map {
      $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
    }.joined(separator: "&")
  }

  static func randomToken() -> String {
    base64URL(Data(SymmetricKey(size: .bits256).withUnsafeBytes { Array($0) }))
  }

  static func challenge(_ verifier: String) -> String {
    base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
  }

  static func base64URL(_ data: Data) -> String {
    data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_")
      .replacing("=", with: "")
  }
}
