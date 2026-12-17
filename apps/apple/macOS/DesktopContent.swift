import MailPresentation
import SwiftUI

struct DesktopContent: View {
  @Bindable var host: DesktopWindow
  private var current: MacMail? { MacRuntime.shared.mail }
  private var catalog: InterfaceCatalog { UnwiredMac.shared.catalog }

  var body: some View {
    Group {
      if host.kind == .settings {
        DesktopSettings(mail: current, catalog: catalog)
      } else if let current, current === host.mail {
        GeometryReader { bounds in
          Group {
            if let inbox = host.inbox {
              inbox.view { IsolatedDocument(rich: $0, fallback: $1) }
            } else {
              Color.clear
            }
          }
          .composer(Binding(get: { host.composer }, set: { _ in
            if let editor = host.composer { host.editorClosed(editor) }
          }), readerWidth: max(360, bounds.size.width - (bounds.size.width <= 900 ? 340 : 593)), catalog: catalog)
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
      if host.palette { CommandPanel(host: host).padding(.top, 8) }
    }
  }
}

private struct CommandPanel: View {
  @Bindable var host: DesktopWindow
  @State private var search = ""
  @FocusState private var focused: Bool
  private var catalog: InterfaceCatalog { UnwiredMac.shared.catalog }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      TextField("Type a command", text: $search)
        .focused($focused)
        .onExitCommand { host.palette = false }
      if let editor = host.composer {
        Button(catalog.text("drafts.send")) {
          host.palette = false
          Task { await editor.perform(.send) }
        }.disabled(!editor.canSend)
      }
      ForEach(MacInbox.Command.allCases, id: \.self) { command in
        let title = catalog.text("native." + command.rawValue)
        if host.inbox != nil && (search.isEmpty || title.localizedCaseInsensitiveContains(search)) {
          Button(title) {
            host.palette = false
            host.inbox?.run(command)
          }.disabled(!host.allows(command))
        }
      }
      Button(catalog.text("native.showInbox")) { host.palette = false; UnwiredMac.shared.showInbox() }
      Button(catalog.text("native.settings")) { host.palette = false; UnwiredMac.shared.showSettings() }
    }
    .buttonStyle(.plain)
    .padding(12).frame(width: 460).glassEffect(in: .rect(cornerRadius: 12))
    .onAppear { focused = true }
  }
}

private struct DesktopSettings: View {
  let mail: MacMail?
  let catalog: InterfaceCatalog
  @State private var selection = "Email Accounts"
  @State private var search = ""
  private let sections = ["Email Accounts", "Profiles", "Language"]

  var body: some View {
    NavigationSplitView {
      List(selection: $selection) {
        ForEach(sections.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { name in
          Label(name, systemImage: name == "Profiles" ? "person" : name == "Language" ? "globe" : "envelope")
        }
      }
      .searchable(text: $search)
      .navigationSplitViewColumnWidth(224)
    } detail: {
      Form {
        if selection == "Language" {
          Picker("Language", selection: Binding(get: { catalog.override ?? "" }, set: {
            catalog.override = $0.isEmpty ? nil : $0
            UnwiredMac.shared.installMenus()
          })) {
            Text("System").tag("")
            ForEach(catalog.languages, id: \.code) { Text($0.name).tag($0.code) }
          }
        } else if let mail {
          ForEach(mail.profiles.keys.sorted(), id: \.self) { key in
            Section(mail.profiles[key] ?? "") {
              ForEach(mail.connections.indices, id: \.self) { index in
                let connection = mail.connections[index]
                if mail.profile(connection) == key { Text(connection.address) }
              }
            }
          }
        }
      }
      .formStyle(.grouped).navigationTitle(selection)
    }
  }
}
