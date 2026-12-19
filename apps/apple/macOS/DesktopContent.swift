import AppKit
import MailPresentation
import SwiftUI

struct DesktopContent: View {
  @Environment(\.colorScheme) private var scheme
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
                  await inbox.refreshCollections()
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
            catalog: catalog
          ) {
            _ = $0.window?.makeFirstResponder($0)
          }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
          if let inbox = host.inbox {
            // The bar's own 16pt padding leaves 12pt between the notice and Search.
            VStack(spacing: -4) {
              if host.composer == nil {
                inbox.outgoing?.refusal(colors: MailColors(scheme: scheme))
              }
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
          Label(catalog.text("native.inboxUnavailable"), systemImage: "lock")
        } actions: {
          Button(catalog.text("common.retry")) { MacRuntime.shared.start() }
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
          MacCommandButton(
            catalog: catalog, compact: bounds.size.width < 760, width: 266, height: 32
          ) {
            host.palette.toggle()
          }
          .opacity(host.palette ? 0 : 1)
          .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 17)
          .offset(y: 12)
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
          // New Message keeps its From menu visible, so the 179pt field opens to the left.
          let opened = host.kind == .composer ? (source?.maxX ?? 0) - 179 : origin
          let x = min(max(8, opened), bounds.size.width - width - 8)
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
  @Environment(\.colorScheme) private var scheme
  @State private var moreFrame = CGRect.zero
  @State private var moreOpen = false

  private func action(
    _ command: MacInbox.Command, _ key: String, _ symbol: String, active: Bool = false
  ) -> some View {
    Button {
      host.run(command)
    } label: {
      icon(symbol, active: active)
    }
    .accessibilityLabel(catalog.text(key)).help(catalog.text(key))
    // A sheet blocks the toolbar without dimming it, and `run` checks the window again.
    .disabled(host.inbox?.allows(command) != true)
  }

  private func icon(_ symbol: String, active: Bool) -> some View {
    Image(systemName: symbol).accessibilityHidden(true)
      .frame(width: 34, height: 36).contentShape(Rectangle())
      .background {
        if active {
          MailColors(scheme: scheme).quiet.frame(width: 32, height: 28)
            .clipShape(.rect(cornerRadius: 6))
        }
      }
  }

  var body: some View {
    let draft = host.composer?.draft
    let response =
      draft?.response?.message == host.inbox?.selectedMessage?.id
        && draft?.connection == host.inbox?.selectedID?.thread.scope.connection.id
      ? draft?.response?.kind : nil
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
          action(.reply, "native.reply", "arrowshape.turn.up.left", active: response == .reply)
          action(
            .replyAll, "native.replyAll", "arrowshape.turn.up.left.2",
            active: response == .replyAll)
          action(
            .forward, "native.forward", "arrowshape.turn.up.right", active: response == .forward)
        }.frame(width: 108).modifier(MacControlGlass())
        HStack(spacing: 0) {
          action(
            .pin, host.inbox?.pinned == true ? "contextMenu.unpin" : "contextMenu.pin",
            host.inbox?.pinned == true ? "pin.slash" : "pin")
          Spacer().frame(width: 34)
          // SwiftUI's Menu opens from the button's leading edge, past the window.
          Button {
            guard !host.blocked else { return }
            moreOpen = true
            UnwiredMac.shared.showMore(in: host, below: moreFrame)
            moreOpen = false
          } label: {
            icon("ellipsis", active: moreOpen)
          }
          .disabled(![.print, .toggleRead, .moveTo].contains { host.inbox?.allows($0) == true })
          .accessibilityLabel(catalog.text("message.more")).help(catalog.text("message.more"))
        }.frame(width: 108).modifier(MacControlGlass())
          .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
          } action: {
            moreFrame = $0
          }
      }
    }.buttonStyle(ReaderCommandStyle()).font(.system(size: 14))
  }
}

private struct ReaderCommandStyle: ButtonStyle {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.foregroundStyle(MailColors(scheme: scheme).primary)
      .opacity(!enabled ? 0.35 : configuration.isPressed ? 0.6 : 1)
  }
}

private struct InboxBar: View {
  @Environment(\.colorScheme) private var scheme
  let inbox: MacInbox
  let catalog: InterfaceCatalog
  @State private var query = ""
  @FocusState private var focused: Bool

  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: "magnifyingglass").font(.system(size: 11)).frame(width: 16)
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
        Button(catalog.text("search.clear"), systemImage: "xmark.circle.fill") { query = "" }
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
          colors: [.clear, MailColors(scheme: scheme).content], startPoint: .top,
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
            Group {
              if key == "↩" {
                Image(systemName: "return")
                  .accessibilityLabel(catalog.text("shortcuts.key.return"))
                  .accessibilityRemoveTraits(.isImage)
              } else {
                Text(String(key))
              }
            }.font(.system(size: 11, weight: .semibold)).padding(.horizontal, 6)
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
  private var colors: MailColors { MailColors(scheme: scheme) }

  private func title(_ key: String) -> String { catalog.text("settings.destinations." + key) }

  /// Matches the Inbox sidebar's rows, whose selection stays quiet while focused.
  private func row(_ name: String, _ symbol: String) -> some View {
    Button {
      selection = name
    } label: {
      HStack(spacing: 8) {
        // The Language symbol is wider than the 16pt icon slot.
        Image(systemName: symbol).font(.system(size: name == "language" ? 11 : 13))
          .frame(width: 16).foregroundStyle(colors.ink).accessibilityHidden(true)
        Text(title(name)).fontWeight(selection == name ? .semibold : .regular)
      }
      .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
      .background(
        selection == name ? colors.selection : .clear, in: .rect(cornerRadius: 6)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityAddTraits(selection == name ? .isSelected : [])
  }

  /// The frames' Settings group: a heading, one card of 40pt rows and an optional footer.
  private func group<Rows: View>(
    _ heading: String, footer: String? = nil, @ViewBuilder rows: () -> Rows
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(heading).font(.subheadline.weight(.semibold)).foregroundStyle(colors.secondary)
        .frame(height: 24, alignment: .bottom).padding(.leading, 12)
        .accessibilityAddTraits(.isHeader)
      VStack(spacing: 0) {
        Group(subviews: rows()) { rows in
          ForEach(rows) { row in
            row.frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
              .overlay(alignment: .bottom) {
                if row.id != rows.last?.id { Color.primary.opacity(0.1).frame(height: 1) }
              }
          }
        }
      }.padding(.horizontal, 12).background(colors.quiet, in: .rect(cornerRadius: 10))
      if let footer {
        Text(footer).font(.subheadline).foregroundStyle(colors.secondary).padding(.leading, 12)
      }
    }
  }

  private func choice<Options: View>(
    _ title: String, selection: Binding<String>, @ViewBuilder options: () -> Options
  ) -> some View {
    HStack {
      Text(title).accessibilityHidden(true)
      Spacer()
      Picker(title, selection: selection, content: options).labelsHidden().fixedSize()
        .buttonStyle(.borderless)
        .background(alignment: .trailing) {
          Circle().fill(Color.primary.opacity(0.08)).frame(width: 18, height: 18)
        }
    }
  }

  @ViewBuilder private var groups: some View {
    if selection == "language" {
      group(catalog.text("language.title"), footer: catalog.text("language.detail")) {
        choice(catalog.text("language.title"), selection: $language) {
          Text(catalog.text("language.systemDefault")).tag("")
          ForEach(catalog.languages, id: \.code) { Text($0.name).tag($0.code) }
        }
        .onChange(of: language) {
          catalog.override = language.isEmpty ? nil : language
          UnwiredMac.shared.installMenus()
        }
      }
    } else if let mail {
      let profiles = mail.profiles.keys.sorted()
      if selection == "profiles" {
        group(title(selection)) {
          ForEach(profiles, id: \.self) { key in
            let name = mail.profiles[key] ?? ""
            HStack(spacing: 10) {
              MacProfileAvatar(name: name, style: mail.profileStyles[key], size: 24)
              Text(name)
            }
          }
        }
        group(
          catalog.text("profiles.settings.device"),
          footer: catalog.text("profiles.settings.deviceFooter")
        ) {
          choice(catalog.text("profiles.startup"), selection: $startup) {
            ForEach(profiles, id: \.self) { key in Text(mail.profiles[key] ?? "").tag(key) }
          }
          .onChange(of: ObjectIdentifier(mail), initial: true) { startup = mail.startupProfile }
          .onChange(of: startup) { mail.startupProfile = startup }
        }
      } else {
        let connections = profiles.flatMap { key in
          mail.connections.filter { mail.profile($0) == key }
        }
        if !connections.isEmpty {
          group(catalog.text("settings.sections.accounts")) {
            ForEach(connections.indices, id: \.self) { index in
              HStack(spacing: 10) {
                Image(systemName: "at").frame(width: 16).foregroundStyle(colors.ink)
                  .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                  Text(connections[index].address)
                  Text(mail.profiles[mail.profile(connections[index])] ?? "")
                    .font(.subheadline).foregroundStyle(colors.secondary)
                }
              }.frame(minHeight: 52).accessibilityElement(children: .combine)
            }
          }
        }
      }
    }
  }

  var body: some View {
    NavigationSplitView {
      ScrollView {
        VStack(spacing: 0) {
          HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).accessibilityHidden(true)
              .foregroundStyle(colors.secondary)
            TextField(
              catalog.text("search.placeholder"), text: $search,
              prompt: Text(catalog.text("search.placeholder")).foregroundStyle(colors.secondary)
            )
            .textFieldStyle(.plain).onExitCommand { search = "" }
          }
          .padding(.horizontal, 8).frame(height: 28)
          .background(colors.quiet, in: .rect(cornerRadius: 6)).padding(.bottom, 20)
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
        }.padding(.leading, 16).padding(.trailing, 8).padding(.top, -2)
      }
      .toolbar(removing: .sidebarToggle)
      .onChange(of: selection) { search = "" }
      .navigationSplitViewColumnWidth(224)
    } detail: {
      ScrollView {
        VStack(spacing: 8) { groups }
          .padding(.leading, 20).padding(.trailing, 24).padding(.top, 12).padding(.bottom, 24)
      }
      .background(colors.content.ignoresSafeArea())
      .navigationTitle(title(selection))
      .toolbar {
        ToolbarItem(placement: .navigation) {
          Text(title(selection)).font(.title3.weight(.semibold))
            .padding(.leading, 16).padding(.top, 12)
        }.sharedBackgroundVisibility(.hidden)
      }
    }
    .foregroundStyle(colors.primary)
  }
}
