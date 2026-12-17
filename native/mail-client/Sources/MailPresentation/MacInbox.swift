#if os(macOS)
  import MailDomain
  import MailEngine
  import SwiftUI

  /// Encoded only in the account's encrypted window-places document.
  public struct MacPlace: Codable, Equatable {
    struct View: Codable, Equatable {
      let mailbox: String?
      var folder, unified: String?
      var pins, outbox, drafts: Bool?

      var isInbox: Bool {
        (folder == nil || folder == "INBOX") && unified == nil && pins != true && outbox != true && drafts != true
      }
    }
    struct Selection: Codable, Equatable {
      let mailbox, id: String
      let epoch, receivedAt: String?
      var folder: String?
      var pages: Int?
    }
    public let profile: String
    let view: View
    let selected: Selection?
  }

  /// Window-local command validation and dispatch use the same subscription as the reader.
  @Observable public final class MacInbox {
    public enum Command: String, CaseIterable {
      case newMessage, search, refresh, nextMessage, previousMessage, allInboxes, archive, delete, undo, print
    }

    public let profile: String
    let connections: [InboxConnection]
    private var index: Int
    private var pending: MacPlace.Selection?
    private(set) var model: InboxModel
    private(set) var query = ""
    public private(set) var searchRequest = 0
    public var profiles: [String: String] = [:]
    public var switchProfile: (String) -> Void = { _ in }
    public var settings: () -> Void = {}
    public var commands: () -> Void = {}
    public var zoomable: Bool { model.body?.rich != nil }
    public var compose: () -> Void = {}
    public var printMessage: () -> Void = {}
    public var invalidatePlace: () -> Void = {}

    public init?(profile: String, connections: [InboxConnection], restoring place: MacPlace? = nil) {
      guard let account = connections.first?.workers.first?.scope.account, !profile.isEmpty,
        connections.allSatisfy({ connection in
          guard connection.workers.count == 1, let worker = connection.workers.first else { return false }
          return worker.scope.account == account && (worker.scope.profile ?? "personal") == profile
        }) else { return nil }
      self.profile = profile
      let items = [InboxConnection(readOnlyInboxes: connections)] + connections
      self.connections = items
      let saved = place?.profile == profile ? place : nil
      let restored = saved?.view.mailbox.flatMap { mailbox in
        connections.firstIndex { $0.workers.first?.scope.connection.id == mailbox }.map { $0 + 1 }
      }
      let start = restored ?? 0
      index = start
      if let saved, saved.view.isInbox, saved.view.mailbox == nil || restored != nil,
        saved.selected?.folder == nil || saved.selected?.folder == "INBOX" {
        pending = saved.selected
      }
      model = InboxModel(workers: items[start].workers, assistance: items[start].assistance)
    }

    public var place: MacPlace? {
      guard let snapshot = model.snapshot else { return nil }
      let selected = model.selection.map { id in
        MacPlace.Selection(mailbox: id.thread.scope.connection.id, id: id.message,
          epoch: id.thread.scope.connection.epoch, receivedAt: id.receivedAt,
          pages: snapshot.coverage.first { $0.scope == id.thread.scope }?.revealed)
      }
      return MacPlace(profile: profile, view: .init(mailbox: index == 0 ? nil : sender), selected: selected)
    }

    public var sender: String? {
      model.selection?.thread.scope.connection.id ?? connections[index].workers.first?.scope.connection.id
    }

    func observe() async {
      let restored = pending
      pending = nil
      await model.observe(profile: profile, query: query, initialPages: restored?.pages ?? 0) { rows in
        guard let restored else { return nil }
        return rows.first {
          let connection = $0.id.thread.scope.connection
          return connection.id == restored.mailbox && $0.id.message == restored.id
            && (restored.epoch == nil || restored.epoch == connection.epoch)
            && (restored.receivedAt == nil || restored.receivedAt == $0.id.receivedAt)
        }?.id
      }
    }

    public func search(_ text: String) {
      guard text != query else { return }
      query = text
      reload()
    }

    private func reload() {
      pending = nil
      model = InboxModel(workers: connections[index].workers, assistance: connections[index].assistance)
    }

    func choose(_ next: Int) {
      guard next != index, connections.indices.contains(next) else { return }
      index = next
      reload()
    }

    private func adjacent(_ offset: Int) -> MailboxProjection.ID? {
      guard let rows = model.snapshot?.rows else { return nil }
      guard let index = rows.firstIndex(where: { $0.id == model.selection }) else {
        return offset > 0 ? rows.first?.id : nil
      }
      return rows.indices.contains(index + offset) ? rows[index + offset].id : nil
    }

    public func allows(_ command: Command) -> Bool {
      switch command {
      case .newMessage: sender != nil && model.snapshot != nil
      case .allInboxes: true
      case .refresh, .search: model.snapshot != nil
      case .nextMessage: adjacent(1) != nil
      case .previousMessage: adjacent(-1) != nil
      case .archive: model.canArchive
      case .delete: !model.saving && model.selected.map { model.snapshot?.canTrash($0) == true } == true
      case .undo: model.canUndo
      case .print: model.selected != nil && model.body != nil
      }
    }

    public func run(_ command: Command) {
      guard allows(command) else { return }
      switch command {
      case .newMessage: compose()
      case .allInboxes: choose(0)
      case .search: searchRequest += 1
      case .refresh:
        let selected = index == 0 ? connections.dropFirst() : connections[index...index]
        Task { [model] in
          for connection in selected { await connection.reconnect() }
          await model.reconnect()
        }
      case .nextMessage: model.select(adjacent(1))
      case .previousMessage: model.select(adjacent(-1))
      case .archive: model.archive()
      case .delete: model.change(.trash)
      case .undo: model.restore()
      case .print: printMessage()
      }
    }

    public var printPage: (MailboxProjection.ID, String)? {
      guard let row = model.selected, let body = model.body else { return nil }
      return (row.id, MessageReader.printPage(row.message, body: body))
    }

    public func view<Document: View>(
      render: @escaping (ReaderBody.Rich, Binding<Bool>) -> Document
    ) -> some View {
      MailWindow(model: model, connections: connections, connection: Binding(get: { self.index }, set: choose),
        render: render, desktop: self)
        .id(ObjectIdentifier(model))
        .onChange(of: place) { if self.place != nil { self.invalidatePlace() } }
    }

    var profileMenu: some View {
      Picker("Mail Profile", selection: Binding(get: { self.profile }, set: { self.switchProfile($0) })) {
        ForEach(profiles.keys.sorted(), id: \.self) { key in
          Text(self.profiles[key] ?? "").tag(key)
        }
      }.labelsHidden().padding(.vertical, 6)
    }

    var sidebarActions: some View {
      Button("Settings", systemImage: "gearshape", action: settings)
        .buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading).padding()
    }

    @ViewBuilder var toolbar: some View {
      Button("Commands", systemImage: "command", action: commands).help("Commands (⌘K)")
      Menu("More", systemImage: "ellipsis") {
        Button("Print…", systemImage: "printer") { self.run(.print) }.disabled(!allows(.print))
      }
      Button("Delete", systemImage: "trash") { self.run(.delete) }.disabled(!allows(.delete))
    }
  }
#endif
