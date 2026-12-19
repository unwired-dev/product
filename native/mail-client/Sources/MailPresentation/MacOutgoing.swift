#if os(macOS)
  import MailDomain
  import MailEngine
  import SwiftUI

  /// A window owns selection only. Admission, recovery and Undo use the account's one repository.
  @Observable public final class MacOutgoing {
    enum Folder { case drafts, outbox }
    let profile: String
    private let runtime: RefreshCoordinator
    let catalog: InterfaceCatalog
    private let open: (Draft) -> Void
    private(set) var drafts = [Draft]()
    private var warnings = Set<Draft.ID>()
    private var nextReminder: Date?
    var draftBadge: Int { warnings.count }
    private(set) var entries = [OutboxEntry]()
    var outboxEmptied: (() -> Void)?
    var folder: Folder? { didSet { selection = nil } }
    private var selection: Draft.ID?
    private var refused: OutboxEntry?
    private var returning = Set<Draft.ID>()
    private var failed = false
    private var generation = 0

    public init(
      profile: String, runtime: RefreshCoordinator, catalog: InterfaceCatalog,
      open: @escaping (Draft) -> Void
    ) {
      self.profile = profile
      self.runtime = runtime
      self.catalog = catalog
      self.open = open
    }

    public func reload() async {
      generation += 1
      let request = generation
      do {
        let saved = try await runtime.drafts.list(profile: profile)
        let pending = try await runtime.outbox.list(profile: profile)
        let deadlines = saved.isEmpty ? [:] : await runtime.reminders(profile)
        guard generation == request, !Task.isCancelled else { return }
        drafts = saved.map(\.draft).sorted { $0.updatedAt > $1.updatedAt }
        warnings = runtime.outbox.draftWarnings(drafts)
        let now = Date()
        nextReminder = nil
        for draft in drafts {
          guard let dueAt = deadlines[draft.id] else { continue }
          let due = Date(timeIntervalSince1970: Double(dueAt) / 1000)
          if due <= now {
            warnings.insert(draft.id)
          } else {
            nextReminder = min(nextReminder ?? due, due)
          }
        }
        entries = pending
        if let refused, !pending.contains(refused) { self.refused = nil }
        if pending.isEmpty && folder == .outbox {
          folder = nil
          outboxEmptied?()
        }
        failed = false
      } catch {
        guard generation == request, !Task.isCancelled else { return }
        drafts = []
        warnings = []
        nextReminder = nil
        entries = []
        failed = true
      }
    }

    public func admitted(_ entry: OutboxEntry) {
      generation += 1
      drafts.removeAll { $0.id == entry.id }
      warnings.remove(entry.id)
      if !entries.contains(where: { $0.id == entry.id }) { entries.append(entry) }
      failed = false
    }

    func undo(_ entry: OutboxEntry) async {
      guard editable(entry), entries.contains(entry), returning.insert(entry.id).inserted else {
        return
      }
      defer { returning.remove(entry.id) }
      do {
        let restored = try await runtime.outbox.undo(entry, profile: profile)
        open(restored)
      } catch { refused = entry }
      await reload()
    }

    private func editable(_ entry: OutboxEntry) -> Bool {
      entry.editable && [.waiting, .queued, .failed].contains(entry.state)
    }

    private func title(_ draft: Draft) -> String {
      draft.subject.isEmpty ? catalog.text("drafts.noSubject") : draft.subject
    }

    private func recipients(_ draft: Draft) -> String {
      let names = (draft.to + draft.cc + draft.bcc).map { $0.name ?? $0.address }
      return names.isEmpty ? catalog.text("drafts.noRecipients") : names.joined(separator: ", ")
    }

    private func status(_ entry: OutboxEntry) -> String {
      switch entry.state {
      case .queued: catalog.text("outbox.queued.offline_unlisted")
      case .failed: catalog.text("outbox.notice.failed")
      case .unknown: catalog.text("outbox.notice.unknown")
      default: catalog.text("outbox.state." + entry.state.rawValue)
      }
    }

    private func item(
      _ target: Folder, _ label: String, _ symbol: String, _ count: Int, colors: MailColors
    )
      -> some View
    {
      Button {
        self.folder = target
      } label: {
        HStack {
          Label {
            Text(self.catalog.text(label)).fontWeight(folder == target ? .semibold : .regular)
          } icon: {
            Image(systemName: symbol).frame(width: 16).foregroundStyle(colors.ink)
              .accessibilityHidden(true)
          }.labelIconToTitleSpacing(8)
          Spacer()
          if count > 0 {
            Text(count, format: .number).foregroundStyle(
              target == .drafts ? colors.warning : colors.secondary)
          }
        }.padding(.horizontal, 8).frame(minHeight: 28).contentShape(Rectangle())
          .background(
            folder == target ? colors.selection : .clear,
            in: RoundedRectangle(cornerRadius: 6))
      }.buttonStyle(.plain).accessibilityAddTraits(folder == target ? .isSelected : [])
    }

    @ViewBuilder func sidebar(colors: MailColors) -> some View {
      item(.drafts, "drafts.heading", "doc", draftBadge, colors: colors)
        .task(id: nextReminder) {
          guard let nextReminder = self.nextReminder else { return }
          do {
            try await Task.sleep(for: .seconds(max(0, nextReminder.timeIntervalSinceNow)))
          } catch { return }
          await self.reload()
        }
      if !entries.isEmpty {
        item(.outbox, "outbox.heading", "tray.and.arrow.up", entries.count, colors: colors)
      }
    }

    private var summary: String {
      if folder == .drafts { return catalog.text("drafts.count", count: drafts.count) }
      let attention = entries.filter { [.failed, .unknown].contains($0.state) }.count
      let waiting = catalog.text("outbox.waiting", count: entries.count - attention)
      guard attention > 0 else { return waiting }
      return catalog.text(
        "outbox.summary",
        values: [
          "waiting": waiting, "attention": catalog.text("outbox.attention", count: attention),
        ])
    }

    static func text(_ block: Draft.Block) -> String {
      if let spans = block.spans { return spans.map(\.text).joined() }
      return (block.rows ?? []).map { row in
        row.map { $0.blocks.map(text).joined(separator: " ") }.joined(separator: "\t")
      }.joined(separator: "\n")
    }

    private func text(_ draft: Draft) -> String {
      draft.body.map(Self.text).joined(separator: "\n")
    }

    private func edited(_ draft: Draft) -> String {
      let date = Date(timeIntervalSince1970: draft.updatedAt / 1000)
      if Calendar.current.isDateInToday(date) {
        return date.formatted(date: .omitted, time: .shortened)
      }
      let week = Calendar.current.date(byAdding: .day, value: -6, to: .now) ?? .now
      return date >= Calendar.current.startOfDay(for: week) && date < .now
        ? date.formatted(.dateTime.weekday(.abbreviated))
        : date.formatted(.dateTime.month(.abbreviated).day())
    }

    private func row(
      _ draft: Draft, entry: OutboxEntry? = nil, colors: MailColors
    ) -> some View {
      let selected = selection == draft.id
      let secondary = selected ? Color.white : colors.secondary
      return HStack(spacing: 8) {
        Button {
          self.selection = draft.id
          if entry == nil { self.open(draft) }
        } label: {
          VStack(alignment: .leading, spacing: 1) {
            HStack {
              Text(
                entry == nil
                  ? self.recipients(draft)
                  : self.catalog.text("message.to", values: ["recipients": self.recipients(draft)]))
              Spacer()
              if entry == nil {
                Text(self.edited(draft)).font(.subheadline).foregroundStyle(secondary)
              }
            }
            Text(self.title(draft))
            Text(entry.map(self.status) ?? self.text(draft).replacing("\n", with: " "))
              .foregroundStyle(secondary)
          }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            .foregroundStyle(selected ? Color.white : colors.primary)
        }.buttonStyle(.plain)
        if let entry, editable(entry) {
          Button(catalog.text(entry.state == .waiting ? "outbox.undo" : "outbox.edit")) {
            Task { await self.undo(entry) }
          }
          .buttonStyle(OutboxButtonStyle(colors: colors, selected: selected))
          .disabled(returning.contains(entry.id))
        }
      }
      .padding(.leading, 22).padding(.trailing, 12).frame(minHeight: 68)
      .background(selected ? colors.accent : .clear, in: .rect(cornerRadius: 7))
      .overlay(alignment: .bottom) {
        if !selected { colors.rule.frame(height: 1) }
      }
    }

    func list(colors: MailColors) -> some View {
      VStack(alignment: .leading, spacing: 0) {
        Text(summary).font(.subheadline).foregroundStyle(colors.secondary)
          .padding(.horizontal, 14).padding(.bottom, 9)
        if failed {
          Text(catalog.text("drafts.listFailed")).padding()
          Button(catalog.text("outbox.tryAgain")) { Task { await self.reload() } }.padding()
        } else if folder == .drafts && drafts.isEmpty {
          ContentUnavailableView(
            catalog.text("drafts.empty"), systemImage: "doc",
            description: Text(catalog.text("drafts.emptyDetail")))
        } else {
          ScrollView {
            LazyVStack(spacing: 0) {
              if folder == .drafts {
                ForEach(drafts, id: \.id) {
                  self.row($0, colors: colors)
                }
              } else {
                ForEach(entries, id: \.id) {
                  self.row($0.draft, entry: $0, colors: colors)
                }
              }
            }.padding(.horizontal, 6)
          }
          // A sent Draft keeps its ID, so the lists must not share rows.
          .id(folder)
        }
        Spacer(minLength: 0)
      }
      .background(colors.content.ignoresSafeArea())
      .navigationSplitViewColumnWidth(340)
      .toolbar {
        ToolbarItem(placement: .navigation) {
          Text(catalog.text(folder == .drafts ? "drafts.heading" : "outbox.heading"))
            .font(.title3.weight(.semibold)).padding(.leading, 9).padding(.top, 10)
        }.sharedBackgroundVisibility(.hidden)
      }
    }

    @ViewBuilder public func refusal(colors: MailColors) -> some View {
      if let refused, folder == .outbox {
        HStack(spacing: 28) {
          Label(
            catalog.text("outbox.notReturned", values: ["subject": title(refused.draft)]),
            systemImage: "exclamationmark.triangle.fill"
          ).labelIconToTitleSpacing(13).font(.title3).lineLimit(1)
          Button(catalog.text("outbox.tryAgain")) { Task { await self.undo(refused) } }
            .buttonStyle(.plain).font(.title2).fixedSize()
            .foregroundStyle(colors.scheme == .light ? colors.ink : colors.primary)
            .disabled(returning.contains(refused.id))
        }
        .fontWeight(.semibold).foregroundStyle(colors.primary)
        .padding(.leading, 17).padding(.trailing, 20).frame(minHeight: 48)
        .modifier(MacControlGlass()).padding(.horizontal, 16)
      }
    }

    @ViewBuilder func detail(colors: MailColors) -> some View {
      let entry = entries.first { $0.id == selection }
      if let draft = folder == .drafts ? drafts.first(where: { $0.id == selection }) : entry?.draft
      {
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            Text(title(draft)).font(.system(size: 20, weight: .bold)).padding(.bottom, 16)
              .accessibilityAddTraits(.isHeader)
            let to = ["recipients": recipients(draft)]
            if folder == .drafts {
              Text(catalog.text("message.summaryTo", values: to)).fontWeight(.semibold)
            } else {
              Text(draft.from).fontWeight(.semibold)
              Text(catalog.text("message.to", values: to)).font(.subheadline)
                .foregroundStyle(colors.secondary).padding(.top, 2)
            }
            colors.rule.frame(height: 1).padding(.top, 13)
              .padding(.bottom, folder == .drafts ? 12 : 16)
            VStack(alignment: .leading, spacing: 17) {
              ForEach(draft.body.indices, id: \.self) { index in
                Text(Self.text(draft.body[index]))
              }
            }.font(.title3).lineSpacing(4).textSelection(.enabled)
          }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 40).padding(.top, 21).padding(.bottom, 40)
        }
        .foregroundStyle(colors.primary)
      } else {
        MacNoThread(colors: colors, catalog: catalog)
      }
    }
  }

  /// A native bezel follows the window, so it has no visible edge on a selected row in Light.
  private struct OutboxButtonStyle: ButtonStyle {
    let colors: MailColors
    let selected: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
      configuration.label.lineLimit(1).fixedSize()
        .foregroundStyle(selected ? .white : colors.primary)
        .padding(.horizontal, 12).padding(.vertical, 4).frame(minHeight: 24)
        .background(selected ? colors.selectedQuiet : colors.quiet, in: .rect(cornerRadius: 6))
        .contentShape(.rect(cornerRadius: 6))
        .opacity(!enabled ? 0.35 : configuration.isPressed ? 0.6 : 1)
    }
  }
#endif
