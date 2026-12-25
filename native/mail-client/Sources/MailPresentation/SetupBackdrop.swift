#if os(iOS)
  import SwiftUI

  /// iPad's Inbox before its first mailbox, dimmed behind the setup sheet. Nothing in it acts.
  public struct SetupBackdrop: View {
    private let profile: String
    private let catalog: InterfaceCatalog
    private let scale = MailScale.ipadList
    private let text = MailType.ipadList
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type

    public init(profile: String, catalog: InterfaceCatalog) {
      self.profile = profile
      self.catalog = catalog
    }

    private var colors: MailColors { MailColors(scheme: scheme) }

    public var body: some View {
      GeometryReader { bounds in
        // The widths of the Inbox that follows.
        let wide = bounds.size.width >= 1100 && !type.isAccessibilitySize
        HStack(spacing: 0) {
          if wide { sidebar.sidebarPanel(scale: scale).frame(width: 236 * scale + 16) }
          list.frame(width: wide ? 340 * scale : min(391, bounds.size.width * 0.47))
          colors.rule.frame(width: 1).ignoresSafeArea(edges: .bottom)
          Text(catalog.text("message.empty")).font(.body).foregroundStyle(colors.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea(edges: .bottom)
            .overlay(alignment: .topTrailing) { toolbar }
        }
      }
      .overlay(alignment: .bottom) { search }
      .background(colors.content.ignoresSafeArea())
      .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var sidebar: some View {
      VStack(alignment: .leading, spacing: 0) {
        SidebarHide(catalog: catalog) {}
        SidebarList(
          mailboxes: SidebarMailboxes(), connections: [], collapsed: .constant([]),
          catalog: catalog, scale: scale, shows: { $0 == .allInboxes }, open: { _ in },
          profile: {
            ProfileSwitcherLabel(name: profile, icon: nil, color: nil, compact: false)
          }, outbox: {}
        )
        .contentMargins(.top, 6, for: .scrollContent)
        SidebarFooter(catalog: catalog, drafts: {}, settings: {})
      }
      .foregroundStyle(colors.primary)
    }

    private var list: some View {
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 10) {
          Image(systemName: "command").font(.footnote).accessibilityHidden(true)
          Text(catalog.text("commands.open")).lineLimit(1)
          Spacer(minLength: 0)
          KeyCap(catalog.text("commands.shortcut"))
        }
        .font(.subheadline).foregroundStyle(colors.secondary)
        .padding(.leading, 14).padding(.trailing, MailSpacing.s).frame(minHeight: 36)
        .glassEffect(.regular.tint(colors.glassTint)).frame(minHeight: 44)
        .padding(.top, 14)
        Text(catalog.text("inbox.allInboxes")).font(text.title3Emphasized)
          .foregroundStyle(colors.primary).frame(minHeight: 23).padding(.top, 7)
        Text(catalog.text("inbox.noMailboxesYet")).font(text.subheadline)
          .foregroundStyle(colors.secondary)
      }
      .padding(.horizontal, 14 * scale)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var toolbar: some View {
      let groups = [
        ["archivebox", "trash", "folder"],
        ["arrowshape.turn.up.left", "arrowshape.turn.up.left.2", "arrowshape.turn.up.right"],
        ["pin", "ellipsis"],
      ]
      return HStack(spacing: MailSpacing.m) {
        ForEach(groups, id: \.self) { group in
          HStack(spacing: 0) {
            ForEach(group, id: \.self) {
              Image(systemName: $0).frame(width: 40).accessibilityHidden(true)
            }
          }
          .foregroundStyle(colors.primary.opacity(0.35))
          .frame(height: 44).glassEffect(.regular.tint(colors.glassTint))
        }
      }
      .dynamicTypeSize(.large).padding(.top, 14).padding(.trailing, MailSpacing.l)
    }

    private var search: some View {
      HStack(spacing: MailSpacing.s) {
        Image(systemName: "magnifyingglass").accessibilityHidden(true)
        Text(catalog.text("search.placeholder"))
        Spacer(minLength: 0)
      }
      .font(.subheadline).foregroundStyle(colors.secondary)
      .padding(.horizontal, MailSpacing.l).frame(maxWidth: 460, minHeight: 46)
      .glassEffect(.regular.tint(colors.glassTint))
      .frame(maxWidth: .infinity)
      .overlay(alignment: .trailing) {
        Image(systemName: "square.and.pencil").foregroundStyle(colors.ink)
          .frame(width: 46, height: 46)
          .glassEffect(.regular.tint(colors.glassTint), in: Circle()).accessibilityHidden(true)
      }
      .padding(.horizontal, MailSpacing.l)
      .padding(.bottom, -MailSpacing.xs)
    }
  }
#endif
