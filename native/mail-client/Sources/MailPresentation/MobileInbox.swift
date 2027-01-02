import Foundation

// As in mail-core, each query word starts a title word or synonym and can skip later letters.
nonisolated func commandMatches(_ query: String, title: String, keywords: String = "") -> Bool {
  func words(_ text: String) -> [Substring] {
    text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
      .split { !$0.isLetter && !$0.isNumber }
  }
  let names = words(title + " " + keywords)
  return words(query).allSatisfy { part in
    names.contains { word in
      guard word.first == part.first else { return false }
      var rest = part
      for letter in word where rest.first == letter { rest.removeFirst() }
      return rest.isEmpty
    }
  }
}

#if os(iOS)
  import MailDomain
  import MailEngine
  import MessageEditor
  import SwiftUI

  // The segmented Picker ignores tint. Set its native appearance before the first window renders.
  @MainActor private let searchAppearance: Void = {
    let control = UISegmentedControl.appearance()
    control.selectedSegmentTintColor = UIColor { @Sendable traits in
      UIColor(MailColors(scheme: traits.userInterfaceStyle == .dark ? .dark : .light).accent)
    }
    // Like the system's own segment labels, these keep one size at every text size.
    let font = UIFont.systemFont(ofSize: 15)
    control.setTitleTextAttributes(
      [
        .foregroundColor: UIColor(MailColors(scheme: .light).accentOnFill),
        .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
      ],
      for: .selected)
    control.setTitleTextAttributes(
      [.foregroundColor: UIColor.label.withAlphaComponent(0.85), .font: font], for: .normal)
  }()

  /// A narrower window shows two columns: the list or Mailboxes, and the reader.
  let threeColumnWidth: CGFloat = 1100

  extension Animation {
    static func search(opening: Bool) -> Animation {
      .timingCurve(0.23, 1, 0.32, 1, duration: opening ? 0.2 : 0.15)
    }
  }

  extension MobileScene {
    enum Page { case list, reader, calendar, settings }

    /// The pages over Mailboxes in iPhone's one stack: the list and the reader or the calendar, or
    /// Settings over any of them.
    var pages: [Page] {
      get {
        var pages = [Page]()
        if showsCalendar {
          pages.append(.calendar)
        } else if !showsMailboxes {
          pages.append(.list)
          if inbox.selected != nil { pages.append(.reader) }
        }
        if account, UIDevice.current.userInterfaceIdiom == .phone { pages.append(.settings) }
        return pages
      }
      set {
        // Going back is all SwiftUI does here. A cover or a message out of sight stays.
        let left = Set(pages).subtracting(newValue)
        if left.contains(.settings) { account = false }
        if left.contains(.reader) { inbox.select(nil) }
        if left.contains(.list) { showsMailboxes = true }
        if left.contains(.calendar) {
          showsMailboxes = true
          showsCalendar = false
        }
      }
    }
  }

  private extension MobileScene {
    var presentsSettingsCover: Bool {
      account && (!compact || UIDevice.current.userInterfaceIdiom == .pad)
    }
  }

  public struct MobileInbox<Document: View, Account: View, Guard: View>: View {
    @Bindable var scene: MobileScene
    let render: (ReaderBody.Rich, Binding<Bool>) -> Document
    let account: () -> Account
    let focus: (DocumentEditor) -> Void
    let sheetGuard: (@escaping () -> Void) -> Guard
    @Environment(\.horizontalSizeClass) private var size
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SceneStorage("mailbox") private var mailbox: String?
    @SceneStorage("unifiedProfile") private var unifiedProfile: String?
    @SceneStorage("view") private var view: String?
    @SceneStorage("reader") private var reader: String?
    @SceneStorage("pages") private var pages = 0
    private struct Recovery: Identifiable {
      let id: Draft.ID
      let profile: String
    }
    @State private var recovery: Recovery?
    @State private var started = false
    /// Building the whole iPad window at once blocks the main thread for over 100 ms (#4817). The
    /// sidebar and search bar follow the list and reader in the next pass.
    @State private var built = false
    private var showsWholeWindow: Bool { built || size == .compact }
    @State private var bottomInset: CGFloat = 0
    @State private var windowWidth: CGFloat = 0
    @State private var filterWidth: CGFloat = 0
    private let fieldWidth: CGFloat = 460
    @FocusState private var focused: Bool
    @AppStorage("dev.unwired.preference.command-palette-hint") private var hint = ""

    public init(
      scene: MobileScene, @ViewBuilder account: @escaping () -> Account,
      render: @escaping (ReaderBody.Rich, Binding<Bool>) -> Document,
      focus: @escaping (DocumentEditor) -> Void,
      sheetGuard: @escaping (_ close: @escaping () -> Void) -> Guard
    ) {
      _ = searchAppearance
      self.scene = scene
      self.account = account
      self.render = render
      self.focus = focus
      self.sheetGuard = sheetGuard
    }

    private var searchBar: some View {
      let compact = size == .compact
      let phone = compact && UIDevice.current.userInterfaceIdiom == .phone
      let diameter: CGFloat = compact ? 48 : 46
      let colors = MailColors(scheme: scheme)
      // On iPhone, Gmail's pause takes Filter's place.
      let paused = scene.syncSummary.flatMap {
        compact && !type.isAccessibilitySize && $0.kind == .paused ? $0 : nil
      }
      // Filter leaves with the list that Mailboxes covers.
      let showsFilter = !scene.searching && !scene.showsMailboxes
      let filtered = (scene.filtering || paused != nil) && showsFilter
      let spacing: CGFloat = compact ? MailSpacing.m : MailSpacing.s
      // Center Search alone, or the summary and Search together when filtering.
      let beforeSearch = showsFilter ? filterWidth + spacing : 0
      let covered = scene.showsMailboxes ? scene.sidebarWidth : 0
      let centered = max(
        scene.sidebarWidth + MailSpacing.xl,
        (covered + windowWidth - fieldWidth) / 2 - (filtered ? beforeSearch / 2 : beforeSearch))
      let resting = restsAsIcon && !scene.searching
      // The regular-width field stays in place when a hardware keyboard types into it.
      let raised = focused && (compact || bottomInset > 100)
      return HStack(spacing: spacing) {
        if compact && scene.showsMailboxes {
          Spacer(minLength: 0)
          NewMessage(scene: scene, diameter: diameter)
        } else {
          searchControls(
            paused: paused, filtered: filtered, diameter: diameter,
            // The open field ends as far from the window's edge as it starts, clear of Close.
            fieldEnd: restsAsIcon && scene.searching
              ? max(0, windowWidth - centered - fieldWidth - spacing - diameter - MailSpacing.l) : 0
          )
        }
      }
      .buttonStyle(.plain).tint(colors.ink).foregroundStyle(colors.ink)
      .shadow(color: phone ? colors.smallGlassShadow : .clear, radius: 4, y: 2)
      .padding(.leading, compact ? 28 : resting ? MailSpacing.l : centered)
      .padding(.trailing, compact ? 28 : MailSpacing.l)
      .animation(compact ? nil : .search(opening: scene.searching), value: scene.searching)
      .padding(
        .bottom, raised ? MailSpacing.m : max(-6, (compact ? 28 : 18) - bottomInset)
      )
      .background {
        LinearGradient(
          colors: [.clear, colors.content.opacity(0.94), colors.content],
          startPoint: .top, endPoint: .bottom
        )
        .padding(.leading, compact ? 0 : scene.sidebarWidth)
        .padding(.top, !compact ? -16 : scene.showsMailboxes ? 4 : -60)
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
      }
    }

    /// In iPad portrait, Search rests as an icon beside New Message.
    private var restsAsIcon: Bool { padBar && windowWidth < threeColumnWidth }
    /// The regular-width bar on iPad. A large iPhone in landscape is regular width too.
    private var padBar: Bool {
      size != .compact && UIDevice.current.userInterfaceIdiom == .pad
    }

    @ViewBuilder private func searchControls(
      paused: SyncSummary?, filtered: Bool, diameter: CGFloat, fieldEnd: CGFloat
    ) -> some View {
      let compact = size == .compact
      let colors = MailColors(scheme: scheme)
      let resting = restsAsIcon && !scene.searching
      if !scene.searching, let paused {
        PausedCapsule(scene: scene, said: paused, compact: true)
      } else if !scene.searching && !scene.showsMailboxes {
        FilterControl(scene: scene, compact: compact, leads: restsAsIcon)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.width
          } action: {
            filterWidth = $0
          }
      }
      if compact && filtered {
        Spacer(minLength: 0)
        Button {
          scene.navigate(.search)
        } label: {
          Label(scene.catalog.text("search.title"), systemImage: "magnifyingglass")
            .labelStyle(.iconOnly)
            .foregroundStyle(colors.primary)
            .frame(width: diameter, height: diameter).glassEffect(
              .regular.tint(colors.glassTint), in: Circle()
            )
            .dynamicTypeSize(.large)
        }
      } else {
        HStack(spacing: MailSpacing.s) {
          // One view in both states, so the symbol moves with the field that grows around it.
          Image(systemName: "magnifyingglass")
            .font(resting ? .body : .subheadline)
            .foregroundStyle(resting ? colors.ink : colors.secondary)
            .frame(width: resting ? diameter : nil, height: resting ? diameter : nil)
            .accessibilityHidden(true)
          if !resting {
            TextField(
              scene.catalog.text("search.placeholder"), text: $scene.query,
              prompt: Text(scene.catalog.text("search.placeholder")).foregroundStyle(
                colors.secondary)
            )
            .font(compact ? .body : .subheadline)
            .foregroundStyle(colors.primary)
            .padding(.leading, compact && scene.searching ? 3 : 0)
            .focused($focused)
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .onSubmit { scene.keepSearch() }
            .commandHeader(scene)
          }
        }
        .padding(.horizontal, resting ? 0 : MailSpacing.l)
        .frame(
          maxWidth: compact ? .infinity : resting ? diameter : fieldWidth, minHeight: diameter
        )
        // The iPad field keeps its height, so its text and symbol keep their size.
        .dynamicTypeSize(...(padBar ? .large : .accessibility5))
        .glassEffect(.regular.tint(colors.glassTint).interactive(resting))
        .overlay {
          if resting {
            Button {
              scene.searching = true
            } label: {
              Color.clear.contentShape(Circle())
            }
            .accessibilityLabel(scene.catalog.text("search.title"))
          }
        }
        .padding(.trailing, fieldEnd)
        // With Reduce Motion the icon and the field cross-fade in place. An open field keeps its
        // identity, and so its focus, when the window turns.
        .id(reduceMotion && resting)
        .frame(maxWidth: .infinity, alignment: restsAsIcon ? .trailing : .leading)
      }
      // New Message turns into Close in one circle, which the keyboard raises.
      ZStack {
        if scene.searching {
          Button {
            focused = false
            scene.searching = false
          } label: {
            Image(systemName: "xmark")
              .font(compact ? .body : .title3)
              .foregroundStyle(compact ? colors.primary : colors.ink)
              .frame(width: diameter, height: diameter)
              .contentShape(Circle())
              .dynamicTypeSize(.large)
          }
          .accessibilityLabel(scene.catalog.text("search.close"))
        } else {
          NewMessage(scene: scene, diameter: diameter, glass: false)
            .foregroundStyle(compact && filtered ? colors.primary : colors.ink)
        }
      }
      .glassEffect(.regular.tint(colors.glassTint), in: Circle())
      .geometryGroup()
    }

    private var mailboxWindow: some View {
      MailWindow(
        model: scene.inbox, connections: scene.connections,
        connection: .constant(scene.selection), catalog: scene.catalog,
        render: render, settings: account
      )
      .environment(\.showsSidebar, showsWholeWindow)
      .allowsHitTesting(!scene.palette)
      .safeAreaInset(edge: .bottom) {
        if let entry = scene.undo {
          HStack {
            Text(scene.catalog.text("outbox.state.sending"))
            Button(scene.catalog.text("native.undo")) { scene.undoSend(entry) }.frame(minHeight: 44)
          }.padding(.horizontal, 18).glassEffect()
            .task(id: entry.id) {
              let remaining = entry.sendAt / 1000 - Date.now.timeIntervalSince1970
              do { try await Task.sleep(for: .seconds(max(0, remaining))) } catch { return }
              if entry == scene.undo { scene.undo = nil }
            }
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        if !scene.account, !scene.showsCalendar, showsWholeWindow,
          scene.composer?.placement(compact: scene.compact) == .card
            || (scene.composer == nil && (size != .compact || scene.inbox.selection == nil))
        {
          VStack(spacing: 0) {
            MobileSyncStatus(scene: scene, compact: size == .compact).zIndex(1)
            // Above the search bar's background fade, which reaches up behind it.
            ChangeToast(model: scene.inbox, catalog: scene.catalog, mobile: scene).zIndex(1)
            OutboxRefusal(model: scene.shownOutbox, compact: size == .compact).zIndex(1)
            searchBar
              .onGeometryChange(for: CGFloat.self) {
                $0.size.height
              } action: {
                scene.listEnd = size == .compact ? $0 + MailSpacing.xl : 0
              }
          }
          .allowsHitTesting(!scene.palette)
        }
      }
      .coordinateSpace(name: "mail-window")
      .onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: {
        windowWidth = $0
        // Once this pass is laid out. Flushing it instead makes iPadOS close the sidebar for good.
        if !built { Task { built = true } }
      }
      .onGeometryChange(for: CGFloat.self) {
        $0.safeAreaInsets.bottom
      } action: {
        bottomInset = $0
      }
      .onChange(of: focused) {
        scene.searchFocused = focused
        if focused { scene.searching = true }
      }
      .onChange(of: scene.searching) { focused = scene.searching }
      .onChange(of: size, initial: true) {
        if scene.compact != (size == .compact) { scene.editingFilters = false }
        scene.compact = size == .compact
      }
      .onAppear {
        guard !started else { return }
        started = true
        scene.restore(
          .init(
            mailbox: mailbox, unifiedProfile: unifiedProfile, view: view, reader: reader,
            pages: pages))
      }
      .onChange(of: scene.inbox.loadedQuery, initial: true) { scene.loaded() }
      .onChange(of: scene.inbox.snapshot?.coverage.map(\.scope)) {
        if scene.destination.scope == nil, let snapshot = scene.inbox.snapshot {
          scene.reconcileFilter(visible: snapshot.coverage.map(\.scope))
        }
      }
      .onChange(of: scene.place) {
        guard let place = scene.place else { return }
        (mailbox, unifiedProfile, view) = (place.mailbox, place.unifiedProfile, place.view)
        (reader, pages) = (place.reader, place.pages)
      }
      .onChange(of: scene.inbox.selection) {
        guard scene.inbox.selection != nil else { return }
        scene.keepSearch()
        if scene.compact { focused = false }
      }
    }

    public var body: some View {
      mailboxWindow
        .environment(\.invitationCalendar, scene.calendars?.invitations)
        .fullScreenCover(
          isPresented: Binding(
            get: { scene.presentsSettingsCover },
            set: { scene.account = $0 }
          )
        ) {
          account().writingFailure(scene, cover: true).commandsOverlay(scene, sheet: true)
        }
        .sheet(
          item: Binding(
            get: { scene.snoozesInReader ? nil : scene.snoozing },
            set: { scene.snoozing = $0 })
        ) { SnoozeSheet(scene: scene, request: $0) }
        .sheet(isPresented: $scene.draftList) { DraftList(scene: scene) }
        .task(id: phase == .active && !scene.account ? scene.connection.profileBookmark : nil) {
          if phase == .active && !scene.account { await scene.refreshSenders() }
        }
        .task(id: phase == .active) {
          if phase == .active { await scene.outgoing?.reload() }
        }
        .task(id: phase == .active ? scene.connection.profileBookmark : nil) {
          if phase == .active { await scene.pins.reconnect() }
        }
        .alert(
          scene.pinError ?? "",
          isPresented: Binding(
            get: { scene.pinError != nil }, set: { if !$0 { scene.pinError = nil } })
        ) {
          Button(scene.catalog.text("common.ok")) {}
        }
        // The card's keyboard must not move the window behind it, but Search rises above its own.
        .ignoresSafeArea(
          .keyboard,
          edges: scene.composer?.placement(compact: scene.compact) == .card && !scene.searchFocused
            ? .bottom : []
        )
        .composer(
          $scene.composer, readerWidth: scene.readerWidth, catalog: scene.catalog, focus: focus,
          sheetGuard: sheetGuard
        )
        .onChange(of: scene.composer == nil) {
          if scene.composer == nil { scene.finishNavigation() }
        }
        .onChange(of: scene.palette) { if scene.palette { hint = "seen" } }
        .onChange(of: scene.composer?.question) {
          if scene.composer?.question == true { scene.palette = false }
        }
        .task(id: scene.recoveryProfile) {
          recovery = nil
          if let profile = scene.recoveryProfile, let draft = await scene.recovery(in: profile) {
            recovery = Recovery(id: draft.id, profile: profile)
          }
        }
        .alert(item: $recovery) { offer in
          Alert(
            title: Text(scene.catalog.text("drafts.recover.title")),
            message: Text(scene.catalog.text("drafts.recover.detail")),
            primaryButton: .default(Text(scene.catalog.text("drafts.recover.restore"))) {
              scene.answerRecovery(id: offer.id, profile: offer.profile, restore: true)
            },
            secondaryButton: .destructive(Text(scene.catalog.text("drafts.recover.discard"))) {
              scene.answerRecovery(id: offer.id, profile: offer.profile, restore: false)
            })
        }
        .alert(
          scene.question?.title ?? "",
          // Only its buttons close it, so each answer arrives once.
          isPresented: Binding(get: { scene.question != nil }, set: { _ in }),
          presenting: scene.question
        ) { question in
          Button(question.action, role: question.destructive ? .destructive : nil) {
            scene.answerQuestion(true)
          }
          Button(scene.catalog.text("common.cancel"), role: .cancel) {
            scene.answerQuestion(false)
          }
        } message: {
          Text($0.detail)
        }
        .alert(scene.catalog.text("message.openFailed"), isPresented: $scene.failure) {
          Button(scene.catalog.text("common.ok")) {}
        }
        .alert(scene.catalog.text("message.forwardFailed"), isPresented: $scene.forwardRefused) {
          Button(scene.catalog.text("common.ok")) {}
        } message: {
          Text(scene.catalog.text("message.forwardFailedDetail"))
        }
        .writingFailure(scene, cover: false)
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
            Button(
              draft.subject.isEmpty ? scene.catalog.text("drafts.newMessage") : draft.subject
            ) {
              dismiss()
              scene.open(id: draft.id)
            }
          }
          if failed { Text(scene.catalog.text("drafts.loadFailed")) }
        }
        .navigationTitle(scene.catalog.text("drafts.heading"))
        .toolbar { Button(scene.catalog.text("common.done")) { dismiss() }.topBarGlass() }
        // Drafts from other devices can arrive while the list is open.
        .task(id: scene.outgoing?.drafts) {
          let profile = scene.connection.profile
          do {
            saved = try await scene.drafts.list(profile: profile).map(\.draft)
            failed = false
          } catch { failed = true }
        }
      }
    }

  }

  struct NewMessage: View {
    let scene: MobileScene

    var diameter: CGFloat?
    /// False where the bar draws the circle.
    var glass = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      Button {
        scene.open()
      } label: {
        let label = Label(
          scene.catalog.text("drafts.newMessage"), systemImage: "square.and.pencil"
        ).labelStyle(.iconOnly)
        if let diameter {
          label.frame(width: diameter, height: diameter).contentShape(Circle())
            .glassEffect(
              glass ? .regular.tint(MailColors(scheme: scheme).glassTint) : .identity, in: Circle()
            )
            .dynamicTypeSize(.large)
        } else {
          label
        }
      }
      .keyboardShortcut("n")
      .disabled(
        scene.opening || scene.composer != nil || scene.palette || scene.newMessageSender == nil)
    }
  }

  /// Titles Account, which lives in the application target and presents over the same window's
  /// Inbox, and Calendar. It opens the command palette.
  public struct MobileAccountTitle: View {
    @Environment(MobileScene.self) private var scene: MobileScene?
    @Environment(\.colorScheme) private var scheme
    let title: String

    public init(_ title: String) { self.title = title }

    public var body: some View {
      if let scene, UIDevice.current.userInterfaceIdiom == .pad {
        CommandInput(scene: scene)
      } else {
        Text(title).font(.headline).foregroundStyle(MailColors(scheme: scheme).primary)
          .accessibilityAddTraits(.isHeader).commandHeader(scene)
      }
    }
  }

  private struct CommandAnchor: PreferenceKey {
    struct Source {
      let id: UUID
      let bounds: Anchor<CGRect>
      let composer: Bool
    }
    static var defaultValue: [Source] { [] }
    static func reduce(value: inout [Source], nextValue: () -> [Source]) {
      value += nextValue()
    }
  }

  struct KeyCap: View {
    let title: String
    @Environment(\.colorScheme) private var scheme

    init(_ title: String) { self.title = title }

    var body: some View {
      Text(title).font(.caption.weight(.medium)).lineLimit(1).fixedSize()
        .padding(.horizontal, 7).frame(minWidth: 31, minHeight: 19)
        .background(MailColors(scheme: scheme).primary.opacity(0.07), in: .rect(cornerRadius: 5))
    }
  }

  /// What the Command Input draws. As in the frames of the largest text size, only the title grows,
  /// and it shrinks to fit rather than shortening to "…".
  struct CommandLabel: View {
    let catalog: InterfaceCatalog
    var title = true
    var composer = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
      HStack(spacing: 10) {
        Image(systemName: "command").accessibilityHidden(true).font(.footnote)
          .dynamicTypeSize(.large)
        if title {
          Text(catalog.text("commands.open")).lineLimit(1).minimumScaleFactor(0.5)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
          Spacer(minLength: 0)
        }
        if !composer { KeyCap(catalog.text("commands.shortcut")).dynamicTypeSize(.large) }
      }
      .font(.subheadline).foregroundStyle(MailColors(scheme: scheme).secondary)
      .padding(.leading, composer ? 13 : 14).padding(.trailing, MailSpacing.s)
      .frame(minHeight: type.isAccessibilitySize ? 44 : composer ? 32.2 : 36)
    }
  }

  struct CommandInput: View {
    let scene: MobileScene
    var composer = false
    var compactReader = false
    @State private var id = UUID()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      Button {
        scene.commandSource = id
        scene.palette = true
      } label: {
        CommandLabel(
          catalog: scene.catalog, title: compactReader || !scene.compact, composer: composer
        )
        .frame(width: compactReader ? 200 : nil)
        .frame(maxWidth: scene.compact ? nil : (scene.account ? 300 : 278))
        .glassEffect(.regular.tint(MailColors(scheme: scheme).glassTint))
        .opacity(scene.palette && scene.commandSource == id ? 0 : 1)
        .anchorPreference(key: CommandAnchor.self, value: .bounds) {
          [.init(id: id, bounds: $0, composer: composer)]
        }
        .frame(minHeight: 44).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(scene.catalog.text("commands.openPalette"))
    }
  }

  extension View {
    func commandHeader(_ scene: MobileScene?, inset: CGFloat = 0) -> some View {
      padding(.vertical, inset).frame(minHeight: 44)
        .contentShape(Rectangle())
        .simultaneousGesture(
          DragGesture(minimumDistance: 16, coordinateSpace: .global).onChanged { value in
            if value.translation.height >= 24,
              value.translation.height > abs(value.translation.width)
            {
              scene?.palette = true
            }
          }
        )
        .accessibilityActions {
          if let scene {
            Button(scene.catalog.text("commands.openPalette")) { scene.palette = true }
          }
        }
        .padding(.vertical, -inset)
    }

    fileprivate func writingFailure(_ scene: MobileScene, cover: Bool) -> some View {
      alert(
        scene.writing?.exitFailure.map { scene.catalog.text($0) } ?? "",
        isPresented: Binding(
          get: { scene.presentsSettingsCover == cover && scene.writing?.exitFailure != nil },
          set: {
            if !$0 && scene.presentsSettingsCover == cover { scene.writing?.exitFailure = nil }
          })
      ) {
        Button(scene.catalog.text("common.ok")) {}
      }
      .modifier(
        StarRefusal(
          notices: scene.inbox.notices, connections: scene.connections, catalog: scene.catalog,
          active: scene.presentsSettingsCover == cover))
    }

    func commandsOverlay(_ scene: MobileScene, sheet: Bool) -> some View {
      let active = (scene.composer?.sheet == true || scene.presentsSettingsCover) == sheet
      return
        self
        .accessibilityHidden(scene.palette && active)
        .background {
          if active && !scene.palette && !scene.editingFilters {
            Button(scene.catalog.text("commands.open")) { scene.palette = true }
              .keyboardShortcut("k").hiddenShortcut()
            Button(scene.catalog.text("commands.search")) { scene.navigate(.search) }
              .keyboardShortcut("f").hiddenShortcut()
            // Mail's bar, which holds New Message, is not on the Calendar page.
            if scene.showsCalendar && !scene.account { NewMessage(scene: scene).hiddenShortcut() }
            if UIDevice.current.userInterfaceIdiom == .pad, let target = scene.moveShortcutTarget {
              Button(scene.catalog.text("commands.move")) {
                Task { await scene.openMovePicker(for: target) }
              }
              .keyboardShortcut("v", modifiers: []).hiddenShortcut()
            }
          }
        }
        .overlayPreferenceValue(CommandAnchor.self) { sources in
          if scene.palette && active {
            GeometryReader { proxy in
              let viewport = CGRect(origin: .zero, size: proxy.size)
              let visible = sources.filter {
                let frame = proxy[$0.bounds]
                return !frame.isEmpty && viewport.intersects(frame)
              }
              let source = visible.first { $0.id == scene.commandSource } ?? visible.last
              CommandPalette(
                scene: scene, anchor: source.map { proxy[$0.bounds] }, size: proxy.size,
                composer: source?.composer == true
              )
              .onAppear { if scene.commandSource == nil { scene.commandSource = source?.id } }
            }
          }
        }
    }

    func hiddenShortcut() -> some View {
      frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
    }
  }

  private struct CommandPalette: View {
    let scene: MobileScene
    let anchor: CGRect?
    let size: CGSize
    let composer: Bool
    @State private var contentHeight: CGFloat = 0
    @Environment(\.colorScheme) private var scheme
    private var colors: MailColors { MailColors(scheme: scheme) }
    @State private var query = ""
    @State private var navigating = false
    @State private var highlight = 0
    @FocusState private var focused: Bool
    @State private var target: MailboxProjection.ID?
    @State private var removed: MailboxSelection.Role?
    /// The Move picker is open; the scene keeps it so the command input can make room.
    private var moving: Bool {
      get { scene.movePicker }
      nonmutating set { scene.movePicker = newValue }
    }
    /// The iPad draws the Move picker as the Mac's (owner decision on #4391), with 44pt rows.
    private var macPicker: Bool { moving && !scene.compact }
    /// The picker row chosen with the arrow keys.
    @State private var chosen: String?
    @State private var targets = [SearchCoordinator.MoveTarget]()
    private var inbox: InboxModel { scene.inbox }

    private struct Command {
      let group, title, symbol: String
      let shortcut: String?
      let action: (() -> Void)?
      var keywords = ""
      var hint: String?
      var opensPicker = false
      /// Tells apart picker rows that share a title, such as a label named Archive.
      var id = ""
      /// The row's identity in the list: its id, or its group and title in the command list.
      var key: String { id.isEmpty ? group + "\u{1F}" + title : id }
    }

    /// The model and message the picker's other folders were loaded for, once nothing is saving.
    private struct TargetLoad: Hashable {
      let model: ObjectIdentifier
      let target: MailboxProjection.ID?
      let ready: Bool
    }

    /// The message's own folders, then each other connection of the Profile that takes a copy.
    private var destinations: [Command] {
      guard let target, inbox.selection == target, let mailbox = scene.readerMailbox,
        let own = mailbox.title(scene.catalog)
      else { return [] }
      var rows = [Command]()
      let inboxTitle = scene.catalog.text("commands.inbox")
      if mailbox.worker.provider == "gmail",
        inbox.selected?.message.labels.contains("INBOX") == true
      {
        rows.append(
          Command(
            group: own, title: inboxTitle, symbol: "tray", shortcut: nil, action: nil,
            hint: scene.catalog.text(
              scene.compact ? "commands.currentMailbox" : "commands.currentFolder")))
      }
      for label in inbox.destinations {
        let isInbox = label.id == "INBOX"
        rows.append(
          Command(
            group: own, title: isInbox ? inboxTitle : label.name,
            symbol: isInbox ? "tray" : "folder", shortcut: nil,
            action: {
              inbox.change(.move(label.id), target) { [catalog = scene.catalog] in
                announceChange("move", catalog)
              }
            }, id: "folder:" + label.id))
      }
      if inbox.canArchive {
        rows.append(
          Command(
            group: own, title: scene.catalog.text("native.archive"), symbol: "archivebox",
            shortcut: nil, action: { if inbox.selection == target { inbox.archive() } },
            id: "archive"))
      }
      // Like the message's own folders, other connections' folders need an Inbox that can change.
      for destination in targets
      where !inbox.readOnly && !inbox.saving
        && inbox.selected.map({ inbox.snapshot?.canTransfer($0) == true }) == true
      {
        guard
          let heading = scene.profileMailboxes.first(where: {
            $0.worker.scope == destination.scope
          })?.title(scene.catalog)
        else { continue }
        let isInbox = destination.folder.uppercased() == "INBOX"
        rows.append(
          Command(
            group: heading, title: isInbox ? inboxTitle : destination.name,
            symbol: isInbox ? "tray" : "folder", shortcut: nil,
            action: { inbox.move(target, to: destination) },
            id: "copy:" + destination.scope.connection.id.rawValue + "/" + destination.folder))
      }
      return rows
    }

    private var commands: [Command] {
      if moving {
        return destinations.filter { commandMatches(query, title: $0.title, keywords: "") }
      }
      var rows = [Command]()
      func text(_ key: String) -> String { scene.catalog.text(key) }
      let app = text("commands.app")
      let go = text("commands.navigation")
      func add(
        _ group: String, _ title: String, _ symbol: String, _ shortcut: String? = nil,
        enabled: Bool = true, run: @escaping () -> Void
      ) {
        rows.append(
          Command(
            group: group, title: title, symbol: symbol, shortcut: shortcut,
            action: enabled ? run : nil))
      }
      if scene.composer == nil && !scene.account {
        let current = target != nil && inbox.selection == target && inbox.removed == removed
        let group =
          current
          ? scene.catalog.text(
            "commands.selectionWith", values: ["subject": inbox.selected?.message.subject ?? ""])
          : scene.catalog.text("commands.selection")
        let ready = current && scene.canRespond
        add(group, text("message.reply"), "arrowshape.turn.up.left", "R", enabled: ready) {
          scene.respond(.reply)
        }
        if ready {
          add(group, text("message.replyAll"), "arrowshape.turn.up.left.2", "⇧R") {
            scene.respond(.replyAll)
          }
        }
        add(group, text("message.forward"), "arrowshape.turn.up.right", "F", enabled: ready) {
          scene.respond(.forward)
        }
        if current, let target, let row = inbox.selected, let removed {
          rows.append(
            Command(
              group: group, title: text("contextMenu.restore"), symbol: "tray.and.arrow.down",
              shortcut: nil,
              action: inbox.canRestore(row) ? { scene.moveToInbox(target, from: removed) } : nil,
              keywords: text("commands.keywords.restore")))
        } else {
          add(
            group, text("native.archive"), "archivebox", "E", enabled: current && inbox.canArchive
          ) {
            inbox.archive()
          }
        }
        if current, let target, !inbox.readOnly, let row = inbox.selected,
          inbox.snapshot?.canTrash(row) == true
        {
          add(group, text("native.delete"), "trash", "⌫", enabled: !inbox.saving) {
            inbox.change(.trash, target)
          }
        }
        let movable = destinations.contains { $0.action != nil }
        rows.append(
          Command(
            group: group, title: scene.catalog.text("commands.move"), symbol: "folder",
            shortcut: UIDevice.current.userInterfaceIdiom == .pad ? "V" : nil,
            action: movable
              ? {
                moving = true; query = ""; navigating = false; chosen = nil
              } : nil,
            keywords: scene.catalog.text("commands.keywords.move"), opensPicker: true))
        if current, let row = inbox.selected, let pinned = scene.pins.state(row) {
          let action = pinned ? "unpin" : "pin"
          rows.append(
            Command(
              group: group, title: scene.catalog.text("contextMenu." + action),
              symbol: pinned ? "pin.slash" : "pin", shortcut: "⇧L",
              action: { scene.setPin(row, pinned: !pinned) },
              keywords: scene.catalog.text("commands.keywords." + action)))
        }
        if current, let row = inbox.selected, scene.canSnooze(row) {
          rows.append(
            Command(
              group: group, title: text("snooze.action"), symbol: "clock", shortcut: nil,
              action: { scene.snoozing = SnoozeRequest(row: row) },
              keywords: text("commands.keywords.snooze")))
          if row.snooze != nil {
            rows.append(
              Command(
                group: group, title: text("snooze.end"), symbol: "tray.and.arrow.down",
                shortcut: nil, action: { scene.snooze(row, nil) },
                keywords: text("commands.keywords.unsnooze")))
          }
        }
        if current, let target, let row = inbox.selected, inbox.canStar(row) {
          let starred = row.message.starred
          let action = starred ? "unstar" : "star"
          rows.append(
            Command(
              group: group, title: text("gmailActions.label." + action),
              symbol: starred ? "star.slash" : "star", shortcut: nil,
              action: {
                inbox.change(.star(!starred), target) { [catalog = scene.catalog] in
                  announceChange(action, catalog)
                }
              },
              keywords: text("commands.keywords." + action)))
        }
        if current, let target, !inbox.readOnly, let row = inbox.selected, inbox.canMarkRead(row) {
          let unread = row.message.unread
          add(
            group, text(unread ? "message.markRead" : "message.markUnread"),
            unread ? "envelope" : "envelope.badge", "⇧⌘U"
          ) {
            inbox.change(.toggleRead, target, unread: unread)
          }
        }
        let coveringReader =
          current && scene.compact && UIDevice.current.userInterfaceIdiom == .phone
        add(
          app, text("native.newMessage"), "square.and.pencil", "⌘N",
          enabled: scene.newMessageSender != nil && !scene.opening
            && (!scene.searching || coveringReader)
        ) { scene.open() }
      }
      add(app, text("commands.search"), "magnifyingglass", "⌘F") {
        scene.navigate(.search)
      }
      add(go, text("commands.inbox"), "tray") { scene.navigate(.inbox) }
      add(go, text("inbox.allInboxes"), "tray.2") { scene.navigate(.allInboxes) }
      if scene.calendar != nil {
        add(go, text("calendar.title"), "calendar") { scene.navigate(.calendar) }
      }
      add(go, text("drafts.heading"), "doc") { scene.navigate(.drafts) }
      if scene.hasSettings && !scene.account {
        add(go, text("settings.title"), "gearshape") { scene.navigate(.account) }
      }
      return rows.filter { commandMatches(query, title: $0.title, keywords: $0.keywords) }
    }

    private func run(_ row: Command) {
      guard
        let current = commands.first(where: {
          $0.id == row.id && $0.title == row.title && $0.group == row.group
        }),
        let action = current.action
      else { return }
      if !current.opensPicker { scene.palette = false }
      action()
    }

    /// Escape and Back leave the picker for the command list; otherwise Escape closes.
    private func escape() {
      if moving {
        moving = false
        query = ""
        navigating = false; chosen = nil
      } else {
        scene.palette = false
      }
    }

    @ViewBuilder private func field(_ rows: [Command]) -> some View {
      if macPicker { macField(rows) } else { commandField(rows) }
    }

    private func commandField(_ rows: [Command]) -> some View {
      // The iPhone picker's field centres ⌘ in a 26pt box 12pt in, with the chip 8pt after it.
      HStack(spacing: moving ? MailSpacing.s : MailSpacing.m) {
        Image(systemName: "command").font(.footnote).foregroundStyle(
          scene.compact ? colors.secondary : colors.primary
        )
        .frame(width: moving ? 26 : nil)
        .padding(.trailing, scene.compact || composer ? 0 : 10)
        let placeholder = scene.catalog.text(
          moving ? "commands.chooseMailbox" : "commands.placeholder")
        HStack(spacing: MailSpacing.s) {
          if moving {
            Text(scene.catalog.text("commands.moveChip")).font(.subheadline.weight(.semibold))
              .foregroundStyle(colors.accentOnFill).lineLimit(1).fixedSize()
              .padding(.horizontal, 10).frame(minHeight: 26)
              .background(colors.accent, in: Capsule())
          }
          TextField(
            placeholder, text: $query,
            prompt: Text(placeholder).foregroundStyle(colors.secondary)
          )
          .focused($focused)
          .autocorrectionDisabled().textInputAutocapitalization(.never)
          .onSubmit {
            if showsSelection && rows.indices.contains(highlight) { run(rows[highlight]) }
          }
        }
        if !scene.compact {
          Button {
            escape()
          } label: {
            KeyCap(scene.catalog.text("commands.keys.escape")).foregroundStyle(colors.secondary)
              .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityLabel(scene.catalog.text("commands.keys.close"))
            .keyboardShortcut(.cancelAction)
        }
      }
      .font(scene.compact ? .body : .subheadline)
      .padding(.leading, moving ? MailSpacing.m : MailSpacing.l)
      .padding(.trailing, scene.compact ? MailSpacing.l : MailSpacing.xs)
      .frame(minHeight: 44)
      .foregroundStyle(colors.primary)
    }

    /// The Mac Move picker's field: a "Move to" chip, "Choose a folder" and its esc key cap.
    private func macField(_ rows: [Command]) -> some View {
      let placeholder = scene.catalog.text("commands.chooseFolder")
      return HStack(spacing: 10) {
        Image(systemName: "command").font(.system(size: 11)).frame(width: 14)
          .accessibilityHidden(true)
        Text(scene.catalog.text("commands.moveChip")).font(.system(size: 13, weight: .semibold))
          .foregroundStyle(colors.accentOnFill).lineLimit(1).fixedSize()
          .padding(.horizontal, MailSpacing.s).frame(minHeight: 20)
          .background(colors.accent, in: .rect(cornerRadius: MailRadius.control))
        TextField(
          placeholder, text: $query, prompt: Text(placeholder).foregroundStyle(colors.secondary)
        )
        .focused($focused)
        .autocorrectionDisabled().textInputAutocapitalization(.never)
        .onSubmit { if rows.indices.contains(highlight) { run(rows[highlight]) } }
        // The Mac draws the caret in the primary text colour.
        .tint(colors.primary)
        .padding(.leading, MailSpacing.s)
        // The key cap is drawn at the Mac's size inside a 44pt touch area.
        Button(action: escape) {
          Text(scene.catalog.text("commands.keys.escape")).font(.system(size: 10, weight: .medium))
            .foregroundStyle(colors.secondary).frame(minWidth: 29, minHeight: 17)
            .background(colors.quiet, in: .rect(cornerRadius: 5))
            .padding(.horizontal, MailSpacing.s).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, -MailSpacing.s)
        .accessibilityLabel(scene.catalog.text("commands.backLabel"))
        .keyboardShortcut(.cancelAction)
      }
      .font(.system(size: 13)).padding(.leading, 14).padding(.trailing, MailSpacing.s)
      .frame(minHeight: 44)
      .foregroundStyle(colors.primary)
    }

    /// The picker list's height, as the Mac computes it: rows of 44pt and headings of 26pt.
    private func macListHeight(_ rows: [Command]) -> CGFloat {
      let headings = rows.indices.filter { $0 == 0 || rows[$0].group != rows[$0 - 1].group }.count
      return CGFloat(max(rows.count, 1) * 44 + headings * 26)
    }

    private var macSeparator: some View {
      colors.separator.frame(height: 1).padding(.horizontal, MailSpacing.s).frame(height: 9)
    }

    private func macHint(_ key: String, _ action: String, width: CGFloat) -> some View {
      HStack(spacing: 5) {
        Text(scene.catalog.text("commands.keys." + key)).fontWeight(.medium)
          .frame(minWidth: width, minHeight: 17).background(
            colors.quiet, in: .rect(cornerRadius: 5))
        Text(scene.catalog.text("commands.keys." + action))
      }
    }

    /// The Mac Move picker's panel, with rows tall enough to touch.
    private func macPanel(_ rows: [Command]) -> some View {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: MailSpacing.s) {
          Button(action: escape) {
            HStack(spacing: MailSpacing.xs) {
              Image(systemName: "chevron.left").font(.system(size: 10)).frame(width: 14)
                .accessibilityHidden(true)
              Text(scene.catalog.text("commands.back"))
            }
            .padding(.horizontal, MailSpacing.s).frame(height: 24)
            .background(colors.quiet, in: .rect(cornerRadius: MailRadius.control))
            .frame(minHeight: 44).contentShape(Rectangle())
          }
          .buttonStyle(.plain).padding(.vertical, -MailSpacing.s)
          .accessibilityLabel(scene.catalog.text("commands.backLabel"))
          Text(scene.catalog.text("commands.moveOne")).fontWeight(.semibold)
          Spacer(minLength: 0)
          Text(inbox.selected?.message.subject ?? "").font(.system(size: 11))
            .foregroundStyle(colors.secondary).padding(.trailing, 6)
        }
        .lineLimit(1).padding(.horizontal, MailSpacing.xs).frame(height: 28)
        macSeparator
        ScrollViewReader { reader in
          ScrollView {
            VStack(alignment: .leading, spacing: 0) {
              if rows.isEmpty {
                Text(scene.catalog.text("commands.noneFound")).foregroundStyle(colors.secondary)
                  .frame(height: 44).padding(.horizontal, MailSpacing.s)
              }
              ForEach(rows.enumerated(), id: \.element.key) { i, row in
                if i == 0 || rows[i - 1].group != row.group {
                  Text(row.group).lineLimit(1).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(colors.secondary).padding(.horizontal, 10)
                    .padding(.top, MailSpacing.xs)
                    .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                }
                let selected = i == highlight
                Button {
                  run(row)
                } label: {
                  HStack(spacing: 10) {
                    Image(systemName: row.symbol).resizable().scaledToFit()
                      .frame(width: 12, height: 12).frame(width: 14).accessibilityHidden(true)
                    // As on the Mac, only the current folder's name dims.
                    Text(row.title).lineLimit(1).opacity(row.hint == nil ? 1 : 0.35)
                    Spacer()
                    if let hint = row.hint {
                      Text(hint).font(.system(size: 11)).foregroundStyle(colors.secondary)
                    }
                  }
                  .padding(.horizontal, 10).frame(height: 44).contentShape(Rectangle())
                }
                // The current folder is not a control; it is dimmed above instead of disabled.
                .buttonStyle(.plain)
                .accessibilityRemoveTraits(row.hint == nil ? [] : .isButton)
                .allowsHitTesting(row.hint == nil).hoverEffectDisabled(row.hint != nil)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .foregroundStyle(selected ? colors.accentOnFill : colors.primary)
                .background(
                  selected ? colors.accent : .clear, in: .rect(cornerRadius: MailRadius.control)
                )
                .id(row.key)
              }
            }
          }
          .frame(maxHeight: min(macListHeight(rows), 536))
          .onChange(of: highlight) {
            if rows.indices.contains(highlight) { reader.scrollTo(rows[highlight].key) }
          }
        }
        macSeparator
        HStack(spacing: MailSpacing.l) {
          macHint("arrows", "select", width: 28)
          macHint("return", "move", width: 42)
          macHint("escape", "back", width: 29)
        }
        .font(.system(size: 10)).foregroundStyle(colors.secondary).padding(.horizontal, 10)
        .frame(height: 23)
      }
      .font(.system(size: 13)).foregroundStyle(colors.primary).padding(6)
    }

    private var showsSelection: Bool { !scene.compact || navigating || !query.isEmpty }

    private func results(_ rows: [Command]) -> some View {
      let compact = scene.compact
      return ScrollViewReader { reader in
        ScrollView {
          VStack(spacing: 0) {
            if rows.isEmpty { Text(scene.catalog.text("commands.noneFound")).padding() }
            ForEach(rows.enumerated(), id: \.element.key) { i, row in
              if i == 0 || rows[i - 1].group != row.group {
                if i > 0 && !moving {
                  colors.rule.frame(height: 1).padding(.horizontal, compact ? 14 : 10).padding(
                    .vertical, compact ? 6 : 5)
                }
                Text(row.group).font(.footnote.weight(.semibold)).foregroundStyle(colors.secondary)
                  .lineLimit(1).frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                  .padding(.horizontal, compact ? 14 : MailSpacing.m).padding(.top, 10).padding(
                    .bottom, compact ? 2 : MailSpacing.xs)
              }
              let selected = showsSelection && i == highlight
              Button {
                run(row)
              } label: {
                HStack(spacing: compact ? MailSpacing.m : 10) {
                  // The picker's folder symbols are a step smaller than the commands', as drawn.
                  // On iPad the frames draw the star smaller than the other commands too.
                  let star = row.symbol.hasPrefix("star")
                  let symbolFont: Font =
                    moving ? .subheadline : (compact ? .body : star ? .footnote : .subheadline)
                  Group {
                    Image(systemName: row.symbol).font(symbolFont)
                      .imageScale(
                        row.symbol == "arrowshape.turn.up.left.2" || row.symbol == "tray.2"
                          ? .small : .medium
                      )
                      .frame(width: compact ? 26 : 22, height: compact ? 24 : 20)
                      .accessibilityHidden(true)
                    Text(row.title)
                  }
                  // The current mailbox dims as drawn, while its label keeps full contrast.
                  .opacity(row.hint == nil ? 1 : 0.35)
                  Spacer()
                  if let hint = row.hint {
                    Text(hint).font(.footnote).foregroundStyle(colors.secondary)
                      .padding(.trailing, 5)
                  } else if row.action == nil {
                    Text(
                      scene.catalog.text(
                        row.group == scene.catalog.text("commands.app")
                          ? "commands.notAvailable"
                          : target == nil ? "commands.selectConversation" : "commands.unavailable")
                    )
                    .font(.caption)
                  } else if !compact, let shortcut = row.shortcut {
                    Text(shortcut).foregroundStyle(
                      selected ? colors.accentOnFill : colors.secondary
                    ).padding(
                      .trailing, row.opensPicker ? 0 : MailSpacing.xs)
                  }
                  if row.opensPicker, row.action != nil {
                    Image(systemName: "chevron.forward").font(compact ? .caption : .footnote)
                      .foregroundStyle(selected ? colors.accentOnFill : colors.secondary)
                      .frame(width: compact ? 26 : 22).padding(.trailing, MailSpacing.xs)
                      .accessibilityHidden(true)
                  }
                }
                .font(compact ? .body : .subheadline)
                .padding(.horizontal, compact ? MailSpacing.m : 10).frame(minHeight: 44)
                .contentShape(
                  Rectangle())
              }
              // A row with a hint is not a control; it is dimmed above instead of disabled.
              .disabled(row.action == nil && row.hint == nil).buttonStyle(.plain)
              .accessibilityRemoveTraits(row.hint == nil ? [] : .isButton)
              .allowsHitTesting(row.hint == nil).hoverEffectDisabled(row.hint != nil)
              .accessibilityAddTraits(selected ? .isSelected : [])
              .foregroundStyle(selected ? colors.accentOnFill : colors.primary)
              .background(selected ? colors.accent : .clear, in: .rect(cornerRadius: 10))
              .id(row.key)
            }
          }.padding(.horizontal, MailSpacing.s).padding(
            .top, moving ? 0 : compact ? 2 : MailSpacing.s
          )
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            contentHeight = $0
          }
        }
        // The picker hugs its rows, as its frames show, within the 678pt panel less its 142pt of
        // field, header and grabber.
        .frame(maxHeight: moving && contentHeight > 0 ? min(contentHeight, 536) : nil)
        .onChange(of: highlight) {
          if rows.indices.contains(highlight) { reader.scrollTo(rows[highlight].key) }
        }
      }
    }

    /// The iPhone picker's way back to the command list, and what it moves.
    private var pickerHeader: some View {
      VStack(spacing: 0) {
        HStack(spacing: 10) {
          Button(action: escape) {
            HStack(spacing: 2) {
              Image(systemName: "chevron.left").frame(width: 26, height: 24)
                .accessibilityHidden(true)
              Text(scene.catalog.text("commands.back")).lineLimit(1)
            }
            .padding(.leading, MailSpacing.s).padding(.trailing, MailSpacing.m).frame(minHeight: 44)
            .background(colors.quiet, in: Capsule()).contentShape(Rectangle())
          }
          .buttonStyle(.plain).accessibilityLabel(scene.catalog.text("commands.backLabel"))
          .keyboardShortcut(.cancelAction)
          Text(scene.catalog.text("commands.moveOne")).fontWeight(.semibold).lineLimit(1)
          Spacer(minLength: 0)
        }
        .font(.subheadline).foregroundStyle(colors.primary)
        .padding(.horizontal, MailSpacing.m).padding(.top, 6).padding(.bottom, MailSpacing.xs)
        colors.rule.frame(height: 1).padding(.horizontal, 22).padding(.vertical, 6)
      }
    }

    private func panel(_ rows: [Command]) -> some View {
      VStack(spacing: 0) {
        if scene.compact {
          HStack(spacing: MailSpacing.m) {
            field(rows).background(colors.commandField, in: Capsule())
            Button(scene.catalog.text("common.cancel")) { scene.palette = false }.keyboardShortcut(
              moving ? nil : .cancelAction
            )
            .foregroundStyle(colors.ink).frame(minHeight: 44)
          }.padding(.leading, MailSpacing.l).padding(.trailing, MailSpacing.m).padding(
            .vertical, MailSpacing.xs)
        }
        if moving { pickerHeader }
        results(rows)
        if scene.compact {
          Capsule().fill(colors.secondary.opacity(0.35)).frame(width: 36, height: 5)
            .padding(.vertical, 10).accessibilityHidden(true)
        } else {
          colors.rule.frame(height: 1).padding(.horizontal, 18)
          HStack(spacing: 6) {
            KeyCap(scene.catalog.text("commands.keys.arrows"))
            Text(scene.catalog.text("commands.keys.select")).padding(.trailing, MailSpacing.m)
            KeyCap(scene.catalog.text("commands.keys.return"))
            Text(scene.catalog.text("commands.keys.run")).padding(.trailing, MailSpacing.m)
            KeyCap(scene.catalog.text("commands.keys.escape"))
            Text(scene.catalog.text("commands.keys.close"))
            Spacer()
          }.font(.caption).foregroundStyle(colors.secondary).padding(.horizontal, MailSpacing.xl)
            .padding(.top, 6).padding(.bottom, 15)
        }
      }
    }

    var body: some View {
      let rows = commands
      let enabled = rows.indices.filter { rows[$0].action != nil }
      ZStack(alignment: .topLeading) {
        (scene.compact ? colors.scrim : .black.opacity(0.001))
          .ignoresSafeArea().onTapGesture { scene.palette = false }
        if scene.compact {
          panel(rows)
            .frame(maxHeight: moving ? nil : 678)
            .background {
              UnevenRoundedRectangle(bottomLeadingRadius: 32, bottomTrailingRadius: 32)
                .fill(colors.content).ignoresSafeArea(edges: .top)
                // A radius of 3/8 of the frame's 30pt blur draws its fall-off.
                .shadow(color: colors.iphonePaletteShadow, radius: 11.25, y: 10)
            }
        } else {
          let width = min(460, max(0, size.width - 16))
          let x = min(max(anchor?.minX ?? 8, 8), size.width - width - 8)
          let y = min(max(anchor?.minY ?? 8, 0), max(0, size.height - 230))
          let height = anchor?.height ?? 36
          let inset = max(0, (44 - height) / 2)
          let available = max(0, size.height - y - height - 9)
          // The footer is 47pt. The Mac-style picker adds 81pt of header, rules, hints and padding.
          let limit =
            macPicker
            ? min(macListHeight(rows), 536) + 81
            : composer && contentHeight > 0 ? contentHeight + 47 : 658
          // The Mac picker's 301pt field grows from the input's leading edge; its 36pt capsule,
          // centred in the 44pt row, sits 6pt above the panel.
          VStack(alignment: .leading, spacing: macPicker ? 2 : MailSpacing.s - inset) {
            field(rows)
              .frame(width: min(macPicker ? 301 : anchor?.width ?? 278, width))
              .background {
                if macPicker {
                  // The Mac's 36pt field with its glass and focus ring, as MacControlGlass draws it.
                  colors.panel.frame(height: 36).clipShape(Capsule()).glassEffect()
                    .shadow(color: colors.smallGlassShadow, radius: 4, y: 2)
                    .overlay {
                      Capsule().strokeBorder(colors.focusRing, lineWidth: 3).padding(-3)
                    }
                } else {
                  colors.content.frame(height: height).clipShape(Capsule())
                    .glassEffect(.regular.tint(colors.glassTint))
                    .overlay {
                      Capsule().stroke(
                        colors.focusRing, lineWidth: 3
                      )
                      .padding(.leading, -2).padding(.trailing, composer ? -2 : -10)
                      .padding(.vertical, -2)
                    }
                }
              }
            if macPicker {
              macPanel(rows)
                .frame(width: width, height: min(limit, available), alignment: .top)
                .background(
                  colors.panel.opacity(scheme == .light ? 0.6 : 0.9),
                  in: .rect(cornerRadius: MailRadius.menu)
                )
                .paletteGlass(cornerRadius: MailRadius.menu)
            } else {
              panel(rows)
                .frame(width: width, height: min(limit, available))
                .paletteGlass(
                  .regular.tint(colors.glassTint), cornerRadius: 14, scale: MailScale.ipadList)
            }
          }.offset(x: x, y: y - inset)
        }
      }
      .onAppear {
        let move = scene.requestedMove
        scene.requestedMove = nil
        target = move?.target ?? inbox.selection
        removed = inbox.removed
        targets = move?.peers ?? []
        moving = move != nil
        focused = true
      }
      // Loads again once a change that was saving when the palette opened has finished.
      .task(id: TargetLoad(model: ObjectIdentifier(inbox), target: target, ready: !inbox.saving)) {
        let model = inbox
        guard let target, !model.saving else { return }
        let loaded = await model.moveTargets(for: target)
        if model === inbox && !Task.isCancelled { targets = loaded }
      }
      // Folders that arrive late never retarget a choice made with the arrow keys: it follows its
      // row's id while that row can still run.
      .onChange(of: rows.map(\.id)) {
        guard moving, navigating, let chosen else { return }
        if let index = enabled.first(where: { rows[$0].id == chosen }) {
          highlight = index
        } else {
          highlight = enabled.first ?? -1
        }
      }
      .onChange(of: enabled, initial: true) {
        if !(moving && navigating && chosen != nil) { highlight = enabled.first ?? -1 }
      }
      .onChange(of: moving) {
        highlight = enabled.first ?? -1
        // The iPad swaps in the Mac picker's own field, so the new field takes the focus.
        Task {
          await Task.yield()
          focused = true
        }
      }
      .onChange(of: query) {
        chosen = nil
        highlight = enabled.first ?? -1
      }
      .onKeyPress(keys: [.upArrow, .downArrow]) { press in
        guard let position = enabled.firstIndex(of: highlight) else { return .ignored }
        navigating = true
        highlight =
          enabled[(position + (press.key == .upArrow ? -1 : 1) + enabled.count) % enabled.count]
        chosen = moving ? rows[highlight].id : nil
        return .handled
      }
      .background {
        Button(scene.catalog.text("common.cancel"), action: escape).keyboardShortcut(".")
          .hiddenShortcut()
      }
    }
  }
#endif
