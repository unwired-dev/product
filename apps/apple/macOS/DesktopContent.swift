import AppKit
import MailDomain
import MailEngine
import MailPresentation
import SwiftUI
#if PILOT_TESTING
  import MailScenarios
#endif

struct DesktopContent: View {
  @Environment(\.colorScheme) private var scheme
  @Bindable var host: DesktopWindow
  /// Building the whole Inbox at once blocks the main thread for over 100 ms (#4714). The sidebar,
  /// search bar and reader commands follow the list and reader in the next pass.
  @State private var built = false
  private var current: MacMail? { MacRuntime.shared.mail }
  /// The calendar has no mail to search, and an open composer needs the room.
  private var showsBar: Bool { host.composer == nil && host.inbox?.showsCalendar != true }
  private var catalog: InterfaceCatalog { UnwiredMac.shared.catalog }

  var body: some View {
    Group {
      if host.kind == .settings {
        DesktopSettings(
          host: host, mail: current, catalog: catalog, selection: $host.settingsSection)
      } else if let current, current === host.mail {
        GeometryReader { bounds in
          let readerWidth = max(
            360, bounds.size.width - (bounds.size.width <= 900 ? 340 : 593))
          Group {
            if let inbox = host.inbox {
              inbox.view { IsolatedDocument(rich: $0, fallback: $1) }
                .environment(current.writing.list(inbox.profile))
                .environment(\.invitationCalendar, current.calendars.invitations)
                .environment(\.showsSidebar, built)
                #if PILOT_TESTING
                  .transformEnvironment(\.dynamicTypeSize) { size in
                    if ProcessInfo.processInfo.environment["UNWIRED_MAC_DESIGN"]
                      == MacRecoveryFixture.larger.rawValue
                    {
                      size = .xxxLarge
                    }
                  }
                #endif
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
              }), readerWidth: readerWidth, catalog: catalog
          ) {
            $0.focus()
          }
          // Over the list beside a docked Draft, Undo stays in reach at its usual height.
          .overlay(alignment: .bottomLeading) {
            if let inbox = host.inbox, host.composer?.placement(compact: false) == .dock {
              inbox.changeToast(colors: MailColors(scheme: scheme))
                .frame(maxWidth: 340)
                .frame(width: max(0, bounds.size.width - readerWidth), alignment: .trailing)
                .padding(.bottom, 68)
            }
          }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
          if let inbox = host.inbox, host.composer == nil { inbox.syncStatus }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
          if let inbox = host.inbox, built {
            // The bar's own 16pt padding leaves 12pt between the notice and Search.
            VStack(spacing: -4) {
              if host.composer == nil {
                inbox.outgoing?.refusal(colors: MailColors(scheme: scheme))
                inbox.changeToast(colors: MailColors(scheme: scheme))
              }
              // Collapsed, not removed, so an open composer keeps the search text.
              InboxBar(inbox: inbox, catalog: catalog).id(ObjectIdentifier(inbox))
                .overlay(alignment: .trailing) {
                  #if REGISTRATION
                    if host.composer == nil, case .inbox = MacRuntime.shared.registration {
                      MacSetup(host: host, registration: MacRuntime.shared.registration)
                        .padding(.trailing, 68)
                    }
                  #endif
                }
                .disabled(!showsBar).accessibilityHidden(!showsBar)
                .opacity(showsBar ? 1 : 0).allowsHitTesting(showsBar)
                .frame(height: showsBar ? nil : 0, alignment: .bottom)
            }
          }
        }
      } else {
        #if REGISTRATION
          if host.kind == .inbox, current == nil {
            MacSetup(host: host, registration: MacRuntime.shared.registration)
              .onAppear { host.window.toolbar = NSToolbar() }
              .onDisappear { host.window.toolbar = nil }
          } else {
            Color.clear
          }
        #else
          ContentUnavailableView {
            Label(catalog.text("native.inboxUnavailable"), systemImage: "lock")
          } actions: {
            Button(catalog.text("common.retry")) { MacRuntime.shared.start() }
          }
        #endif
      }
    }
    .onChange(of: current.map(ObjectIdentifier.init), initial: true) { host.connect(current) }
    .task(id: host.inbox == nil) {
      // The yield alone can return before the first pass, which then builds the whole window.
      CATransaction.flush()
      await Task.yield()
      built = host.inbox != nil
      #if PILOT_TESTING
        if built { PerformanceProbe.record("built") }
      #endif
    }
    .onChange(of: current?.writing.exitFailure, initial: true) {
      guard let writing = current?.writing, let key = writing.exitFailure,
        let window = NSApp.keyWindow ?? UnwiredMac.shared.windows.first?.window
      else { return }
      writing.exitFailure = nil
      let alert = NSAlert()
      alert.messageText = catalog.text(key)
      alert.beginSheetModal(for: window)
    }
    .overlayPreferenceValue(MacCommandAnchor.self) { anchor in
      GeometryReader { bounds in
        let source = anchor.map { bounds[$0] }
        let reader = host.kind == .inbox
        let leading = max(8, (source?.minX ?? max(0, bounds.size.width - 687)) + 16)
        let available = bounds.size.width - leading - 16
        if reader, let inbox = host.inbox, !inbox.showsCalendar, built {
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
  @State private var moreOpen = false

  private var zooming: Bool {
    guard let message = host.zooming, let inbox = host.inbox else { return false }
    return message == inbox.selectedID && inbox.allows(.messageZoom)
  }

  private var choosingSnooze: Bool {
    guard let message = host.choosingSnooze, let inbox = host.inbox else { return false }
    return message == inbox.selectedID && inbox.allows(.snooze)
  }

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
      if host.inbox?.selectionCount != nil {
        // Only the changes that every picked message takes, where the reader's groups end.
        Spacer(minLength: 0)
        HStack(spacing: 0) {
          action(.archive, "native.archive", "archivebox")
          action(.delete, "native.delete", "trash")
        }.frame(width: 74).modifier(MacControlGlass())
      } else if width >= 193 {
        HStack(spacing: 0) {
          if host.inbox?.removed == .trash {
            action(.restore, "contextMenu.restore", "tray.and.arrow.down")
          } else {
            action(.archive, "native.archive", "archivebox")
          }
          action(.delete, "native.delete", "trash")
          action(.moveTo, "commands.move", "folder")
        }.frame(width: 108).modifier(MacControlGlass())
      }
      if width >= 419, host.inbox?.selectionCount == nil {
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
          action(.snooze, "snooze.action", "clock", active: choosingSnooze)
          // SwiftUI's Menu opens from the button's leading edge, past the window.
          Button {
            guard !host.blocked else { return }
            moreOpen = true
            UnwiredMac.shared.showMore(in: host, below: host.readerGroup ?? .zero)
            moreOpen = false
          } label: {
            icon("ellipsis", active: moreOpen || zooming)
          }
          .disabled(
            ![.print, .toggleRead, .spam, .restore, .moveTo, .showOriginal].contains {
              host.inbox?.allows($0) == true
            }
          )
          .accessibilityLabel(catalog.text("message.more")).help(catalog.text("message.more"))
        }.frame(width: 108).modifier(MacControlGlass())
          .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
          } action: {
            host.readerGroup = $0
          }
          .onDisappear { host.readerGroup = nil }
          .background {
            ReaderPopover(
              host: host, message: \.zooming, shown: zooming,
              label: catalog.text("reading.zoomMenu")
            ) { MacZoomPanel(inbox: $0) { [host] in host.run($0) } }
          }
      }
    }
    .frame(width: host.inbox?.selectionCount == nil ? nil : width)
    .buttonStyle(ReaderCommandStyle()).font(.system(size: 14))
    .background(alignment: .trailing) {
      ReaderPopover(
        host: host, message: \.choosingSnooze, shown: choosingSnooze,
        label: catalog.text("snooze.until")
      ) { inbox in
        MacSnoozePanel(inbox: inbox) { [host] in host.choosingSnooze = nil }
      }
      .frame(width: 108)
    }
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
      .accessibilityLabel(placeholder)
      .textFieldStyle(.plain)
      .focused($focused)
      // Find can run before the bar joins the window.
      .onChange(of: inbox.searchRequest, initial: true) {
        if inbox.searchRequest > 0 { focused = true }
      }
      .onExitCommand {
        query = ""; focused = false
      }
      .task(id: query) {
        if !query.isEmpty {
          do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
        if !Task.isCancelled { inbox.search(query) }
      }
      // The invitation card ends the search when it opens the Outbox.
      .onChange(of: inbox.searchEnds) { query = "" }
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
      LinearGradient(
        colors: [.clear, MailColors(scheme: scheme).content], startPoint: .top,
        endPoint: .bottom
      )
      .padding(.leading, inbox.sidebarShown ? 252 : 0).allowsHitTesting(false)
    }
  }
}

private struct ShortcutSheet: View {
  let catalog: InterfaceCatalog
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var scheme
  private var colors: MailColors { MailColors(scheme: scheme) }

  /// “⎋” stands for the esc key, which the frames spell.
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
                Text(key == "⎋" ? catalog.text("commands.escape") : String(key))
                  .accessibilityLabel(
                    key == "⎋" ? catalog.text("shortcuts.key.escape") : String(key))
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
        VStack(spacing: 16) {
          group(
            "navigate",
            [
              ("nextMessage", "J"), ("previousMessage", "K"), ("allInboxes", "⌘1"),
              ("search", "⌘F"), ("commandPalette", "⌘K"),
            ])
          group(
            "select",
            [("extendSelection", "⇧↓"), ("selectAll", "⌘A"), ("clearSelection", "⎋")])
        }
        VStack(spacing: 16) {
          group(
            "act",
            [
              ("archive", "E"), ("delete", "⌫"), ("reply", "R"), ("replyAll", "⇧R"),
              ("forward", "F"), ("pin", "⇧L"), ("moveTo", "V"), ("snooze", "S"), ("undo", "⌘Z"),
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

func settingsChoice<Value: Hashable, Options: View>(
  _ title: String, value: String, selection: Binding<Value>, @ViewBuilder options: () -> Options
) -> some View {
  HStack {
    Text(title).accessibilityHidden(true)
    Spacer()
    // The closed control shows only the name, without the menu item's symbol.
    Picker(selection: selection, content: options) {
      Text(title)
    } currentValueLabel: {
      Text(value)
    }
    .labelsHidden().fixedSize().buttonStyle(.borderless)
    .background(alignment: .trailing) {
      Circle().fill(Color.primary.opacity(0.08)).frame(width: 18, height: 18)
    }
  }
}

private struct DesktopSettings: View {
  let host: DesktopWindow
  let mail: MacMail?
  let catalog: InterfaceCatalog
  @Binding var selection: String
  @Environment(\.colorScheme) private var scheme
  @State private var search = ""
  @AppStorage("interfaceLanguage") private var language = ""
  @State private var startup = ""
  @State private var ruleEditor: RuleEditor?
  @State private var chosenProfile: String?
  @AppStorage("UnwiredMessageZoom") private var zoom = 100
  @AppStorage("UnwiredFitWideMessages") private var fitWide = true
  private let sections = [
    ("accounts", [("mailboxes", "at"), ("profiles", "rectangle.stack.person.crop")]),
    ("mail", [("reading", "text.book.closed"), ("calendar", "calendar")]),
    ("composing", [("signatures", "signature"), ("templates", "doc.on.doc")]),
    ("automation", [("rules", "arrow.triangle.branch")]),
    (
      "application",
      [("appearance", "paintbrush"), ("language", "translate"), ("privacy", "hand.raised")]
    ),
  ]
  /// Until setup ends, Settings offers only the error reporting choice.
  private var settingUp: Bool {
    #if REGISTRATION
      MacRuntime.shared.settingUp
    #else
      false
    #endif
  }
  private var signedOut: Bool {
    #if REGISTRATION
      MacRuntime.shared.signedOut
    #else
      false
    #endif
  }
  private var signIn: MailboxSignIn { .shared }
  private var destination: String { settingUp ? "privacy" : selection }
  private var colors: MailColors { MailColors(scheme: scheme) }

  /// Whether the page's title and cards start 12pt from the sidebar.
  private var closeToSidebar: Bool {
    ["signatures", "templates", "rules", "appearance", "privacy", "reporting", "calendar"].contains(
      destination)
  }

  private func title(_ key: String) -> String {
    catalog.text(key == "reporting" ? "errorReporting.title" : "settings.destinations." + key)
  }

  /// Matches the Inbox sidebar's rows, whose selection stays quiet while focused.
  private func row(_ name: String, _ symbol: String) -> some View {
    let selected = destination == name || name == "privacy" && destination == "reporting"
    return Button {
      host.showSettingsSection(name)
    } label: {
      HStack(spacing: 8) {
        // The Language symbol is wider than the 16pt icon slot.
        Image(systemName: symbol).font(.system(size: name == "language" ? 11 : 13))
          .frame(width: 16).foregroundStyle(colors.ink).accessibilityHidden(true)
        Text(title(name)).fontWeight(selected ? .semibold : .regular)
      }
      .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
      .background(
        selected ? colors.selection : .clear, in: .rect(cornerRadius: 6)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
  }

  /// The frames' Settings group: a heading, one card of 40pt rows and an optional footer.
  private func group<Rows: View>(
    _ heading: String, footer: String? = nil, separator: Alignment = .bottom,
    @ViewBuilder rows: () -> Rows
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(heading).font(.subheadline.weight(.semibold)).foregroundStyle(colors.secondary)
        .frame(height: 24, alignment: .bottom).padding(.leading, 12)
        .accessibilityAddTraits(.isHeader)
      VStack(spacing: 0) {
        Group(subviews: rows()) { rows in
          ForEach(rows) { row in
            row.frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
              .overlay(alignment: separator) {
                if row.id != rows.last?.id {
                  (selection == "reading" ? colors.separator : Color.primary.opacity(0.1))
                    .frame(height: 1)
                }
              }
          }
        }
      }.padding(.horizontal, 12).background(colors.quiet).clipShape(.rect(cornerRadius: 10))
      if let footer {
        Text(footer).font(.subheadline).foregroundStyle(colors.secondary).padding(.leading, 12)
      }
    }
  }

  @ViewBuilder private func profileGroups(_ mail: MacMail) -> some View {
    let profiles = mail.profiles
    // A Profile removed elsewhere leaves the first one selected.
    let selected = chosenProfile.flatMap { profiles[$0] } ?? profiles.list.first
    group(catalog.text("profiles.settings.profiles")) {
      ForEach(profiles.list, id: \.id) { profile in
        let name = profiles.name(profile.id)
        Button {
          chosenProfile = profile.id
        } label: {
          HStack(spacing: 10) {
            ProfileAvatar(name: name, icon: profile.icon, color: profile.color, size: 24)
            VStack(alignment: .leading, spacing: 2) {
              Text(name)
              Text(profiles.connections(profile.id)).font(.subheadline)
                .foregroundStyle(colors.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
              if profile.id == startup {
                Text(catalog.text("profiles.startup")).fontWeight(.medium)
                  .foregroundStyle(colors.secondary)
              }
              Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                .frame(width: 8).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
          }.frame(minHeight: 52)
        }
        .buttonStyle(SettingsRowStyle())
        .accessibilityLabel(name)
        .accessibilityValue(profile.id == startup ? catalog.text("profiles.startup") : "")
        .accessibilityHint(profiles.connections(profile.id))
        .accessibilityAddTraits(profile.id == selected?.id ? .isSelected : [])
      }
      Button(catalog.text("profiles.add")) { host.newProfile() }.foregroundStyle(colors.ink)
        .buttonStyle(SettingsRowStyle()).disabled(profiles.saving)
    }
    if let selected {
      profileDetails(selected, in: profiles)
    }
    group(
      catalog.text("profiles.settings.device"),
      footer: catalog.text("profiles.settings.deviceFooter")
    ) {
      settingsChoice(
        catalog.text("profiles.startup"), value: profiles.name(startup), selection: $startup
      ) {
        ForEach(profiles.list, id: \.id) { Text(profiles.name($0.id)).tag($0.id) }
      }
      .onChange(of: ObjectIdentifier(mail), initial: true) { startup = mail.startupProfile }
      .onChange(of: startup) { mail.startupProfile = startup }
    }
  }

  private func profileDetails(_ profile: ProfileDetails, in profiles: MacProfiles) -> some View {
    let name = profiles.name(profile.id)
    let color = profile.color ?? "graphite"
    let icon = profile.icon ?? "firstLetter"
    let colorName = catalog.text("profiles.colors." + color)
    let iconName = catalog.text("profiles.icons." + icon)
    return group(name, footer: catalog.text("profiles.settings.synchronized")) {
      if profiles.canEdit(profile.id) {
        HStack {
          Text(catalog.text("profiles.name")).accessibilityHidden(true)
          ProfileName(
            title: catalog.text("profiles.name"), name: name,
            contested: profile.competing?["name"] != nil
          ) { entry in
            await host.changeProfiles(.rename) {
              try await $0.rename(profile.id, from: name, to: entry)
            }
          }
          // A rename elsewhere, or another chosen Profile, starts from the listed name.
          .id([profile.id, name]).foregroundStyle(colors.secondary)
        }
        settingsChoice(
          catalog.text("profiles.color"), value: colorName,
          selection: Binding(get: { color }, set: { restyle(profile.id, color: $0) })
        ) {
          ForEach(MacProfiles.colors, id: \.self) { each in
            Label {
              Text(catalog.text("profiles.colors." + each))
            } icon: {
              Image(nsImage: swatch(each))
            }.tag(each)
          }
        }.disabled(profiles.saving)
        settingsChoice(
          catalog.text("profiles.icon"), value: iconName,
          selection: Binding(get: { icon }, set: { restyle(profile.id, icon: $0) })
        ) {
          ForEach(MacProfiles.icons, id: \.self) { each in
            Label(
              catalog.text("profiles.icons." + each),
              systemImage: ProfileAvatar.symbols[each] ?? "character"
            ).tag(each)
          }
        }.disabled(profiles.saving)
      } else {
        LabeledContent(catalog.text("profiles.name"), value: name)
        LabeledContent(catalog.text("profiles.color"), value: colorName)
        LabeledContent(catalog.text("profiles.icon"), value: iconName)
      }
    }
  }

  private func restyle(_ id: String, color: String? = nil, icon: String? = nil) {
    Task {
      await host.changeProfiles(.restyle) { try await $0.restyle(id, color: color, icon: icon) }
    }
  }

  /// Menus draw a plain symbol in their own text color, so the Profile Color is in the image.
  private func swatch(_ color: String) -> NSImage {
    let fill = NSColor(colors.profile(color))
    let symbol = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
    return symbol?.withSymbolConfiguration(.init(paletteColors: [fill])) ?? NSImage()
  }

  @ViewBuilder private func readingGroups(_ mail: MacMail) -> some View {
    group(catalog.text("reading.appText")) {
      HStack {
        Text(catalog.text("reading.textSize"))
        Spacer()
        Text(catalog.text("reading.followsSystem_mac")).foregroundStyle(colors.secondary)
      }
    }
    // The Mac Reading frames put the rule above Message zoom.
    group(
      catalog.text("reading.received"), footer: catalog.text("reading.footer_mac"), separator: .top
    ) {
      let percent = MessageZoom(zoom).percent
      settingsChoice(
        catalog.text("reading.zoom_mac"),
        value: catalog.text("reading.percent", values: ["value": percent.formatted()]),
        selection: Binding(get: { percent }, set: { zoom = $0 })
      ) {
        ForEach(MessageZoom.levels, id: \.self) { value in
          Text(catalog.text("reading.percent", values: ["value": value.formatted()])).tag(value)
        }
      }
      HStack {
        let title = catalog.text("reading.fitWide_mac")
        Text(title).accessibilityHidden(true)
        Spacer()
        // The Light switch brightens its tint against the card.
        Toggle(title, isOn: $fitWide).labelsHidden().toggleStyle(.switch)
          .tint(scheme == .light ? colors.accent.mix(with: .black, by: 0.125) : colors.accent)
      }.frame(minHeight: 44)
    }
    if let model = mail.reading {
      VStack(alignment: .leading, spacing: MailSpacing.s) {
        group(catalog.text("message.markRead")) {
          ForEach(mail.profiles.list, id: \.id) { profile in
            MarkReadRow(
              name: mail.profiles.name(profile.id), row: model.row(profile.id), catalog: catalog)
          }
        }
        MarkReadFooter(rows: mail.profiles.list.map { model.row($0.id) }, catalog: catalog)
          .font(.subheadline).foregroundStyle(colors.secondary).padding(.leading, MailSpacing.m)
      }
    }
  }

  @ViewBuilder private var groups: some View {
    if settingUp || selection == "reporting" {
      ReportingPage(catalog: catalog, regular: true, signedOut: signedOut)
    } else if selection == "privacy" {
      ReportingGroup(catalog: catalog, regular: true) { host.showSettingsSection("reporting") }
    } else if selection == "appearance" {
      AppearancePage(catalog: catalog, regular: true, list: mail?.writing.list("default"))
    } else if selection == "language" {
      group(catalog.text("language.title"), footer: catalog.text("language.detail")) {
        settingsChoice(
          catalog.text("language.title"),
          value: catalog.languages.first { $0.code == language }?.name
            ?? catalog.text("language.systemDefault"),
          selection: $language
        ) {
          Text(catalog.text("language.systemDefault")).tag("")
          ForEach(catalog.languages, id: \.code) { Text($0.name).tag($0.code) }
        }
        .onChange(of: language) {
          catalog.override = language.isEmpty ? nil : language
          UnwiredMac.shared.installMenus()
        }
      }
    } else if let mail {
      if selection == "signatures" {
        SignaturesPage(
          model: mail.writing, catalog: catalog, regular: true,
          identities: mail.connections.compactMap(WritingSettings.Identity.init)
        ) { command in
          #if REGISTRATION
            guard let account = mail.connections.first?.id?.account else {
              throw SessionFailure.unavailable
            }
            _ = try await ApplicationSession.shared.perform(in: host.window) {
              try await $0.synchronize(command, for: account)
            }
          #endif
        }.id(ObjectIdentifier(mail))
      } else if selection == "templates" {
        TemplatesPage(
          model: mail.writing, catalog: catalog, regular: true,
          profiles: mail.profiles.list.map { ($0.id, mail.profiles.name($0.id)) }, host: host
        )
        // Mailbox moves replace the workers, but the account still owns this edit.
        .id(ObjectIdentifier(mail.writing))
      } else if selection == "rules" {
        RulesPage(
          writing: mail.writing, catalog: catalog, regular: true,
          profiles: mail.profiles.list.map { profile in
            .init(
              id: profile.id, name: mail.profiles.name(profile.id),
              connections: mail.connections.filter { mail.profile($0) == profile.id })
          }, editing: $ruleEditor
        ).id(ObjectIdentifier(mail.writing))
      } else if selection == "profiles" {
        profileGroups(mail)
      } else if selection == "reading" {
        readingGroups(mail)
      } else if selection == "calendar" {
        CalendarSettings(
          calendars: mail.calendars,
          profiles: mail.profiles.list.map {
            .init(
              id: $0.id, name: mail.profiles.name($0.id), address: mail.calendarAddress(in: $0.id))
          }, catalog: catalog, regular: true, present: host.signInCalendar
        )
        .id(ObjectIdentifier(mail))
      } else {
        let accounts = mail.profiles.mailboxes
        let unfinished = host.unfinishedRemoval
        if !accounts.isEmpty || unfinished != nil {
          group(catalog.text("settings.sections.accounts")) {
            ForEach(accounts) { account in
              let refused = mail.profiles.needsSignIn(account)
              HStack(spacing: 10) {
                HStack(spacing: 10) {
                  Image(systemName: "at").frame(width: 16).foregroundStyle(colors.ink)
                    .accessibilityHidden(true)
                  VStack(alignment: .leading, spacing: 2) {
                    Text(account.address)
                    Text(mail.profiles.detail(account)).font(.subheadline)
                      .foregroundStyle(refused ? colors.warning : colors.secondary)
                  }
                }.accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if refused, signIn.offers(account.id) { signInButton(account) }
                Button(catalog.text("settings.remove")) { host.removeMailbox(account) }
                  .buttonStyle(SetupButton(inSheet: true))
                  .disabled(host.removing != nil || signIn.signingIn != nil)
                  .accessibilityLabel(
                    catalog.text("mailboxes.remove", values: ["address": account.address])
                  )
                  .pending(
                    host.removing == account.id, label: catalog.text("mailboxes.removing"))
              }.frame(minHeight: 52)
            }
            if let unfinished, let notice = unfinished.removalNotice {
              HStack(spacing: 10) {
                Text(catalog.text(notice)).foregroundStyle(colors.warning)
                Spacer(minLength: 0)
                Button(catalog.text("common.retry")) { host.finishRemoval(of: unfinished.account) }
                  .buttonStyle(SetupButton(inSheet: true))
                  .disabled(host.registering || signIn.signingIn != nil)
              }.frame(minHeight: 52)
            }
          }
        }
      }
    }
  }

  private func signInButton(_ account: MacProfiles.Account) -> some View {
    let imap = account.mailbox.consent == nil
    return Button(catalog.text(imap ? "mailboxes.enterPasswordAction" : "mailboxes.signIn")) {
      signIn.start(account.id, in: host)
    }
    .buttonStyle(SetupButton(inSheet: true))
    .disabled(signIn.signingIn != nil || host.removing != nil)
    .accessibilityLabel(
      catalog.text(
        imap ? "mailboxes.enterPasswordFor" : "mailboxes.signInFor",
        values: ["address": account.address])
    )
    .pending(signIn.signingIn == account.id, label: catalog.text("registration.connecting"))
  }

  private var leaveSetup: some View {
    Button {
      #if REGISTRATION
        UnwiredMac.shared.showInbox().welcomed = false
      #endif
      host.window.close()
    } label: {
      Text(catalog.text(signedOut ? "errorReporting.backToWelcome" : "onboarding.back"))
        .frame(maxWidth: .infinity, minHeight: 28)
        .background(colors.quiet, in: .rect(cornerRadius: 6)).contentShape(.rect)
    }.buttonStyle(.plain)
  }

  var body: some View {
    NavigationSplitView {
      ScrollView {
        VStack(spacing: 0) {
          if settingUp {
            leaveSetup
            row("privacy", "hand.raised")
          } else {
            HStack(spacing: 5) {
              Image(systemName: "magnifyingglass").font(.system(size: 11)).accessibilityHidden(true)
                .foregroundStyle(colors.secondary)
              TextField(
                catalog.text("search.placeholder"), text: $search,
                prompt: Text(catalog.text("search.placeholder")).foregroundStyle(colors.secondary)
              )
              .accessibilityLabel(catalog.text("search.placeholder"))
              .textFieldStyle(.plain).onExitCommand { search = "" }
            }
            .padding(.horizontal, 8).frame(height: 28)
            .background(colors.quiet, in: .rect(cornerRadius: 6)).padding(.bottom, 20)
            ForEach(sections, id: \.0) { section, items in
              let rows = items.filter {
                search.isEmpty || title($0.0).localizedStandardContains(search)
              }
              if !rows.isEmpty {
                Text(catalog.text("settings.sections." + section))
                  .font(.subheadline.weight(.semibold)).foregroundStyle(colors.secondary)
                  .padding(.bottom, 4)
                  .frame(maxWidth: .infinity, minHeight: 28, alignment: .bottomLeading)
                  .padding(.leading, 8).accessibilityAddTraits(.isHeader)
                ForEach(rows, id: \.0) { name, symbol in row(name, symbol) }
              }
            }
          }
        }.padding(.horizontal, 16).padding(.top, -2)
      }
      .toolbar(removing: .sidebarToggle)
      .onChange(of: selection) { search = "" }
      .sidebarPanel()
      .navigationSplitViewColumnWidth(232)
    } detail: {
      ScrollView {
        VStack(spacing: 8) { groups }
          .padding(.leading, destination == "reading" || closeToSidebar ? MailSpacing.m : 20)
          .padding(.trailing, 24).padding(.top, 12).padding(.bottom, 24)
      }
      .background(colors.content.ignoresSafeArea())
      .navigationTitle(title(destination))
      .toolbar {
        ToolbarItem(placement: .navigation) {
          Text(title(destination)).font(.title3.weight(.semibold))
            .padding(.leading, closeToSidebar ? 8 : 16).padding(.top, 12)
        }.sharedBackgroundVisibility(.hidden)
      }
    }
    .sheet(item: Bindable(signIn).repair) {
      MailboxPasswordSheet(repair: $0, host: host, catalog: catalog)
    }
    .windowButtons(at: CGPoint(x: 24, y: 22))
    .foregroundStyle(colors.primary)
  }
}

/// A row that acts when clicked. Its fill reaches the card's edges, past the rows' inset.
private struct SettingsRowStyle: ButtonStyle {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    let colors = MailColors(scheme: scheme)
    configuration.label.opacity(enabled ? 1 : 0.35)
      .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
      .background {
        if configuration.isPressed { colors.selection.padding(.horizontal, -12) }
      }
      .contentShape(Rectangle())
  }
}

/// A Profile's name, saved when editing ends.
private struct ProfileName: View {
  let title, name: String
  let contested: Bool
  let rename: (String) async -> Bool
  @State private var entry: String
  @State private var submitted: String?
  @FocusState private var focused: Bool

  init(
    title: String, name: String, contested: Bool, rename: @escaping (String) async -> Bool
  ) {
    self.title = title
    self.name = name
    self.contested = contested
    self.rename = rename
    _entry = State(initialValue: name)
  }

  var body: some View {
    TextField(title, text: $entry).labelsHidden().accessibilityLabel(title).textFieldStyle(.plain)
      .multilineTextAlignment(.trailing).autocorrectionDisabled()
      .focused($focused).disabled(submitted != nil)
      // Return on a name that another device also changed keeps the one shown.
      .onSubmit { submit(confirming: contested) }
      .onExitCommand {
        entry = name
        focused = false
      }
      .onChange(of: focused) { if !focused { submit() } }
      // Choosing another Profile does not take the focus first.
      .onDisappear { submit() }
  }

  private func submit(confirming: Bool = false) {
    let chosen = entry.trimmingCharacters(in: .whitespacesAndNewlines)
    guard submitted == nil else { return }
    guard !chosen.isEmpty, confirming || chosen != name else {
      entry = name
      return
    }
    submitted = chosen
    Task {
      if !(await rename(chosen)) { entry = name }
      submitted = nil
    }
  }
}
