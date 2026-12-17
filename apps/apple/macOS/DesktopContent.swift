import MailPresentation
import SwiftUI

struct DesktopContent: View {
  @Bindable var host: DesktopWindow
  private var current: MacMail? { MacRuntime.shared.mail }
  private var catalog: InterfaceCatalog { UnwiredMac.shared.catalog }

  var body: some View {
    Group {
      if host.kind == .settings {
        DesktopSettings(mail: current, catalog: catalog, selection: $host.settingsSection)
          .toolbar {
            Button(catalog.text("commands.open"), systemImage: "command") { host.palette.toggle() }
          }
      } else if let current, current === host.mail {
        GeometryReader { bounds in
          Group {
            if let inbox = host.inbox {
              inbox.view { IsolatedDocument(rich: $0, fallback: $1, overrideZoom: inbox.zoom) }
                .task(id: current.version) { await inbox.outgoing?.reload() }
                .id(ObjectIdentifier(inbox))
            } else {
              Color.clear
            }
          }
          .composer(Binding(get: { host.composer }, set: { _ in
            if let editor = host.composer { host.editorClosed(editor) }
          }), readerWidth: max(360, bounds.size.width - (bounds.size.width <= 900 ? 340 : 593)), catalog: catalog)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
          if let inbox = host.inbox {
            InboxBar(inbox: inbox, catalog: catalog).id(ObjectIdentifier(inbox))
          }
        }
      } else {
        ContentUnavailableView {
          Label("Inbox Unavailable", systemImage: "lock")
        } actions: {
          Button("Try Again") { MacRuntime.shared.start() }
        }
      }
    }
    .onChange(of: current.map(ObjectIdentifier.init), initial: true) { host.connect(current) }
    .overlay(alignment: .top) {
      if host.palette {
        Color.clear.contentShape(Rectangle()).onTapGesture { host.palette = false }
        CommandPanel(host: host).padding(.top, 8)
      }
    }
    .sheet(isPresented: $host.shortcuts) { ShortcutSheet(catalog: catalog) }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: host.window)) { _ in
      host.palette = false
    }
  }
}

private struct InboxBar: View {
  let inbox: MacInbox
  let catalog: InterfaceCatalog
  @State private var query = ""
  @FocusState private var focused: Bool

  var body: some View {
    HStack {
      Image(systemName: "magnifyingglass").accessibilityHidden(true)
      TextField(catalog.text("search.placeholder"), text: $query)
        .textFieldStyle(.plain)
        .focused($focused)
        .onChange(of: inbox.searchRequest) { focused = true }
        .onExitCommand { query = ""; focused = false }
        .task(id: query) {
          if !query.isEmpty {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
          }
          if !Task.isCancelled { inbox.search(query) }
        }
      if !query.isEmpty {
        Button("Clear Search", systemImage: "xmark.circle.fill") { query = "" }
          .labelStyle(.iconOnly).buttonStyle(.plain)
      }
    }
    .disabled(!inbox.allows(.search))
    .padding(.horizontal, 12).frame(maxWidth: 400, minHeight: 40).glassEffect()
    .frame(maxWidth: .infinity)
    .overlay(alignment: .trailing) {
      Button(catalog.text("native.newMessage"), systemImage: "square.and.pencil") { inbox.run(.newMessage) }
        .buttonStyle(.glass).disabled(!inbox.allows(.newMessage))
    }
    .padding(16)
  }
}

private struct CommandPanel: View {
  @Bindable var host: DesktopWindow
  @State private var search = ""
  @State private var selected = 0
  @FocusState private var focused: Bool
  private var catalog: InterfaceCatalog { UnwiredMac.shared.catalog }

  private struct Entry {
    let title: String
    let enabled: Bool
    let run: () -> Void
  }

  private var matches: [Entry] {
    var entries: [Entry] = []
    if let editor = host.composer {
      entries.append(Entry(title: catalog.text("drafts.send"), enabled: editor.canSend) {
        Task { await editor.perform(.send) }
      })
    }
    if host.inbox != nil {
      entries += MacInbox.Command.allCases.map { command in
        Entry(title: catalog.text("native." + command.rawValue), enabled: host.allows(command)) {
          if host.allows(command) { host.inbox?.run(command) }
        }
      }
    }
    entries.append(Entry(title: catalog.text("native.showInbox"), enabled: true) { UnwiredMac.shared.showInbox() })
    entries.append(Entry(title: catalog.text("native.settings"), enabled: true) { UnwiredMac.shared.showSettings() })
    return entries.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
  }

  private func invoke(_ entry: Entry) {
    guard entry.enabled else { return }
    host.palette = false
    entry.run()
  }

  var body: some View {
    let rows = matches
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Image(systemName: "command").accessibilityHidden(true)
        TextField(catalog.text("commands.placeholder"), text: $search)
          .textFieldStyle(.plain)
          .focused($focused)
          .onExitCommand { host.palette = false }
          .onChange(of: search) { selected = 0 }
          .onSubmit { if rows.indices.contains(selected) { invoke(rows[selected]) } }
          .onKeyPress(.downArrow) { selected = max(0, min(rows.count - 1, selected + 1)); return .handled }
          .onKeyPress(.upArrow) { selected = max(0, selected - 1); return .handled }
        Button(catalog.text("commands.close"), systemImage: "xmark") { host.palette = false }.labelStyle(.iconOnly)
      }.padding(8)
      Divider()
      if rows.isEmpty { Text(catalog.text("commands.empty")).foregroundStyle(.secondary).padding(8) }
      ForEach(rows.indices, id: \.self) { index in
        let entry = rows[index]
        Button { invoke(entry) } label: {
          Text(entry.title).padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .background(index == selected ? Color.primary.opacity(0.1) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .disabled(!entry.enabled)
        .onHover { if $0 { selected = index } }
        .accessibilityAddTraits(index == selected ? .isSelected : [])
      }
    }
    .buttonStyle(.plain)
    .padding(8).frame(width: 460).glassEffect(in: .rect(cornerRadius: 12))
    .onAppear { focused = true }
  }
}

private struct ShortcutSheet: View {
  let catalog: InterfaceCatalog
  @Environment(\.dismiss) private var dismiss

  private func group(_ name: String, _ rows: [(String, String)]) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(catalog.text("shortcuts.group." + name)).font(.headline).accessibilityAddTraits(.isHeader)
      ForEach(rows, id: \.0) { item, keys in
        HStack {
          Text(catalog.text("shortcuts.row." + item))
          Spacer()
          Text(keys).monospaced().padding(5).background(.quaternary, in: .rect(cornerRadius: 5))
        }.accessibilityElement(children: .combine)
      }
    }.frame(maxWidth: .infinity)
  }

  var body: some View {
    VStack(spacing: 24) {
      HStack {
        Text(catalog.text("shortcuts.title")).font(.title2.bold())
        Spacer()
        Button(catalog.text("common.done")) { dismiss() }.keyboardShortcut(.defaultAction)
      }
      HStack(alignment: .top, spacing: 32) {
        group("navigate", [("nextMessage", "J"), ("previousMessage", "K"), ("allInboxes", "⌘1"), ("search", "⌘F"), ("commandPalette", "⌘K")])
        VStack(spacing: 24) {
          group("act", [("archive", "E"), ("delete", "⌫"), ("undo", "⌘Z")])
          group("compose", [("newMessage", "⌘N"), ("send", "⌘↩")])
        }
      }
      Spacer()
    }.padding(24).frame(width: 760, height: 500).onExitCommand { dismiss() }
  }
}

private struct DesktopSettings: View {
  let mail: MacMail?
  let catalog: InterfaceCatalog
  @Binding var selection: String
  @State private var search = ""
  @AppStorage("interfaceLanguage") private var language = ""
  @State private var startup = ""
  private let sections = ["mailboxes", "profiles", "language"]

  private func title(_ key: String) -> String { catalog.text("settings.destinations." + key) }

  var body: some View {
    NavigationSplitView {
      List(selection: $selection) {
        ForEach(sections.filter { search.isEmpty || title($0).localizedCaseInsensitiveContains(search) }, id: \.self) { name in
          Label(title(name), systemImage: name == "profiles" ? "person" : name == "language" ? "globe" : "envelope")
        }
      }
      .searchable(text: $search)
      .onChange(of: selection) { search = "" }
      .navigationSplitViewColumnWidth(224)
    } detail: {
      Form {
        if selection == "language" {
          Section {
            Picker(catalog.text("language.title"), selection: $language) {
              Text(catalog.text("language.systemDefault")).tag("")
              ForEach(catalog.languages, id: \.code) { Text($0.name).tag($0.code) }
            }
            .onChange(of: language) {
              catalog.override = language.isEmpty ? nil : language
              UnwiredMac.shared.installMenus()
            }
          } footer: { Text(catalog.text("language.detail")) }
        } else if let mail {
          let profiles = mail.profiles.keys.sorted()
          if selection == "profiles" {
            Section(title(selection)) {
              ForEach(profiles, id: \.self) { key in Label(mail.profiles[key] ?? "", systemImage: "person") }
            }
            Section {
              Picker(catalog.text("profiles.startup"), selection: $startup) {
                ForEach(profiles, id: \.self) { key in Text(mail.profiles[key] ?? "").tag(key) }
              }
              .onChange(of: ObjectIdentifier(mail), initial: true) { startup = mail.startupProfile }
              .onChange(of: startup) { mail.startupProfile = startup }
            } header: { Text(catalog.text("profiles.settings.device")) }
              footer: { Text(catalog.text("profiles.settings.deviceFooter")) }
          } else {
            ForEach(profiles, id: \.self) { key in
              Section(mail.profiles[key] ?? "") {
                ForEach(mail.connections.indices, id: \.self) { index in
                  let connection = mail.connections[index]
                  if mail.profile(connection) == key { Label(connection.address, systemImage: "envelope") }
                }
              }
            }
          }
        }
      }
      .formStyle(.grouped).navigationTitle(title(selection))
    }
  }
}
