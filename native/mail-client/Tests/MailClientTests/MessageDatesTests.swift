#if os(macOS)
  import AppKit
  import MailDomain
  import SwiftUI
  import Testing
  import WebKit

  @testable import MailEngine
  @testable import MailPresentation

  /// A date in an open message, from its mark to its day in the calendar.
  @Suite(.hangLimit) @MainActor struct MessageDatesTests {
    private let google = SyntheticCalendars()
    private let thursday = CalendarDate(year: 2026, month: 11, day: 12)

    private final class Loaded: NSObject, WKNavigationDelegate {
      let done = AsyncStream<Void>.makeStream()
      func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        done.continuation.yield()
      }
    }

    /// A mailbox whose only message was sent on Monday 9 November 2026.
    private func worker(text: String? = nil, html: String? = nil) async throws -> MailboxWorker {
      let gmail = Gmail(count: 1)
      let worker = await gmail.worker()
      try await worker.refresh(allowBackfill: { false })
      let content = try String(
        decoding: JSONEncoder().encode(text ?? html), as: UTF8.self)
      let body =
        #"{"version":2,"id":"1","\#(text == nil ? "html" : "text")":\#(content),"#
        + #""attachments":[],"headers":{"date":"Mon, 9 Nov 2026 09:12:00 +0100"}}"#
      try await gmail.cache(body, id: "1", protectedIDs: [], revision: gmail.read().revision)
      return worker
    }

    private func connect() {
      google.state.withLock {
        $0.connections = [
          CalendarConnection(
            id: "grant", profile: "personal", address: "mara@example.invalid",
            selected: ["mara@example.invalid"], needsSignIn: false)
        ]
        $0.lists["grant"] = [#"{"id":"mara@example.invalid","summary":"Mara"}"#]
      }
    }

    /// English, whatever this Mac's language.
    private func calendar() -> CalendarPage {
      let directory = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../packages/localization/catalogs.bundle").standardizedFileURL
      let catalog = InterfaceCatalog(directory: directory, preferred: { ["en"] })
      return CalendarPage(
        Calendars(google), profile: "personal", name: { "Personal" }, suggesting: nil,
        catalog: catalog, present: { try await $0() })
    }

    private func open(_ worker: MailboxWorker) async throws -> MacInbox {
      let inbox = try #require(
        MacInbox(
          profile: "personal", connections: [InboxConnection(address: "a", worker: worker) {}],
          calendar: calendar()))
      inbox.transfer = { NoImages() }
      return inbox
    }

    private struct NoImages: RemoteImages {
      func image(_ url: URL) async -> Data? { nil }
    }

    private func message(in model: InboxModel) async throws -> ThreadMessage {
      try await waitUntil { model.snapshot?.rows.isEmpty == false }
      model.select(model.snapshot?.rows.first?.id)
      try await waitUntil { model.open?.presentation != nil }
      return try #require(model.open)
    }

    @Test func aDocumentMarksOnlyItsOwnDates() async throws {
      connect()
      let worker = try await worker(
        html: """
          <p>Meet <b>Thursday</b> at
          17:00, or 11/12? No: on 11/12.</p>
          <p style="display:none">See you 20 November.</p>
          <p><a href="https://shop.example/">Sale until 21 November</a></p>
          <table><tr><td>12</td><td>November</td></tr></table>
          <blockquote>See you 22 November.</blockquote>
          """)
      let inbox = try await open(worker)
      let watch = Task { await inbox.observe() }
      defer { watch.cancel() }
      let message = try await message(in: inbox.model)
      let lookup = try #require(inbox.dates)
      #expect(!lookup.isConnected)
      await lookup.page.refresh()
      #expect(lookup.isConnected)

      let rich = try #require(message.presentation?.body.rich)
      // As the reader's own web view.
      let configuration = WKWebViewConfiguration()
      configuration.defaultWebpagePreferences.allowsContentJavaScript = false
      let view = WKWebView(
        frame: CGRect(x: 0, y: 0, width: 640, height: 480), configuration: configuration)
      let links = MessageLinks(), dates = DocumentDates()
      links.attach(to: view)
      dates.attach(to: view)
      defer {
        links.stop()
        dates.stop()
      }
      let loaded = Loaded()
      view.navigationDelegate = loaded
      view.loadHTMLString(rich.document, baseURL: nil)
      var finished = loaded.done.stream.makeAsyncIterator()
      _ = await finished.next()
      await links.offer(rich, naming: "Open Link")
      let original = try await view.evaluateJavaScript("document.body.innerText") as? String
      func marks() async throws -> [String] {
        try await view.callAsyncJavaScript(
          "return [...document.querySelectorAll('unwired-date')].map((mark) => mark.textContent)",
          contentWorld: .defaultClient) as? [String] ?? []
      }
      dates.marks = DateMarks(lookup: lookup, message: message)
      dates.load()
      try await waitUntil { try await !marks().isEmpty }
      let marked = try await marks().map {
        $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")
      }
      #expect(marked == ["Thursday", "at 17:00", "11/12"])
      // The document's own rule for lines must not replace the date's.
      let line = try await view.callAsyncJavaScript(
        """
        const style = getComputedStyle(document.querySelector('unwired-date'));
        return [style.textDecorationStyle, style.textDecorationThickness,
          style.textDecorationColor === style.color].join(' ');
        """, contentWorld: .defaultClient)
      #expect(line as? String == "dotted 1px false")
      // The marks change no words.
      #expect(try await view.evaluateJavaScript("document.body.innerText") as? String == original)
      // The sender's page cannot learn of a choice or make one.
      let handler = try await view.evaluateJavaScript("typeof window.webkit")
      #expect(handler as? String == "undefined")

      _ = try await view.callAsyncJavaScript(
        "document.querySelectorAll('unwired-date')[1].click()", contentWorld: .defaultClient)
      try await waitUntil { lookup.question != nil }
      let question = try #require(lookup.question)
      #expect(question.phrase == "Thursday at 17:00" && question.date.days == [thursday])
      #expect(question.message === message && question.place.width > 20)
      #expect(view.bounds.contains(question.place))

      // Without a calendar, the dates are text again.
      dates.marks = nil
      try await waitUntil { try await marks().isEmpty }
      #expect(try await view.evaluateJavaScript("document.body.innerText") as? String == original)
    }

    @Test func theDayOpensInTheCalendarAndTheMessageStays() async throws {
      connect()
      let inbox = try await open(worker(text: "See you on Thursday."))
      let watch = Task { await inbox.observe() }
      defer { watch.cancel() }
      let message = try await message(in: inbox.model)
      let reader = try #require(message.presentation)
      let found = await reader.dates(in: "See you on Thursday.", received: .now)
      let lookup = try #require(inbox.dates), calendar = try #require(inbox.calendar)
      let before = calendar.day
      await lookup.page.refresh()
      lookup.ask(about: "Thursday", try #require(found.first), at: .zero, in: message)
      // The window's calendar stays on its day until the person continues there.
      lookup.page.day = thursday
      #expect(calendar.day == before && calendar.layout == .week && !inbox.showsCalendar)
      lookup.continueToCalendar(thursday)
      #expect(lookup.question == nil && inbox.showsCalendar)
      #expect(calendar.day == thursday && calendar.layout == .day)
      inbox.go(inbox.destination)
      #expect(!inbox.showsCalendar && inbox.model.open === message)
    }

    @Test func aPhoneReturnsToTheMessageThatNamedTheDay() async throws {
      connect()
      let worker = try await worker(text: "See you on Thursday.")
      let mobile = MobileScene(
        connections: [InboxConnection(address: "a@example.org", worker: worker) {}],
        drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog(),
        calendars: Calendars(google), calendarSignIn: { try await $0() },
        transfer: { NoImages() })
      mobile.compact = true
      let list = MobileScene.Route.list(.mailbox(worker.scope, folder: nil))
      mobile.navigate(list)
      let watch = Task { await mobile.observe() }
      defer { watch.cancel() }
      let message = try await message(in: mobile.inbox)
      try await continueToThursday(from: message, with: #require(mobile.dates))
      #expect(mobile.showsCalendar && mobile.inbox.readerCovered)
      #expect(mobile.calendar?.day == thursday && mobile.calendar?.layout == .day)
      // The next launch opens the calendar alone.
      #expect(mobile.place?.view == "CALENDAR" && mobile.place?.reader == nil)
      mobile.navigate(list)
      #expect(!mobile.showsCalendar && !mobile.inbox.readerCovered)
      #expect(mobile.inbox.open === message)
      // Choosing the list from the message itself still closes it.
      mobile.navigate(list)
      #expect(mobile.inbox.open == nil)
    }

    private func continueToThursday(from message: ThreadMessage, with lookup: DateLookup)
      async throws
    {
      await lookup.page.refresh()
      let found = await message.presentation?.dates(in: "Thursday", received: .now)
      lookup.ask(about: "Thursday", try #require(found?.first), at: .zero, in: message)
      lookup.continueToCalendar(thursday)
    }

    @Test func anIPadReturnsToTheSearchThatFoundTheMessage() async throws {
      connect()
      let worker = try await worker(text: "See you on Thursday.")
      let scene = MobileScene(
        connections: [InboxConnection(address: "a@example.org", worker: worker) {}],
        drafts: DraftRepository(DraftFixture()), outbox: nil, catalog: InterfaceCatalog(),
        calendars: Calendars(google), calendarSignIn: { try await $0() },
        transfer: { NoImages() })
      let list = MobileScene.Route.list(.mailbox(worker.scope, folder: nil))
      scene.navigate(list)
      let watch = Task { await scene.observe() }
      defer { watch.cancel() }
      try await waitUntil { scene.inbox.snapshot?.rows.isEmpty == false }
      scene.navigate(.search)
      let message = try await message(in: scene.inbox)
      try await continueToThursday(from: message, with: #require(scene.dates))
      #expect(scene.showsCalendar && scene.searching)
      scene.navigate(list)
      #expect(!scene.showsCalendar && scene.searching && scene.inbox.open === message)
      // Choosing the list from the search itself still ends it.
      scene.navigate(list)
      #expect(!scene.searching && scene.inbox.open == nil)
    }

    /// A card about a text that the message no longer shows leads nowhere, and neither does one
    /// that a calendar disconnected meanwhile would answer.
    @Test func aQuestionEndsWithItsTextOrItsCalendar() async throws {
      connect()
      let store = try Outlook()
      defer { Task { await store.close() } }
      try await store.command("unsent")
      let worker = MailboxWorker(mailbox: store, profile: "personal")
      try await worker.refresh(allowBackfill: { false })
      let model = InboxModel(workers: [worker])
      model.transfer = { NoImages() }
      let watch = Task { await model.observe(profile: "personal", query: "") }
      defer { watch.cancel() }
      try await waitUntil { model.snapshot?.rows.isEmpty == false }
      try await store.command("denyFiles")
      model.select(model.snapshot?.rows.first { $0.message.subject == "Unsent" }?.id)
      let open = try #require(model.open)
      try await waitUntil { open.presentation != nil }
      await open.reading?.value
      var shown = [CalendarDate]()
      let lookup = DateLookup(calendar()) { shown.append($0) }
      await lookup.page.refresh()
      let date = try #require(
        await open.presentation?.dates(in: "Thursday", received: .now).first)
      lookup.ask(about: "Thursday", date, at: .zero, in: open)
      #expect(lookup.question != nil)
      try await store.command("send")
      model.loadAttachments(of: open)
      try await waitUntil { !open.loadingAttachments }
      #expect(lookup.question == nil)
      lookup.continueToCalendar(thursday)

      lookup.ask(about: "Thursday", date, at: .zero, in: open)
      #expect(lookup.question != nil)
      google.state.withLock { $0.connections = [] }
      await lookup.page.refresh()
      #expect(lookup.question == nil)
      lookup.continueToCalendar(thursday)
      #expect(shown.isEmpty)
    }

    /// A line says why a time in another zone is on another day here.
    @Test func aTimeInAnotherZoneExplainsItsDay() async throws {
      connect()
      let inbox = try await open(worker(text: "Hi"))
      let watch = Task { await inbox.observe() }
      defer { watch.cancel() }
      let message = try await message(in: inbox.model), lookup = try #require(inbox.dates)
      await lookup.page.refresh()
      let moment = try Date("2026-11-13T04:00:00Z", strategy: .iso8601)
      let phrase = "thursday at 8 PM PST"
      let zone = try #require(TimeZone(identifier: "Europe/Prague"))
      let found = MessageReader.Mention.all(
        in: phrase, sent: "Mon, 9 Nov 2026 09:12:00 +0100", received: moment, zone: zone,
        languages: [])
      lookup.ask(about: phrase, try #require(found.first), at: .zero, in: message)
      let question = try #require(lookup.question)
      let day = CalendarDate(year: 2026, month: 11, day: 13)
      let note = try #require(lookup.note(question, on: day))
      #expect(note.hasPrefix("Thursday at 8 PM PST is "))
      #expect(note.contains(lookup.page.catalog.clock(moment, zone: .current)))
    }
  }
#endif
