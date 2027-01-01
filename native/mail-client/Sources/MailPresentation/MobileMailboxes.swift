#if os(iOS)
  import MailDomain
  import MailEngine
  import SwiftUI

  /// iPhone's Mailboxes page, one Back away from each list.
  struct MobileMailboxes: View {
    let scene: MobileScene
    @ScaledMetric private var icon: CGFloat = 24
    @State private var scrolled = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type

    private var colors: MailColors { MailColors(scheme: scheme) }

    var body: some View {
      let connections = scene.profileMailboxes
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ProfileSwitcher(scene: scene).padding(.bottom, MailSpacing.s)
          section("favorites", scene.catalog.text("mailboxes.favorites")) {
            group(scene.mailboxes.favorites(connections, catalog: scene.catalog))
          }
          ForEach(scene.mailboxes.sections(connections, catalog: scene.catalog)) { mailbox in
            section(mailbox.id, mailbox.title) { group(mailbox.rows) }
          }
          card {
            row("doc", scene.catalog.text("drafts.heading")) { scene.navigate(.drafts) }
          }
          .padding(.top, 30)
        }
        .padding(.horizontal, MailSpacing.l).padding(.vertical, MailSpacing.xs)
      }
      .contentMargins(.bottom, scene.listEnd, for: .scrollContent)
      // The top inset shrinks with the large title, so this passes 0 once the title is gone.
      .onScrollGeometryChange(for: Bool.self) {
        $0.contentOffset.y + $0.contentInsets.top > 1
      } action: {
        scrolled = $1
      }
      .foregroundStyle(colors.primary)
      .background(colors.content.ignoresSafeArea())
      .navigationTitle(scene.catalog.text("mailboxes.title"))
      .navigationBarTitleDisplayMode(
        UIDevice.current.userInterfaceIdiom == .phone ? .large : .inline
      )
      .toolbarBackground(colors.barTint, for: .navigationBar)
      .toolbar {
        if UIDevice.current.userInterfaceIdiom == .pad {
          ToolbarItem(placement: .principal) { CommandInput(scene: scene) }
        } else {
          // The system draws both titles in full black or white.
          ToolbarItem(placement: .largeTitle) {
            title(.largeTitle.bold()).frame(maxWidth: .infinity, alignment: .leading)
          }
          // A custom small title would also show at rest, over the large one.
          if scrolled { ToolbarItem(placement: .title) { title(.headline) } }
        }
        if scene.hasSettings {
          ToolbarItem(placement: .primaryAction) {
            Button(scene.catalog.text("settings.title"), systemImage: "gearshape") {
              scene.navigate(.account)
            }
            .topBarGlass()
          }
        }
      }
    }

    private func title(_ font: Font) -> some View {
      Text(scene.catalog.text("mailboxes.title")).font(font).foregroundStyle(colors.primary)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func section<Rows: View>(
      _ key: String, _ title: String, @ViewBuilder rows: () -> Rows
    ) -> some View {
      let hidden = scene.collapsed.contains(key)
      Button {
        withAnimation { scene.collapsed.formSymmetricDifference([key]) }
      } label: {
        HStack(spacing: MailSpacing.s) {
          Text(title).font(.headline).lineLimit(type.isAccessibilitySize ? nil : 1)
            .truncationMode(.middle)
          Spacer(minLength: 0)
          Image(systemName: hidden ? "chevron.right" : "chevron.down").font(.caption2)
            .foregroundStyle(colors.secondary).accessibilityHidden(true)
        }
        // The frames' headline line. The system's is 20.3pt at the default size.
        .frame(minHeight: 22)
        .padding(.leading, MailSpacing.xs).padding(.top, MailSpacing.l).padding(.bottom, 10)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      // A button, so VoiceOver lists the disclosure with the controls.
      .accessibilityLabel(title)
      .accessibilityValue(hidden ? scene.catalog.text("mailboxes.collapsed") : "")
      if !hidden { rows() }
    }

    private func group(_ rows: [SidebarRow]) -> some View {
      card {
        ForEach(rows) { item in
          if item.id != rows.first?.id {
            colors.separator.frame(height: 1).padding(.horizontal, MailSpacing.l)
          }
          row(
            item.symbol, item.title, count: item.count, failed: item.failure != nil,
            label: item.label, value: item.value(scene.catalog), separated: true
          ) { scene.navigate(.list(item.destination)) }
          if item.destination == .pins, scene.calendar != nil {
            colors.separator.frame(height: 1).padding(.horizontal, MailSpacing.l)
            row("calendar", scene.catalog.text("calendar.title"), separated: true) {
              scene.navigate(.calendar)
            }
          }
          if item.destination == .unified(.sent), let outbox = scene.outgoing, outbox.offersOutbox {
            colors.separator.frame(height: 1).padding(.horizontal, MailSpacing.l)
            row(
              "tray.and.arrow.up", scene.catalog.text("outbox.heading"),
              count: outbox.entries.count, failed: outbox.failed, value: outbox.spokenSummary,
              separated: true
            ) { scene.navigate(.outbox) }
          }
        }
      }
    }

    private func card<Rows: View>(@ViewBuilder rows: () -> Rows) -> some View {
      VStack(spacing: 0, content: rows)
        .background(colors.quiet, in: .rect(cornerRadius: MailRadius.mailboxGroup))
    }

    private func row(
      _ symbol: String, _ title: String, count: Int = 0, failed: Bool = false,
      label: String? = nil, value: String = "", separated: Bool = false,
      action: @escaping () -> Void
    ) -> some View {
      Button(action: action) {
        HStack(spacing: MailSpacing.m) {
          Image(systemName: symbol).font(.subheadline).frame(width: icon)
            .foregroundStyle(colors.ink).accessibilityHidden(true)
          Text(title).lineLimit(type.isAccessibilitySize ? nil : 1)
          Spacer(minLength: 0)
          HStack(spacing: MailSpacing.s) {
            SidebarCount(count: count, failed: failed, catalog: scene.catalog, colors: colors)
              .foregroundStyle(colors.rowValue)
            Image(systemName: "chevron.right").fontWeight(.semibold)
              .foregroundStyle(colors.rowChevron)
              .accessibilityHidden(true)
          }
        }
        .padding(.horizontal, MailSpacing.l)
        // The rows' separators are part of their 52pt.
        .frame(maxWidth: .infinity, minHeight: separated ? 51 : 52, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(label ?? title)
      .accessibilityValue(value)
    }
  }

  /// iPad's Mailboxes: a column beside the list, or in its place where three columns do not fit.
  struct MobileSidebar: View {
    @Bindable var scene: MobileScene
    let hide: () -> Void
    @State private var scrolled = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      VStack(alignment: .leading, spacing: 0) {
        SidebarList(
          mailboxes: scene.mailboxes, connections: scene.profileMailboxes,
          collapsed: $scene.collapsed, catalog: scene.catalog, scale: MailScale.ipadList,
          shows: {
            scene.outgoing?.folder != .outbox && !scene.showsCalendar && scene.destination == $0
          },
          open: { scene.navigate(.list($0)) },
          calendar: scene.calendar.map { _ in
            SidebarCalendar(shown: scene.showsCalendar) { scene.navigate(.calendar) }
          },
          profile: { ProfileSwitcher(scene: scene) },
          outbox: {
            if let outbox = scene.outgoing, outbox.offersOutbox {
              let active = outbox.folder == .outbox
              SidebarAction(
                symbol: "tray.and.arrow.up", title: "outbox.heading", catalog: scene.catalog,
                active: active,
                // The list's own subtitle counts the messages while it shows.
                count: active ? 0 : outbox.entries.count, failed: outbox.failed,
                value: outbox.spokenSummary
              ) { scene.navigate(.outbox) }
            }
          }
        )
        .contentMargins(.top, 6, for: .scrollContent)
        .safeAreaBar(edge: .top, spacing: 0) {
          // The frames draw it inside the panel. The system's button floats above it.
          SidebarHide(catalog: scene.catalog, action: hide)
            .background((scrolled ? colors.barTint : .clear).ignoresSafeArea())
        }
        .onScrollGeometryChange(for: Bool.self) {
          $0.contentOffset.y + $0.contentInsets.top > 1
        } action: {
          scrolled = $1
        }
        SidebarFooter(
          catalog: scene.catalog, drafts: { scene.navigate(.drafts) },
          settings: scene.hasSettings ? { scene.navigate(.account) } : nil)
      }
      // The largest text the frames draw in the panel's width.
      .dynamicTypeSize(...DynamicTypeSize.accessibility3)
      .foregroundStyle(colors.primary)
    }
  }

  /// The panel's margin and the rows' inset in it.
  private let sidebarInset = MailSpacing.s + MailSpacing.s * MailScale.ipadList

  struct SidebarHide: View {
    let catalog: InterfaceCatalog
    let action: () -> Void

    var body: some View {
      Button(action: action) {
        Label(catalog.text("native.hideSidebar"), systemImage: "sidebar.leading")
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }
      .labelStyle(.iconOnly).buttonStyle(.plain).font(.body.weight(.light))
      .dynamicTypeSize(.large)
      .frame(maxWidth: .infinity, alignment: .trailing)
      .padding(.top, 14).padding(.bottom, 2).padding(.horizontal, sidebarInset)
    }
  }

  /// Drafts and Settings, below the sidebar's list.
  struct SidebarFooter: View {
    let catalog: InterfaceCatalog
    let drafts: () -> Void
    let settings: (() -> Void)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      VStack(alignment: .leading, spacing: 0) {
        colors.separator.frame(height: 1).padding(.top, MailSpacing.xs).padding(.bottom, 3)
        SidebarAction(symbol: "doc", title: "drafts.heading", catalog: catalog, action: drafts)
        if let settings {
          SidebarAction(
            symbol: "gearshape", title: "settings.title", catalog: catalog, action: settings)
        }
      }
      .font(MailType.ipadList.body)
      .padding(.horizontal, sidebarInset)
    }
  }

  /// A sidebar row that opens no mailbox: Outbox, Drafts or Settings.
  private struct SidebarAction: View {
    let symbol, title: String
    let catalog: InterfaceCatalog
    var active = false
    var count = 0
    var failed = false
    var value = ""
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      Button(action: action) {
        HStack(spacing: MailSpacing.s * MailScale.ipadList) {
          SidebarSymbol(name: symbol, scale: MailScale.ipadList)
            .foregroundStyle(colors.ink)
          Text(catalog.text(title)).fontWeight(active ? .semibold : .regular)
          Spacer(minLength: 0)
          SidebarCount(count: count, failed: failed, catalog: catalog, colors: colors)
            .foregroundStyle(colors.secondary)
        }
        .padding(.horizontal, MailSpacing.s * MailScale.ipadList)
        .padding(.vertical, MailSpacing.xs)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(
          active ? colors.selection : .clear,
          in: .rect(cornerRadius: MailRadius.control * MailScale.ipadList)
        )
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityValue(value).accessibilityAddTraits(active ? .isSelected : [])
    }
  }

  /// The window's Mail Profile, with a menu of the Profiles that own a mailbox.
  private struct ProfileSwitcher: View {
    let scene: MobileScene
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var pixels

    /// A menu draws images only, so the avatar becomes one.
    private func monogram(_ profile: ProfileDetails) -> UIImage? {
      let renderer = ImageRenderer(
        content: ProfileAvatar(
          name: profile.name, icon: profile.icon, color: profile.color,
          size: scene.compact ? 28 : 24
        ).environment(\.colorScheme, scheme))
      renderer.scale = pixels
      return renderer.uiImage?.withRenderingMode(.alwaysOriginal)
    }

    var body: some View {
      let profile = scene.profile(scene.activeProfile)
      Menu {
        ForEach(scene.openProfiles, id: \.self) { id in
          let mailboxes = scene.connections(in: id)
          Toggle(
            isOn: Binding(
              get: { id == scene.activeProfile }, set: { _ in scene.navigate(.profile(id)) })
          ) {
            Text(scene.profile(id).name)
            Text(
              scene.catalog.profileDetail(
                providers: mailboxes.map { $0.providerName(scene.catalog) },
                signIn: mailboxes.contains {
                  scene.mailboxes.signedOut.contains($0.worker.scope.connection.id)
                }, unread: scene.mailboxes.inboxUnread(mailboxes)))
            if let monogram = monogram(scene.profile(id)) {
              Image(uiImage: monogram).accessibilityHidden(true)
            }
          }
        }
      } label: {
        ProfileSwitcherLabel(
          name: profile.name, icon: profile.icon, color: profile.color, compact: scene.compact)
      }
      .buttonStyle(.plain)
      .task(id: scene.mailboxes) { await scene.readSavedMailboxes() }
      .task(id: scene.inbox.unavailable) {
        if scene.inbox.unavailable { await scene.readSavedMailboxes() }
      }
      .accessibilityLabel(scene.catalog.text("profiles.mailProfile"))
      .accessibilityValue(
        scene.catalog.profileValue(profile.name, icon: profile.icon, color: profile.color))
    }
  }

  struct ProfileSwitcherLabel: View {
    let name: String
    let icon, color: String?
    let compact: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let scale = MailScale.ipadList
      HStack(spacing: 10) {
        ProfileAvatar(name: name, icon: icon, color: color, size: 28)
        Text(name).font(compact ? .headline : MailType.ipadList.body.weight(.semibold))
          .lineLimit(type.isAccessibilitySize ? nil : 1)
        Spacer(minLength: 0)
        Image(systemName: "chevron.down").font(compact ? .caption : .system(size: 8 * scale))
          .foregroundStyle(colors.secondary).accessibilityHidden(true)
      }
      .foregroundStyle(colors.primary)
      .padding(.horizontal, compact ? MailSpacing.m : MailSpacing.s * scale)
      .padding(.vertical, compact ? 0 : MailSpacing.xs)
      .frame(minHeight: compact ? 48 : 44)
      .background(
        colors.quiet,
        in: .rect(cornerRadius: compact ? MailRadius.profileSwitcher : MailRadius.control * scale)
      )
      .contentShape(Rectangle())
    }
  }
#endif
