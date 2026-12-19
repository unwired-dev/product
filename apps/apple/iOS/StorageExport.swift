#if REGISTRATION || PILOT_TESTING
  import AppleAdapters
  import MailDomain
  import MailEngine
  import MailPresentation
  import SwiftUI

  enum StoragePage: String, Hashable, Identifiable {
    case storage, export, mailboxes
    var id: Self { self }

    var title: String {
      switch self {
      case .storage: deviceText("mail")
      case .export: text("storageExport.export")
      case .mailboxes: text("storageExport.mailboxes")
      }
    }
  }

  private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

  private func label(_ key: String, _ values: [String: String] = [:], count: Int? = nil) -> String {
    text("storageExport." + key, values, count: count)
  }

  /// Text that names the device.
  private func deviceText(_ key: String, _ values: [String: String] = [:]) -> String {
    label(key + "_" + device, values)
  }

  /// The frames count in gigabytes from a tenth of one.
  private func size(_ bytes: Int) -> String {
    guard bytes >= 100_000_000 else {
      return Int64(bytes).formatted(
        .byteCount(style: .file, spellsOutZero: false).locale(interfaceLocale))
    }
    return Measurement(value: Double(bytes) / 1e9, unit: UnitInformationStorage.gigabytes)
      .formatted(
        .measurement(
          width: .abbreviated, usage: .asProvided,
          numberFormatStyle: .number.precision(.fractionLength(0...1)).locale(interfaceLocale)
        ).locale(interfaceLocale))
  }

  private func name(_ mailbox: StoredMail.Mailbox) -> String {
    let folder =
      switch mailbox.folder {
      case .inbox: text("commands.inbox")
      case .sent: text("mailboxes.sent")
      case .drafts: label("drafts")
      case .archive: text("mailboxes.archive")
      case .spam: text("mailboxes.spam")
      case .trash: text("mailboxes.trash")
      case .named(let name): name
      }
    return label("mailbox", ["account": mailbox.account, "folder": folder])
  }

  private struct StorageRow<Value: View>: View {
    let title: String
    var detail: String?
    let regular: Bool
    @ViewBuilder let value: Value
    private let colors = AccountColors()

    var body: some View {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(title).lineHeight(regular ? nil : .multiple(factor: 22 / 17))
          if let detail {
            if regular {
              Text(detail).font(.footnote).foregroundStyle(colors.secondary)
            } else {
              FilledText(
                text: detail, style: .footnote, font: .systemFont(ofSize: 13), lineHeight: 18,
                color: colors.secondary)
            }
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        value.foregroundStyle(colors.secondary)
      }
      .padding(.vertical, detail == nil ? 0 : regular ? 10 : 13)
      .frame(minHeight: detail == nil ? (regular ? 46 : 52) : (regular ? 61 : 68))
      .contentShape(.rect)
    }
  }

  /// The iPhone frames bind `labelSecondary` in Dark and `labelTertiary`, which the system tints.
  private struct Disclosure: View {
    var value: String?
    let regular: Bool
    @Environment(\.colorScheme) private var scheme
    private let colors = AccountColors()

    var body: some View {
      HStack(spacing: regular ? 10 : 8) {
        if let value {
          Text(value).fontWeight(regular ? .medium : nil)
            .foregroundStyle(
              regular || scheme == .light ? colors.secondary : Color.white.opacity(0.55))
        }
        Image(systemName: "chevron.right")
          .font(regular ? .footnote.weight(.semibold) : .body.weight(.semibold))
          .foregroundStyle(regular ? colors.secondary : Color(.label).opacity(0.25))
          .accessibilityHidden(true)
      }
    }
  }

  private struct Footer: View {
    let value: String
    let regular: Bool

    var body: some View {
      Text(value).font(regular ? .footnote : .subheadline)
        .lineHeight(.multiple(factor: regular ? 16 / 13 : 20 / 15))
        .foregroundStyle(AccountColors().secondary)
        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, regular ? 14 : 16)
    }
  }

  /// The last group of Privacy & Data.
  struct StorageGroup: View {
    let model: StorageModel
    let regular: Bool
    let open: (StoragePage) -> Void
    @Environment(\.scenePhase) private var phase

    var body: some View {
      accountGroup(label("title"), regular: regular) {
        Button {
          open(.storage)
        } label: {
          StorageRow(
            title: StoragePage.storage.title, detail: label("mailDetail"), regular: regular
          ) {
            Disclosure(
              value: model.stored.map { size($0.downloaded + $0.index) }, regular: regular)
          }
        }.buttonStyle(.plain)
        Divider()
        StorageRow(title: label("export"), regular: regular) {
          Button(label("exportOpen")) { open(.export) }
            .buttonStyle(QuietButton(colors: AccountColors(), regular: regular))
        }.frame(minHeight: regular ? 55 : 62)
      }
      .task(id: phase == .active) { if phase == .active { await model.load() } }
    }
  }

  /// The iPhone's pushed pages.
  struct StoragePages: View {
    let page: StoragePage
    let model: StorageModel
    @State private var next: StoragePage?

    var body: some View {
      StoragePageContent(page: page, model: model, regular: false) { next = $0 }
        .navigationTitle(page.title).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .principal) { MobileAccountTitle(page.title) } }
        .navigationDestination(item: $next) { StoragePages(page: $0, model: model) }
    }
  }

  struct StoragePageContent: View {
    let page: StoragePage
    @Bindable var model: StorageModel
    let regular: Bool
    let open: (StoragePage) -> Void
    @State private var confirming = false
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    private let colors = AccountColors()

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: regular ? 9.2 : 10.4) {
          switch page {
          case .storage: storage
          case .mailboxes: mailboxes
          case .export:
            switch model.export {
            case .ready: confirmation
            case .running(let progress): running(progress)
            case .done(let folder, let summary): done(folder, summary)
            }
          }
        }
        .font(regular ? .subheadline : .body)
        .padding(.horizontal, regular ? 0 : 16).padding(.top, regular ? 1 : 8)
        .padding(.bottom, 24)
      }
      .background(colors.content.ignoresSafeArea()).privacySensitive()
      .task(id: phase == .active) { if phase == .active { await model.load() } }
      .onDisappear { if page == .export { model.leaveExport() } }
      .alert(
        failure?.title ?? "",
        isPresented: Binding(get: { failure != nil }, set: { if !$0 { model.failure = nil } })
      ) {
        Button(text("common.ok")) {}
      } message: {
        Text(failure?.reason ?? "")
      }
    }

    private var failure: (title: String, reason: String)? {
      func reason(_ reason: StorageModel.Failure.Reason) -> String {
        switch reason {
        case .full: deviceText("failed.full")
        case .changed: label("failed.changed")
        case .other: label("failed.other")
        }
      }
      return switch (page, model.failure) {
      case (.storage, .clear(let why)): (label("failed.clear"), reason(why))
      case (.export, .export(let why)): (label("failed.export"), reason(why))
      default: nil
      }
    }

    private func group<Content: View>(
      _ title: String? = nil, @ViewBuilder content: () -> Content
    ) -> some View {
      accountGroup(title, regular: regular, content: content)
        .padding(.top, title == nil ? 0 : regular ? 12 : 13)
    }

    private func quiet(_ title: String, action: @escaping () -> Void) -> some View {
      Button(title, action: action).buttonStyle(QuietButton(colors: colors, regular: regular))
    }

    @ViewBuilder private var unread: some View {
      if model.unreadable {
        group {
          StorageRow(title: text("storage.failed"), regular: regular) {
            quiet(text("common.retry")) { Task { await model.load() } }
          }.padding(.vertical, 10)
        }
      } else {
        ProgressView().frame(maxWidth: .infinity, minHeight: 120)
      }
    }

    // MARK: Mail on This iPhone

    @ViewBuilder private var storage: some View {
      if let stored = model.stored {
        group(deviceText("onDevice")) {
          StorageRow(
            title: label("downloaded"), detail: label("downloadedDetail"), regular: regular
          ) { Text(size(stored.downloaded)) }.accessibilityElement(children: .combine)
          Divider()
          StorageRow(title: label("index"), regular: regular) { Text(size(stored.index)) }
            .accessibilityElement(children: .combine)
        }
        if !stored.mailboxes.isEmpty {
          group(label("byMailbox")) {
            ForEach(stored.mailboxes) { mailbox in
              if mailbox.id != stored.mailboxes.first?.id { Divider() }
              StorageRow(
                title: name(mailbox),
                detail: label(
                  "mailboxDetail",
                  [
                    "messages": label("messages", count: mailbox.messages),
                    "attachments": label("attachments", count: mailbox.attachments),
                  ]), regular: regular
              ) { Text(size(mailbox.bytes)) }.accessibilityElement(children: .combine)
            }
          }
        }
        group {
          StorageRow(
            title: label("copies"), detail: label("frees", ["size": size(stored.clearable)]),
            regular: regular
          ) {
            quiet(label("clear")) { confirming = true }.disabled(!model.canClear)
              .alert(label("clearTitle"), isPresented: $confirming) {
                Button(text("common.cancel"), role: .cancel) {}
                Button(label("clearAction"), role: .destructive) { model.clear() }
              } message: {
                Text(deviceText("clearConfirm", ["size": size(stored.clearable)]))
              }
          }
        }
        Footer(value: label("clearFooter"), regular: regular)
      } else {
        unread
      }
    }

    // MARK: Export Synced Data

    private var selection: String {
      let count = model.selected.count
      let total = model.stored?.mailboxes.count ?? 0
      guard count < total else { return label("allMailboxes", count: total) }
      return label("someMailboxes", ["total": total.formatted()], count: count)
    }

    /// The iPad frames rule the top edge of two groups.
    @ViewBuilder private var topRule: some View { if regular { Divider() } }

    @ViewBuilder private var confirmation: some View {
      if model.stored == nil {
        unread
      } else {
        group(StoragePage.storage.title) {
          Button {
            open(.mailboxes)
          } label: {
            StorageRow(title: label("mailboxes"), regular: regular) {
              Disclosure(value: selection, regular: regular)
            }
          }.buttonStyle(.plain).overlay(alignment: .top) { topRule }
          Divider()
          StorageRow(title: label("format"), regular: regular) {
            PopUp(
              title: label("format"), value: label("formats." + model.format.rawValue),
              selection: $model.format, regular: regular
            ) {
              ForEach(MailExportFormat.allCases, id: \.self) {
                Text(label("formats." + $0.rawValue)).tag($0)
              }
            }
          }
        }
        Footer(value: label("formatFooter"), regular: regular)
        group(label("whatHappens")) {
          StorageRow(
            title: label("messages", count: model.selectedMessages),
            detail: deviceText("alreadyHere", ["size": size(model.selectedBytes)]),
            regular: regular
          ) {}.accessibilityElement(children: .combine)
        }
        Footer(value: deviceText("localOnly"), regular: regular)
        group {
          StorageRow(
            title: label("notEncrypted"), detail: label("notEncryptedDetail"), regular: regular
          ) {}.accessibilityElement(children: .combine).overlay(alignment: .top) { topRule }
          // The iPad frame draws this line above the group instead.
          if !regular { Divider() }
          StorageRow(
            title: deviceText("destination"),
            detail: label("newFolder", ["folder": model.folderName]), regular: regular
          ) {
            quiet(label("exportAction")) { model.startExport() }.disabled(!model.canExport)
          }
        }
      }
    }

    private var mailboxes: some View {
      group {
        ForEach(model.stored?.mailboxes ?? []) { mailbox in
          if mailbox.id != model.stored?.mailboxes.first?.id { Divider() }
          let included = !model.excluded.contains(mailbox.id)
          Button {
            if included {
              model.excluded.insert(mailbox.id)
            } else {
              model.excluded.remove(mailbox.id)
            }
          } label: {
            StorageRow(title: name(mailbox), regular: regular) {
              if included {
                Image(systemName: "checkmark").foregroundStyle(colors.primary)
                  .accessibilityHidden(true)
              }
            }
          }
          .buttonStyle(.plain).accessibilityAddTraits(included ? .isSelected : [])
        }
      }
    }

    private func number(_ value: Int) -> String { value.formatted(.number.locale(interfaceLocale)) }

    @ViewBuilder private func running(_ progress: CachedMailExport.Progress?) -> some View {
      group {
        StorageRow(
          title: label(
            "exporting",
            [
              "written": number(progress?.written ?? 0),
              "total": number(progress?.total ?? model.selectedMessages),
            ]),
          detail: progress.map { progress in
            label(
              "written",
              [
                "mailbox": model.mailbox(progress.mailbox).map(name) ?? "",
                "size": size(progress.bytes),
              ])
          }, regular: regular
        ) {
          if let remaining = model.remaining {
            let minutes = (Double(remaining.components.seconds) / 60).rounded(.up)
            Text(label("minutesLeft", count: max(1, Int(minutes)))).monospacedDigit()
          }
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.updatesFrequently)
      }
      Footer(value: deviceText("saving", ["folder": model.folderName]), regular: regular)
      group {
        StorageRow(title: label("cancelExport"), detail: label("cancelDetail"), regular: regular) {
          quiet(text("common.cancel")) { model.cancelExport() }.disabled(model.cancelling)
            .accessibilityLabel(label("cancelExport"))
        }
      }
    }

    @ViewBuilder private func done(_ folder: URL, _ summary: MailExportSummary) -> some View {
      let title = label("exported", count: summary.messages)
      group {
        StorageRow(
          title: title, detail: label("files", count: summary.mailboxes), regular: regular
        ) { Text(text("common.done")) }.accessibilityElement(children: .combine)
      }
      .onAppear { AccessibilityNotification.Announcement(title).post() }
      Footer(value: deviceText("doneFooter"), regular: regular)
      group {
        Button {
          // Files opens this scheme at the folder.
          var files = URLComponents(url: folder, resolvingAgainstBaseURL: false)
          files?.scheme = "shareddocuments"
          if let url = files?.url { openURL(url) }
        } label: {
          StorageRow(
            title: label("showInFiles"),
            detail: label(
              "folderPath",
              ["destination": deviceText("destination"), "folder": folder.lastPathComponent]),
            regular: regular
          ) { Disclosure(regular: regular) }
        }.buttonStyle(.plain)
      }
    }
  }

  #if REGISTRATION
    extension ApplicationSession {
      func providerName(_ mailbox: SessionMailbox?, address: String) -> String {
        let domain = address.split(separator: "@").last?.lowercased() ?? ""
        let icloud =
          mailbox?.consent == nil && ["icloud.com", "me.com", "mac.com"].contains(domain)
        return catalog.text(
          icloud
            ? "imap.providers.icloud" : "mailProviders." + (mailbox?.consent?.rawValue ?? "imap"))
      }
    }

    final class AccountStorage: MailStorage {
      private let account: MailboxScope.Account
      private unowned let session: ApplicationSession
      private var counted: AppleSession.Downloads?

      init(account: MailboxScope.Account, session: ApplicationSession) {
        self.account = account
        self.session = session
      }

      private func opened() throws -> (AppleSession, AccountSession, [MailboxWorker]) {
        guard let adapter = session.adapter, let workers = session.refresh?.workers else {
          throw MailboxFailure.unavailable
        }
        guard case .account(let current) = try adapter.state(), current.account == account,
          workers.allSatisfy({ $0.scope.account == account })
        else { throw MailboxFailure.invalidated }
        return (adapter, current, workers)
      }

      func stored() async throws -> StoredMail {
        let (adapter, current, workers) = try opened()
        let mailboxes = try await CachedMailExport.mailboxes(in: workers)
        let downloads = try await adapter.downloads(account: account)
        counted = downloads
        var providers = [MailboxScope.Connection.ID: String]()
        for scope in workers.map(\.scope) {
          let id = scope.connection.id
          providers[id] = session.providerName(
            current.mailboxes.first { $0.id == id },
            address: try adapter.identity(in: scope).address)
        }
        return StoredMail(
          mailboxes, providers: providers, downloaded: downloads.stored, index: downloads.lists,
          clearable: downloads.clearable, usage: downloads.usage)
      }

      func clear() async throws {
        guard let counted else { throw MailboxFailure.unavailable }
        try await opened().0.clearDownloads(account: account, confirmed: counted)
      }

      func folderName() throws -> String { try LocalMailExport.folderName(for: .now) }

      func export(
        format: MailExportFormat, selected: Set<CachedMailbox.ID>,
        progress: @escaping @Sendable (CachedMailExport.Progress) -> Void
      ) async throws -> (folder: URL, summary: MailExportSummary) {
        let (adapter, current, workers) = try opened()
        guard let owner = try session.stores(current, adapter).first else {
          throw MailboxFailure.unavailable
        }
        let time = BackgroundTime()
        time.begin()
        let returns = Task {
          let returns = NotificationCenter.default.notifications(
            named: UIApplication.willEnterForegroundNotification
          ).map { _ in }
          for await _ in returns { time.begin() }
        }
        defer {
          returns.cancel()
          time.end()
        }
        let unlocked: @Sendable () async throws -> Void = {
          repeat {
            try await Task.sleep(for: .seconds(1))
          } while await !UIApplication.shared.isProtectedDataAvailable
        }
        let account = account
        return try await LocalMailExport.save(
          format: format, date: .now, confirmedUnencrypted: true, using: owner, unlocked: unlocked
        ) {
          try await CachedMailExport.write(
            account: account, workers: workers, selected: selected, to: $0, unlocked: unlocked,
            progress: progress)
        }
      }
    }

    /// The time iOS gives an export after the person leaves the app.
    private final class BackgroundTime {
      private var task = UIBackgroundTaskIdentifier.invalid

      func begin() {
        guard task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "Export") { [weak self] in
          self?.end()
        }
      }

      func end() {
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
      }
    }
  #else
    /// The mail of the approved frames. An export pauses where the progress frame does.
    final class ScenarioStorage: MailStorage {
      private var cleared = false

      /// Every progress takes a second, so the estimate is the same in every run.
      static func model() -> StorageModel {
        var time = ContinuousClock.now
        return StorageModel(service: ScenarioStorage()) {
          time += .seconds(1)
          return time
        }
      }

      private func mailbox(
        _ account: String, _ folder: CachedMailbox.Folder, messages: Int, attachments: Int,
        bodies: Int, bytes: Int
      ) -> StoredMail.Mailbox {
        .init(
          id: .init(connection: .init(stringLiteral: account), folder: "\(folder)"),
          account: account, folder: folder, messages: messages,
          attachments: cleared ? 0 : attachments, bodies: cleared ? 0 : bodies,
          bytes: cleared ? 0 : bytes)
      }

      func stored() async throws -> StoredMail {
        StoredMail(
          mailboxes: [
            mailbox(
              "Gmail", .inbox, messages: 12_480, attachments: 1_204, bodies: 600_000_000,
              bytes: 2_100_000_000),
            mailbox(
              "Gmail", .archive, messages: 8_310, attachments: 640, bodies: 400_000_000,
              bytes: 1_300_000_000),
            mailbox(
              "iCloud Mail", .inbox, messages: 2_115, attachments: 98, bodies: 150_000_000,
              bytes: 500_000_000),
            mailbox(
              "iCloud Mail", .named("Family"), messages: 604, attachments: 31,
              bodies: 50_000_000, bytes: 200_000_000),
          ],
          downloaded: cleared ? 200_000_000 : 4_100_000_000, index: 100_000_000,
          clearable: cleared ? 0 : 3_900_000_000)
      }

      func clear() async throws { cleared = true }
      func folderName() throws -> String { try LocalMailExport.folderName(for: .now) }

      func export(
        format: MailExportFormat, selected: Set<CachedMailbox.ID>,
        progress: @escaping @Sendable (CachedMailExport.Progress) -> Void
      ) async throws -> (folder: URL, summary: MailExportSummary) {
        let mailboxes = try await stored().mailboxes.filter { selected.contains($0.id) }
        let total = mailboxes.reduce(0) { $0 + $1.messages }
        var written = 0
        do {
          for step in 1...80 {
            written = total * 42 / 100 * step / 80
            var last = 0
            let current = mailboxes.first {
              last += $0.messages
              return written <= last
            }
            progress(
              .init(
                mailbox: (current ?? mailboxes[0]).id, written: written, total: total,
                bytes: written * 50_000))
            try await Task.sleep(for: .milliseconds(20))
          }
          try await Task.sleep(for: .seconds(15))
          written = total
        } catch {}
        let complete = written == total
        let folder = URL.documentsDirectory.appending(path: try folderName())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return (
          folder,
          MailExportSummary(messages: written, mailboxes: mailboxes.count, complete: complete)
        )
      }
    }
  #endif
#endif
