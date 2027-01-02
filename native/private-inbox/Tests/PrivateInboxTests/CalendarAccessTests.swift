import Foundation
import Testing

@testable import PrivateInbox

@MainActor struct CalendarAccessTests {
  private let google = SyntheticGoogleRegistrationProvider()
  private let directory = FileManager.default.temporaryDirectory.appending(
    path: UUID().uuidString)
  private let service = "dev.unwired.calendar.tests.\(UUID().uuidString)"

  // A registration with one Gmail connection, whose Google account may have calendar scopes.
  private func registered(
    deviceRevoked: @escaping () async throws -> Bool = { false },
    _ body: (RegistrationStore, CalendarAccess) async throws -> Void
  )
    async throws
  {
    let keys = DeviceKeychain(service: service, items: .init(RecordingKeychain()))
    defer { try? FileManager.default.removeItem(at: directory) }
    google.scopes = [RegistrationStore.gmailScope]
    google.gmailReply = { url, _ in
      url.path().hasSuffix("/calendarList/primary")
        ? (200, Data(#"{"id":"mara@example.invalid"}"#.utf8))
        : (200, Data(#"{"items":[]}"#.utf8))
    }
    let store = google.store(
      keys: keys,
      mailCache: PrivateInboxStore(
        directory: directory, service: service, items: .init(RecordingKeychain()),
        protectedDataAvailable: { true }), deviceRevoked: { _ in try await deviceRevoked() })
    store.stopErrorReporting = {}
    _ = try await store.signIn()
    _ = try await store.authorizeGmail()
    let account = try #require(try store.saved().product?.productAccountId)
    try await body(store, SessionVault(store).calendars(account: account))
  }

  @Test func aMailboxGrantNeverOpensCalendars() async throws {
    try await registered { store, access in
      // Google merges scopes, so the mailbox's own token could read calendars.
      google.scopes.formUnion(RegistrationStore.calendarScopes)
      _ = try await store.authorizeGmail()
      #expect(try await access.connections().isEmpty)
    }
  }

  @Test func decliningCalendarAccessKeepsGmail() async throws {
    try await registered { store, access in
      let mailbox = try #require(try store.saved().connections.first)
      google.calendarScopes = ["https://www.googleapis.com/auth/calendar.calendarlist.readonly"]
      await #expect(throws: RegistrationError.declined) {
        _ = try await access.connect(profile: "default", suggesting: nil)
      }
      google.outcome = .cancelled
      await #expect(throws: RegistrationError.cancelled) {
        _ = try await access.connect(profile: "default", suggesting: nil)
      }
      #expect(try await access.connections().isEmpty)
      let kept = try #require(try store.saved().connections.first)
      #expect(kept.credential == mailbox.credential && kept.authorizationNeeded != true)
    }
  }

  @Test func aConnectionReadsOnlySelectedCalendarsInItsProfile() async throws {
    try await registered { store, access in
      let id = try await access.connect(profile: "default", suggesting: "mara@example.invalid")
      #expect(google.hints.last == "mara@example.invalid")
      let connection = try #require(try await access.connections().first)
      #expect(connection.selected == ["mara@example.invalid"])
      #expect(connection.profile == "default")
      let span = DateInterval(start: Date(timeIntervalSince1970: 0), duration: 86400)
      _ = try await access.events(id, calendar: "mara@example.invalid", in: span, page: nil)
      let request = try #require(google.gmailRequests.last)
      #expect(request.host() == "www.googleapis.com")
      #expect(request.path().contains("/calendars/mara%40example%2Einvalid/events"))
      let sent = google.gmailRequests.count
      await #expect(throws: CalendarAccess.Failure.removed) {
        _ = try await access.events(id, calendar: "family", in: span, page: nil)
      }
      #expect(google.gmailRequests.count == sent)
      try await access.select(["family"], connection: id)
      _ = try await access.events(id, calendar: "family", in: span, page: nil)
      #expect(google.gmailBodies.allSatisfy { $0 == nil })
      _ = store
    }
  }

  @Test func onlyARefusedGrantAsksToSignInAgain() async throws {
    try await registered { store, access in
      let id = try await access.connect(profile: "default", suggesting: nil)
      try await access.select(["mara@example.invalid", "family"], connection: id)
      func needed() async throws -> Bool? {
        try await access.connections().first?.authorizationNeeded
      }
      for failure in [URLError(.notConnectedToInternet) as any Error, URLError(.badServerResponse)]
      {
        google.refreshFailure = failure
        await #expect(throws: (any Error).self) { _ = try await access.calendars(id, page: nil) }
        #expect(try await needed() == false)
      }
      google.refreshFailure = nil
      // A usage limit, and a Google project whose Calendar API is off: neither offline nor the
      // person's to sign in for.
      for reason in ["rateLimitExceeded", "accessNotConfigured"] {
        google.gmailReply = { _, _ in
          (403, Data(#"{"error":{"errors":[{"reason":"\#(reason)"}]}}"#.utf8))
        }
        await #expect(throws: RegistrationError.self) {
          _ = try await access.calendars(id, page: nil)
        }
      }
      #expect(try await needed() == false)
      google.refreshFailure = NSError(domain: "org.openid.appauth.oauth_token", code: -10)
      await #expect(throws: CalendarAccess.Failure.authorizationRequired) {
        _ = try await access.calendars(id, page: nil)
      }
      #expect(try await needed() == true)
      #expect(try store.saved().connections.first?.authorizationNeeded != true)

      google.refreshFailure = nil
      google.gmailReply = { _, _ in (200, Data(#"{"id":"mara@example.invalid"}"#.utf8)) }
      let subject = google.subject
      google.subject = "another-account"
      await #expect(throws: CalendarAccess.Failure.accountChanged) {
        _ = try await access.connect(profile: "default", renewing: id, suggesting: nil)
      }
      google.subject = subject
      #expect(
        try await access.connect(profile: "default", renewing: id, suggesting: nil) == id)
      let renewed = try #require(try await access.connections().first)
      #expect(!renewed.authorizationNeeded)
      #expect(renewed.selected == ["mara@example.invalid", "family"])
    }
  }

  private let event = Data(#"{"id":"e1","summary":"Dentist"}"#.utf8)
  private nonisolated func refusal(_ reason: String) -> Data {
    Data(#"{"error":{"errors":[{"reason":"\#(reason)"}]}}"#.utf8)
  }

  @Test func anEventIsAddedOnceToASelectedCalendarAndMailsNobody() async throws {
    try await registered { _, access in
      let id = try await access.connect(profile: "default", suggesting: nil)
      let first = google.gmailRequests.count
      await #expect(throws: CalendarAccess.Failure.removed) {
        try await access.add(event, event: "e1", to: "family", connection: id, confirming: false)
      }
      #expect(google.gmailRequests.count == first)
      google.gmailReply = { _, body in (200, body ?? Data()) }
      let saved = try await access.add(
        event, event: "e1", to: "mara@example.invalid", connection: id, confirming: false)
      #expect(saved == event)
      #expect(google.gmailRequests.count == first + 1)
      let request = try #require(google.gmailRequests.last)
      #expect(
        request.absoluteString
          == "https://www.googleapis.com/calendar/v3/calendars/mara%40example%2Einvalid/events?sendUpdates=none"
      )
      #expect(google.gmailMethods.last == "POST")
    }
  }

  /// Google can have saved the event although no answer arrived. Another try finds it.
  @Test func aLostAnswerNeverAddsASecondEvent() async throws {
    try await registered { _, access in
      let id = try await access.connect(profile: "default", suggesting: nil)
      var calendar: [String: Data] = [:]
      var posts = 0
      @MainActor func add(confirming: Bool) async throws -> Data {
        try await access.add(
          event, event: "e1", to: "mara@example.invalid", connection: id, confirming: confirming)
      }
      func answer(_ url: URL, _ body: Data?) -> (Int, Data) {
        guard let body else { return calendar["e1"].map { (200, $0) } ?? (404, Data()) }
        posts += 1
        guard calendar["e1"] == nil else { return (409, refusal("duplicate")) }
        calendar["e1"] = body
        return (200, body)
      }
      google.gmailReply = {
        _ = answer($0, $1)
        throw GmailRequestInterrupted()
      }
      await #expect(throws: CalendarAccess.Failure.unconfirmed) { try await add(confirming: false) }
      // While Google cannot be asked, nobody knows.
      google.refreshFailure = URLError(.notConnectedToInternet)
      await #expect(throws: CalendarAccess.Failure.unconfirmed) { try await add(confirming: true) }
      google.refreshFailure = nil
      google.gmailReply = answer
      #expect(try await add(confirming: true) == event)
      #expect(posts == 1)
      // Google answers that the ID is taken, and the event is the one that was sent.
      #expect(try await add(confirming: false) == event)
      #expect(calendar.count == 1)
      // It never arrived, so it is sent again.
      calendar = [:]
      #expect(try await add(confirming: true) == event)
      // The ID is taken, and the event cannot be read.
      google.gmailReply = { url, body in
        if body == nil { throw RegistrationError.unavailable }
        return answer(url, body)
      }
      await #expect(throws: CalendarAccess.Failure.unconfirmed) { try await add(confirming: false) }
      // The calendar was withdrawn with the event in it, whatever Google answers to the next request.
      // It can also have become readable again only after the lookup.
      for (status, reason) in [
        (404, "notFound"), (429, "rateLimitExceeded"), (400, "invalid"),
        (403, "requiredAccessLevel"),
      ] {
        google.gmailReply = { _, body in
          body == nil ? (404, self.refusal("notFound")) : (status, self.refusal(reason))
        }
        await #expect(throws: CalendarAccess.Failure.unconfirmed) {
          try await add(confirming: true)
        }
      }
      // The ID is taken, and the account lost its permission before the event was read.
      google.gmailReply = { _, body in
        body == nil ? (401, Data()) : (409, self.refusal("duplicate"))
      }
      await #expect(throws: CalendarAccess.Failure.unconfirmed) { try await add(confirming: false) }
      #expect(try await access.connections().first?.authorizationNeeded == true)
      await #expect(throws: CalendarAccess.Failure.authorizationRequired) {
        try await add(confirming: true)
      }
    }
  }

  @Test func onlyAnAnswerThatCanFollowASaveIsUnconfirmed() async throws {
    try await registered { _, access in
      let calendar = "mara@example.invalid"
      let id = try await access.connect(profile: "default", suggesting: nil)
      @MainActor func failure(_ reply: @escaping (URL, Data?) throws -> (Int, Data)) async
        -> CalendarAccess.Failure?
      {
        google.gmailReply = reply
        do {
          _ = try await access.add(
            event, event: "e1", to: calendar, connection: id, confirming: false)
          Issue.record("It was added")
          return nil
        } catch { return error as? CalendarAccess.Failure }
      }
      #expect(await failure { _, _ in (500, Data()) } == .unconfirmed)
      // The transport's answer for a request that never left this device.
      google.gmailReply = { _, _ in throw GmailTransport.failure(URLError(.notConnectedToInternet))
      }
      await #expect {
        _ = try await access.add(
          event, event: "e1", to: calendar, connection: id, confirming: false)
      } throws: { SessionVault.isOffline($0) }
      #expect(await failure { _, _ in (400, Data()) } == nil)
      #expect(await failure { _, _ in (403, self.refusal("rateLimitExceeded")) } == nil)
      #expect(await failure { _, _ in (403, self.refusal("requiredAccessLevel")) } == .refused)
      #expect(await failure { _, _ in (404, self.refusal("notFound")) } == .refused)
      #expect(try await access.connections().first?.authorizationNeeded == false)
      #expect(
        await failure { _, _ in (403, self.refusal("insufficientPermissions")) }
          == .authorizationRequired)
      #expect(try await access.connections().first?.authorizationNeeded == true)
      // Nothing is sent until the person signs in again.
      let sent = google.gmailRequests.count
      #expect(await failure { _, _ in (200, Data()) } == .authorizationRequired)
      #expect(google.gmailRequests.count == sent)
    }
  }

  @Test func disconnectingBeforeTheRequestStartsAddsNothing() async throws {
    try await registered { _, access in
      let id = try await access.connect(profile: "default", suggesting: nil)
      google.beforeGmail = { try? await access.disconnect(id) }
      google.gmailReply = { _, _ in
        Issue.record("The event was sent")
        return (200, Data())
      }
      await #expect(throws: CalendarAccess.Failure.removed) {
        try await access.add(
          event, event: "e1", to: "mara@example.invalid", connection: id, confirming: false)
      }
    }
  }

  /// A provider write needs a current proof, as for mail.
  @Test(arguments: [false, true]) func onlyATrustedDeviceAddsEvents(confirming: Bool) async throws {
    var revoked: Result<Bool, any Error> = .failure(URLError(.notConnectedToInternet))
    try await registered(deviceRevoked: { try revoked.get() }) { store, access in
      let id = try await access.connect(profile: "default", suggesting: nil)
      google.gmailReply = { _, body in
        if body != nil { Issue.record("The event was sent") }
        return (404, Data())
      }
      @MainActor func add() async throws {
        _ = try await access.add(
          event, event: "e1", to: "mara@example.invalid", connection: id, confirming: confirming)
      }
      await #expect {
        try await add()
      } throws: {
        confirming
          ? $0 as? CalendarAccess.Failure == .unconfirmed : SessionVault.isOffline($0)
      }
      revoked = .success(true)
      await #expect(throws: RegistrationError.revoked) { try await add() }
      #expect(try store.load()?.product == nil)
    }
  }

  /// Grants from before the apps added events had another scope.
  @Test func aGrantThatOnlyReadsAsksToSignInOnce() async throws {
    try await registered { store, access in
      let id = try await access.connect(profile: "default", suggesting: nil)
      var saved = try store.saved()
      saved.calendars?[0].addsEvents = nil
      try store.save(saved)
      #expect(try await access.connections().first?.authorizationNeeded == true)
      #expect(try await access.connect(profile: "default", renewing: id, suggesting: nil) == id)
      #expect(try await access.connections().first?.authorizationNeeded == false)
    }
  }

  @Test func disconnectingWhileReadingKeepsGmailAndAnswersNothing() async throws {
    try await registered { store, access in
      let mailbox = try #require(try store.saved().connections.first)
      let id = try await access.connect(profile: "default", suggesting: nil)
      google.beforeGmail = { try? await access.disconnect(id) }
      await #expect(throws: CalendarAccess.Failure.removed) {
        _ = try await access.calendars(id, page: nil)
      }
      #expect(try await access.connections().isEmpty)
      #expect(try store.saved().connections.first?.credential == mailbox.credential)
    }
  }

  @Test func aRemovalDuringTheTokenRefreshSendsNoRequest() async throws {
    try await registered { _, access in
      let span = DateInterval(start: Date(timeIntervalSince1970: 0), duration: 86400)
      let id = try await access.connect(profile: "default", suggesting: nil)
      let sent = google.gmailRequests.count
      google.beforeRefresh = { try? await access.select([], connection: id) }
      await #expect(throws: CalendarAccess.Failure.removed) {
        _ = try await access.events(id, calendar: "mara@example.invalid", in: span, page: nil)
      }
      google.beforeRefresh = { try? await access.disconnect(id) }
      await #expect(throws: CalendarAccess.Failure.removed) {
        _ = try await access.calendars(id, page: nil)
      }
      #expect(google.gmailRequests.count == sent)
    }
  }

  @Test func aRemovedDeviceSendsNoRequestAfterAFailedPurge() async throws {
    try await registered { store, access in
      let device = try #require(try store.saved().product?.trustedDeviceId)
      let id = try await access.connect(profile: "default", suggesting: nil)
      let sent = google.gmailRequests.count
      // The removal is known, and the registration is still there.
      google.beforeRefresh = { store.rememberRemoval(of: device) }
      await #expect(throws: PrivateInboxError.mailboxInvalidated) {
        _ = try await access.calendars(id, page: nil)
      }
      await #expect(throws: PrivateInboxError.mailboxInvalidated) {
        _ = try await access.connect(profile: "default", suggesting: nil)
      }
      #expect(google.gmailRequests.count == sent)
    }
  }

  @Test func aDeviceRemovedDuringSignInSendsNoRequest() async throws {
    try await registered { store, access in
      let device = try #require(try store.saved().product?.trustedDeviceId)
      let sent = google.gmailRequests.count
      google.beforeCalendarSignIn = { store.rememberRemoval(of: device) }
      await #expect(throws: PrivateInboxError.mailboxInvalidated) {
        _ = try await access.connect(profile: "default", suggesting: nil)
      }
      #expect(google.gmailRequests.count == sent)
      #expect(try store.saved().calendars == nil)
    }
  }

  @Test func aRemovedProfileLosesItsGrantsAndGetsNoNewOne() async throws {
    try await registered { store, access in
      let account = try #require(try store.saved().product?.productAccountId)
      try store.saveVault(
        ProductSyncVault(
          productAccountId: account, ring: .create(), published: true,
          recoveryKeyConfirmed: true))
      @MainActor func record(_ definition: [String: Any]) throws {
        try store.recordProfiles([
          "profiles": [definition.merging(["id": "work", "updatedAt": 1.0]) { $1 }], "owners": [],
        ])
      }
      try record(["name": "Work", "version": 1])
      let kept = try await access.connect(profile: "default", suggesting: nil)
      _ = try await access.connect(profile: "work", suggesting: nil)
      #expect(try store.saved().calendars?.count == 2)
      // Another device removed it.
      try record(["version": 2])
      #expect(try store.saved().calendars?.map(\.id) == [kept])
      await #expect(throws: CalendarAccess.Failure.removed) {
        _ = try await access.connect(profile: "work", suggesting: nil)
      }
      #expect(try store.saved().calendars?.map(\.id) == [kept])
    }
  }

  @Test func theCacheIsEncryptedAndLeavesWithTheAccount() async throws {
    try await registered { store, access in
      #expect(try await access.cache().document == nil)
      #expect(try await access.saveCache(#"{"title":"Private event"}"#, expected: 0) == 1)
      let file = directory.appending(path: "calendars.enc")
      #expect(try Data(contentsOf: file).range(of: Data("Private event".utf8)) == nil)
      // A damaged cache is read again from Google.
      try Data("damaged".utf8).write(to: file)
      #expect(try await access.cache() == (0, nil))
      #expect(try await access.saveCache(#"{"title":"Private event"}"#, expected: 0) == 1)
      try await store.purge(notice: "signed-out")
      #expect(!FileManager.default.fileExists(atPath: file.path))
      await #expect(throws: PrivateInboxError.mailboxInvalidated) { _ = try await access.cache() }
    }
  }

  private func opened(
    _ connection: MailboxConnection, in store: RegistrationStore, profile: String = "default"
  ) -> CalendarAccess.Mailbox {
    .init(
      id: connection.id, epoch: connection.epoch,
      generation: store.mailboxGeneration(connection.id).uuidString, profile: profile)
  }

  @Test func addedInvitationsAreEncryptedAndLeaveWithTheirMailbox() async throws {
    try await registered { store, access in
      let mailbox = opened(try #require(try store.saved().connections.first), in: store)
      let files = try #require(
        try await access.invitationEvents(beside: mailbox)[mailbox.id]?.files)
      #expect(
        try await access.saveInvitationEvents(
          "Private event", of: mailbox.id, files: files, beside: mailbox, expected: 0) == 1)
      await #expect(throws: PrivateInboxError.conflict) {
        try await access.saveInvitationEvents(
          "Older", of: mailbox.id, files: files, beside: mailbox, expected: 0)
      }
      let saved = try await access.invitationEvents(beside: mailbox)
      #expect(saved[mailbox.id]?.document == "Private event")
      let file = directory.appending(path: "mailboxes/\(mailbox.id)/invitation-events.enc")
      #expect(try Data(contentsOf: file).range(of: Data("Private event".utf8)) == nil)
      // The mailbox was connected again, so an open message of the earlier one records nothing.
      let earlier = CalendarAccess.Mailbox(
        id: mailbox.id, epoch: mailbox.epoch, generation: UUID().uuidString,
        profile: mailbox.profile)
      await #expect(throws: PrivateInboxError.mailboxInvalidated) {
        try await access.invitationEvents(beside: earlier)
      }
      await #expect(throws: PrivateInboxError.mailboxInvalidated) {
        try await access.saveInvitationEvents(
          "Other", of: mailbox.id, files: files, beside: earlier, expected: 1)
      }
      // The provider gives the same account another address.
      google.address = "renamed@example.invalid"
      _ = try await store.authorizeGmail()
      let connection = try #require(try store.saved().connections.first)
      #expect(connection.id == mailbox.id && connection.receipt.address == google.address)
      let renamed = try await access.invitationEvents(beside: opened(connection, in: store))
      #expect(renamed[mailbox.id]?.document == "Private event")
      // Product Sync adopts the epoch of another device, and the mailbox was not removed.
      try store.recordMailboxChanges(
        connections: [["id": mailbox.id, "epoch": "adopted"]], settledRemovals: [])
      let adopted = opened(try #require(try store.saved().connections.first), in: store)
      #expect(adopted.epoch == "adopted")
      #expect(try await access.invitationEvents(beside: adopted)[mailbox.id]?.files == files)
      // The deletion of the account was refused, so its mailboxes and their files stay.
      try store.recordRemoval(.deletion)
      store.forgetMailboxAccess()
      await #expect(throws: PrivateInboxError.mailboxInvalidated) {
        try await access.invitationEvents(beside: adopted)
      }
      try store.recordRemoval(nil)
      let kept = opened(try #require(try store.saved().connections.first), in: store)
      #expect(try await access.invitationEvents(beside: kept)[mailbox.id]?.files == files)
      // What was read before the mailbox was removed is not written once it is connected again.
      try await store.forgetConnection(mailbox.id)
      let again = opened(try #require(try store.saved().connections.first), in: store)
      #expect(try await access.invitationEvents(beside: again)[mailbox.id]?.revision == 0)
      await #expect(throws: PrivateInboxError.mailboxInvalidated) {
        try await access.saveInvitationEvents(
          "Earlier", of: mailbox.id, files: files, beside: again, expected: 0)
      }
      let latest = try await access.invitationEvents(beside: again)[mailbox.id]?.files
      _ = try await access.saveInvitationEvents(
        "Later", of: mailbox.id, files: latest, beside: again, expected: 0)
      try await store.purge(notice: "signed-out")
      #expect(!FileManager.default.fileExists(atPath: file.path))
    }
  }

  /// A response is saved in the mailbox, or first in the Outbox. Both can wait behind a request.
  @Test func addedInvitationsTellWhenAResponseCanBeNew() async throws {
    try await registered { store, access in
      let mailbox = opened(try #require(try store.saved().connections.first), in: store)
      @MainActor func mail() async throws -> [String] {
        try #require(try await access.invitationEvents(beside: mailbox)[mailbox.id]).mail
      }
      let first = try await mail()
      _ = try await access.saveInvitationEvents(
        "Private event", of: mailbox.id, files: store.mailboxFiles(of: mailbox.id), beside: mailbox,
        expected: 0)
      #expect(try await mail() == first)
      var known: Set = [first]
      for revision in 0..<2 {
        _ = try await store.commitMailbox(
          connection: mailbox.id, address: google.address, expectedRevision: revision,
          document: "{}", generation: mailbox.generation)
        #expect(known.insert(try await mail()).inserted)
        let owner = try #require(try await store.openDrafts()["owner"] as? String)
        _ = try await store.commitDrafts(
          owner: owner, expectedRevision: revision, document: "{}")
        #expect(known.insert(try await mail()).inserted)
      }
    }
  }

  @Test func addedInvitationsAreReadWithinOneMailProfile() async throws {
    try await registered { store, access in
      let account = try #require(try store.saved().product?.productAccountId)
      google.subject = "synthetic-other-mailbox"
      _ = try await store.authorizeGmail()
      let vault = try ProductSyncVault(
        productAccountId: account, ring: .create(), published: true, recoveryKeyConfirmed: true)
      try store.saveVault(vault)
      let mailboxes = try store.saved().connections
      try #require(mailboxes.count == 2)
      for mailbox in mailboxes {
        _ = try await access.saveInvitationEvents(
          mailbox.id, of: mailbox.id, files: store.mailboxFiles(of: mailbox.id),
          beside: opened(mailbox, in: store), expected: 0)
      }
      let both = mailboxes.map { opened($0, in: store) }
      let files = store.mailboxFiles(of: both[1].id)
      let moved = opened(mailboxes[1], in: store, profile: "work")
      #expect(try await access.invitationEvents(beside: both[0]).count == 2)
      #expect(
        try await access.saveInvitationEvents(
          "Moved", of: both[1].id, files: files, beside: both[0], expected: 1) == 2)
      #expect(
        try await access.invitationEvents(beside: both[1])[both[1].id]?.document == "Moved")
      @MainActor func move(to definition: [String: Any]) throws {
        try store.recordProfiles([
          "profiles": [definition.merging(["id": "work", "updatedAt": 1.0]) { $1 }],
          "owners": [
            [
              "record": vault.ring.identifier("mailbox", mailboxes[1].receipt.account),
              "epoch": mailboxes[1].epoch as Any, "version": 1, "profile": "work",
              "updatedAt": 1.0,
            ]
          ],
        ])
      }
      try move(to: ["name": "Work", "version": 1])
      for mailbox in [both[0], moved] {
        #expect(try await access.invitationEvents(beside: mailbox).map(\.key) == [mailbox.id])
      }
      // A message that was opened in the earlier Profile reads and records nothing in the new one.
      await #expect(throws: PrivateInboxError.mailboxInvalidated) {
        try await access.invitationEvents(beside: both[1])
      }
      await #expect(throws: PrivateInboxError.mailboxInvalidated) {
        try await access.saveInvitationEvents(
          "Other", of: both[1].id, files: files, beside: both[1], expected: 2)
      }
      await #expect(throws: PrivateInboxError.mailboxInvalidated) {
        try await access.saveInvitationEvents(
          "Other", of: both[1].id, files: files, beside: both[0], expected: 2)
      }
      // Another device removes the Profile, so its mailbox waits for a new one.
      try move(to: ["name": "Work", "version": 1, "pendingRemoval": true])
      #expect(
        try await access.invitationEvents(beside: both[0]).map(\.key) == [both[0].id])
      await #expect(throws: PrivateInboxError.mailboxInvalidated) {
        try await access.invitationEvents(beside: moved)
      }
    }
  }
}
