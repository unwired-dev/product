import Foundation

// Microsoft own-mailbox access, including native-only preparation and attachment uploads.
extension RegistrationStore {
  // Only reads of the signed-in person's own mail reach a Microsoft credential: its folders, their
  // own folders, messages and delta rounds, its messages, their search, MIME and attachments, its
  // automatic replies, the one mailbox setting, and its Outlook category list. The path is checked
  // decoded, so an encoded separator cannot add a segment.
  static func graphURL(_ value: String) throws -> URL {
    guard let url = URL(string: value), url.scheme == "https", url.host == "graph.microsoft.com",
      url.port == nil, url.user == nil, url.password == nil, url.fragment == nil,
      url.path.range(
        of:
          #"^/v1\.0/me/(mail[Ff]olders((/[\w=-]+|\('[\w=-]+'\))(/messages(/delta|/[\w=-]+)?|/childFolders)?)?|messages(/[\w=-]+(/\$value|/attachments(/[\w=-]+)?)?)?|mailboxSettings/automaticRepliesSetting|outlook/masterCategories)$"#,
        options: .regularExpression) != nil
    else { throw RegistrationError.unavailable }
    return url
  }

  // One Graph read for a Microsoft connection. Given the operation gate it holds, the read releases
  // it while Microsoft renews its token and while Graph answers. `progress` hears how many bytes of
  // Graph's answer arrived.
  func graph(
    url value: String, connection id: String, address: String, generation expected: String,
    gate: RegistrationOperationGate? = nil, progress: (@Sendable (Int) -> Void)? = nil
  ) async throws -> [String: Any] {
    try await graphCall(
      url: Self.graphURL(value), method: "GET", body: nil, connection: id, address: address,
      generation: expected, gate: gate, progress: progress)
  }

  // Graph's beta importMime: a non-draft message in a folder, from MIME, without sending it. This is
  // the one place the beta API is named, so its v1.0 successor replaces only this address.
  static let graphImportFolders = "https://graph.microsoft.com/beta/me/mailFolders/"

  // A message another connection moved here, imported byte for byte into a folder ID or well-known
  // name. Graph takes the MIME base64 encoded in one request of at most 4 MB.
  func graphImport(
    folder: String, message: Data, connection: String, address: String, generation: String,
    permitted: @escaping @MainActor () -> Bool = { true }, gate: RegistrationOperationGate? = nil
  ) async throws -> [String: Any] {
    guard Self.graphID(folder), !message.isEmpty, message.count <= Self.graphMessageLimit,
      let url = URL(string: Self.graphImportFolders + folder + "/importMime")
    else { throw RegistrationError.unavailable }
    return try await graphCall(
      url: url, method: "POST", body: message.base64EncodedData(), contentType: "text/plain",
      connection: connection, address: address, generation: generation, permitted: permitted,
      gate: gate)
  }

  // Whether the connection's tokens grant Graph's import. Only a work or school account's
  // administrator can grant it, so one without it asks Microsoft at most once per session, by
  // refreshing its tokens without a prompt. A refusal leaves the saved tokens as they were, and a
  // personal account never asks.
  func graphImports(
    connection id: String, address: String, gate: RegistrationOperationGate? = nil
  ) async throws -> Bool {
    let (credential, mailbox) = try connectedMailbox(id)
    guard mailbox.mailProvider == .microsoftGraph, mailbox.address == address,
      verifiedMailboxes.contains(id)
    else { return false }
    let microsoft = try microsoftProvider()
    switch microsoft.importGrant(credential) {
    case .granted: return true
    case .never: return false
    case .askable: guard importGrantRequests.insert(id).inserted else { return false }
    }
    let generation = mailboxGeneration(id)
    guard let identity = try? await outside(gate, { try await microsoft.extendImport(credential) }),
      microsoft.importGrant(identity.credential) == .granted
    else { return false }
    // Keep the new tokens only for the same connection, still holding the tokens they extend.
    guard generation == mailboxGeneration(id), var latest = try load(),
      latest.connection(id)?.credential == credential
    else { return false }
    latest.update(id) { $0.credential = identity.credential }
    try save(latest)
    return true
  }

  // One message's original MIME, byte for byte, of at most 40 MB: the source of a move to another
  // connection. The bytes are never stored or logged.
  func graphSource(
    message: String, connection id: String, address: String, generation expected: String,
    gate: RegistrationOperationGate? = nil
  ) async throws -> Data {
    let result = try await graphCall(
      url: Self.graphURL(Self.graphMessages + "/\(message)/$value"), method: "GET", body: nil,
      connection: id, address: address, generation: expected, gate: gate, raw: true)
    guard result["status"] as? Int == 200, let bytes = result["data"] as? Data,
      !bytes.isEmpty, bytes.count <= 40 * 1024 * 1024
    else { throw PrivateInboxError.unavailable }
    return bytes
  }

  // The one Microsoft write: one message's read state, its Outlook categories, or its move to a
  // well-known folder or a folder ID. This file writes the request, so only identifiers, the read
  // state and category names cross from TypeScript.
  func graphModify(
    message: String, read: Bool?, folder: String?, categories: [String]? = nil,
    connection: String, address: String, generation: String,
    permitted: @escaping @MainActor () -> Bool = { true }, gate: RegistrationOperationGate? = nil
  ) async throws -> [String: Any] {
    func valid(_ value: String) -> Bool {
      value.range(of: #"^[\w=-]{1,512}$"#, options: .regularExpression) != nil
    }
    guard valid(message),
      [read != nil, folder != nil, categories != nil].filter({ $0 }).count == 1,
      folder.map(valid) ?? true, categories?.allSatisfy(Self.categoryName) ?? true,
      let url = URL(
        string: "https://graph.microsoft.com/v1.0/me/messages/\(message)"
          + (folder == nil ? "" : "/move"))
    else { throw RegistrationError.unavailable }
    let body: [String: Any] =
      folder.map { ["destinationId": $0] } ?? categories.map { ["categories": $0] }
      ?? ["isRead": read ?? false]
    return try await graphCall(
      url: url, method: folder == nil ? "PATCH" : "POST",
      body: try JSONSerialization.data(withJSONObject: body), connection: connection,
      address: address, generation: generation, permitted: permitted, gate: gate)
  }

  // An Outlook category name: one line of at most 255 characters. Format characters such as the
  // emoji joiner stay allowed.
  static func categoryName(_ value: String) -> Bool {
    !value.isEmpty && value.count <= 255
      && !value.unicodeScalars.contains {
        [.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
      }
  }

  // The one category list write, in exactly one of three shapes: a new category's `displayName`
  // and `color`, the `color` for the category that `category` names, or that category alone to
  // delete it. The colour is one of Graph's presets.
  func graphChangeCategory(
    change: [String: Any], connection: String, address: String, generation: String
  ) async throws -> [String: Any] {
    let list = "https://graph.microsoft.com/v1.0/me/outlook/masterCategories"
    let color = change["color"] as? String
    let category = change["category"] as? String
    guard color.map({ $0 == "none" || (0...24).map { "preset\($0)" }.contains($0) }) ?? true,
      category.map(Self.graphID) ?? true
    else { throw RegistrationError.unavailable }
    let (url, method, body): (String, String, Data)
    switch (Set(change.keys), change["displayName"] as? String, category, color) {
    case (["displayName", "color"], let name?, nil, let color?) where Self.categoryName(name):
      (url, method) = (list, "POST")
      body = try JSONSerialization.data(withJSONObject: ["displayName": name, "color": color])
    case (["category", "color"], nil, let category?, let color?):
      (url, method) = ("\(list)/\(category)", "PATCH")
      body = try JSONSerialization.data(withJSONObject: ["color": color])
    case (["category"], nil, let category?, nil):
      (url, method, body) = ("\(list)/\(category)", "DELETE", Data())
    default:
      throw RegistrationError.unavailable
    }
    guard let url = URL(string: url) else { throw RegistrationError.unavailable }
    return try await graphCall(
      url: url, method: method, body: body, connection: connection, address: address,
      generation: generation)
  }

  // The automatic-reply fields the read decodes, the only mailbox settings TypeScript may change:
  // text, or a date and time with its time zone.
  static func automaticReplyField(_ field: String, _ value: Any) -> Bool {
    switch field {
    case "status", "externalAudience", "internalReplyMessage", "externalReplyMessage":
      return value is String
    case "scheduledStartDateTime", "scheduledEndDateTime":
      guard let time = value as? [String: Any] else { return false }
      return Set(time.keys) == ["dateTime", "timeZone"] && time.values.allSatisfy { $0 is String }
    default:
      return false
    }
  }

  // The one mailbox settings write: Graph merges `automaticReplies` into the stored automatic
  // replies. This file wraps them, so no other mailbox setting can be written; only the known
  // fields, of at most 1 MiB, cross.
  func graphSaveAutomaticReplies(
    automaticReplies: [String: Any], connection: String, address: String, generation: String
  ) async throws -> [String: Any] {
    guard automaticReplies.allSatisfy({ Self.automaticReplyField($0.key, $0.value) }),
      let body = try? JSONSerialization.data(
        withJSONObject: ["automaticRepliesSetting": automaticReplies]),
      body.count <= 1024 * 1024,
      let url = URL(string: "https://graph.microsoft.com/v1.0/me/mailboxSettings")
    else { throw RegistrationError.unavailable }
    return try await graphCall(
      url: url, method: "PATCH", body: body, connection: connection, address: address,
      generation: generation)
  }

  // Graph's sendMail takes the whole message base64 encoded in one request of at most 4 MB.
  static let graphMessageLimit = 3_000_000
  // Graph attaches a file of at least 3 MB only through an upload session, and a smaller one in one
  // request. Each uploaded range stays under the 4 MB request size, in multiples of 320 KiB.
  static let graphUploadMinimum = 3_000_000
  static let graphUploadRange = 12 * 320 * 1024
  static let graphMessages = "https://graph.microsoft.com/v1.0/me/messages"

  // The one Microsoft send: the message as MIME through Graph's sendMail, which files its copy in
  // Sent Items. Any failure once the request starts may follow Microsoft accepting the message:
  // deliveryUnknown.
  func graphSend(
    segments: [Any], connection: String, address: String, generation: String,
    permitted: @escaping @MainActor () -> Bool = { true }, gate: RegistrationOperationGate? = nil
  )
    async throws -> [String: Any]
  {
    let owner = try mailboxAccount(connection).productAccountId
    let message = try await outgoingMessage(
      segments: segments, owner: owner, limit: Self.graphMessageLimit)
    guard let url = URL(string: "https://graph.microsoft.com/v1.0/me/sendMail") else {
      throw RegistrationError.unavailable
    }
    return try await graphCall(
      url: url, method: "POST", body: message.base64EncodedData(), contentType: "text/plain",
      connection: connection, address: address, generation: generation, sending: true,
      permitted: permitted, gate: gate)
  }

  // Sends the Outlook draft graphPrepare kept, which Graph then files in Sent Items. Any failure once
  // the request starts may follow Microsoft accepting the message: deliveryUnknown.
  func graphSendDraft(
    draft: String, connection: String, address: String, generation: String,
    permitted: @escaping @MainActor () -> Bool = { true }, gate: RegistrationOperationGate? = nil
  )
    async throws -> [String: Any]
  {
    guard Self.graphID(draft), let url = URL(string: "\(Self.graphMessages)/\(draft)/send") else {
      throw RegistrationError.unavailable
    }
    return try await graphCall(
      url: url, method: "POST", body: Data(), connection: connection, address: address,
      generation: generation, sending: true, permitted: permitted, gate: gate)
  }

  private static func graphID(_ value: String) -> Bool {
    value.range(of: #"^[\w=-]{1,512}$"#, options: .regularExpression) != nil
  }

  // Cleanup intent stays in the encrypted Draft document until this complete search succeeds.
  // Requery after deletion rather than advancing an offset through a changing Drafts folder.
  // Given the operation gate it holds, each wait for Microsoft releases it.
  func graphDiscard(
    messageId: String, connection: String, address: String, generation: String,
    gate: RegistrationOperationGate? = nil
  ) async throws -> [String: Any] {
    guard messageId.range(of: #"^[\w.-]{1,200}@[\w.-]{1,200}$"#, options: .regularExpression) != nil
    else {
      throw RegistrationError.unavailable
    }
    var search = URLComponents(
      string: "https://graph.microsoft.com/v1.0/me/mailFolders/drafts/messages")
    search?.queryItems = [
      URLQueryItem(name: "$filter", value: "internetMessageId eq '<\(messageId)>'"),
      URLQueryItem(name: "$select", value: "id"),
    ]
    guard let url = search?.url else { throw RegistrationError.unavailable }
    for _ in 0..<200 {
      let reply = try await graphCall(
        url: url, method: "GET", body: nil, connection: connection,
        address: address, generation: generation, gate: gate)
      guard reply["status"] as? Int == 200 else { return reply }
      guard let body = reply["body"] as? String,
        let json = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
        let found = json["value"] as? [[String: Any]]
      else { throw RegistrationError.unavailable }
      if found.isEmpty {
        // An empty continuation is not proof that all matching drafts were removed.
        guard json["@odata.nextLink"] == nil else { throw RegistrationError.unavailable }
        return ["status": 204, "body": ""]
      }
      for each in found {
        guard let id = each["id"] as? String, Self.graphID(id),
          let target = URL(string: "\(Self.graphMessages)/\(id)")
        else { throw RegistrationError.unavailable }
        let removed = try await graphCall(
          url: target, method: "DELETE", body: Data(),
          connection: connection, address: address, generation: generation, gate: gate)
        guard let status = removed["status"] as? Int, status == 204 || status == 404 else {
          return removed
        }
      }
    }
    throw RegistrationError.unavailable
  }

  // Keeps a message too large for sendMail as an Outlook draft. The drafts an interrupted attempt
  // left under the same Message-ID were never sent and are deleted first. Then the MIME without
  // files is saved, and each named Draft Asset's verified bytes are attached here, so they never
  // cross the bridge. Returns the draft once every file is attached, or the first refused
  // request's answer after deleting the new draft. Nothing here sends, so every failure can be
  // tried again.
  func graphPrepare(
    segments: [Any], messageId: String, files: [Any], connection: String, address: String,
    generation: String, gate: RegistrationOperationGate? = nil
  ) async throws -> [String: Any] {
    let owner = try mailboxAccount(connection).productAccountId
    struct File {
      let id: String
      let digest: String
      let item: [String: Any]
    }
    func matches(_ value: Any?, _ pattern: String) -> String? {
      (value as? String).flatMap {
        $0.range(of: pattern, options: .regularExpression) == nil ? nil : $0
      }
    }
    let attached = try files.map { value in
      let file = value as? [String: Any]
      let asset = file?["asset"] as? [String: Any]
      let contentId = file?["contentId"]
      guard let id = matches(asset?["id"], "^[0-9a-z]{8,64}$"),
        let digest = matches(asset?["digest"], "^[0-9a-f]{64}$"),
        let name = file?["name"] as? String,
        let type = matches(file?["type"], #"^[\w.+-]+/[\w.+-]+$"#),
        contentId == nil || matches(contentId, #"^[\x21-\x7E]{1,255}$"#) != nil
      else { throw RegistrationError.unavailable }
      var item: [String: Any] = ["name": name, "contentType": type, "isInline": contentId != nil]
      item["contentId"] = contentId
      return File(id: id, digest: digest, item: item)
    }
    let message = try await outgoingMessage(
      segments: segments, owner: owner, limit: Self.graphMessageLimit)
    func call(_ url: URL?, _ method: String, _ body: Data?, _ type: String = "application/json")
      async throws -> (Int, [String: Any])
    {
      guard let url else { throw RegistrationError.unavailable }
      let reply = try await graphCall(
        url: url, method: method, body: body, contentType: type, connection: connection,
        address: address, generation: generation, gate: gate)
      return (reply["status"] as? Int ?? 0, reply)
    }
    func json(_ reply: [String: Any]) -> [String: Any]? {
      (reply["body"] as? String).flatMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
      }
    }
    let discarded = try await graphDiscard(
      messageId: messageId, connection: connection,
      address: address, generation: generation, gate: gate)
    guard discarded["status"] as? Int == 204 else { return discarded }
    let (status, created) = try await call(
      URL(string: Self.graphMessages), "POST", message.base64EncodedData(), "text/plain")
    guard status == 201, let draft = json(created)?["id"] as? String, Self.graphID(draft) else {
      return created
    }
    let attachments = "\(Self.graphMessages)/\(draft)/attachments"
    // Attaches one file; returns Graph's answer when it refuses.
    func attach(_ file: File, _ bytes: Data) async throws -> [String: Any]? {
      var item = file.item
      if bytes.count < Self.graphUploadMinimum {
        item["@odata.type"] = "#microsoft.graph.fileAttachment"
        item["contentBytes"] = bytes.base64EncodedString()
        let (status, reply) = try await call(
          URL(string: attachments), "POST",
          try JSONSerialization.data(withJSONObject: item, options: .withoutEscapingSlashes))
        return status == 201 ? nil : reply
      }
      item["attachmentType"] = "file"
      item["size"] = bytes.count
      let (status, reply) = try await call(
        URL(string: attachments + "/createUploadSession"), "POST",
        try JSONSerialization.data(withJSONObject: ["AttachmentItem": item]))
      guard status == 201 else { return reply }
      // The session's URL carries its own authorization, so the Graph token never reaches it.
      guard let value = json(reply)?["uploadUrl"] as? String, let url = URL(string: value),
        url.scheme == "https", url.user == nil, url.password == nil, let host = url.host,
        host.hasSuffix(".office.com") || host.hasSuffix(".office365.com")
      else { throw RegistrationError.unavailable }
      var start = 0
      while start < bytes.count {
        try Task.checkCancellation()
        try await requireTrustedDevice(try mailboxAccount(connection))
        // The wait releases the gate, so the mailbox can go until the request starts.
        let allowed: @MainActor @Sendable () -> Bool = { [self] in
          (try? mailboxAccount(connection))?.productAccountId == owner
            && verifiedMailboxes.contains(connection)
            && mailboxGeneration(connection).uuidString == generation
        }
        guard allowed() else { throw PrivateInboxError.mailboxInvalidated }
        let end = min(start + Self.graphUploadRange, bytes.count)
        let (status, data): (Int, Data)
        do {
          let microsoft = try microsoftProvider()
          (status, data) = try await GmailTransport.$submissionAllowed.withValue(allowed) {
            try await outside(gate) {
              try await microsoft.upload(
                url: url, body: bytes.subdata(in: start..<end),
                range: "bytes \(start)-\(end - 1)/\(bytes.count)")
            }
          }
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          throw RegistrationError.unavailable
        }
        guard (200..<300).contains(status) else {
          return ["status": status, "body": String(decoding: data, as: UTF8.self)]
        }
        // Only the final 201 confirms the attachment; an upload still in progress cannot be sent.
        guard status == (end == bytes.count ? 201 : 200) else {
          throw RegistrationError.unavailable
        }
        start = end
      }
      return nil
    }
    // Best effort: a draft left behind is replaced by the next attempt.
    func discard() async {
      _ = try? await call(URL(string: "\(Self.graphMessages)/\(draft)"), "DELETE", Data())
    }
    do {
      for file in attached {
        let bytes: Data
        do {
          bytes = try await draftAssetBytes(owner: owner, id: file.id, digest: file.digest)
        } catch PrivateInboxError.invalidStore {
          // Bytes that no longer verify against their digest are not sent either.
          throw PrivateInboxError.attachmentMissing
        }
        if let refused = try await attach(file, bytes) {
          await discard()
          return refused
        }
      }
    } catch {
      await discard()
      throw error
    }
    return ["status": 201, "body": #"{"id":"\#(draft)"}"#]
  }

  // Renews the connection's access token. Separate, so that the request that follows, which can
  // outlive the connection, does not keep its saved tokens.
  private func graphToken(
    _ id: String, _ microsoft: any MicrosoftMailProvider, gate: RegistrationOperationGate?,
    current: () -> Bool
  ) async throws -> String {
    let credential = try connectedMailbox(id).0
    let identity: MicrosoftMailIdentity
    do {
      identity = try await outside(gate) {
        try await self.renewedMicrosoft(id, credential: credential)
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch  where !current() {
      // The connection changed while its old credential renewed.
      throw PrivateInboxError.mailboxInvalidated
    } catch RegistrationError.gmailUnavailable {
      throw refused(id)
    } catch {
      throw RegistrationError.unavailable
    }
    try Task.checkCancellation()
    guard current() else { throw PrivateInboxError.mailboxInvalidated }
    // Keep renewed tokens unless the connection changed while they were renewed.
    if identity.credential != credential, var latest = try load(),
      latest.connection(id)?.credential == credential
    {
      latest.update(id) { $0.credential = identity.credential }
      try save(latest)
    }
    return identity.accessToken
  }

  // One Graph request for a Microsoft connection, fenced like a Gmail request: work from before a
  // removal or another verification is stale, and a refused grant asks for authorization again.
  // While `sending`, a failure once the request starts is deliveryUnknown, and Graph's answer is
  // returned whatever changed meanwhile, as the message may already be sent.
  private func graphCall(
    url: URL, method: String, body: Data?, contentType: String = "application/json",
    connection id: String, address: String, generation expected: String, sending: Bool = false,
    permitted: @escaping @MainActor () -> Bool = { true }, gate: RegistrationOperationGate? = nil,
    progress: (@Sendable (Int) -> Void)? = nil, raw: Bool = false
  ) async throws -> [String: Any] {
    let generation = mailboxGeneration(id)
    guard generation.uuidString == expected else { throw PrivateInboxError.mailboxInvalidated }
    _ = try mailboxAccount(id)
    guard verifiedMailboxes.contains(id) else { throw RegistrationError.unavailable }
    let mailbox = try connectedMailbox(id).1
    guard mailbox.mailProvider == .microsoftGraph else { throw RegistrationError.unavailable }
    guard mailbox.address == address else { throw PrivateInboxError.mailboxInvalidated }
    func current() -> Bool {
      generation == mailboxGeneration(id) && verifiedMailboxes.contains(id)
        && (try? connectedMailbox(id))?.1.account == mailbox.account
    }
    // A write requires current device trust; the offline cache preflight cannot authorize it.
    if body != nil {
      let product = try mailboxAccount(id)
      try await requireTrustedDevice(product)
      guard current() else { throw PrivateInboxError.mailboxInvalidated }
    }
    let microsoft = try microsoftProvider()
    let token = try await graphToken(id, microsoft, gate: gate, current: current)
    guard sending || permitted() else { throw PrivateInboxError.mailboxInvalidated }
    let status: Int
    let data: Data
    if sending {
      let product = try mailboxAccount(id)
      try await requireTrustedDevice(product)
      _ = try mailboxAccount(id)
      guard current() else { throw PrivateInboxError.mailboxInvalidated }
      guard permitted(), deliveryAllowed() else { throw RegistrationError.unavailable }
    }
    // A provider write releases the gate, so its owner can lose the mailbox until the request starts.
    let allowed: @MainActor @Sendable () -> Bool = { [self] in
      current() && permitted() && (!sending || deliveryAllowed())
    }
    // A 403 for anything but mail, such as the categories or an import, refuses only that.
    let mail =
      url.path.range(
        of: #"^/v1\.0/me/(mail[Ff]olders|messages)\b"#, options: .regularExpression) != nil
    do {
      let request = {
        try await self.mailReply(
          id, refuses: { status, _ in status == 401 || (status == 403 && mail) }
        ) {
          try await GmailTransport.$progress.withValue(progress) {
            try await microsoft.graph(
              token, url: url, method: method, body: body, contentType: contentType)
          }
        }
      }
      if body != nil {
        (status, data) = try await GmailTransport.$submissionAllowed.withValue(allowed) {
          try await outside(gate, request)
        }
      } else {
        (status, data) = try await outside(gate, request)
      }
    } catch RegistrationError.unavailable where sending {
      // It never left this device, so it is safe to try again.
      throw RegistrationError.unavailable
    } catch  where sending {
      throw PrivateInboxError.deliveryUnknown
    } catch RegistrationError.unavailable where body != nil && !allowed() {
      throw PrivateInboxError.mailboxInvalidated
    } catch is GmailRequestInterrupted {
      throw RegistrationError.unavailable
    }
    guard sending || current() else { throw PrivateInboxError.mailboxInvalidated }
    if raw { return ["status": status, "data": data] }
    return ["status": status, "body": String(decoding: data, as: UTF8.self)]
  }
}
