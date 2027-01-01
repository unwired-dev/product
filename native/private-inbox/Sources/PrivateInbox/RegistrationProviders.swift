import AuthenticationServices
import Foundation
import GoogleSignIn

#if os(iOS)
  import UIKit
#else
  import AppKit
#endif

typealias RegistrationWindow = @MainActor () -> ASPresentationAnchor?

extension PrivateInboxStore {
  fileprivate static func applicationCache(_ identifier: String) -> PrivateInboxStore {
    PrivateInboxStore(
      directory: URL.applicationSupportDirectory.appending(path: identifier).appending(
        path: "PrivateInbox"),
      service: identifier + ".private-inbox")
  }

  @MainActor static func applicationStore(runtime: Runtime = .bridge) async throws
    -> PrivateInboxStore
  {
    guard let bundle = Bundle.main.bundleIdentifier else { throw PrivateInboxError.unavailable }
    let identifier = runtime == .swift ? SessionVault.storageIdentifier(bundle) : bundle
    var staging = Staging.application
    staging.other = applicationCache(identifier == bundle ? bundle + ".swift" : bundle)
    let selected = runtime == .bridge || SessionVault.choice != nil
    return try await acquire(
      runtime, staging: staging,
      // Both installations share temporary files and notifications, so one Mac process owns both.
      owner: applicationCache(bundle),
      acknowledgedRemoval: {
        // An unreadable choice permits only the staging cleanup preceding this check.
        guard selected else { throw SessionVault.OpeningError.keychain }
        let keys = DeviceKeychain(service: identifier + ".google-registration")
        #if os(macOS)
          // Another process can have owned the installation since this one last read it.
          keys.forget()
          // Only the owner of the installation reads its registration, so a Keychain failure is
          // first known here.
          if runtime == .swift {
            // Another process can have saved the choice before this one took the lock.
            let choice = DeviceKeychain(service: bundle + ".swift-storage")
            guard let separate = SessionVault.readChoice(choice) else {
              throw SessionVault.OpeningError.keychain
            }
            guard separate == (identifier != bundle) else {
              throw SessionVault.OpeningError.choiceChanged
            }
            do { _ = try keys.read("registration") } catch {
              throw SessionVault.OpeningError.keychain
            }
          }
        #endif
        #if UNWIRED_REGISTRATION_MOCK
          let deployment = "https://synthetic.example.invalid"
          let clientID = "synthetic-client"
        #else
          // The standalone Inbox fixture has no registration configuration.
          guard
            let deployment = Bundle.main.object(forInfoDictionaryKey: "UnwiredConvexURL")
              as? String,
            let clientID = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String
          else { return false }
        #endif
        return try RegistrationStore.load(
          keys: keys, deployment: deployment, clientID: clientID, requireCompatible: true
        )?.accountRemoval?.acknowledged == true
      }
    ) { applicationCache(identifier) }
  }
}

extension SessionVault {
  private static var shared: SessionVault?

  // The host and OAuth audience never change. Only the private directory and Keychain
  // services use the separate name, and the bridge always keeps its original name.
  private static var separate = false

  fileprivate static func storageIdentifier(_ bundle: String) -> String {
    separate ? bundle + ".swift" : bundle
  }

  private static var opening = 0
  private static var settling: [CheckedContinuation<Void, Never>] = []
  private static var selecting = false
  fileprivate static var choice: DeviceKeychain?

  /// Whether `separate` holds until exit. Until a Mac process opens an installation, another one
  /// can still save the choice.
  private static var settled: Bool {
    #if os(iOS)
      choice != nil
    #else
      choice != nil && (separate || !PrivateInboxStore.unopened)
    #endif
  }

  public static var canSeparate: Bool {
    guard choice != nil, !separate, shared == nil, PrivateInboxStore.unopened else { return false }
    do {
      try takeOriginal()?.close()
      return true
    } catch { return false }
  }

  /// On Mac, fails while another copy runs, which is no reason to leave its storage for good.
  /// iOS has no lock to return.
  private static func takeOriginal() throws -> FileHandle? {
    guard let bundle = Bundle.main.bundleIdentifier else { throw PrivateInboxError.unavailable }
    return try PrivateInboxStore.applicationCache(bundle).takeOwnership()
  }

  /// The person confirmed that existing drafts and pending sends must remain in place.
  public static func useSeparateStorage() async throws {
    // An activation or a push can be opening the installation behind the confirmation.
    while opening > 0 { await withCheckedContinuation { settling.append($0) } }
    #if os(iOS)
      guard UIApplication.shared.isProtectedDataAvailable else { throw PrivateInboxError.locked }
    #endif
    guard canSeparate, let choice, !selecting
    else { throw PrivateInboxError.unavailable }
    selecting = true
    defer { selecting = false }
    let lock = try takeOriginal()
    defer { try? lock?.close() }
    try await saveChoice(choice)
    separate = true
  }

  @concurrent nonisolated private static func saveChoice(_ keys: DeviceKeychain) async throws {
    do { try keys.insert(Data([1]), account: "separate") } catch {
      // Another Mac process can have saved the same choice.
      guard await savedChoice(keys) == true else { throw OpeningError.keychain }
    }
  }

  @concurrent nonisolated private static func savedChoice(_ keys: DeviceKeychain) async -> Bool? {
    #if os(iOS)
      await keys.warm()
    #endif
    return readChoice(keys)
  }

  /// Nil when the choice cannot be read.
  nonisolated fileprivate static func readChoice(_ keys: DeviceKeychain) -> Bool? {
    do {
      #if os(iOS)
        let saved = try keys.read("separate")
      #else
        // Skip this process's copy, which misses what another process saved.
        let saved = try keys.items.store.read(service: keys.service, account: "separate")
      #endif
      guard let saved else { return false }
      return saved == Data([1]) ? true : nil
    } catch { return nil }
  }

  public enum OpeningError: Error { case keychain, choiceChanged }

  #if os(iOS)
    @concurrent nonisolated private static func registered(_ name: String) async throws -> Bool {
      let keys = DeviceKeychain(service: name + ".google-registration")
      await keys.warm()
      return try keys.read("registration") != nil
    }
  #endif

  public static func application(
    window: @escaping @MainActor () -> ASPresentationAnchor?,
    signedOut: () -> Void = {},
    withdrawNotifications: @escaping @MainActor (String?) -> Void
  ) async throws -> SessionVault {
    guard let bundle = Bundle.main.bundleIdentifier else { throw RegistrationError.unavailable }
    guard !selecting else { throw OpeningError.keychain }
    opening += 1
    defer {
      opening -= 1
      if opening == 0 {
        for continuation in settling { continuation.resume() }
        settling = []
      }
    }
    if !settled {
      let keys = DeviceKeychain(service: bundle + ".swift-storage")
      let saved = await savedChoice(keys)
      // Another open can have started meanwhile with the earlier choice.
      if !settled {
        // Without a choice, still run the serialized cleanup below. No registration may be read.
        choice = saved == nil ? nil : keys
        separate = saved ?? false
      }
    }
    #if os(iOS)
      // Even if this read fails, acquisition must clear abandoned plaintext and retry the
      // strict registration check before any access to mail.
      let present = choice == nil ? nil : try? await registered(storageIdentifier(bundle))
      if present == false {
        // Expo can schedule reminders during a rollback. A signed-out installation
        // has no notification reconciler and owns no reminders to preserve.
        if separate { withdrawNotifications(nil) }
        signedOut()
      }
    #endif
    let cache: PrivateInboxStore
    do { cache = try await PrivateInboxStore.applicationStore(runtime: .swift) } catch {
      if error as? OpeningError == .choiceChanged {
        return try await application(
          window: window, signedOut: signedOut, withdrawNotifications: withdrawNotifications)
      }
      #if os(iOS)
        guard present != nil else { throw OpeningError.keychain }
      #endif
      throw error
    }
    if let shared { return shared }
    #if os(macOS)
      // Another process may still own this installation until acquisition succeeds.
      await DeviceKeychain(service: storageIdentifier(bundle) + ".google-registration").warm()
      if let shared { return shared }
    #endif
    let store = try RegistrationStore.application(
      mailCache: cache, storage: storageIdentifier(bundle), presentation: window)
    store.stopErrorReporting = { try ErrorReportingRuntime.shared.disableForAccountRemoval() }
    store.reportFailure = { ErrorReportingRuntime.shared.record(.operation) }
    store.withdrawNotifications = withdrawNotifications
    #if os(macOS)
      // An earlier build can have left notifications for the original account.
      if separate, try store.load() == nil { withdrawNotifications(nil) }
    #endif
    let vault = SessionVault(store)
    shared = vault
    return vault
  }

  public static func handleGoogleRedirect(_ url: URL) -> Bool {
    guard let client = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String,
      acceptsGoogleRedirect(url, client: client)
    else { return false }
    return GIDSignIn.sharedInstance.handle(url)
  }

  static func acceptsGoogleRedirect(_ url: URL, client: String) -> Bool {
    guard client.hasSuffix(".apps.googleusercontent.com"),
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return false }
    let scheme = client.components(separatedBy: ".").reversed().joined(separator: ".")
    return parts.scheme?.lowercased() == scheme.lowercased() && parts.host == nil
      && parts.percentEncodedPath == "/oauth2callback" && parts.fragment == nil
  }
}

extension RegistrationStore {
  static func foregroundWindow() -> ASPresentationAnchor? {
    #if os(iOS)
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }?.windows.first { $0.isKeyWindow }
    #else
      NSApp.keyWindow
    #endif
  }

  static func application(
    mailCache: PrivateInboxStore?, storage: String? = nil,
    presentation: @escaping RegistrationWindow = foregroundWindow
  ) throws -> RegistrationStore {
    guard let bundle = Bundle.main.bundleIdentifier,
      let clientID = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String,
      clientID.hasSuffix(".apps.googleusercontent.com"),
      let deployment = Bundle.main.object(forInfoDictionaryKey: "UnwiredConvexURL") as? String,
      let base = URL(string: deployment), base.scheme == "https", base.host != nil,
      base.user == nil, base.password == nil, base.query == nil, base.fragment == nil
    else { throw RegistrationError.unavailable }
    // Microsoft mail needs the public-client application registered for this redirect scheme.
    let microsoftClientID =
      Bundle.main.object(forInfoDictionaryKey: "UnwiredMicrosoftClientID") as? String ?? ""
    let authentication = MicrosoftAuthentication(presentation: presentation)
    let identifier = storage ?? bundle
    let store = RegistrationStore(
      keys: DeviceKeychain(service: identifier + ".google-registration"),
      profileNotificationKey: identifier == bundle
        ? notificationProfilesOffKey : notificationProfilesOffKey + ".swift",
      deployment: deployment, clientID: clientID,
      provider: NativeGoogleRegistrationProvider(clientID: clientID, presentation: presentation),
      apple: NativeAppleRegistrationProvider(audience: bundle, presentation: presentation),
      microsoft: microsoftClientID.isEmpty
        ? nil
        : GraphMailProvider(
          clientID: microsoftClientID, callbackScheme: "msauth." + bundle,
          authenticate: { try await authentication.authenticate($0, callbackScheme: $1) }),
      productSync: RegistrationBackend.productSync(base: base),
      deviceRevoked: { product in
        try await RegistrationBackend.mutation(
          base: base, identity: nil, path: "productAccount:isTrustedDeviceRevoked",
          args: [
            "productAccountId": product.productAccountId,
            "trustedDeviceId": product.trustedDeviceId,
            "trustedDeviceCredential": product.trustedDeviceCredential,
          ], function: "query")
      },
      transport: { request in try await RegistrationBackend.send(base: base, request) },
      mailCache: mailCache,
      connect: { identity, deviceIdentifier, previous in
        try await RegistrationBackend.connect(
          base: base, identity: identity, deviceIdentifier: deviceIdentifier,
          previous: previous)
      })
    // A deployment change or newer receipt cannot be treated as a first sign-in.
    _ = try store.load(requireCompatible: true)
    return store
  }
}

@MainActor final class NativeGoogleRegistrationProvider: GoogleRegistrationProvider {
  let clientID: String
  private let mailSession = URLSession(configuration: .ephemeral)
  let presentation: RegistrationWindow
  init(clientID: String, presentation: @escaping RegistrationWindow) {
    self.clientID = clientID
    self.presentation = presentation
  }

  func identity(_ user: GIDGoogleUser, nonce: String? = nil) throws -> GoogleRegistrationIdentity {
    guard let subject = user.userID, let token = user.idToken?.tokenString else {
      throw RegistrationError.invalidIdentity
    }
    let claims = try IdentityTokenClaims.validate(
      token, issuers: IdentityTokenClaims.google, audience: clientID, subject: subject, nonce: nonce
    )
    return GoogleRegistrationIdentity(
      subject: subject,
      credential: try NSKeyedArchiver.archivedData(
        withRootObject: user, requiringSecureCoding: true),
      idToken: token, accessToken: user.accessToken.tokenString,
      scopes: Set(user.grantedScopes ?? []), tokenExpiresAt: claims.exp)
  }

  func signIn(mail: Bool, hint: String?, settings: Bool) async throws -> GoogleRegistrationIdentity
  {
    try await signIn(
      hint: hint,
      scopes: (mail ? [RegistrationStore.gmailScope] : [])
        + (settings ? [RegistrationStore.gmailSettingsScope] : []))
  }

  func signInCalendar(hint: String?) async throws -> GoogleRegistrationIdentity {
    try await signIn(hint: hint, scopes: RegistrationStore.calendarScopes.sorted())
  }

  private func signIn(hint: String?, scopes: [String]) async throws -> GoogleRegistrationIdentity {
    GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
    let nonce = UUID().uuidString + UUID().uuidString
    // The SDK's transient cache is cleared after copying into our device-only Keychain.
    defer { GIDSignIn.sharedInstance.signOut() }
    let result: GIDSignInResult
    do {
      guard let window = presentation() else { throw RegistrationError.unavailable }
      #if os(iOS)
        guard var presenter = window.rootViewController else { throw RegistrationError.unavailable }
        while let presented = presenter.presentedViewController { presenter = presented }
        result = try await GIDSignIn.sharedInstance.signIn(
          withPresenting: presenter, hint: hint, additionalScopes: scopes, nonce: nonce)
      #else
        result = try await GIDSignIn.sharedInstance.signIn(
          withPresenting: window, hint: hint, additionalScopes: scopes, nonce: nonce)
      #endif
    } catch {
      let failure = error as NSError
      if failure.domain == kGIDSignInErrorDomain
        && failure.code == GIDSignInError.canceled.rawValue
      {
        throw RegistrationError.cancelled
      }
      throw error
    }
    return try identity(result.user, nonce: nonce)
  }

  func refresh(_ credential: Data) async throws -> GoogleRegistrationIdentity {
    guard
      let user = try NSKeyedUnarchiver.unarchivedObject(
        ofClass: GIDGoogleUser.self, from: credential)
    else {
      throw RegistrationError.invalidIdentity
    }
    let refreshed = try await user.refreshTokensIfNeeded()
    return try identity(refreshed)
  }

  func verifyGmail(_ identity: GoogleRegistrationIdentity) async throws -> GmailRegistrationReceipt
  {
    let address: String
    do {
      address = try await GmailTransport.profileAddress(
        token: identity.accessToken, session: mailSession)
    } catch let error as URLError where error.code == .cancelled {
      throw CancellationError()
    } catch is CancellationError {
      throw CancellationError()
    } catch  where RegistrationStore.transientMailboxFailure(error) {
      throw error
    } catch {
      throw RegistrationError.gmailUnavailable
    }
    return GmailRegistrationReceipt(subject: identity.subject, address: address)
  }

  func gmail(
    _ identity: GoogleRegistrationIdentity, url: URL, body: Data?, contentType: String,
    method: String
  ) async throws -> (Int, Data) {
    try await GmailTransport.send(
      token: identity.accessToken, url: url, body: body, session: mailSession,
      contentType: contentType, method: method)
  }
}
