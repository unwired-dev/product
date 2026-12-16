#if os(iOS)
  import MailDomain
  import MailEngine
  import SwiftUI

  public struct MobileInbox<Document: View, Account: View>: View {
    @Bindable var scene: MobileScene
    let render: (ReaderBody.Rich, Binding<Bool>) -> Document
    let account: () -> Account
    @Environment(\.horizontalSizeClass) private var size
    @SceneStorage("mailbox") private var mailbox: String?
    @SceneStorage("reader") private var reader: String?
    private struct Recovery: Identifiable {
      let id, profile: String
    }
    @State private var recovery: Recovery?
    @State private var started = false
    @FocusState private var focused: Bool
    @AppStorage("dev.unwired.preference.command-palette-hint") private var hint = ""

    public init(scene: MobileScene, @ViewBuilder account: @escaping () -> Account,
      render: @escaping (ReaderBody.Rich, Binding<Bool>) -> Document)
    {
      self.scene = scene
      self.account = account
      self.render = render
    }

    public var body: some View {
      MailWindow(model: scene.inbox, connections: scene.connections,
        connection: Binding(get: { scene.index }, set: scene.choose), render: render)
        .id(ObjectIdentifier(scene.inbox))
        .disabled(scene.palette || scene.composer?.placement(compact: scene.compact) == .card)
        .safeAreaInset(edge: .bottom) {
          if let entry = scene.undo {
            HStack {
              Text("Sending…")
              Button("Undo") { scene.undoSend(entry) }.frame(minHeight: 44)
            }.padding(.horizontal, 18).glassEffect()
              .task(id: entry.id) {
                let remaining = entry.sendAt / 1000 - Date.now.timeIntervalSince1970
                do { try await Task.sleep(for: .seconds(max(0, remaining))) } catch { return }
                if entry == scene.undo { scene.undo = nil }
              }
          }
        }
        .safeAreaInset(edge: .bottom) {
          if scene.composer == nil && (size != .compact || scene.inbox.selection == nil) {
            HStack(spacing: 12) {
              Spacer(minLength: 0)
              HStack {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                TextField("Search Mail", text: $scene.query)
                  .focused($focused)
                  .autocorrectionDisabled().textInputAutocapitalization(.never)
                  .commandHeader(scene)
              }
              .padding(.horizontal, 16).frame(maxWidth: size == .compact ? .infinity : 400, minHeight: 48)
              .glassEffect()
              if scene.searching {
                Button("Cancel") { scene.searching = false }.frame(minHeight: 44)
              } else {
                if size != .compact { Spacer(minLength: 0) }
                NewMessage(scene: scene).buttonStyle(.glass).controlSize(.large)
              }
            }
            .padding(.horizontal, 20).padding(.bottom, 4)
          }
        }
        .onChange(of: focused) {
          scene.searchFocused = focused
          if focused { scene.searching = true }
        }
        .onChange(of: scene.searching) { focused = scene.searching }
        .onChange(of: size, initial: true) { scene.compact = size == .compact }
        .onAppear {
          guard !started else { return }
          started = true
          scene.restore(mailbox: mailbox, message: reader)
        }
        .onChange(of: scene.inbox.loadedQuery, initial: true) { scene.loaded() }
        .onChange(of: scene.index) {
          mailbox = scene.connection.bookmark()
          reader = nil
        }
        .onChange(of: scene.inbox.selection) {
          if scene.compact && scene.inbox.selection != nil { focused = false }
          mailbox = scene.connection.bookmark()
          reader = scene.inbox.selection.map { scene.connection.bookmark($0.message) }
        }
        .sheet(isPresented: $scene.account) {
          account().commandsOverlay(scene, sheet: true)
        }
        .sheet(isPresented: $scene.draftList) { DraftList(scene: scene) }
        .composer($scene.composer, readerWidth: scene.readerWidth, catalog: scene.catalog)
        .onChange(of: scene.composer == nil) { if scene.composer == nil { scene.finishNavigation() } }
        .onChange(of: scene.palette) { if scene.palette { hint = "seen" } }
        .onChange(of: scene.composer?.question) { if scene.composer?.question == true { scene.palette = false } }
        .task(id: scene.recoveryProfile) {
          recovery = nil
          if let profile = scene.recoveryProfile, let draft = await scene.recovery(in: profile) {
            recovery = Recovery(id: draft.id, profile: profile)
          }
        }
        .alert(item: $recovery) { offer in
          Alert(title: Text(scene.catalog.text("drafts.recover.title")),
            message: Text(scene.catalog.text("drafts.recover.detail")),
            primaryButton: .default(Text(scene.catalog.text("drafts.recover.restore"))) {
              scene.answerRecovery(id: offer.id, profile: offer.profile, restore: true)
            }, secondaryButton: .destructive(Text(scene.catalog.text("drafts.recover.discard"))) {
              scene.answerRecovery(id: offer.id, profile: offer.profile, restore: false)
            })
        }
        .alert("Couldn’t open mail", isPresented: $scene.failure) { Button("OK") {} }
        .commandsOverlay(scene, sheet: false)
        .environment(scene)
    }
  }

  private struct DraftList: View {
    let scene: MobileScene
    @State private var saved = [Draft]()
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
      NavigationStack {
        List {
          ForEach(saved, id: \.id) { draft in
            Button(draft.subject.isEmpty ? "New Message" : draft.subject) {
              dismiss()
              scene.open(id: draft.id)
            }
          }
          if failed { Text("Couldn’t load Drafts") }
        }
        .navigationTitle("Drafts")
        .toolbar { Button("Done") { dismiss() } }
        .task {
          let profile = scene.connection.profile
          do {
            saved = try await scene.drafts.list(profile: profile).map(\.draft)
          } catch { failed = true }
        }
      }
    }

  }

  struct NewMessage: View {
    let scene: MobileScene

    var body: some View {
      Button("New Message", systemImage: "square.and.pencil") { scene.open() }
        .labelStyle(.iconOnly).keyboardShortcut("n")
        .disabled(scene.opening || scene.composer != nil || !scene.connection.canSend)
    }
  }

  /// Account lives in the application target and presents over the same window's Inbox.
  public struct MobileAccountTitle: View {
    @Environment(MobileScene.self) private var scene: MobileScene?
    let title: String

    public init(_ title: String) { self.title = title }

    public var body: some View {
      if let scene, UIDevice.current.userInterfaceIdiom == .pad {
        CommandInput(scene: scene)
      } else {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader).commandHeader(scene)
      }
    }
  }

  struct CommandInput: View {
    let scene: MobileScene

    var body: some View {
      Button { scene.palette = true } label: {
        Label("Commands", systemImage: "command").labelStyle(.iconOnly)
        if scene.compact {
          Text("⌘K").font(.caption).foregroundStyle(.secondary)
        } else {
          Text("Commands")
        }
      }
      .buttonStyle(.glass).frame(minHeight: 44).accessibilityLabel("Open Command Palette")
    }
  }

  extension View {
    func commandHeader(_ scene: MobileScene?) -> some View {
      frame(minHeight: 44)
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 16, coordinateSpace: .global).onChanged { value in
          if value.translation.height >= 24, value.translation.height > abs(value.translation.width) {
            scene?.palette = true
          }
        })
        .accessibilityAction(named: "Open Command Palette") { scene?.palette = true }
    }

    func commandsOverlay(_ scene: MobileScene, sheet: Bool) -> some View {
      let active = (scene.composer?.sheet == true || scene.account) == sheet
      return self
        .accessibilityHidden(scene.palette && active)
        .background {
          if active && !scene.palette {
            Button("Commands") { scene.palette = true }.keyboardShortcut("k").hiddenShortcut()
            Button("Search Mail") { scene.navigate(.search) }
              .keyboardShortcut("f").hiddenShortcut()
          }
        }
        .overlay {
          if scene.palette && active { CommandPalette(scene: scene) }
        }
    }

    func hiddenShortcut() -> some View {
      frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
    }
  }

  private struct CommandPalette: View {
    let scene: MobileScene
    @State private var query = ""
    @State private var highlight = 0
    @FocusState private var focused: Bool
    @State private var target: MailboxProjection.ID?
    private var inbox: InboxModel { scene.inbox }

    private struct Command {
      let group, title, symbol: String
      let action: (() -> Void)?

      func matches(_ query: String) -> Bool {
        let words = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).split(separator: " ")
        return query.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
          .split(separator: " ").allSatisfy { part in
            words.contains { word in
              var rest = part
              for letter in word where rest.first == letter { rest.removeFirst() }
              return rest.isEmpty
            }
          }
      }
    }

    private var commands: [Command] {
      var rows = [Command]()
      func add(_ group: String, _ title: String, _ symbol: String, enabled: Bool = true, run: @escaping () -> Void) {
        rows.append(Command(group: group, title: title, symbol: symbol, action: enabled ? run : nil))
      }
      if scene.composer == nil && !scene.account {
        let current = target != nil && inbox.selection == target
        let group = current ? "Selected Message · " + (inbox.selected?.message.subject ?? "") : "Selected Message"
        let ready = current && scene.canRespond
        add(group, "Reply", "arrowshape.turn.up.left", enabled: ready) { scene.respond(.reply) }
        if ready { add(group, "Reply All", "arrowshape.turn.up.left.2") { scene.respond(.replyAll) } }
        add(group, "Forward", "arrowshape.turn.up.right", enabled: ready) { scene.respond(.forward) }
        add(group, "Archive", "archivebox", enabled: current && inbox.canArchive) { inbox.archive() }
        if current, let target, !inbox.readOnly {
          if let row = inbox.selected, inbox.snapshot?.canTrash(row) == true {
            add(group, "Delete", "trash") { inbox.change(.trash, target) }
          }
          add(group, inbox.selected?.message.unread == true ? "Mark as Read" : "Mark as Unread", "envelope") {
            inbox.change(.toggleRead, target)
          }
        }
        add("App", "New Message", "square.and.pencil", enabled: scene.connection.canSend && !scene.opening && !scene.searching) { scene.open() }
      }
      add("App", "Search Mail", "magnifyingglass") {
        scene.navigate(.search)
      }
      add("Go To", "Inbox", "tray") { scene.navigate(.inbox) }
      add("Go To", "Drafts", "doc") { scene.navigate(.drafts) }
      if scene.hasAccount && !scene.account { add("Go To", "Account", "person.crop.circle") { scene.navigate(.account) } }
      return rows.filter { $0.matches(query) }
    }

    private func run(_ row: Command) {
      guard let action = commands.first(where: { $0.title == row.title && $0.group == row.group })?.action else { return }
      scene.palette = false
      action()
    }

    var body: some View {
      let rows = commands
      let enabled = rows.indices.filter { rows[$0].action != nil }
      ZStack(alignment: .top) {
        Color.black.opacity(0.3).ignoresSafeArea().onTapGesture { scene.palette = false }
        VStack(spacing: 0) {
          HStack(spacing: 12) {
            HStack(spacing: 12) {
              Image(systemName: "command").font(.footnote).foregroundStyle(.secondary)
              TextField("Type a command", text: $query).focused($focused)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .onSubmit { if rows.indices.contains(highlight) { run(rows[highlight]) } }
            }.padding(.horizontal, 16).frame(minHeight: 44)
              .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            Button("Cancel") { scene.palette = false }.keyboardShortcut(.cancelAction).frame(minHeight: 44)
          }.padding(.horizontal).padding(.top, 8)
          ScrollViewReader { reader in
            ScrollView {
              VStack(spacing: 0) {
                if rows.isEmpty { Text("No Commands Found").padding() }
                ForEach(rows.indices, id: \.self) { i in
                  let row = rows[i]
                  if i == 0 || rows[i - 1].group != row.group {
                    Text(row.group).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                      .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                  }
                  Button { run(row) } label: {
                    HStack {
                      Label(row.title, systemImage: row.symbol)
                      Spacer()
                      if row.action == nil { Text(target == nil ? "Select a Thread" : "Not available").font(.caption) }
                    }.frame(minHeight: 44).contentShape(Rectangle()).padding(.horizontal, 10)
                  }
                  .disabled(row.action == nil).buttonStyle(.plain)
                  .foregroundStyle(i == highlight ? Color.white : .primary)
                  .background(i == highlight ? Color(white: 0.3) : .clear, in: .rect(cornerRadius: 10))
                  .id(i)
                }
              }.padding(.horizontal, 8)
            }.onChange(of: highlight) { reader.scrollTo(highlight) }
          }
        }
        .frame(maxWidth: scene.compact ? .infinity : 460, maxHeight: 680)
        .background(Color(uiColor: .systemBackground), in: .rect(cornerRadius: 24))
        .padding(.top, scene.compact ? 0 : 44)
        .onAppear { target = inbox.selection; focused = true }
        .onChange(of: enabled, initial: true) { highlight = enabled.first ?? -1 }
        .onChange(of: query) { highlight = enabled.first ?? -1 }
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
          guard let position = enabled.firstIndex(of: highlight) else { return .ignored }
          highlight = enabled[(position + (press.key == .upArrow ? -1 : 1) + enabled.count) % enabled.count]
          return .handled
        }
        .background {
          Button("Cancel") { scene.palette = false }.keyboardShortcut(".").hiddenShortcut()
        }
      }
    }
  }
#endif
