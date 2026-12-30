import Foundation

@MainActor enum RegistrationBackend {
  // The deployment's HTTP actions live on its .convex.site host.
  private static func site(_ base: URL, path: String) throws -> URL {
    guard let url = ConvexURL.site(base, path: path) else { throw RegistrationError.unavailable }
    return url
  }

  // The deployment's Convex HTTP API for functions, or one of its HTTP action routes. The same
  // transport serves TypeScript's credentialed calls, the vault's own proof-carrying calls and
  // native Draft sync.
  static func send(base: URL, _ request: BackendRequest) async throws -> (Int, Data) {
    try await BackendHTTP.send(urlRequest(base: base, request))
  }

  static func urlRequest(base: URL, _ request: BackendRequest) throws -> URLRequest {
    var urlRequest: URLRequest
    var body = request.args
    switch request.endpoint {
    case .action where request.path.hasPrefix("/"):
      urlRequest = URLRequest(url: try site(base, path: request.path))
      // Convex exchanges and revokes an Apple authorization code with the client that issued it.
      if body["authorizationCode"] != nil { body["appleClientId"] = Bundle.main.bundleIdentifier }
    case .query, .mutation, .action:
      urlRequest = URLRequest(url: base.appending(path: "api/" + request.endpoint.rawValue))
      body = ["path": request.path, "args": request.args, "format": "json"]
    }
    urlRequest.httpMethod = "POST"
    urlRequest.timeoutInterval = 30
    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let identity = request.identity {
      urlRequest.setValue("Bearer " + identity.idToken, forHTTPHeaderField: "Authorization")
    }
    urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
    return urlRequest
  }

  static func mutation<Value: Decodable>(
    base: URL, identity: ProductSignInIdentity?, path: String, args: [String: Any],
    function: String = "mutation"
  ) async throws -> Value {
    guard
      let value: Value = try await optionalResult(
        base: base, identity: identity, path: path, args: args, function: function)
    else { throw RegistrationError.unavailable }
    return value
  }

  // A successful null result is nil. Without an identity, only functions that take the Trusted
  // Device credential as their proof can succeed.
  private static func optionalResult<Value: Decodable>(
    base: URL, identity: ProductSignInIdentity?, path: String, args: [String: Any],
    function: String = "mutation"
  ) async throws -> Value? {
    let (status, data) = try await send(
      base: base,
      BackendRequest(
        endpoint: function == "query" ? .query : .mutation, path: path, args: args,
        identity: identity))
    return try decode(status: status, data: data, path: path)
  }

  static func decode<Value: Decodable>(status: Int, data: Data, path: String) throws -> Value? {
    // Application errors carry a code in errorData whatever the HTTP status.
    guard let result = try? JSONDecoder().decode(ConvexEnvelope<Value>.self, from: data) else {
      throw RegistrationError.unavailable
    }
    if result.status == "success", status == 200 {
      return result.value
    }
    if result.status == "error",
      path == "productSync:putEncryptedPayloadIfUnchanged"
        || path == "productSync:putEncryptedPayloadsAtomically",
      let code = result.errorData?.code, let refusal = ProductSyncWriteFailure(rawValue: code)
    {
      throw refusal
    }
    guard result.status == "error" else { throw RegistrationError.unavailable }
    throw result.errorData.flatMap { RegistrationStore.backendErrors[$0.code] }
      ?? RegistrationError.unavailable
  }

  static func connect(
    base: URL, identity: ProductSignInIdentity, deviceIdentifier: String,
    previous: ProductRegistrationReceipt?
  ) async throws -> ProductRegistrationReceipt {
    #if os(iOS)
      let platform = "ios"
    #else
      let platform = "macos"
    #endif
    let reply: ConnectReply = try await mutation(
      base: base, identity: identity, path: "productAccount:connect",
      args: ProductRegistrationReceipt.connectArguments(
        deviceIdentifier: deviceIdentifier, platform: platform, previous: previous))
    if let providers = reply.signInProviders {
      guard providers.contains(identity.provider), Set(providers).count == providers.count
      else { throw RegistrationError.invalidIdentity }
    }
    return try ProductRegistrationReceipt(connected: reply)
  }

  // Native Draft sync's Product Sync calls; each carries the device proof, and Convex sees only
  // opaque payloads.
  static func productSync(base: URL) -> ProductSyncBackend {
    // Payload calls also present the Mail Profile capability (`mailProfileCapabilityVersion` in
    // @private-email/contracts/productSync); Convex refuses calls without it once Profiles exist.
    func payloadProof(_ product: ProductRegistrationReceipt) -> [String: Any] {
      RegistrationStore.proof(product).merging(["mailProfileCapability": 1]) { $1 }
    }
    func json(_ payload: EncryptedPayload) throws -> Any {
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload))
    }
    return ProductSyncBackend(
      list: { identity, product, prefix in
        struct Page: Decodable {
          let page: [StoredPayload]
          let isDone: Bool
          let continueCursor: String
        }
        // Convex serves at most 100 records per page; read every page for a complete set.
        var records: [StoredPayload] = []
        var cursor: Any = NSNull()
        while true {
          let page: Page = try await mutation(
            base: base, identity: identity,
            path: "productSync:listEncryptedPayloadsForTrustedDevice",
            args: payloadProof(product).merging([
              "payloadIdentifierPrefix": prefix,
              "paginationOpts": ["cursor": cursor, "numItems": 100],
            ]) { $1 },
            function: "query")
          records += page.page
          if page.isDone { return records }
          cursor = page.continueCursor
        }
      },
      put: { identity, product, identifier, payload, expectedUpdatedAt in
        var args = payloadProof(product)
        args["payloadIdentifier"] = identifier
        args["encryptedPayload"] = try json(payload)
        if let expectedUpdatedAt { args["expectedUpdatedAt"] = expectedUpdatedAt }
        return try await mutation(
          base: base, identity: identity, path: "productSync:putEncryptedPayloadIfUnchanged",
          args: args)
      },
      get: { identity, product, identifier in
        try await optionalResult(
          base: base, identity: identity, path: "productSync:getEncryptedPayloadForTrustedDevice",
          args: payloadProof(product).merging(["payloadIdentifier": identifier]) { $1 },
          function: "query")
      },
      getForNotification: { product, identifier in
        try await optionalResult(
          base: base, identity: nil, path: "productSync:getNotificationPayload",
          args: RegistrationStore.proof(product).merging([
            "productAccountId": product.productAccountId, "payloadIdentifier": identifier,
          ]) { $1 },
          function: "query")
      },
      getAll: { identity, product, identifiers in
        try await mutation(
          base: base, identity: identity, path: "productSync:getEncryptedPayloadsForTrustedDevice",
          args: payloadProof(product).merging(["payloadIdentifiers": identifiers]) { $1 },
          function: "query")
      },
      claimDelivery: { product, identifier in
        struct Response: Decodable { let claimed: Bool }
        let response: Response = try await mutation(
          base: base, identity: nil, path: "draftDelivery:claim",
          args: RegistrationStore.proof(product).merging([
            "productAccountId": product.productAccountId, "claimIdentifier": identifier,
          ]) { $1 })
        return response.claimed
      })
  }
}
