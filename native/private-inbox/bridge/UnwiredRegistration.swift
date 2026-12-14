import CryptoKit
import Foundation
import GoogleSignIn
import React
import os

#if os(iOS)
  import UIKit
#else
  import AppKit
#endif

#if os(macOS)
  // AppKit has no expiring pasteboard item, so the app clears the copied key itself: after two
  // minutes, counted through sleep, or when it quits first. A copy made since then is left alone.
  // `org.nspasteboard.ConcealedType` asks clipboard managers to keep no copy of their own; it is
  // published with the key, so none reads the key without it.
  @MainActor private enum RecoveryKeyPasteboard {
    static func copy(_ key: String) -> Bool {
      let pasteboard = NSPasteboard.general
      let copied = pasteboard.prepareForNewContents(with: .currentHostOnly)
      let item = NSPasteboardItem()
      item.setString(key, forType: .string)
      item.setString("", forType: .init("org.nspasteboard.ConcealedType"))
      let written = pasteboard.writeObjects([item])
      let clear = {
        if pasteboard.changeCount == copied { pasteboard.clearContents() }
      }
      let quitting = NotificationCenter.default.addObserver(
        forName: NSApplication.willTerminateNotification, object: nil, queue: .main
      ) { _ in MainActor.assumeIsolated(clear) }
      DispatchQueue.main.asyncAfter(wallDeadline: .now() + 120) {
        NotificationCenter.default.removeObserver(quitting)
        clear()
      }
      return written
    }
  }

  // The page carries no date or page number, also when the person's print settings add them.
  private final class RecoveryKeyPage: NSTextView {
    override var pageHeader: NSAttributedString { NSAttributedString() }
    override var pageFooter: NSAttributedString { NSAttributedString() }
  }

  @MainActor private final class RecoveryKeyPrint: NSObject {
    // `runModal` does not retain its delegate, and each window may have a panel open.
    private static var open: Set<RecoveryKeyPrint> = []
    private let ended: () -> Void
    private init(ended: @escaping () -> Void) { self.ended = ended }

    static func present(
      _ contents: String, from origin: PresentationOrigin, ended: @escaping () -> Void
    ) -> Bool {
      guard let window = origin.window, window.isVisible, window.attachedSheet == nil
      else { return false }
      let info = NSPrintInfo.shared.copy() as! NSPrintInfo
      info.horizontalPagination = .fit
      info.verticalPagination = .fit
      info.isVerticallyCentered = false
      // The width between the margins and a size that keeps the key's line whole.
      let width = info.paperSize.width - info.leftMargin - info.rightMargin
      let page = RecoveryKeyPage(frame: NSRect(x: 0, y: 0, width: width, height: 1))
      page.string = contents
      page.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
      page.appearance = NSAppearance(named: .aqua)
      page.sizeToFit()
      let operation = NSPrintOperation(view: page, printInfo: info)
      // The heading names the job and a PDF saved from the panel.
      operation.jobTitle = contents.components(separatedBy: "\n")[0]
      let delegate = RecoveryKeyPrint(ended: ended)
      open.insert(delegate)
      operation.runModal(
        for: window, delegate: delegate,
        didRun: #selector(printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
      return true
    }

    @objc private func printOperationDidRun(
      _ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?
    ) {
      Self.open.remove(self)
      ended()
    }
  }
#endif

@MainActor final class NativeGoogleRegistrationProvider: GoogleRegistrationProvider {
  let clientID: String
  private let mailSession = URLSession(configuration: .ephemeral)
  init(clientID: String) { self.clientID = clientID }

  func identity(_ user: GIDGoogleUser, nonce: String? = nil) throws -> GoogleRegistrationIdentity {
    guard let subject = user.userID, let token = user.idToken?.tokenString else {
      throw RegistrationError.invalidIdentity
    }
    try IdentityTokenClaims.validate(
      token, issuers: IdentityTokenClaims.google, audience: clientID, subject: subject, nonce: nonce
    )
    return GoogleRegistrationIdentity(
      subject: subject,
      credential: try NSKeyedArchiver.archivedData(
        withRootObject: user, requiringSecureCoding: true),
      idToken: token, accessToken: user.accessToken.tokenString,
      scopes: Set(user.grantedScopes ?? []))
  }

  func signIn(mail: Bool, hint: String?, settings: Bool) async throws -> GoogleRegistrationIdentity {
    GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
    let nonce = UUID().uuidString + UUID().uuidString
    let scopes =
      (mail ? [RegistrationStore.gmailScope] : [])
      + (settings ? [RegistrationStore.gmailSettingsScope] : [])
    // The SDK's transient cache is cleared after copying into our device-only Keychain.
    defer { GIDSignIn.sharedInstance.signOut() }
    let result: GIDSignInResult
    do {
      #if os(iOS)
        guard
          let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.windows.first(where: {
              $0.isKeyWindow
            }),
          var presenter = window.rootViewController
        else { throw RegistrationError.unavailable }
        while let presented = presenter.presentedViewController { presenter = presented }
        result = try await GIDSignIn.sharedInstance.signIn(
          withPresenting: presenter, hint: hint, additionalScopes: scopes, nonce: nonce)
      #else
        guard let window = NSApp.keyWindow else { throw RegistrationError.unavailable }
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

@objc(UnwiredRegistration)
final class UnwiredRegistration: RCTEventEmitter {
  private static let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "dev.unwired.mail", category: "registration")
  @MainActor private static let operations = RegistrationOperationGate()
  @MainActor private static var sharedStore: RegistrationStore?
  @MainActor private static var reads: [String: Task<Void, Never>] = [:]
  @MainActor private static var remoteLoads: [String: RemoteLoad] = [:]
  private final class RemoteLoad {
    let budget = RemoteContentBudget()
    var requests: [String: Task<Void, Never>] = [:]
  }
  // Save to Files stages Recovery Key files here. Each launch removes any that an app ended with
  // the picker open left behind, since the system purges temporary files only when it chooses.
  static let recoveryKeyExports = FileManager.default.temporaryDirectory
    .appendingPathComponent("RecoveryKeyExports", isDirectory: true)
  // The same for the reader's Export as PDF….
  static let messagePDFExports = FileManager.default.temporaryDirectory
    .appendingPathComponent("MessagePDFExports", isDirectory: true)

  // React Native runs this module's methods here, so it counts listeners here; events are sent
  // here too.
  private let queue = DispatchQueue(label: "dev.unwired.registration")
  override var methodQueue: DispatchQueue! { queue }
  // Whether JavaScript listens for events; read and written on `queue`.
  private var listening = false

  override init() {
    super.init()
    try? FileManager.default.removeItem(at: Self.recoveryKeyExports)
    try? FileManager.default.removeItem(at: Self.messagePDFExports)
    #if os(iOS)
      // expo-print's rendered PDFs, which Export as PDF… alone makes and removes once staged.
      try? FileManager.default.removeItem(
        at: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
          .appendingPathComponent("Print", isDirectory: true))
    #endif
  }

  @MainActor private func store() async throws -> RegistrationStore {
    if let store = Self.sharedStore { return store }
    #if UNWIRED_REGISTRATION_MOCK
      let store = try syntheticRegistrationStore(mailCache: try await Self.launchMailCache())
      SyntheticDraftSaveFailure.observe()
      SyntheticDraftImportHold.observe()
      store.stopErrorReporting = { try ErrorReportingRuntime.shared.disableForAccountRemoval() }
      store.withdrawNotifications = { UnwiredNotifications.withdraw($0) }
      Self.sharedStore = store
      return store
    #else
      guard let bundle = Bundle.main.bundleIdentifier,
        let clientID = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String,
        clientID.hasSuffix(".apps.googleusercontent.com"),
        let deployment = Bundle.main.object(forInfoDictionaryKey: "UnwiredConvexURL") as? String,
        let base = URL(string: deployment), base.scheme == "https", base.host != nil,
        base.user == nil, base.password == nil, base.query == nil, base.fragment == nil
      else { throw RegistrationError.unavailable }
      // Microsoft mail needs the public-client application registered for this redirect scheme.
      let microsoftClientID = Self.microsoftClientID
      let authentication = MicrosoftAuthentication()
      let store = RegistrationStore(
        keys: DeviceKeychain(service: bundle + ".google-registration"),
        deployment: deployment, clientID: clientID,
        provider: NativeGoogleRegistrationProvider(clientID: clientID),
        apple: NativeAppleRegistrationProvider(audience: bundle),
        microsoft: microsoftClientID.isEmpty
          ? nil
          : GraphMailProvider(
            clientID: microsoftClientID, callbackScheme: "msauth." + bundle,
            authenticate: { try await authentication.authenticate($0, callbackScheme: $1) }),
        productSync: Self.productSync(base: base),
        deviceRevoked: { product in
          try await Self.mutation(
            base: base, identity: nil, path: "productAccount:isTrustedDeviceRevoked",
            args: [
              "productAccountId": product.productAccountId,
              "trustedDeviceId": product.trustedDeviceId,
              "trustedDeviceCredential": product.trustedDeviceCredential,
            ], function: "query")
        },
        transport: { request in try await Self.send(base: base, request) },
        mailCache: try await Self.launchMailCache(),
        connect: { identity, deviceIdentifier, previous in
          try await Self.connect(
            base: base, identity: identity, deviceIdentifier: deviceIdentifier,
            previous: previous)
        })
      store.stopErrorReporting = { try ErrorReportingRuntime.shared.disableForAccountRemoval() }
      store.withdrawNotifications = { UnwiredNotifications.withdraw($0) }
      Self.sharedStore = store
      return store
    #endif
  }

  // The mailbox cache for this process. Downloaded Attachments from an earlier process have no
  // reader left, so they are removed before any Inbox opens.
  @MainActor private static func launchMailCache() async throws -> PrivateInboxStore? {
    let cache = try? PrivateInboxStore.applicationStore()
    if let cache {
      try await cache.perform { try $0.removeAttachments() }
    }
    // Picked files an earlier process did not import have no Draft left to add them to.
    try? FileManager.default.removeItem(at: RegistrationStore.pickedDraftFiles)
    return cache
  }

  // The deployment's HTTP actions live on its .convex.site host.
  private static func site(_ base: URL, path: String) throws -> URL {
    guard let url = ConvexURL.site(base, path: path) else { throw RegistrationError.unavailable }
    return url
  }

  // The deployment's Convex HTTP API for functions, or one of its HTTP action routes. The same
  // transport serves TypeScript's credentialed calls, the vault's own proof-carrying calls and
  // native Draft sync.
  @MainActor static func send(base: URL, _ request: BackendRequest) async throws -> (Int, Data) {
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
    return try await BackendHTTP.send(urlRequest)
  }

  @MainActor private static func mutation<Value: Decodable>(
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
  @MainActor private static func optionalResult<Value: Decodable>(
    base: URL, identity: ProductSignInIdentity?, path: String, args: [String: Any],
    function: String = "mutation"
  ) async throws -> Value? {
    let (status, data) = try await send(
      base: base,
      BackendRequest(
        endpoint: function == "query" ? .query : .mutation, path: path, args: args,
        identity: identity))
    // Application errors carry a code in errorData whatever the HTTP status.
    guard let result = try? JSONDecoder().decode(ConvexEnvelope<Value>.self, from: data) else {
      throw RegistrationError.unavailable
    }
    if result.status == "success", status == 200 {
      return result.value
    }
    if result.status == "error", path == "productSync:putEncryptedPayloadIfUnchanged",
      let code = result.errorData?.code, let refusal = ProductSyncWriteFailure(rawValue: code)
    {
      throw refusal
    }
    throw result.errorData.flatMap { RegistrationStore.backendErrors[$0.code] }
      ?? RegistrationError.unavailable
  }

  @MainActor private static func connect(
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
    return try ProductRegistrationReceipt(connected: reply)
  }

  func perform(
    _ name: String, _ resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock,
    operation: @escaping @MainActor (RegistrationStore) async throws -> Any
  ) {
    Task { @MainActor in await self.settle(name, resolve, reject: reject, operation: operation) }
  }

  @MainActor private func settle(
    _ name: String, _ resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock,
    operation: @escaping @MainActor (RegistrationStore) async throws -> Any
  ) async {
    do {
      let value = try await Self.operations.perform { try await operation(store()) }
      resolve(value)
    } catch {
      // Foreign errors can echo account or server content even through private OSLog fields.
      let code = RegistrationStore.rejectionCode(error)
      Self.logger.error(
        "\(name, privacy: .public) failed: \(code, privacy: .public)")
      reject(code, nil, nil)
    }
  }

  // An operation that resolves without a value.
  func performStep(
    _ name: String, _ resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock,
    operation: @escaping @MainActor (RegistrationStore) async throws -> Void
  ) {
    perform(name, resolve, reject: reject) { store -> Any in
      try await operation(store)
      return NSNull()
    }
  }

  // The registration flow runs in TypeScript; each method is one purpose-named vault operation.
  @objc(registration:rejecter:)
  func registration(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("registration", resolve, reject: reject) { store -> Any in
      guard let projection = try store.registration() else { return NSNull() }
      return projection
    }
  }
  @objc(signInIdentity:hint:resolver:rejecter:)
  func signInIdentity(
    _ provider: String, hint: Bool, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("signInIdentity", resolve, reject: reject) {
      guard let provider = SignInProvider(rawValue: provider) else {
        throw RegistrationError.unavailable
      }
      return try await $0.signInIdentity(provider, hint: hint)
    }
  }
  @objc(renewIdentity:rejecter:)
  func renewIdentity(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("renewIdentity", resolve, reject: reject) { try await $0.renewIdentity() }
  }
  @objc(appleCredentialState:rejecter:)
  func appleCredentialState(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("appleCredentialState", resolve, reject: reject) {
      try await $0.appleCredentialState()
    }
  }
  @objc(reuseSession:rejecter:)
  func reuseSession(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("reuseSession", resolve, reject: reject) { try $0.reuseSession() }
  }
  @objc(saveIdentity:resolver:rejecter:)
  func saveIdentity(
    _ replacing: Bool, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("saveIdentity", resolve, reject: reject) { try $0.saveIdentity(replacing: replacing) }
  }
  @objc(connect:resolver:rejecter:)
  func connect(
    _ mode: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("connect", resolve, reject: reject) {
      guard let mode = RegistrationStore.ConnectMode(rawValue: mode) else {
        throw RegistrationError.unavailable
      }
      try await $0.connectIdentity(mode)
    }
  }
  // Product Sync's native steps; TypeScript sequences synchronization.
  @objc(createKeyRing:rejecter:)
  func createKeyRing(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("createKeyRing", resolve, reject: reject) { try $0.createKeyRing() }
  }
  @objc(recordInitialization:resolver:rejecter:)
  func recordInitialization(
    _ initialized: Bool, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("recordInitialization", resolve, reject: reject) {
      try $0.recordInitialization(initialized)
    }
  }
  @objc(reenroll:rejecter:)
  func reenroll(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("reenroll", resolve, reject: reject) { try await $0.reenroll() }
  }
  @objc(beginEnrollment:resolver:rejecter:)
  func beginEnrollment(
    _ notice: String?, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("beginEnrollment", resolve, reject: reject) {
      try $0.beginEnrollment(notice: notice)
    }
  }
  @objc(openEnrollment:resolver:rejecter:)
  func openEnrollment(
    _ approval: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("openEnrollment", resolve, reject: reject) {
      ["opened": try $0.openEnrollment(approval)]
    }
  }
  @objc(confirmAdmission:rejecter:)
  func confirmAdmission(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("confirmAdmission", resolve, reject: reject) {
      ["admitted": try await $0.confirmAdmission()]
    }
  }
  @objc(recoverPendingDevice:resolver:rejecter:)
  func recoverPendingDevice(
    _ entry: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("recoverPendingDevice", resolve, reject: reject) {
      ["rejected": try await $0.recoverPendingDevice(entry)]
    }
  }
  @objc(recoverTrustedDevice:envelope:resolver:rejecter:)
  func recoverTrustedDevice(
    _ entry: String, envelope: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("recoverTrustedDevice", resolve, reject: reject) {
      ["rejected": try await $0.recoverTrustedDevice(entry, envelope: envelope)]
    }
  }
  @objc(readsAsEnrollmentCode:resolver:rejecter:)
  func readsAsEnrollmentCode(
    _ entry: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("readsAsEnrollmentCode", resolve, reject: reject) { $0.readsAsEnrollmentCode(entry) }
  }
  @objc(sealEnrollment:request:resolver:rejecter:)
  func sealEnrollment(
    _ code: String, request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("sealEnrollment", resolve, reject: reject) {
      try $0.sealEnrollment(code, request: request)
    }
  }
  @objc(adoptRotation:resolver:rejecter:)
  func adoptRotation(
    _ envelope: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("adoptRotation", resolve, reject: reject) { try $0.adoptRotation(envelope) }
  }
  @objc(settleRevocation:resolver:rejecter:)
  func settleRevocation(
    _ keyEpoch: Double, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("settleRevocation", resolve, reject: reject) {
      guard let epoch = Int(exactly: keyEpoch) else { throw RegistrationError.unavailable }
      try $0.settleRevocation(keyEpoch: epoch)
    }
  }
  @objc(adoptIdentity:rejecter:)
  func adoptIdentity(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("adoptIdentity", resolve, reject: reject) { try $0.adoptIdentity() }
  }
  @objc(prepareRevocation:resolver:rejecter:)
  func prepareRevocation(
    _ proposal: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("prepareRevocation", resolve, reject: reject) {
      try $0.prepareRevocation(proposal)
    }
  }
  @objc(submitRevocation:resolver:rejecter:)
  func submitRevocation(
    _ entry: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("submitRevocation", resolve, reject: reject) { try $0.submitRevocation(entry) }
  }
  @objc(withdrawRevocation:rejecter:)
  func withdrawRevocation(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("withdrawRevocation", resolve, reject: reject) { try $0.withdrawRevocation() }
  }
  @objc(discardRevocation:rejecter:)
  func discardRevocation(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("discardRevocation", resolve, reject: reject) { try $0.discardRevocation() }
  }
  @objc(finishSynchronization:rejecter:)
  func finishSynchronization(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("finishSynchronization", resolve, reject: reject) { $0.finishSynchronization() }
  }
  @objc(sealMailboxDescriptor:descriptor:resolver:rejecter:)
  func sealMailboxDescriptor(
    _ record: String, descriptor: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("sealMailboxDescriptor", resolve, reject: reject) {
      try $0.sealMailboxDescriptor(record, descriptor)
    }
  }
  @objc(openMailboxDescriptors:resolver:rejecter:)
  func openMailboxDescriptors(
    _ records: [Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("openMailboxDescriptors", resolve, reject: reject) {
      try $0.openMailboxDescriptors(records)
    }
  }
  @objc(recordMailboxChanges:settledRemovals:resolver:rejecter:)
  func recordMailboxChanges(
    _ connections: [[String: Any]], settledRemovals: [String],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("recordMailboxChanges", resolve, reject: reject) {
      try $0.recordMailboxChanges(connections: connections, settledRemovals: settledRemovals)
    }
  }
  @objc(purgeMailbox:resolver:rejecter:)
  func purgeMailbox(
    _ connection: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("purgeMailbox", resolve, reject: reject) { try await $0.purgeMailbox(connection) }
  }
  @objc(removeQueuedPushRoutes:rejecter:)
  func removeQueuedPushRoutes(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("removeQueuedPushRoutes", resolve, reject: reject) {
      try await $0.removeQueuedPushRoutes()
    }
  }
  @objc(recordMailboxReadback:confirmed:epochs:resolver:rejecter:)
  func recordMailboxReadback(
    _ addresses: [String], confirmed: [String: String], epochs: [String: String],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("recordMailboxReadback", resolve, reject: reject) {
      try $0.recordMailboxReadback(addresses: addresses, confirmed: confirmed, epochs: epochs)
    }
  }
  @objc(sealProfileRecord:resolver:rejecter:)
  func sealProfileRecord(
    _ record: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("sealProfileRecord", resolve, reject: reject) { try $0.sealProfileRecord(record) }
  }
  @objc(signatureIdentifiers:resolver:rejecter:)
  func signatureIdentifiers(
    _ records: [String], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("signatureIdentifiers", resolve, reject: reject) {
      try $0.signatureIdentifiers(records)
    }
  }
  @objc(openProfileRecords:resolver:rejecter:)
  func openProfileRecords(
    _ records: [Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("openProfileRecords", resolve, reject: reject) { try $0.openProfileRecords(records) }
  }
  @objc(recordProfiles:resolver:rejecter:)
  func recordProfiles(
    _ state: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("recordProfiles", resolve, reject: reject) { try $0.recordProfiles(state) }
  }
  @objc(forgetMailboxAccess:resolver:rejecter:)
  func forgetMailboxAccess(
    _ keeping: [String], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("forgetMailboxAccess", resolve, reject: reject) {
      $0.forgetMailboxAccess(keeping: Set(keeping))
    }
  }
  @objc(retryMailboxCleanup:rejecter:)
  func retryMailboxCleanup(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("retryMailboxCleanup", resolve, reject: reject) {
      try await $0.retryMailboxCleanup()
    }
  }
  @objc(refreshMailbox:resolver:rejecter:)
  func refreshMailbox(
    _ connection: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("refreshMailbox", resolve, reject: reject) {
      try await $0.refreshMailbox(connection)
    }
  }
  @objc(signInMailbox:suggest:provider:resolver:rejecter:)
  func signInMailbox(
    _ connection: String?, suggest: Bool, provider: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("signInMailbox", resolve, reject: reject) {
      guard let provider = MailProvider(rawValue: provider) else {
        throw RegistrationError.unavailable
      }
      return try await $0.signInMailbox(connection, suggest: suggest, provider: provider)
    }
  }
  @objc(authorizeMailboxSettings:access:resolver:rejecter:)
  func authorizeMailboxSettings(
    _ connection: String, access: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("authorizeMailboxSettings", resolve, reject: reject) {
      guard let access = MailboxSettingsAccess(rawValue: access) else {
        throw RegistrationError.unavailable
      }
      try await $0.authorizeMailboxSettings(connection, access: access)
    }
  }
  @objc(verifyMailbox:rejecter:)
  func verifyMailbox(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("verifyMailbox", resolve, reject: reject) { try await $0.verifyMailbox() }
  }
  @objc(confirmMailbox:resolver:rejecter:)
  func confirmMailbox(
    _ connection: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("confirmMailbox", resolve, reject: reject) { try $0.confirmMailbox(connection) }
  }
  // `setup` names the reviewed endpoint, the mailbox address and the password, which goes no
  // further than this device's registration record.
  @objc(connectImap:resolver:rejecter:)
  func connectImap(
    _ setup: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("connectImap", resolve, reject: reject) {
      guard let address = setup["address"] as? String, let host = setup["host"] as? String,
        let port = (setup["port"] as? Double).flatMap({ Int(exactly: $0) }),
        let username = setup["username"] as? String, let password = setup["password"] as? String,
        let smtp = setup["smtp"] as? [String: Any], let smtpHost = smtp["host"] as? String,
        let smtpPort = (smtp["port"] as? Double).flatMap({ Int(exactly: $0) }),
        let security = smtp["security"] as? String, ["tls", "starttls"].contains(security),
        let smtpUsername = smtp["username"] as? String,
        smtp["password"] == nil || smtp["password"] is String
      else { throw RegistrationError.unavailable }
      return try await $0.connectImap(
        address: address, account: ImapAccount(host: host, port: port, username: username),
        password: password,
        smtp: SmtpAccount(
          host: smtpHost, port: smtpPort, startTLS: security == "starttls", username: smtpUsername),
        smtpPassword: smtp["password"] as? String)
    }
  }
  // The endpoints `domain`'s SRV records name, or null. It reads no registration state, so it
  // runs beside the operations queue.
  @objc(discoverImap:resolver:rejecter:)
  func discoverImap(
    _ domain: String, resolve: @escaping RCTPromiseResolveBlock,
    reject _: @escaping RCTPromiseRejectBlock
  ) {
    Task { @MainActor in
      guard let servers = await MailServiceDiscovery.servers(domain: domain) else {
        return resolve(NSNull())
      }
      resolve([
        "imap": ["host": servers.imap.host, "port": servers.imap.port],
        "smtp": [
          "host": servers.smtp.host, "port": servers.smtp.port,
          "security": servers.implicitTLS ? "tls" : "starttls",
        ],
      ])
    }
  }
  @objc(verifyImap:resolver:rejecter:)
  func verifyImap(
    _ connection: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("verifyImap", resolve, reject: reject) { try await $0.verifyImap(connection) }
  }
  @objc(storeMailbox:rejecter:)
  func storeMailbox(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("storeMailbox", resolve, reject: reject) { try $0.storeMailbox() }
  }
  @objc(markMailbox:access:resolver:rejecter:)
  func markMailbox(
    _ connection: String, access: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("markMailbox", resolve, reject: reject) {
      try $0.markMailbox(connection, access: access)
    }
  }
  @objc(recordMailboxSetup:resolver:rejecter:)
  func recordMailboxSetup(
    _ reason: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("recordMailboxSetup", resolve, reject: reject) { try $0.recordMailboxSetup(reason) }
  }
  @objc(saveSignInProviders:resolver:rejecter:)
  func saveSignInProviders(
    _ providers: [String], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("saveSignInProviders", resolve, reject: reject) {
      let parsed = providers.compactMap(SignInProvider.init)
      guard parsed.count == providers.count else { throw RegistrationError.unavailable }
      try $0.saveSignInProviders(parsed)
    }
  }
  @objc(recordRemoval:resolver:rejecter:)
  func recordRemoval(
    _ operation: String?, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("recordRemoval", resolve, reject: reject) {
      let parsed = operation.flatMap(AccountRemovalState.Operation.init)
      guard (parsed == nil) == (operation == nil) else { throw RegistrationError.unavailable }
      try $0.recordRemoval(parsed)
    }
  }
  @objc(prepareSignOut:rejecter:)
  func prepareSignOut(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("prepareSignOut", resolve, reject: reject) { try $0.prepareSignOut() }
  }
  @objc(endSession:rejecter:)
  func endSession(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("endSession", resolve, reject: reject) { try $0.endSession() }
  }
  @objc(purge:resolver:rejecter:)
  func purge(
    _ notice: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("purge", resolve, reject: reject) {
      guard ["revoked", "deleted", "signed-out"].contains(notice) else {
        throw RegistrationError.unavailable
      }
      try await $0.purge(notice: notice)
    }
  }
  @objc(call:resolver:rejecter:)
  func call(
    _ request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("call", resolve, reject: reject) { try await $0.call(request) }
  }
  @objc(routeMailboxes:rejecter:)
  func routeMailboxes(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("routeMailboxes", resolve, reject: reject) { try await Self.route($0) }
  }
  @objc(stopMailboxWatches:rejecter:)
  func stopMailboxWatches(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("stopMailboxWatches", resolve, reject: reject) {
      try await $0.stopMailboxWatches()
    }
  }
  @objc(removeMailbox:resolver:rejecter:)
  func removeMailbox(
    _ connection: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("removeMailbox", resolve, reject: reject) { try await $0.removeMailbox(connection) }
  }
  @objc(confirmRecoveryKey:resolver:rejecter:)
  func confirmRecoveryKey(
    _ entry: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    performStep("confirmRecoveryKey", resolve, reject: reject) { try $0.confirmRecoveryKey(entry) }
  }
  @objc(readsAsRecoveryKey:resolver:rejecter:)
  func readsAsRecoveryKey(
    _ entry: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    perform("readsAsRecoveryKey", resolve, reject: reject) { $0.readsAsRecoveryKey(entry) }
  }
}

extension UnwiredRegistration {
  override static func requiresMainQueueSetup() -> Bool { true }

  // A running Draft import's progress, `{ id, fraction }`, and a mailbox read's,
  // `{ request, received }`, while JavaScript listens.
  override func supportedEvents() -> [String]! { ["draftImportProgress", "mailboxReadProgress"] }
  override func startObserving() { listening = true }
  override func stopObserving() { listening = false }

  private static var microsoftClientID: String {
    Bundle.main.object(forInfoDictionaryKey: "UnwiredMicrosoftClientID") as? String ?? ""
  }

  // Hosts offer Microsoft mail only when this build can authorize it.
  override func constantsToExport() -> [AnyHashable: Any]! {
    #if UNWIRED_REGISTRATION_MOCK
      ["microsoftMail": true]
    #else
      ["microsoftMail": !Self.microsoftClientID.isEmpty]
    #endif
  }

  // Routes with this process's APNs registration and the build's Cloud Pub/Sub topic; without a
  // fully qualified topic this build registers no routes.
  @MainActor private static func route(_ store: RegistrationStore, deviceChanged: Bool = false)
    async throws
  {
    let topic = (Bundle.main.object(forInfoDictionaryKey: "UnwiredGmailTopic") as? String)
      .flatMap { topic in
        topic.range(of: topicPattern, options: .regularExpression) == nil ? nil : topic
      }
    let now = Date().timeIntervalSince1970 * 1_000
    if deviceChanged {
      try await store.pushDeviceChanged(device: PushWakes.shared.device, topic: topic, now: now)
    } else {
      try await store.routeMailboxes(device: PushWakes.shared.device, topic: topic, now: now)
    }
  }

  // A token that arrives or rotates after this process routed reaches the relay at once, rather
  // than at the next verification. Before the store opens, that verification routes with it.
  @MainActor static func pushDeviceChanged() {
    guard let store = sharedStore else { return }
    Task { @MainActor in
      do { try await operations.perform { try await route(store, deviceChanged: true) } } catch {
        logger.error("Gmail push rerouting failed")
      }
    }
  }

  private static let topicPattern =
    "^projects/[a-z][a-z0-9-]{4,28}[a-z0-9]/topics/[A-Za-z][A-Za-z0-9._~%+-]{2,254}$"

  // Mailbox preflight and registration changes share custody across all suspension points, except
  // that a Gmail or Graph read releases it while its token renews and the provider answers. A
  // `transfer`, an IMAP message's bytes, obtains only the store under the gate, so a Draft save or
  // its recovery write never waits behind a download; the read checks its connection's generation
  // after the network wait, as ungated work does.
  private func mailbox(
    _ name: String, _ resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock,
    request: String? = nil, transfer: Bool = false,
    operation: @escaping @MainActor (RegistrationStore) async throws -> [String: Any]
  ) {
    DispatchQueue.main.async {
      if let request, Self.reads[request] != nil {
        reject("unavailable", "Gmail could not be reached.", nil)
        return
      }
      let task = Task { @MainActor in
        defer { if let request { Self.reads.removeValue(forKey: request) } }
        do {
          let reply =
            try await transfer
            ? operation(
              Self.operations.perform {
                try Task.checkCancellation()
                return try await self.store()
              })
            : Self.operations.perform {
              try Task.checkCancellation()
              return try await operation(self.store())
            }
          #if UNWIRED_REGISTRATION_MOCK
            try await SyntheticThreadBodyBarrier.wait(name, reply: reply)
          #endif
          resolve(reply)
        } catch {
          Self.rejectMailbox(name, error, reject)
        }
      }
      if let request { Self.reads[request] = task }
    }
  }

  // Long server work, an IDLE wait, a folder search or a history page, that must not stall
  // other mailbox work behind the registration gate. Only the store is obtained under the gate; the
  // IMAP work checks the connection and its generation synchronously before and after its network
  // wait.
  private func ungatedMailbox(
    _ name: String, _ resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock,
    operation: @escaping @MainActor (RegistrationStore) async throws -> [String: Any]
  ) {
    DispatchQueue.main.async {
      Task { @MainActor in
        do {
          let store = try await Self.operations.perform { try await self.store() }
          resolve(try await operation(store))
        } catch {
          Self.rejectMailbox(name, error, reject)
        }
      }
    }
  }

  private static func rejectMailbox(
    _ name: String, _ error: any Error, _ reject: RCTPromiseRejectBlock
  ) {
    let (code, message) = mailboxFailure(name, error)
    reject(code, message, nil)
  }

  // The code and message a mailbox operation's failure reaches TypeScript with.
  private static func mailboxFailure(_ name: String, _ error: any Error) -> (String, String) {
    switch error {
    case is CancellationError:
      return ("cancelled", "The Gmail request was cancelled.")
    case RegistrationError.revoked, RegistrationError.deleted:
      return ("mailbox-revoked", "This device no longer has access.")
    case RegistrationError.gmailUnavailable:
      return ("gmail-unavailable", "Gmail needs authorization again.")
    case PrivateInboxError.locked: return ("locked", "Private storage is locked.")
    case PrivateInboxError.attachmentMissing:
      return ("attachment-missing", "The attachment is no longer on this device.")
    case PrivateInboxError.tooLarge:
      return ("too-large", "The file is too large for Drafts on this device.")
    case PrivateInboxError.conflict: return ("conflict", "The mailbox changed.")
    case PrivateInboxError.mailboxInvalidated:
      return ("mailbox-invalidated", "The mailbox is no longer available.")
    case PrivateInboxError.deliveryUnknown:
      return ("delivery-unknown", "Gmail may have received the message.")
    // A removal moved the account to a newer key epoch; TypeScript adopts it before retrying.
    case ProductSyncWriteFailure.keyRotationRequired:
      return ("key-rotation-required", "Private sync moved to newer keys.")
    case let error as ImapFailure:
      return (error.code, "The mail server could not be read.")
    case let error as SmtpFailure:
      return (error.code, "The outgoing mail server did not take the message.")
    default:
      logger.error("\(name, privacy: .public) failed: unavailable")
      return ("unavailable", "Gmail could not be reached.")
    }
  }

  // Reads the Draft sync keys and session under the registration gate, then works on the network
  // without holding it, so a large upload never stalls saving Drafts or reading Gmail.
  private func syncDrafts(
    _ name: String, owner: String, signedIn: Bool = true,
    _ resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock,
    operation: @escaping @MainActor (RegistrationStore, DraftSync) async throws -> [String: Any]
  ) {
    DispatchQueue.main.async {
      Task { @MainActor in
        do {
          let (store, sync) = try await Self.operations.perform {
            let store = try await self.store()
            return (store, try await store.prepareDraftSync(owner: owner, signedIn: signedIn))
          }
          do {
            let result = try await operation(store, sync)
            _ = try await Self.operations.perform {
              try store.draftSync(owner: owner, signedIn: signedIn)
            }
            resolve(result)
          } catch {
            try await Self.operations.perform {
              try await store.draftSyncFailure(owner: owner, error: error)
            }
          }
        } catch {
          Self.rejectMailbox(name, error, reject)
        }
      }
    }
  }

  // An asset as TypeScript names it for Product Sync: its file identifier, SHA-256 and size.
  private static func syncedAsset(_ asset: Any) throws -> (id: String, digest: String, size: Int) {
    guard let asset = asset as? [String: Any], let id = asset["id"] as? String,
      id.range(of: "^[0-9a-z]{8,64}$", options: .regularExpression) != nil,
      let digest = asset["digest"] as? String,
      digest.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
      let size = (asset["size"] as? Double).flatMap({ Int(exactly: $0) }), size >= 0,
      size <= PrivateInboxStore.draftAssetLimit
    else { throw RegistrationError.unavailable }
    return (id, digest, size)
  }

  @objc(pullDrafts:known:resolver:rejecter:)
  func pullDrafts(
    _ owner: String, known: [String],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pullDrafts", owner: owner, resolve, reject: reject) { _, sync in
      try await sync.pull(known: known)
    }
  }

  // `record` carries the Draft's identifier, the record's write count, its JSON or null to delete
  // it, and the revision it replaces.
  @objc(pushDraft:record:resolver:rejecter:)
  func pushDraft(
    _ owner: String, record: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pushDraft", owner: owner, resolve, reject: reject) { _, sync in
      guard let id = record["id"] as? String, !id.isEmpty, id.count <= 200,
        let version = (record["version"] as? Double).flatMap({ Int(exactly: $0) }), version >= 1
      else { throw RegistrationError.unavailable }
      let draft = record["draft"] as? String
      guard draft != nil || record["draft"] is NSNull else { throw RegistrationError.unavailable }
      return try await sync.push(
        id: id, version: version, draft: draft,
        expected: record["expectedUpdatedAt"] as? Double)
    }
  }

  @objc(pullMailTemplates:known:resolver:rejecter:)
  func pullMailTemplates(
    _ owner: String, known: [String],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pullMailTemplates", owner: owner, resolve, reject: reject) { _, sync in
      try await sync.pull(MailTemplateRecord.self, known: known)
    }
  }

  // `record` carries the template's identifier, the record's write count, its JSON or null to
  // remove it, and the revision it replaces.
  @objc(pushMailTemplate:record:resolver:rejecter:)
  func pushMailTemplate(
    _ owner: String, record: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pushMailTemplate", owner: owner, resolve, reject: reject) { _, sync in
      guard let id = record["id"] as? String, !id.isEmpty, id.count <= 200,
        let version = (record["version"] as? Double).flatMap({ Int(exactly: $0) }), version >= 1
      else { throw RegistrationError.unavailable }
      let template = record["template"] as? String
      guard template != nil || record["template"] is NSNull else {
        throw RegistrationError.unavailable
      }
      return try await sync.push(
        MailTemplateRecord(id: id, version: version, content: template),
        expected: record["expectedUpdatedAt"] as? Double)
    }
  }

  @objc(pullSavedSearches:known:resolver:rejecter:)
  func pullSavedSearches(
    _ owner: String, known: [String],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pullSavedSearches", owner: owner, resolve, reject: reject) { _, sync in
      try await sync.pull(SavedSearchRecord.self, known: known)
    }
  }

  // `record` carries the Saved Search's identifier, the record's write count, its JSON or null to
  // remove it, and the revision it replaces.
  @objc(pushSavedSearch:record:resolver:rejecter:)
  func pushSavedSearch(
    _ owner: String, record: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pushSavedSearch", owner: owner, resolve, reject: reject) { _, sync in
      guard let id = record["id"] as? String, !id.isEmpty, id.count <= 200,
        let version = (record["version"] as? Double).flatMap({ Int(exactly: $0) }), version >= 1
      else { throw RegistrationError.unavailable }
      let search = record["search"] as? String
      guard search != nil || record["search"] is NSNull else {
        throw RegistrationError.unavailable
      }
      return try await sync.push(
        SavedSearchRecord(id: id, version: version, content: search),
        expected: record["expectedUpdatedAt"] as? Double)
    }
  }

  @objc(pullSendReminders:known:resolver:rejecter:)
  func pullSendReminders(
    _ owner: String, known: [String],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pullSendReminders", owner: owner, resolve, reject: reject) { _, sync in
      try await sync.pull(SendReminderRecord.self, known: known)
    }
  }

  // `record` carries the reminder's identifier, naming its Mail Profile and Draft, the record's write
  // count, its JSON and the revision it replaces.
  @objc(pushSendReminder:record:resolver:rejecter:)
  func pushSendReminder(
    _ owner: String, record: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pushSendReminder", owner: owner, resolve, reject: reject) { _, sync in
      guard let id = record["id"] as? String, !id.isEmpty, id.count <= 200,
        let version = (record["version"] as? Double).flatMap({ Int(exactly: $0) }), version >= 1,
        let reminder = record["reminder"] as? String
      else { throw RegistrationError.unavailable }
      return try await sync.push(
        SendReminderRecord(id: id, version: version, content: reminder),
        expected: record["expectedUpdatedAt"] as? Double)
    }
  }

  @objc(pullBlockedSenders:known:resolver:rejecter:)
  func pullBlockedSenders(
    _ owner: String, known: [String],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pullBlockedSenders", owner: owner, resolve, reject: reject) { _, sync in
      try await sync.pull(BlockedSendersRecord.self, known: known)
    }
  }

  // `record` carries the Mail Profile's identifier, the record's write count, its JSON and the
  // revision it replaces.
  @objc(pushBlockedSenders:record:resolver:rejecter:)
  func pushBlockedSenders(
    _ owner: String, record: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pushBlockedSenders", owner: owner, resolve, reject: reject) { _, sync in
      guard let id = record["id"] as? String, !id.isEmpty, id.count <= 200,
        let version = (record["version"] as? Double).flatMap({ Int(exactly: $0) }), version >= 1,
        let senders = record["senders"] as? String
      else { throw RegistrationError.unavailable }
      return try await sync.push(
        BlockedSendersRecord(id: id, version: version, content: senders),
        expected: record["expectedUpdatedAt"] as? Double)
    }
  }

  @objc(pullInboxPreferences:known:resolver:rejecter:)
  func pullInboxPreferences(
    _ owner: String, known: [String],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pullInboxPreferences", owner: owner, resolve, reject: reject) { _, sync in
      try await sync.pull(InboxPreferencesRecord.self, known: known)
    }
  }

  // `record` carries the Mail Profile's identifier, the record's write count, its JSON and the
  // revision it replaces.
  @objc(pushInboxPreferences:record:resolver:rejecter:)
  func pushInboxPreferences(
    _ owner: String, record: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pushInboxPreferences", owner: owner, resolve, reject: reject) { _, sync in
      guard let id = record["id"] as? String, !id.isEmpty, id.count <= 200,
        let version = (record["version"] as? Double).flatMap({ Int(exactly: $0) }), version >= 1,
        let preferences = record["preferences"] as? String
      else { throw RegistrationError.unavailable }
      return try await sync.push(
        InboxPreferencesRecord(id: id, version: version, content: preferences),
        expected: record["expectedUpdatedAt"] as? Double)
    }
  }

  @objc(pullReadingPreferences:known:resolver:rejecter:)
  func pullReadingPreferences(
    _ owner: String, known: [String],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pullReadingPreferences", owner: owner, resolve, reject: reject) { _, sync in
      try await sync.pull(ReadingPreferencesRecord.self, known: known)
    }
  }

  // `record` carries the Mail Profile's identifier, the record's write count, its JSON and the
  // revision it replaces.
  @objc(pushReadingPreferences:record:resolver:rejecter:)
  func pushReadingPreferences(
    _ owner: String, record: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pushReadingPreferences", owner: owner, resolve, reject: reject) { _, sync in
      guard let id = record["id"] as? String, !id.isEmpty, id.count <= 200,
        let version = (record["version"] as? Double).flatMap({ Int(exactly: $0) }), version >= 1,
        let preferences = record["preferences"] as? String
      else { throw RegistrationError.unavailable }
      return try await sync.push(
        ReadingPreferencesRecord(id: id, version: version, content: preferences),
        expected: record["expectedUpdatedAt"] as? Double)
    }
  }

  @objc(pullComposePreferences:known:resolver:rejecter:)
  func pullComposePreferences(
    _ owner: String, known: [String],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pullComposePreferences", owner: owner, resolve, reject: reject) { _, sync in
      try await sync.pull(ComposePreferencesRecord.self, known: known)
    }
  }

  // `record` carries the Mail Profile's identifier, the record's write count, its JSON and the
  // revision it replaces.
  @objc(pushComposePreferences:record:resolver:rejecter:)
  func pushComposePreferences(
    _ owner: String, record: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pushComposePreferences", owner: owner, resolve, reject: reject) { _, sync in
      guard let id = record["id"] as? String, !id.isEmpty, id.count <= 200,
        let version = (record["version"] as? Double).flatMap({ Int(exactly: $0) }), version >= 1,
        let preferences = record["preferences"] as? String
      else { throw RegistrationError.unavailable }
      return try await sync.push(
        ComposePreferencesRecord(id: id, version: version, content: preferences),
        expected: record["expectedUpdatedAt"] as? Double)
    }
  }

  @objc(pullPins:known:resolver:rejecter:)
  func pullPins(
    _ owner: String, known: [String],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pullPins", owner: owner, resolve, reject: reject) { _, sync in
      try await sync.pull(PinsRecord.self, known: known)
    }
  }

  // `record` carries the Mailbox Connection's identifier, the record's write count, its JSON and
  // the revision it replaces.
  @objc(pushPins:record:resolver:rejecter:)
  func pushPins(
    _ owner: String, record: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("pushPins", owner: owner, resolve, reject: reject) { _, sync in
      guard let id = record["id"] as? String, !id.isEmpty, id.count <= 200,
        let version = (record["version"] as? Double).flatMap({ Int(exactly: $0) }), version >= 1,
        let pins = record["pins"] as? String
      else { throw RegistrationError.unavailable }
      return try await sync.push(
        PinsRecord(id: id, version: version, content: pins),
        expected: record["expectedUpdatedAt"] as? Double)
    }
  }

  @objc(uploadDraftAsset:asset:resolver:rejecter:)
  func uploadDraftAsset(
    _ owner: String, asset: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("uploadDraftAsset", owner: owner, resolve, reject: reject) { store, sync in
      let (id, digest, size) = try Self.syncedAsset(asset)
      let bytes = try await Self.operations.perform {
        try await store.draftAssetBytes(owner: owner, id: id, digest: digest)
      }
      guard bytes.count == size else { throw RegistrationError.unavailable }
      try await sync.upload(bytes, id: id, digest: digest)
      return ["owner": owner]
    }
  }

  @objc(downloadDraftAsset:asset:resolver:rejecter:)
  func downloadDraftAsset(
    _ owner: String, asset: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("downloadDraftAsset", owner: owner, resolve, reject: reject) { store, sync in
      let (id, digest, size) = try Self.syncedAsset(asset)
      let bytes = try await sync.download(id: id, digest: digest, size: size)
      return try await Self.operations.perform {
        try await store.storeDraftAsset(owner: owner, id: id, bytes: bytes)
      }
    }
  }

  // Claims Draft `id` for delivery from this Trusted Device through Convex.
  @objc(claimDraftDelivery:id:resolver:rejecter:)
  func claimDraftDelivery(
    _ owner: String, id: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    syncDrafts("claimDraftDelivery", owner: owner, signedIn: false, resolve, reject: reject) {
      _, sync in
      guard !id.isEmpty, id.count <= 200 else { throw RegistrationError.unavailable }
      return try await sync.claimDelivery(draft: id)
    }
  }

  @objc(cancelGmailRequest:)
  func cancelGmailRequest(_ request: String) {
    DispatchQueue.main.async { Self.reads[request]?.cancel() }
  }

  // A Graph read shares Gmail reads' cancellation by request name.
  @objc(graphRequest:mailbox:resolver:rejecter:)
  func graphRequest(
    _ url: String, mailbox scope: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    let request = scope["request"] as? String
    if let request,
      request.count > 200
        || request.range(of: "^[0-9A-Za-z:-]+$", options: .regularExpression) == nil
    {
      reject("unavailable", "Microsoft mail could not be reached.", nil)
      return
    }
    let progress = readProgress(scope, request)
    mailbox("graphRequest", resolve, reject: reject, request: request) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.graph(
        url: url, connection: connection, address: address, generation: generation,
        gate: Self.operations, progress: progress)
    }
  }

  // With `reportProgress` in its scope, a named read reports the bytes of its answer received so far as
  // `mailboxReadProgress`, `{ request, received }`, while JavaScript listens.
  private func readProgress(_ scope: [String: Any], _ request: String?) -> (
    @Sendable (Int) -> Void
  )? {
    guard scope["reportProgress"] as? Bool == true, let request else { return nil }
    return { received in
      self.queue.async {
        guard self.listening else { return }
        self.sendEvent(
          withName: "mailboxReadProgress", body: ["request": request, "received": received])
      }
    }
  }

  @objc(gmailRequest:query:mailbox:resolver:rejecter:)
  func gmailRequest(
    _ path: String, query: [Any], mailbox scope: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    let request = scope["request"] as? String
    if let request,
      request.count > 200
        || request.range(
          of: "^[0-9A-Za-z:-]+$", options: .regularExpression) == nil
    {
      reject("unavailable", "Gmail could not be reached.", nil)
      return
    }
    let progress = readProgress(scope, request)
    mailbox("gmailRequest", resolve, reject: reject, request: request) {
      let (connection, address, generation) = try Self.scope(scope)
      // Name-value pairs, so repeated parameters keep their order.
      let items = try query.map { pair in
        guard let pair = pair as? [String], pair.count == 2 else {
          throw RegistrationError.unavailable
        }
        return URLQueryItem(name: pair[0], value: pair[1])
      }
      return try await $0.gmail(
        path: path, query: items, connection: connection, address: address,
        generation: generation, gate: Self.operations, progress: progress)
    }
  }

  @objc(gmailModify:mailbox:resolver:rejecter:)
  func gmailModify(
    _ change: [String: Any], mailbox scope: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("gmailModify", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      guard let message = change["message"] as? String,
        let add = change["add"] as? [String], let remove = change["remove"] as? [String]
      else { throw RegistrationError.unavailable }
      return try await $0.gmailModify(
        message: message, add: add, remove: remove, connection: connection, address: address,
        generation: generation)
    }
  }

  @objc(gmailCreateLabel:mailbox:resolver:rejecter:)
  func gmailCreateLabel(
    _ name: String, mailbox scope: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("gmailCreateLabel", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.gmailCreateLabel(
        name: name, connection: connection, address: address, generation: generation)
    }
  }

  // `vacation` is the whole vacation responder to store, as Gmail's updateVacation takes it.
  @objc(gmailSaveVacation:mailbox:resolver:rejecter:)
  func gmailSaveVacation(
    _ vacation: [String: Any], mailbox scope: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("gmailSaveVacation", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.gmailSaveVacation(
        vacation: vacation, connection: connection, address: address, generation: generation)
    }
  }

  // `automaticReplies` holds the automatic-reply fields to change, as Graph's mailboxSettings takes
  // them.
  @objc(graphSaveAutomaticReplies:mailbox:resolver:rejecter:)
  func graphSaveAutomaticReplies(
    _ automaticReplies: [String: Any], mailbox scope: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("graphSaveAutomaticReplies", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.graphSaveAutomaticReplies(
        automaticReplies: automaticReplies, connection: connection, address: address,
        generation: generation)
    }
  }

  // `change` is a new Outlook category's `displayName` and `color`, a `category` ID with its new
  // `color`, or a `category` ID alone to delete it.
  @objc(graphChangeCategory:mailbox:resolver:rejecter:)
  func graphChangeCategory(
    _ change: [String: Any], mailbox scope: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("graphChangeCategory", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.graphChangeCategory(
        change: change, connection: connection, address: address, generation: generation)
    }
  }

  // `change` names a Microsoft message and exactly one of `read`, `folder` or `categories`.
  @objc(graphModify:mailbox:resolver:rejecter:)
  func graphModify(
    _ change: [String: Any], mailbox scope: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("graphModify", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      guard let message = change["message"] as? String,
        change["read"] == nil || change["read"] is Bool,
        change["folder"] == nil || change["folder"] is String,
        change["categories"] == nil || change["categories"] is [String]
      else { throw RegistrationError.unavailable }
      return try await $0.graphModify(
        message: message, read: change["read"] as? Bool, folder: change["folder"] as? String,
        categories: change["categories"] as? [String], connection: connection, address: address,
        generation: generation)
    }
  }

  // `message` carries `segments`, each `{ text }` or `{ asset: { id, digest } }`, and an optional
  // `threadId`. Not cancellable: once started, its outcome may only be unknown.
  @objc(gmailSend:mailbox:resolver:rejecter:)
  func gmailSend(
    _ message: [String: Any], mailbox scope: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("gmailSend", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      guard let segments = message["segments"] as? [Any],
        message["threadId"] == nil || message["threadId"] is String
      else { throw RegistrationError.unavailable }
      return try await $0.gmailSend(
        segments: segments, threadId: message["threadId"] as? String, connection: connection,
        address: address, generation: generation)
    }
  }

  // `message` carries `segments` as for gmailSend, and its envelope `recipients`. Not cancellable:
  // once started, its outcome may only be unknown.
  @objc(imapSend:mailbox:resolver:rejecter:)
  func imapSend(
    _ message: [String: Any], mailbox scope: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("imapSend", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      guard let segments = message["segments"] as? [Any],
        let recipients = message["recipients"] as? [String]
      else { throw RegistrationError.unavailable }
      return try await $0.imapSend(
        segments: segments, recipients: recipients, connection: connection, address: address,
        generation: generation)
    }
  }

  // `message` carries `segments`, each `{ text }` or `{ asset: { id, digest } }`, or the
  // `draft` graphPrepare kept. Not cancellable: once started, its outcome may only be unknown.
  @objc(graphSend:mailbox:resolver:rejecter:)
  func graphSend(
    _ message: [String: Any], mailbox scope: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("graphSend", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      if let draft = message["draft"] as? String {
        return try await $0.graphSendDraft(
          draft: draft, connection: connection, address: address, generation: generation)
      }
      guard let segments = message["segments"] as? [Any] else {
        throw RegistrationError.unavailable
      }
      return try await $0.graphSend(
        segments: segments, connection: connection, address: address, generation: generation)
    }
  }

  // `draft` carries the MIME `segments` without files, its `messageId`, and `files`, each
  // `{ asset: { id, digest }, name, type, contentId? }`.
  @objc(graphPrepare:mailbox:resolver:rejecter:)
  func graphPrepare(
    _ draft: [String: Any], mailbox scope: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("graphPrepare", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      guard let segments = draft["segments"] as? [Any],
        let messageId = draft["messageId"] as? String, let files = draft["files"] as? [Any]
      else { throw RegistrationError.unavailable }
      return try await $0.graphPrepare(
        segments: segments, messageId: messageId, files: files, connection: connection,
        address: address, generation: generation)
    }
  }

  @objc(graphDiscard:mailbox:resolver:rejecter:)
  func graphDiscard(
    _ messageId: String, mailbox scope: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("graphDiscard", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.graphDiscard(messageId: messageId, connection: connection,
        address: address, generation: generation)
    }
  }

  @objc(imapOpen:resolver:rejecter:)
  func imapOpen(
    _ scope: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("imapOpen", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.imapOpen(connection: connection, address: address, generation: generation)
    }
  }

  // `request` names the open `session`.
  @objc(imapCapabilities:request:resolver:rejecter:)
  func imapCapabilities(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("imapCapabilities", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.imapCapabilities(
        connection: connection, address: address, generation: generation,
        session: try Self.imapSession(request))
    }
  }

  // `request` names the open `session`.
  @objc(imapListFolders:request:resolver:rejecter:)
  func imapListFolders(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("imapListFolders", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.imapListFolders(
        connection: connection, address: address, generation: generation,
        session: try Self.imapSession(request))
    }
  }

  // Outside the registration gate, so it can cancel a command that holds it.
  @objc(imapClose:request:resolver:rejecter:)
  func imapClose(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    DispatchQueue.main.async {
      do {
        let (connection, _, _) = try Self.scope(scope)
        let session = try Self.imapSession(request)
        Self.sharedStore?.imapClose(connection: connection, session: session)
        resolve([:])
      } catch {
        Self.rejectMailbox("imapClose", error, reject)
      }
    }
  }

  private static func imapSession(_ request: [String: Any]) throws -> String {
    guard let session = request["session"] as? String, !session.isEmpty, session.count <= 64 else {
      throw RegistrationError.unavailable
    }
    return session
  }

  // `request` names the open `session` and the `folder` to examine.
  @objc(imapExamine:request:resolver:rejecter:)
  func imapExamine(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("imapExamine", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      guard let folder = request["folder"] as? String else { throw RegistrationError.unavailable }
      return try await $0.imapExamine(
        connection: connection, address: address, generation: generation,
        session: try Self.imapSession(request), folder: folder)
    }
  }

  // `request` names the open `session` and exactly one read of the examined folder: the `uids`,
  // every message `from` a UID, or the `newest` count of its `total` messages.
  @objc(imapEnvelopes:request:resolver:rejecter:)
  func imapEnvelopes(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("imapEnvelopes", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      let number = { (key: String) in (request[key] as? Double).flatMap { UInt32(exactly: $0) } }
      let read: ImapEnvelopeRead
      switch (request["uids"], number("from"), number("newest"), number("total")) {
      case (.some, nil, nil, nil): read = .uids(try Self.imapUids(request))
      case (nil, .some(let uid), nil, nil): read = .from(uid)
      case (nil, nil, .some(let count), .some(let total)):
        read = .newest(count: Int(count), total: Int(total))
      default: throw RegistrationError.unavailable
      }
      return try await $0.imapEnvelopes(
        connection: connection, address: address, generation: generation,
        session: try Self.imapSession(request), read: read)
    }
  }

  // `request` names the open `session` and the `uids` whose flags to read.
  @objc(imapFlags:request:resolver:rejecter:)
  func imapFlags(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("imapFlags", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.imapFlags(
        connection: connection, address: address, generation: generation,
        session: try Self.imapSession(request), uids: try Self.imapUids(request))
    }
  }

  private static func imapUids(_ request: [String: Any]) throws -> [UInt32] {
    guard let values = request["uids"] as? [Double] else { throw RegistrationError.unavailable }
    let uids = values.compactMap { UInt32(exactly: $0) }
    guard uids.count == values.count else { throw RegistrationError.unavailable }
    return uids
  }

  // `request` names the `folder`, the UID range `above` and optional `below`, the `limit` and the
  // `known` UIDs to check.
  @objc(imapHistory:request:resolver:rejecter:)
  func imapHistory(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    ungatedMailbox("imapHistory", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      guard let folder = request["folder"] as? String,
        let above = (request["above"] as? Double).flatMap({ UInt32(exactly: $0) }),
        let limit = (request["limit"] as? Double).flatMap({ Int(exactly: $0) }),
        let known = request["known"] as? [Double]
      else { throw RegistrationError.unavailable }
      let below = (request["below"] as? Double).flatMap { UInt32(exactly: $0) }
      let uids = known.compactMap { UInt32(exactly: $0) }
      guard uids.count == known.count, (below == nil) == (request["below"] == nil) else {
        throw RegistrationError.unavailable
      }
      return try await $0.imapHistory(
        connection: connection, address: address, generation: generation,
        request: ImapHistoryRequest(
          folder: folder, above: above, below: below, limit: limit, known: uids))
    }
  }

  // `message` names `{ folder, uidValidity, uid }`; a changed UIDVALIDITY reads nothing. The read
  // shares Gmail reads' cancellation by request name: cancelling closes its IMAP session.
  @objc(imapMessage:message:resolver:rejecter:)
  func imapMessage(
    _ scope: [String: Any], message: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    let request = scope["request"] as? String
    if let request,
      request.count > 200
        || request.range(of: "^[0-9A-Za-z:-]+$", options: .regularExpression) == nil
    {
      reject("unavailable", "The mailbox could not be reached.", nil)
      return
    }
    mailbox("imapMessage", resolve, reject: reject, request: request, transfer: true) {
      let (connection, address, generation) = try Self.scope(scope)
      guard let folder = message["folder"] as? String,
        let validity = (message["uidValidity"] as? Double).flatMap({ UInt32(exactly: $0) }),
        let uid = (message["uid"] as? Double).flatMap({ UInt32(exactly: $0) })
      else { throw RegistrationError.unavailable }
      return try await $0.imapMessage(
        connection: connection, address: address, generation: generation, folder: folder,
        uidValidity: validity, uid: uid)
    }
  }

  // `request` names `{ folder, uidValidity, uids }`; a changed UIDVALIDITY reads nothing.
  @objc(imapHeaders:request:resolver:rejecter:)
  func imapHeaders(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("imapHeaders", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      guard let folder = request["folder"] as? String,
        let validity = (request["uidValidity"] as? Double).flatMap({ UInt32(exactly: $0) }),
        let requested = request["uids"] as? [Double]
      else { throw RegistrationError.unavailable }
      let uids = requested.compactMap { UInt32(exactly: $0) }
      guard uids.count == requested.count else { throw RegistrationError.unavailable }
      return try await $0.imapHeaders(
        connection: connection, address: address, generation: generation, folder: folder,
        uidValidity: validity, uids: uids)
    }
  }

  // `request` names the open `session` and the `folder` to select.
  @objc(imapSelect:request:resolver:rejecter:)
  func imapSelect(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("imapSelect", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.imapSelect(
        connection: connection, address: address, generation: generation,
        session: try Self.imapSession(request), folder: try Self.imapText(request, "folder"))
    }
  }

  // `request` names the open `session`, the `uid`, the `flag` (`seen`, `flagged` or `deleted`) and
  // whether to `set` or clear it.
  @objc(imapStore:request:resolver:rejecter:)
  func imapStore(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("imapStore", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      guard let flag = (request["flag"] as? String).flatMap(ImapStoredFlag.init(rawValue:)),
        let set = request["set"] as? Bool
      else { throw RegistrationError.unavailable }
      return try await $0.imapStore(
        connection: connection, address: address, generation: generation,
        session: try Self.imapSession(request), uid: try Self.imapUid(request), flag: flag, set: set)
    }
  }

  // `request` names the open `session`, the `uid` and its `destination` folder.
  @objc(imapMove:request:resolver:rejecter:)
  func imapMove(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("imapMove", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.imapMove(
        connection: connection, address: address, generation: generation,
        session: try Self.imapSession(request), uid: try Self.imapUid(request),
        destination: try Self.imapText(request, "destination"))
    }
  }

  // `request` names the open `session`, the `uid` and its `destination` folder.
  @objc(imapCopy:request:resolver:rejecter:)
  func imapCopy(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("imapCopy", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.imapCopy(
        connection: connection, address: address, generation: generation,
        session: try Self.imapSession(request), uid: try Self.imapUid(request),
        destination: try Self.imapText(request, "destination"))
    }
  }

  // `request` names the open `session` and the `uid` to expunge.
  @objc(imapExpunge:request:resolver:rejecter:)
  func imapExpunge(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("imapExpunge", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.imapExpunge(
        connection: connection, address: address, generation: generation,
        session: try Self.imapSession(request), uid: try Self.imapUid(request))
    }
  }

  private static func imapUid(_ request: [String: Any]) throws -> UInt32 {
    guard let uid = (request["uid"] as? Double).flatMap({ UInt32(exactly: $0) }) else {
      throw RegistrationError.unavailable
    }
    return uid
  }

  private static func imapText(_ request: [String: Any], _ key: String) throws -> String {
    guard let text = request[key] as? String else { throw RegistrationError.unavailable }
    return text
  }

  // `request` names the open `session`, the `folder` to search, the text `query` with any
  // `fields` the query typed (`from`, `since` or `before` and its `value`) or the Sent copy's
  // `messageId`, and how many of the `newest` matches to return.
  @objc(imapSearch:request:resolver:rejecter:)
  func imapSearch(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    ungatedMailbox("imapSearch", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      let criterion: ImapSearchCriterion
      switch (request["query"], request["messageId"]) {
      case (let query as String, nil):
        guard let typed = (request["fields"] ?? [[String: Any]]()) as? [[String: Any]] else {
          throw RegistrationError.unavailable
        }
        let fields = try typed.map {
          guard let field = $0["field"] as? String, let value = $0["value"] as? String,
            let parsed = ImapSearchField(field: field, value: value)
          else { throw RegistrationError.unavailable }
          return parsed
        }
        criterion = .text(query, fields: fields)
      case (nil, let messageId as String): criterion = .messageId(messageId)
      default: throw RegistrationError.unavailable
      }
      guard let folder = request["folder"] as? String,
        let newest = (request["newest"] as? Double).flatMap({ Int(exactly: $0) })
      else { throw RegistrationError.unavailable }
      return try await $0.imapSearch(
        connection: connection, address: address, generation: generation,
        session: try Self.imapSession(request), folder: folder, for: criterion, newest: newest)
    }
  }

  // `request` names the open `session`, the Sent `folder` and the message's `segments`.
  @objc(imapAppend:request:resolver:rejecter:)
  func imapAppend(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("imapAppend", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      guard let folder = request["folder"] as? String, let segments = request["segments"] as? [Any]
      else { throw RegistrationError.unavailable }
      return try await $0.imapAppend(
        connection: connection, address: address, generation: generation,
        session: try Self.imapSession(request), folder: folder, segments: segments)
    }
  }

  // `request` names the open `session`, the `folder` to watch and the most `seconds` to wait.
  // Outside the registration gate, which a wait would hold for minutes.
  @objc(imapIdle:request:resolver:rejecter:)
  func imapIdle(
    _ scope: [String: Any], request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    ungatedMailbox("imapIdle", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      guard let folder = request["folder"] as? String,
        let seconds = (request["seconds"] as? Double).flatMap({ Int(exactly: $0) })
      else { throw RegistrationError.unavailable }
      return try await $0.imapIdle(
        connection: connection, address: address, generation: generation,
        session: try Self.imapSession(request), folder: folder, seconds: seconds)
    }
  }

  @objc(openMailbox:resolver:rejecter:)
  func openMailbox(
    _ connection: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openMailbox", resolve, reject: reject) {
      try await $0.prepareMailbox(connection)
      return try await $0.openMailbox(connection)
    }
  }

  // Resolves as `openMailbox` does, without its revocation query, so a lookup asks no backend.
  @objc(openCachedMailbox:resolver:rejecter:)
  func openCachedMailbox(
    _ connection: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openCachedMailbox", resolve, reject: reject) { try await $0.openMailbox(connection) }
  }

  // Resolves with each connection's `cache`, as `openMailbox` resolves, or the `code` it would
  // reject with.
  @objc(openSavedMailboxes:resolver:rejecter:)
  func openSavedMailboxes(
    _ connections: [String], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openSavedMailboxes", resolve, reject: reject) {
      try await $0.openSavedMailboxes(connections).mapValues { opened -> [String: Any] in
        switch opened {
        case .success(let cache): ["cache": cache]
        case .failure(let error): ["code": Self.mailboxFailure("openSavedMailboxes", error).0]
        }
      }
    }
  }

  // The routes a wake may name, read under the gate so a removal in progress is never missed.
  @objc(mailboxRoutes:rejecter:)
  func mailboxRoutes(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("mailboxRoutes", resolve, reject: reject) {
      try $0.mailboxRoutes(now: Date().timeIntervalSince1970 * 1_000)
    }
  }

  // Resolves with the next wake hint, or null for a reader a reloaded JavaScript context replaced.
  @objc(nextWake:rejecter:)
  func nextWake(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    Task { @MainActor in resolve(await PushWakes.shared.next().map(PushWakes.hint) ?? NSNull()) }
  }

  @objc(completeWake:result:)
  func completeWake(_ id: String, result: String) {
    Task { @MainActor in
      PushWakes.shared.settle(id, ["synchronized", "ignored"].contains(result) ? result : "failed")
    }
  }

  // Resolves once background time for admitted Sends ends: true after a release, false when it was
  // denied or expired.
  @objc(holdDelivery:rejecter:)
  func holdDelivery(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    Task { @MainActor in DeliveryExecution.shared.hold { resolve($0) } }
  }

  @objc func releaseDelivery() {
    Task { @MainActor in DeliveryExecution.shared.release() }
  }

  // `history`, when not null, carries `segments` (name to document) and the names to `keep`.
  @objc(commitMailbox:expectedRevision:document:history:resolver:rejecter:)
  func commitMailbox(
    _ scope: [String: Any], expectedRevision: Double, document: String, history: [String: Any]?,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("commitMailbox", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      try await $0.prepareMailbox(connection)
      guard let revision = Int(exactly: expectedRevision) else {
        throw RegistrationError.unavailable
      }
      var segments: (segments: [String: String], keep: Set<String>)?
      if let history {
        guard let written = history["segments"] as? [String: String],
          let keep = history["keep"] as? [String]
        else { throw RegistrationError.unavailable }
        segments = (written, Set(keep))
      }
      return try await $0.commitMailbox(
        connection: connection, address: address, expectedRevision: revision, document: document,
        generation: generation, history: segments)
    }
  }

  @objc(openMailboxSegment:name:resolver:rejecter:)
  func openMailboxSegment(
    _ scope: [String: Any], name: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openMailboxSegment", resolve, reject: reject) {
      let (connection, _, generation) = try Self.scope(scope)
      return try await $0.openMailboxSegment(connection: connection, name: name, generation: generation)
    }
  }

  @objc(openDrafts:rejecter:)
  func openDrafts(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openDrafts", resolve, reject: reject) { try await $0.openDrafts() }
  }

  // `commit` carries the document and the assets its Drafts keep.
  @objc(commitDrafts:expectedRevision:commit:resolver:rejecter:)
  func commitDrafts(
    _ owner: String, expectedRevision: Double, commit: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("commitDrafts", resolve, reject: reject) {
      guard let revision = Int(exactly: expectedRevision), revision >= 0,
        let document = commit["document"] as? String, let keep = commit["keep"] as? [String]
      else {
        throw RegistrationError.unavailable
      }
      #if UNWIRED_REGISTRATION_MOCK
        try SyntheticDraftSaveFailure.check()
      #endif
      return try await $0.commitDrafts(
        owner: owner, expectedRevision: revision, document: document, keep: keep)
    }
  }

  @objc(openMailTemplates:rejecter:)
  func openMailTemplates(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openMailTemplates", resolve, reject: reject) { try await $0.openMailTemplates() }
  }

  @objc(commitMailTemplates:expectedRevision:document:resolver:rejecter:)
  func commitMailTemplates(
    _ owner: String, expectedRevision: Double, document: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("commitMailTemplates", resolve, reject: reject) {
      guard let revision = Int(exactly: expectedRevision), revision >= 0 else {
        throw RegistrationError.unavailable
      }
      return try await $0.commitMailTemplates(
        owner: owner, expectedRevision: revision, document: document)
    }
  }

  @objc(openSendReminders:rejecter:)
  func openSendReminders(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openSendReminders", resolve, reject: reject) { try await $0.openSendReminders() }
  }

  @objc(commitSendReminders:expectedRevision:document:resolver:rejecter:)
  func commitSendReminders(
    _ owner: String, expectedRevision: Double, document: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("commitSendReminders", resolve, reject: reject) {
      guard let revision = Int(exactly: expectedRevision), revision >= 0 else {
        throw RegistrationError.unavailable
      }
      return try await $0.commitSendReminders(
      owner: owner, expectedRevision: revision, document: document)
    }
  }

  @objc(openBlockedSenders:rejecter:)
  func openBlockedSenders(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openBlockedSenders", resolve, reject: reject) { try await $0.openBlockedSenders() }
  }

  @objc(commitBlockedSenders:expectedRevision:document:resolver:rejecter:)
  func commitBlockedSenders(
    _ owner: String, expectedRevision: Double, document: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("commitBlockedSenders", resolve, reject: reject) {
      guard let revision = Int(exactly: expectedRevision), revision >= 0 else {
        throw RegistrationError.unavailable
      }
      return try await $0.commitBlockedSenders(
        owner: owner, expectedRevision: revision, document: document)
    }
  }

  @objc(openInboxPreferences:rejecter:)
  func openInboxPreferences(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openInboxPreferences", resolve, reject: reject) {
      try await $0.openInboxPreferences()
    }
  }

  @objc(commitInboxPreferences:expectedRevision:document:resolver:rejecter:)
  func commitInboxPreferences(
    _ owner: String, expectedRevision: Double, document: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("commitInboxPreferences", resolve, reject: reject) {
      guard let revision = Int(exactly: expectedRevision), revision >= 0 else {
        throw RegistrationError.unavailable
      }
      return try await $0.commitInboxPreferences(
        owner: owner, expectedRevision: revision, document: document)
    }
  }

  @objc(openReadingPreferences:rejecter:)
  func openReadingPreferences(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openReadingPreferences", resolve, reject: reject) {
      try await $0.openReadingPreferences()
    }
  }

  @objc(commitReadingPreferences:expectedRevision:document:resolver:rejecter:)
  func commitReadingPreferences(
    _ owner: String, expectedRevision: Double, document: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("commitReadingPreferences", resolve, reject: reject) {
      guard let revision = Int(exactly: expectedRevision), revision >= 0 else {
        throw RegistrationError.unavailable
      }
      return try await $0.commitReadingPreferences(
        owner: owner, expectedRevision: revision, document: document)
    }
  }

  @objc(openComposePreferences:rejecter:)
  func openComposePreferences(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openComposePreferences", resolve, reject: reject) {
      try await $0.openComposePreferences()
    }
  }

  @objc(commitComposePreferences:expectedRevision:document:resolver:rejecter:)
  func commitComposePreferences(
    _ owner: String, expectedRevision: Double, document: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("commitComposePreferences", resolve, reject: reject) {
      guard let revision = Int(exactly: expectedRevision), revision >= 0 else {
        throw RegistrationError.unavailable
      }
      return try await $0.commitComposePreferences(
        owner: owner, expectedRevision: revision, document: document)
    }
  }

  @objc(openPins:rejecter:)
  func openPins(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openPins", resolve, reject: reject) { try await $0.openPins() }
  }

  @objc(commitPins:expectedRevision:document:resolver:rejecter:)
  func commitPins(
    _ owner: String, expectedRevision: Double, document: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("commitPins", resolve, reject: reject) {
      guard let revision = Int(exactly: expectedRevision), revision >= 0 else {
        throw RegistrationError.unavailable
      }
      return try await $0.commitPins(owner: owner, expectedRevision: revision, document: document)
    }
  }

  @objc(openUnsubscribeRequests:rejecter:)
  func openUnsubscribeRequests(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openUnsubscribeRequests", resolve, reject: reject) {
      try await $0.openUnsubscribeRequests()
    }
  }

  @objc(commitUnsubscribeRequests:expectedRevision:document:resolver:rejecter:)
  func commitUnsubscribeRequests(
    _ owner: String, expectedRevision: Double, document: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("commitUnsubscribeRequests", resolve, reject: reject) {
      guard let revision = Int(exactly: expectedRevision), revision >= 0 else {
        throw RegistrationError.unavailable
      }
      return try await $0.commitUnsubscribeRequests(
        owner: owner, expectedRevision: revision, document: document)
    }
  }

  @objc(openWindowPlaces:rejecter:)
  func openWindowPlaces(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openWindowPlaces", resolve, reject: reject) { try await $0.openWindowPlaces() }
  }

  @objc(commitWindowPlaces:expectedRevision:document:resolver:rejecter:)
  func commitWindowPlaces(
    _ owner: String, expectedRevision: Double, document: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("commitWindowPlaces", resolve, reject: reject) {
      guard let revision = Int(exactly: expectedRevision), revision >= 0 else {
        throw RegistrationError.unavailable
      }
      return try await $0.commitWindowPlaces(
        owner: owner, expectedRevision: revision, document: document)
    }
  }

  @objc(openSavedSearches:rejecter:)
  func openSavedSearches(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openSavedSearches", resolve, reject: reject) { try await $0.openSavedSearches() }
  }

  @objc(commitSavedSearches:expectedRevision:document:resolver:rejecter:)
  func commitSavedSearches(
    _ owner: String, expectedRevision: Double, document: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("commitSavedSearches", resolve, reject: reject) {
      guard let revision = Int(exactly: expectedRevision), revision >= 0 else {
        throw RegistrationError.unavailable
      }
      return try await $0.commitSavedSearches(
        owner: owner, expectedRevision: revision, document: document)
    }
  }

  @objc(openComposerRecovery:rejecter:)
  func openComposerRecovery(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openComposerRecovery", resolve, reject: reject) {
      try await $0.openComposerRecovery()
    }
  }

  // `record` carries the Draft's document and the assets it names.
  @objc(writeComposerRecovery:id:record:resolver:rejecter:)
  func writeComposerRecovery(
    _ owner: String, id: String, record: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("writeComposerRecovery", resolve, reject: reject) {
      guard let document = record["document"] as? String,
        let assets = record["assets"] as? [String]
      else { throw RegistrationError.unavailable }
      return try await $0.writeComposerRecovery(
        owner: owner, id: id, document: document, assets: assets)
    }
  }

  @objc(removeComposerRecovery:id:resolver:rejecter:)
  func removeComposerRecovery(
    _ owner: String, id: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("removeComposerRecovery", resolve, reject: reject) {
      try await $0.removeComposerRecovery(id: id)
      return [:]
    }
  }

  @objc(importDraftAsset:id:source:resolver:rejecter:)
  func importDraftAsset(
    _ owner: String, id: String, source: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("importDraftAsset", resolve, reject: reject) {
      try await $0.importDraftAsset(owner: owner, id: id, source: source) { fraction in
        #if UNWIRED_REGISTRATION_MOCK
          defer { SyntheticDraftImportHold.wait() }
        #endif
        self.queue.async {
          guard self.listening else { return }
          self.sendEvent(withName: "draftImportProgress", body: ["id": id, "fraction": fraction])
        }
      }
    }
  }

  @objc(readDraftAsset:asset:resolver:rejecter:)
  func readDraftAsset(
    _ owner: String, asset: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("readDraftAsset", resolve, reject: reject) {
      guard let id = asset["id"] as? String, let digest = asset["digest"] as? String,
        let type = asset["type"] as? String
      else { throw RegistrationError.unavailable }
      return try await $0.readDraftAsset(
        owner: owner, id: id, digest: digest, type: type,
        preview: asset["preview"] as? Bool ?? true)
    }
  }

  @objc(discardDraftAsset:id:resolver:rejecter:)
  func discardDraftAsset(
    _ owner: String, id: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("discardDraftAsset", resolve, reject: reject) {
      try await $0.discardDraftAsset(id: id)
      return [:]
    }
  }

  // The system picker waits for the person, so it does not hold the mailbox operation gate.
  @objc(discardPickedDraftFiles:resolver:rejecter:)
  func discardPickedDraftFiles(
    _ uris: [String], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    Task { @MainActor in
      await Task.detached(priority: .userInitiated) {
        for uri in uris {
          if let file = URL(string: uri), file.isFileURL {
            RegistrationStore.discardPickedDraftFile(file)
          }
        }
      }.value
      resolve([:])
    }
  }

  // The system picker waits for the person, so it does not hold the mailbox operation gate.
  @objc(pickDraftFiles:resolver:rejecter:)
  func pickDraftFiles(
    _ source: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    DispatchQueue.main.async {
      Task { @MainActor in
        do {
          resolve(try await DraftFilePicker.pick(source))
        } catch {
          Self.logger.error("pickDraftFiles failed: unavailable")
          reject("unavailable", "The files could not be added.", nil)
        }
      }
    }
  }

  // The connection, address and generation that every mailbox call names.
  private static func scope(_ scope: [String: Any]) throws -> (String, String, String) {
    guard let connection = scope["connection"] as? String,
      let address = scope["address"] as? String,
      let generation = scope["generation"] as? String
    else { throw RegistrationError.unavailable }
    return (connection, address, generation)
  }

  @objc(openMessageBody:id:resolver:rejecter:)
  func openMessageBody(
    _ scope: [String: Any], id: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openMessageBody", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.openMessageBody(
        connection: connection, address: address, generation: generation, id: id)
    }
  }

  @objc(readMessageBodies:ids:resolver:rejecter:)
  func readMessageBodies(
    _ scope: [String: Any], ids: [String], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("readMessageBodies", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.readMessageBodies(
        connection: connection, address: address, generation: generation, ids: ids)
    }
  }

  @objc(commitMessageBody:id:admission:resolver:rejecter:)
  func commitMessageBody(
    _ scope: [String: Any], id: String, admission: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("commitMessageBody", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.commitMessageBody(
        connection: connection, address: address, generation: generation, id: id,
        admission: admission)
    }
  }

  @objc(listMessageBodies:ids:resolver:rejecter:)
  func listMessageBodies(
    _ scope: [String: Any], ids: [String], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("listMessageBodies", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      return try await $0.listMessageBodies(
        connection: connection, address: address, generation: generation, ids: ids)
    }
  }

  @objc(retainMessageBodies:ids:protectedIds:resolver:rejecter:)
  func retainMessageBodies(
    _ scope: [String: Any], ids: [String], protectedIds: [String],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("retainMessageBodies", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      guard let value = scope["revision"] as? Double,
        let revision = Int(exactly: value), revision >= 0
      else { throw RegistrationError.unavailable }
      return try await $0.retainMessageBodies(
        connection: connection, address: address, generation: generation,
        expectedRevision: revision, ids: ids, protectedIds: protectedIds)
    }
  }

  // The message and exact source a remote content call names below its mailbox.
  private static func resource(_ resource: [String: Any]) throws -> (String, String) {
    guard let id = resource["id"] as? String, let url = resource["url"] as? String else {
      throw RegistrationError.unavailable
    }
    return (id, url)
  }

  @objc(openRemoteContent:resource:resolver:rejecter:)
  func openRemoteContent(
    _ scope: [String: Any], resource: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("openRemoteContent", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      let (id, url) = try Self.resource(resource)
      return try await $0.openRemoteContent(
        connection: connection, address: address, generation: generation, id: id, url: url)
    }
  }

  @objc(touchRemoteContent:resource:resolver:rejecter:)
  func touchRemoteContent(
    _ scope: [String: Any], resource: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("touchRemoteContent", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      let (id, url) = try Self.resource(resource)
      return try await $0.touchRemoteContent(
        connection: connection, address: address, generation: generation, id: id, url: url)
    }
  }

  @objc(commitRemoteContent:resource:admission:resolver:rejecter:)
  func commitRemoteContent(
    _ scope: [String: Any], resource: [String: Any], admission: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("commitRemoteContent", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      let (id, url) = try Self.resource(resource)
      return try await $0.commitRemoteContent(
        connection: connection, address: address, generation: generation, id: id, url: url,
        admission: admission)
    }
  }

  // Checks the mailbox under the operation gate, then fetches without holding it, so a slow image
  // server never stalls Gmail or registration, and checks the mailbox again before resolving.
  @objc(fetchRemoteContent:url:request:resolver:rejecter:)
  func fetchRemoteContent(
    _ scope: [String: Any], url: String, request: [String: Any], resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    DispatchQueue.main.async {
      guard let session = request["session"] as? String,
        let requestID = request["request"] as? String,
        let key = try? Self.remoteLoadKey(scope, session: session)
      else {
        reject("refused", "The image cannot be loaded.", nil)
        return
      }
      let load = Self.remoteLoads[key] ?? RemoteLoad()
      let budget = load.budget
      Self.remoteLoads[key] = load
      guard load.requests[requestID] == nil else {
        reject("refused", "The image cannot be loaded.", nil)
        return
      }
      load.requests[requestID] = Task { @MainActor in
        defer { load.requests.removeValue(forKey: requestID) }
        do {
          let (connection, address, generation) = try Self.scope(scope)
          let owned = {
            try await Self.operations.perform {
              try await self.store().remoteContentOwner(
                connection: connection, address: address, generation: generation)
            }
          }
          try Task.checkCancellation()
          try budget.checkDeadline()
          try await owned()
          #if UNWIRED_REGISTRATION_MOCK || UNWIRED_ASSISTANCE_MOCK || UNWIRED_ASSISTANCE_QUALIFICATION
            // Every mock scenario build stays deterministic and never reaches a real server.
            throw RemoteContentError.refused
          #else
            guard let target = URL(string: url) else { throw RemoteContentError.refused }
            let data = try await RemoteContentFetcher(
              exchange: { try await RemoteTransport(budget: budget).exchange($0) },
              budget: budget
            ).fetch(target)
            try Task.checkCancellation()
            try await owned()
            resolve(["data": data.base64EncodedString()])
          #endif
        } catch RemoteContentError.refused {
          reject("refused", "The image cannot be loaded.", nil)
        } catch RemoteContentError.unavailable, RemoteContentError.unanswered {
          reject("unavailable", "The image could not be reached.", nil)
        } catch {
          Self.rejectMailbox("fetchRemoteContent", error, reject)
        }
      }
    }
  }

  private static func remoteLoadKey(_ scope: [String: Any], session: String) throws -> String {
    let (connection, address, generation) = try Self.scope(scope)
    return try JSONEncoder().encode([connection, address, generation, session]).base64EncodedString()
  }

  @objc(cancelRemoteContent:session:finished:resolver:rejecter:)
  func cancelRemoteContent(
    _ scope: [String: Any], session: String, finished: Bool, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    DispatchQueue.main.async {
      do {
        let key = try Self.remoteLoadKey(scope, session: session)
        if let load = Self.remoteLoads[key] {
          for task in load.requests.values { task.cancel() }
          load.requests.removeAll()
          if finished { Self.remoteLoads.removeValue(forKey: key) }
        }
        resolve([:])
      } catch { Self.rejectMailbox("cancelRemoteContent", error, reject) }
    }
  }

  @objc(clearRemoteContent:rejecter:)
  func clearRemoteContent(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("clearRemoteContent", resolve, reject: reject) {
      try await $0.clearRemoteContent()
      return [:]
    }
  }

  // Sends a one-click unsubscribe request once and resolves `{ outcome }`: sent, failed or
  // uncertain. No mailbox credential or session takes part.
  @objc(requestUnsubscribe:resolver:rejecter:)
  func requestUnsubscribe(
    _ url: String, resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    Task { @MainActor in
      #if UNWIRED_REGISTRATION_MOCK || UNWIRED_ASSISTANCE_MOCK || UNWIRED_ASSISTANCE_QUALIFICATION
        // Every mock scenario build stays deterministic and never reaches a real server: the
        // URL's last segment names the outcome, failed when it names none.
        let outcome =
          URL(string: url).flatMap { OneClickUnsubscribe.Outcome(rawValue: $0.lastPathComponent) }
          ?? .failed
      #else
        let budget = RemoteContentBudget(bytes: 1024 * 1024)
        let outcome =
          if let target = URL(string: url) {
            await OneClickUnsubscribe(
              fetcher: RemoteContentFetcher(
                exchange: { try await RemoteTransport(budget: budget).exchange($0) }, budget: budget)
            ).send(target)
          } else {
            OneClickUnsubscribe.Outcome.failed
          }
      #endif
      resolve(["outcome": outcome.rawValue])
    }
  }

  // The device-local remote content policies, as TypeScript encoded them; never synchronized.
  private static let remoteContentSettingsKey = "dev.unwired.remote-content-settings"

  @objc(remoteContentSettings:rejecter:)
  func remoteContentSettings(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    let settings = UserDefaults.standard.string(forKey: Self.remoteContentSettingsKey)
    resolve(["settings": settings.map { $0 as Any } ?? NSNull()])
  }

  @objc(setRemoteContentSettings:resolver:rejecter:)
  func setRemoteContentSettings(
    _ settings: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    UserDefaults.standard.set(settings, forKey: Self.remoteContentSettingsKey)
    resolve([:])
  }

  // Small device-local interface preferences, such as a hint already shown; never synchronized.
  private static func preferenceKey(_ key: String) -> String { "dev.unwired.preference.\(key)" }

  @objc(preference:resolver:rejecter:)
  func preference(
    _ key: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    let value = UserDefaults.standard.string(forKey: Self.preferenceKey(key))
    resolve(["value": value.map { $0 as Any } ?? NSNull()])
  }

  @objc(setPreference:value:resolver:rejecter:)
  func setPreference(
    _ key: String, value: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    UserDefaults.standard.set(value, forKey: Self.preferenceKey(key))
    resolve([:])
  }

  // Mail Assistance Enablement for the signed-in Product Account, which `owner` names.
  @objc(mailAssistance:rejecter:)
  func mailAssistance(
    _ resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("mailAssistance", resolve, reject: reject) { try $0.mailAssistance() }
  }

  @objc(setMailAssistance:profiles:privateCloud:resolver:rejecter:)
  func setMailAssistance(
    _ owner: String, profiles: [String], privateCloud: [String],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("setMailAssistance", resolve, reject: reject) {
      try $0.setMailAssistance(owner: owner, profiles: profiles, privateCloud: privateCloud)
    }
  }

  @objc(saveAttachment:attachment:resolver:rejecter:)
  func saveAttachment(
    _ scope: [String: Any], attachment: [String: Any],
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("saveAttachment", resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      guard let name = attachment["name"] as? String, let data = attachment["data"] as? String,
        let value = attachment["size"] as? Double, let size = Int(exactly: value), size >= 0
      else { throw RegistrationError.unavailable }
      return try await $0.saveAttachment(
        connection: connection, address: address, generation: generation, name: name,
        data: data, size: size, protectedFiles: Set(Self.presentedAttachments.keys))
    }
  }

  @objc(discardAttachment:file:resolver:rejecter:)
  func discardAttachment(
    _ scope: [String: Any], file: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    mailbox("discardAttachment", resolve, reject: reject) {
      Self.renewalOrigins = Self.renewalOrigins.filter { $0.value.file != file }
      let (connection, _, _) = try Self.scope(scope)
      // A file the system is still previewing or sharing is deleted when that presentation ends.
      if Self.presentedAttachments[file] != nil {
        Self.deferredDiscards[file] = connection
        return [:]
      }
      try await $0.discardAttachment(connection: connection, file: file)
      return [:]
    }
  }

  // Presentation leases: active previews and shares by file, and discards waiting for them.
  @MainActor private static var presentedAttachments: [String: Int] = [:]
  @MainActor private static var deferredDiscards: [String: String] = [:]
  // The file and window of a presentation refused for a renewed mailbox generation, by request.
  @MainActor private static var renewalOrigins:
    [String: (file: String, origin: PresentationOrigin)] = [:]

  @MainActor private static func endPresentation(_ file: String) {
    let remaining = (Self.presentedAttachments[file] ?? 1) - 1
    Self.presentedAttachments[file] = remaining > 0 ? remaining : nil
    guard remaining <= 0, let connection = Self.deferredDiscards.removeValue(forKey: file),
      let store = Self.sharedStore
    else { return }
    Task { @MainActor in
      do {
        try await Self.operations.perform {
          // A queued Open/Share may have acquired a new lease while this task awaited the gate.
          if Self.presentedAttachments[file] != nil {
            Self.deferredDiscards[file] = connection
            return
          }
          try await store.discardAttachment(connection: connection, file: file)
        }
      } catch {
        Self.logger.error("Deferred attachment discard failed: unavailable")
      }
    }
  }

  // Resolves once the preview or share sheet is shown. Save to Files resolves once the person
  // saved, with the copy's file name, folder and a link that shows it in Files, or cancelled; the
  // picker waits outside the storage gate.
  @objc(presentAttachment:file:action:request:resolver:rejecter:)
  func presentAttachment(
    _ scope: [String: Any], file: String, action: String, request: String,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    // The initiating window is captured before waiting for the gate or storage. A request the
    // reader repeats once a foreground restore renewed the generation keeps its first window.
    DispatchQueue.main.async {
      let origin =
        Self.renewalOrigins.removeValue(forKey: request)?.origin ?? AttachmentPresenter.origin()
      self.presentAttachment(
        scope, file: file, action: action, request: request, from: origin, resolve: resolve,
        reject: reject)
    }
  }

  @MainActor private func presentAttachment(
    _ scope: [String: Any], file: String, action: String, request: String,
    from origin: PresentationOrigin,
    resolve: @escaping RCTPromiseResolveBlock, reject: @escaping RCTPromiseRejectBlock
  ) {
    let save = AttachmentPresenter.Action(rawValue: action)?.saves == true
    mailbox("presentAttachment", save ? { _ in } : resolve, reject: reject) {
      let (connection, address, generation) = try Self.scope(scope)
      guard let action = AttachmentPresenter.Action(rawValue: action) else {
        throw RegistrationError.unavailable
      }
      let url: URL
      do {
        url = try await $0.attachmentFile(
          connection: connection, address: address, generation: generation, file: file)
      } catch PrivateInboxError.mailboxInvalidated {
        // The refused request keeps its window for the Inbox to repeat it.
        Self.renewalOrigins[request] = (file, origin)
        throw PrivateInboxError.mailboxInvalidated
      }
      Self.presentedAttachments[file, default: 0] += 1
      #if os(macOS)
        // Saving to Downloads needs no window; the copy is written outside the storage gate.
        if [.downloads, .downloadsKeepBoth, .downloadsReplace].contains(action) {
          Task {
            let saved = await AttachmentPresenter.saveToDownloads(url, action)
            Self.endPresentation(file)
            guard let folder = AttachmentPresenter.downloads else {
              return reject("unavailable", nil, nil)
            }
            let name = FileManager.default.displayName(atPath: folder.path)
            switch saved {
            case .saved(let copy): resolve(Self.savedCopy(copy))
            case .exists: resolve(["exists": name])
            case .failed: resolve(["failed": name])
            }
          }
          return [:]
        }
      #endif
      let presented = AttachmentPresenter.present(
        url, action: action, from: origin,
        failed: { folder in
          Self.endPresentation(file)
          resolve(["failed": FileManager.default.displayName(atPath: folder.path)])
        }
      ) { saved in
        Self.endPresentation(file)
        if save { resolve(saved.map(Self.savedCopy) ?? ["cancelled": true]) }
      }
      guard presented else {
        Self.endPresentation(file)
        throw RegistrationError.unavailable
      }
      return [:]
    }
  }

  // A saved copy as the reader reports it: its actual name, the folder's name as Files or Finder
  // shows it, and the Files link that opens it there, or on the Mac its file URL for Finder and
  // whether it is in Downloads.
  private static func savedCopy(_ url: URL) -> [String: Any] {
    let folder = url.deletingLastPathComponent()
    #if os(macOS)
      let show = url.absoluteString
    #else
      var link = URLComponents()
      link.scheme = "shareddocuments"
      link.host = ""
      link.path = url.path
      let show = link.url?.absoluteString ?? ""
    #endif
    var copy: [String: Any] = [
      "name": url.lastPathComponent,
      "folder": FileManager.default.displayName(atPath: folder.path),
      "show": show,
    ]
    #if os(macOS)
      // A copy in Downloads lets the reader offer Save to Downloads next time.
      if folder.resolvingSymlinksInPath().path == AttachmentPresenter.downloads?.path {
        copy["downloads"] = true
      }
    #endif
    return copy
  }

  // Copy on the Recovery Key step: the key stays off Universal Clipboard and leaves the
  // pasteboard after two minutes.
  @objc(copyRecoveryKey:resolver:rejecter:)
  func copyRecoveryKey(
    _ key: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    DispatchQueue.main.async {
      #if os(iOS)
        UIPasteboard.general.setItems(
          [["public.utf8-plain-text": key]],
          options: [.localOnly: true, .expirationDate: Date(timeIntervalSinceNow: 120)])
        resolve(NSNull())
      #else
        RecoveryKeyPasteboard.copy(key) ? resolve(NSNull()) : reject("unavailable", nil, nil)
      #endif
    }
  }

  // Print… on the Mac's Recovery Key step: the system print panel, as a sheet on the window that
  // asked, with `contents` on one page. Resolves once the panel closes, printed or cancelled.
  @objc(printRecoveryKey:resolver:rejecter:)
  func printRecoveryKey(
    _ contents: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    DispatchQueue.main.async {
      #if os(macOS)
        let presented = RecoveryKeyPrint.present(
          contents, from: AttachmentPresenter.origin()
        ) { resolve(NSNull()) }
        if !presented { reject("unavailable", nil, nil) }
      #else
        reject("unavailable", nil, nil)
      #endif
    }
  }

  // Save to Files on the Recovery Key step: the system picker saves a copy of a plain-text file
  // where the person chooses, and the app's temporary file is deleted once the picker closes.
  // Resolves "saved" or "cancelled".
  @objc(saveRecoveryKey:contents:resolver:rejecter:)
  func saveRecoveryKey(
    _ name: String, contents: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    DispatchQueue.main.async {
      let origin = AttachmentPresenter.origin()
      do {
        let file = try stageExport(
          Data(contents.utf8), named: name, under: Self.recoveryKeyExports)
        let discard = {
          _ = try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        let presented = AttachmentPresenter.present(
          file, action: .save, from: origin,
          failed: { _ in
            discard()
            reject("unavailable", nil, nil)
          }
        ) { saved in
          discard()
          resolve(saved == nil ? "cancelled" : "saved")
        }
        guard presented else {
          discard()
          throw RegistrationError.unavailable
        }
      } catch {
        reject("unavailable", nil, nil)
      }
    }
  }

  // Export as PDF… in the iPad reader's More: the system picker saves a copy of the PDF rendered at
  // the file URL `pdf`, named after the message's subject, where the person chooses; the rendered
  // PDF is deleted once staged and the staged copy once the picker closes. Resolves "saved" or
  // "cancelled".
  @objc(saveMessagePDF:name:resolver:rejecter:)
  func saveMessagePDF(
    _ pdf: String, name: String, resolve: @escaping RCTPromiseResolveBlock,
    reject: @escaping RCTPromiseRejectBlock
  ) {
    DispatchQueue.main.async {
      let origin = AttachmentPresenter.origin()
      let rendered = URL(string: pdf)
      defer {
        if let rendered, rendered.isFileURL { _ = try? FileManager.default.removeItem(at: rendered) }
      }
      do {
        guard let rendered, rendered.isFileURL else { throw RegistrationError.unavailable }
        // As on the Mac: a file name cannot hold a slash or a colon, and a subject such as
        // "Contract.docx" keeps its own ending before the PDF's. A name holds at most 255 bytes.
        var title = name.components(separatedBy: CharacterSet(charactersIn: "/:"))
          .joined(separator: "-")
        let pdfEnding =
          (title as NSString).pathExtension.caseInsensitiveCompare("pdf") == .orderedSame
        if !pdfEnding || title.utf8.count > 255 {
          var stem = pdfEnding ? (title as NSString).deletingPathExtension : title
          while stem.utf8.count > 251 { stem.removeLast() }
          title = stem + ".pdf"
        }
        let file = try stageExport(
          Data(contentsOf: rendered), named: title, under: Self.messagePDFExports)
        let discard = {
          _ = try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        let presented = AttachmentPresenter.present(
          file, action: .save, from: origin,
          failed: { _ in
            discard()
            reject("unavailable", nil, nil)
          }
        ) { saved in
          discard()
          resolve(saved == nil ? "cancelled" : "saved")
        }
        guard presented else {
          discard()
          throw RegistrationError.unavailable
        }
      } catch {
        reject("unavailable", nil, nil)
      }
    }
  }

  // Deletes the PDF rendered at the file URL `pdf` that Export as PDF… no longer saves, because the
  // reader moved on while it rendered.
  @objc(discardMessagePDF:resolver:rejecter:)
  func discardMessagePDF(
    _ pdf: String, resolve: @escaping RCTPromiseResolveBlock,
    reject _: @escaping RCTPromiseRejectBlock
  ) {
    if let rendered = URL(string: pdf), rendered.isFileURL {
      try? FileManager.default.removeItem(at: rendered)
    }
    resolve(nil)
  }

  // Native Draft sync's Product Sync calls; each carries the device proof, and Convex sees only
  // opaque payloads.
  @MainActor private static func productSync(base: URL) -> ProductSyncBackend {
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
