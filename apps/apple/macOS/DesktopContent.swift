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
      } else if let current, current === host.mail {
        GeometryReader { bounds in
          Group {
            if let inbox = host.inbox {
              inbox.view { IsolatedDocument(rich: $0, fallback: $1, overrideZoom: inbox.zoom) }
                .task(id: current.version) {
                  await inbox.outgoing?.reload()
                  await inbox.refreshPins()
                }
                .id(ObjectIdentifier(inbox))
            } else {
              Color.clear
            }
          }
          .composer(
            Binding(
              get: { host.composer },
              set: { _ in
                if let editor = host.composer { host.editorClosed(editor) }
              }), readerWidth: max(360, bounds.size.width - (bounds.size.width <= 900 ? 340 : 593)),
            catalog: catalog)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
          if let inbox = host.inbox {
            // The bar's own 16pt padding leaves 12pt between the notice and Search.
            VStack(spacing: -4) {
              if host.composer == nil { inbox.outgoing?.refusal }
              // Collapsed, not removed, so an open composer keeps the search text.
              InboxBar(inbox: inbox, catalog: catalog).id(ObjectIdentifier(inbox))
                .disabled(host.composer != nil).accessibilityHidden(host.composer != nil)
                .opacity(host.composer == nil ? 1 : 0).allowsHitTesting(host.composer == nil)
                .frame(height: host.composer == nil ? nil : 0, alignment: .bottom)
            }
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
    .overlayPreferenceValue(MacCommandAnchor.self) { anchor in
      GeometryReader { bounds in
        let source = anchor.map { bounds[$0] }
        let reader = host.kind == .inbox
        let leading = max(8, (source?.minX ?? max(0, bounds.size.width - 687)) + 16)
        let available = bounds.size.width - leading - 16
        if reader, host.inbox != nil {
          ReaderCommands(host: host, catalog: catalog, width: available)
            .offset(x: leading, y: 12)
        }
        if host.kind == .settings {
          MacCommandButton(catalog: catalog, compact: bounds.size.width < 760, width: 270) {
            host.palette.toggle()
          }
          .opacity(host.palette ? 0 : 1)
          .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 15)
          .offset(y: 10)
        }
        if host.palette {
          Button {
            host.palette = false
          } label: {
            Color.clear.contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(catalog.text("commands.close"))
          let width = min(460, bounds.size.width - 16)
          let origin = reader ? leading : source?.minX ?? (bounds.size.width - width - 16)
          let x = min(max(8, origin), bounds.size.width - width - 8)
          let y = reader ? 12 : max(4, source?.minY ?? 10)
          CommandPanel(host: host, height: max(80, bounds.size.height - y - 100))
            .frame(width: width).offset(x: x, y: y)
        }
      }
      .ignoresSafeArea(.container, edges: .top)
    }
    .sheet(isPresented: $host.shortcuts) { ShortcutSheet(catalog: catalog) }
    .onReceive(
      NotificationCenter.default.publisher(
        for: NSWindow.didResignKeyNotification, object: host.window)
    ) { _ in
      host.palette = false
    }
  }
}

private struct ReaderCommands: View {
  let host: DesktopWindow
  let catalog: InterfaceCatalog
  let width: CGFloat

  private func action(_ command: MacInbox.Command, _ key: String, _ symbol: String) -> some View {
    Button {
      host.run(command)
    } label: {
      Image(systemName: symbol).frame(width: 34, height: 36).contentShape(Rectangle())
    }
    .accessibilityLabel(catalog.text(key)).help(catalog.text(key)).disabled(!host.allows(command))
  }

  private func menuAction(
    _ command: MacInbox.Command, _ key: String, _ symbol: String
  ) -> some View {
    Button(catalog.text(key), systemImage: symbol) { host.run(command) }
      .disabled(!host.allows(command))
  }

  var body: some View {
    HStack(spacing: 10) {
      MacCommandButton(catalog: catalog, compact: width < 655) { host.palette.toggle() }
        .opacity(host.palette ? 0 : 1)
      if width >= 193 {
        HStack(spacing: 0) {
          action(.archive, "native.archive", "archivebox")
          action(.delete, "native.delete", "trash")
          action(.moveTo, "commands.move", "folder")
        }.frame(width: 108).modifier(MacControlGlass())
      }
      if width >= 419 {
        HStack(spacing: 0) {
          action(.reply, "native.reply", "arrowshape.turn.up.left")
          action(.replyAll, "native.replyAll", "arrowshape.turn.up.left.2")
          action(.forward, "native.forward", "arrowshape.turn.up.right")
        }.frame(width: 108).modifier(MacControlGlass())
        HStack(spacing: 0) {
          action(
            .pin, host.inbox?.pinned == true ? "contextMenu.unpin" : "contextMenu.pin",
            host.inbox?.pinned == true ? "pin.slash" : "pin")
          Spacer().frame(width: 34)
          Menu {
            Group {
              menuAction(.print, "native.print", "printer")
              Divider()
              if host.inbox?.selectedMessage?.unread == true {
                menuAction(.toggleRead, "message.markRead", "envelope.open")
                  .keyboardShortcut("u", modifiers: [.command, .shift])
              } else {
                menuAction(.toggleRead, "message.markUnread", "envelope.badge")
                  .keyboardShortcut("u", modifiers: [.command, .shift])
              }
              menuAction(.moveTo, "commands.move", "folder")
            }.labelStyle(.titleAndIcon)
          } label: {
            Image(systemName: "ellipsis").frame(width: 34, height: 36)
          }
          .disabled(![.print, .toggleRead, .moveTo].contains { host.allows($0) })
          .menuStyle(.button).menuIndicator(.hidden).accessibilityLabel(
            catalog.text("message.more"))
        }.frame(width: 108).modifier(MacControlGlass())
      }
    }.buttonStyle(.plain).font(.system(size: 14))
  }
}

private struct InboxBar: View {
  @Environment(\.colorScheme) private var scheme
  let inbox: MacInbox
  let catalog: InterfaceCatalog
  @State private var query = ""
  @FocusState private var focused: Bool

  var body: some View {
    HStack {
      Image(systemName: "magnifyingglass").frame(width: 16)
        .foregroundStyle(MailColors(scheme: scheme).secondary).accessibilityHidden(true)
      let placeholder = catalog.text("search.placeholder")
      TextField(
        placeholder, text: $query,
        prompt: Text(placeholder).foregroundStyle(MailColors(scheme: scheme).secondary)
      )
      .textFieldStyle(.plain)
      .focused($focused)
      .onChange(of: inbox.searchRequest) { focused = true }
      .onExitCommand {
        query = ""; focused = false
      }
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
    .disabled(!inbox.canEditSearch(focused: focused))
    .padding(.horizontal, 14).frame(maxWidth: 400, minHeight: 40).modifier(MacControlGlass())
    .frame(maxWidth: .infinity)
    .overlay(alignment: .trailing) {
      Button {
        inbox.run(.newMessage)
      } label: {
        Image(systemName: "square.and.pencil").frame(width: 40, height: 40).contentShape(Circle())
      }
      .accessibilityLabel(catalog.text("native.newMessage")).help(catalog.text("native.newMessage"))
      .buttonStyle(.plain).foregroundStyle(MailColors(scheme: scheme).ink)
      .modifier(MacControlGlass()).disabled(!inbox.allows(.newMessage))
    }
    .padding(16)
    .background {
      GeometryReader { bounds in
        LinearGradient(
          colors: [.clear, Color(nsColor: .textBackgroundColor)], startPoint: .top,
          endPoint: .bottom
        )
        .padding(.leading, bounds.size.width > 900 ? 252 : 0)
      }.allowsHitTesting(false)
    }
  }
}

private struct ShortcutSheet: View {
  let catalog: InterfaceCatalog
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  private var colors: MailColors { MailColors(scheme: scheme) }

  private func group(_ name: String, _ rows: [(String, String)]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(catalog.text("shortcuts.group." + name)).font(.system(size: 11, weight: .semibold))
        .foregroundStyle(colors.secondary).frame(height: 14).padding(.bottom, -2)
        .accessibilityAddTraits(.isHeader)
      ForEach(rows, id: \.0) { item, keys in
        HStack(spacing: 4) {
          Text(catalog.text("shortcuts.row." + item))
          Spacer()
          ForEach(Array(keys), id: \.self) { key in
            Text(String(key)).font(.system(size: 11, weight: .semibold)).padding(.horizontal, 6)
              .frame(minWidth: 22, minHeight: 22)
              .background(colors.quiet, in: .rect(cornerRadius: 5))
          }
        }.frame(height: 22).accessibilityElement(children: .combine)
      }
    }.frame(maxWidth: .infinity)
  }

  var body: some View {
    VStack(spacing: 14) {
      HStack {
        Text(catalog.text("shortcuts.title")).font(.system(size: 17))
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Button {
          dismiss()
        } label: {
          Text(catalog.text("common.done")).padding(.horizontal, 12).frame(height: 28)
            .background(colors.quiet, in: .rect(cornerRadius: 6)).contentShape(Rectangle())
        }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
      }
      HStack(alignment: .top, spacing: 32) {
        group(
          "navigate",
          [
            ("nextMessage", "J"), ("previousMessage", "K"), ("allInboxes", "⌘1"), ("search", "⌘F"),
            ("commandPalette", "⌘K"),
          ])
        VStack(spacing: 16) {
          group(
            "act",
            [
              ("archive", "E"), ("delete", "⌫"), ("reply", "R"), ("replyAll", "⇧R"),
              ("forward", "F"), ("pin", "⇧L"), ("moveTo", "V"), ("undo", "⌘Z"),
            ])
          group("compose", [("newMessage", "⌘N"), ("send", "⌘↩")])
        }
      }
      Spacer()
    }
    .font(.system(size: 13)).foregroundStyle(colors.primary)
    .padding(28).frame(width: 760, height: 500).onExitCommand { dismiss() }
  }
}

private struct DesktopSettings: View {
  let mail: MacMail?
  let catalog: InterfaceCatalog
  @Binding var selection: String
  @Environment(\.colorScheme) private var scheme
  @State private var search = ""
  @AppStorage("interfaceLanguage") private var language = ""
  @State private var startup = ""
  private let sections = ["mailboxes", "profiles", "language"]

  private func title(_ key: String) -> String { catalog.text("settings.destinations." + key) }

  /// Matches the Inbox sidebar's rows, whose selection stays quiet while focused.
  private func row(_ name: String, _ symbol: String) -> some View {
    Button {
      selection = name
    } label: {
      HStack(spacing: 8) {
        Image(systemName: symbol).frame(width: 16)
          .foregroundStyle(MailColors(scheme: scheme).ink).accessibilityHidden(true)
        Text(title(name)).fontWeight(selection == name ? .semibold : .regular)
      }
      .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
      .background(
        selection == name ? Color.primary.opacity(0.12) : .clear, in: .rect(cornerRadius: 6)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityAddTraits(selection == name ? .isSelected : [])
  }

  private func heading(_ text: String) -> some View {
    Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(
      MailColors(scheme: scheme).secondary)
  }

  var body: some View {
    NavigationSplitView {
      ScrollView {
        VStack(spacing: 0) {
          ForEach(
            sections.filter {
              search.isEmpty || title($0).localizedStandardContains(search)
            },
            id: \.self
          ) { name in
            row(
              name,
              name == "profiles"
                ? "rectangle.stack.person.crop" : name == "language" ? "translate" : "at")
          }
        }.padding(.leading, 16).padding(.trailing, 8)
      }
      .searchable(text: $search, placement: .sidebar)
      .toolbar(removing: .sidebarToggle)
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
          } header: {
            heading(catalog.text("language.title"))
          } footer: {
            Text(catalog.text("language.detail"))
          }
        } else if let mail {
          let profiles = mail.profiles.keys.sorted()
          if selection == "profiles" {
            Section {
              ForEach(profiles, id: \.self) { key in
                Label(mail.profiles[key] ?? "", systemImage: "person")
              }
            } header: {
              heading(title(selection))
            }
            Section {
              Picker(catalog.text("profiles.startup"), selection: $startup) {
                ForEach(profiles, id: \.self) { key in Text(mail.profiles[key] ?? "").tag(key) }
              }
              .onChange(of: ObjectIdentifier(mail), initial: true) { startup = mail.startupProfile }
              .onChange(of: startup) { mail.startupProfile = startup }
            } header: {
              heading(catalog.text("profiles.settings.device"))
            } footer: {
              Text(catalog.text("profiles.settings.deviceFooter"))
            }
          } else {
            ForEach(profiles, id: \.self) { key in
              Section {
                ForEach(mail.connections.indices, id: \.self) { index in
                  let connection = mail.connections[index]
                  if mail.profile(connection) == key {
                    Label(connection.address, systemImage: "envelope")
                  }
                }
              } header: {
                heading(mail.profiles[key] ?? "")
              }
            }
          }
        }
      }
      .formStyle(.grouped).navigationTitle(title(selection))
      .toolbar {
        ToolbarItem(placement: .navigation) {
          Text(title(selection)).font(.title3.weight(.semibold))
            .padding(.leading, 16).padding(.top, 12)
        }.sharedBackgroundVisibility(.hidden)
      }
    }
  }
}
