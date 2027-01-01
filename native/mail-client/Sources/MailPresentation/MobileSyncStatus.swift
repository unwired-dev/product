#if os(iOS)
  import MailDomain
  import MailEngine
  import SwiftUI

  /// Sync Status above the search bar, centered over the list, and its details: a sheet on iPhone,
  /// a popover on the capsule on iPad. Mailboxes in the list's place hides it.
  struct MobileSyncStatus: View {
    @Bindable var scene: MobileScene
    let compact: Bool
    @State private var waited = false
    @State private var authorizing: MailboxScope.Connection.ID?
    @State private var height: CGFloat = 0
    @State private var bottom: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var rows: [SyncRow] { scene.inbox.syncRows(scene.connections) }

    var body: some View {
      let status = scene.syncSummary
      let said = status.flatMap {
        $0.kind != .progress || waited || !scene.inbox.asking.isEmpty ? $0 : nil
      }
      let paused = said?.kind == .paused
      VStack(spacing: 0) {
        // The search bar shows iPhone's pause in Filter's place, except at the text sizes that need
        // more room.
        if let said, !scene.showsMailboxes,
          !(compact && paused && !scene.searching && !type.isAccessibilitySize)
        {
          capsule(said)
            .padding(.horizontal, MailSpacing.l).padding(.bottom, MailSpacing.m)
            .frame(maxWidth: .infinity, alignment: paused && !compact ? .leading : .center)
            .transition(.syncCapsule(reduceMotion: reduceMotion))
        }
      }
      .frame(maxWidth: .infinity)
      .padding(.leading, compact ? 0 : scene.sidebarWidth)
      .padding(.trailing, compact ? 0 : scene.readerWidth)
      .animation(.easeOut(duration: 0.2), value: said == nil)
      .syncProgress(status, waited: $waited)
      .announcing(status, scene.catalog)
      .onChange(of: said == nil) { if said == nil { scene.syncDetails = false } }
      .onDisappear { scene.syncDetails = false }
      .sheet(isPresented: details(compact)) {
        ScrollView {
          content(done: { scene.syncDetails = false })
            .onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              height = $0
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        // The details' own bottom space covers the Home indicator's.
        .ignoresSafeArea(edges: .bottom)
        .onGeometryChange(for: CGFloat.self) {
          $0.safeAreaInsets.bottom
        } action: {
          bottom = $0
        }
        .presentationDetents(height > bottom ? [.height(height - bottom)] : [.medium])
        .presentationDragIndicator(.visible)
      }
    }

    private func details(_ presents: Bool) -> Binding<Bool> {
      Binding(get: { presents && scene.syncDetails }, set: { scene.syncDetails = $0 })
    }

    private func content(done: (() -> Void)? = nil) -> some View {
      SyncDetails(
        rows: rows, catalog: scene.catalog,
        tryAgain: { row in Task { await scene.inbox.tryAgain([row]) } },
        allowAccess: scene.hasSettings
          ? { row in
            scene.syncDetails = false
            if scene.authorize == nil || row.connection.worker.provider == "imap" {
              scene.navigate(.sendingIdentities(row.connection.worker.scope.connection.id))
            } else {
              authorizing = row.connection.worker.scope.connection.id
            }
          } : nil,
        done: done
      )
      // The provider's own sheet cannot open over details that are still closing.
      .onDisappear {
        guard let id = authorizing else { return }
        authorizing = nil
        scene.authorize?(id)
      }
    }

    private func capsule(_ said: SyncSummary) -> some View {
      let failing = rows.retryable
      // The frames draw the paused details wider, from the capsule's leading edge.
      let width: CGFloat = SyncDetails.paused(rows) ? 380 : 360
      return Group {
        if said.kind == .paused {
          PausedCapsule(scene: scene, said: said, compact: compact)
        } else {
          SyncCapsuleContent(
            said: said, catalog: scene.catalog,
            tryAgain: failing.isEmpty ? nil : { Task { await scene.inbox.tryAgain(failing) } },
            showDetails: { scene.syncDetails = true }
          )
          .frame(maxWidth: type.isAccessibilitySize ? .infinity : compact ? 300 : 320)
          .syncGlass(MailColors(scheme: scheme))
        }
      }
      .background(alignment: said.kind == .paused ? .leading : .center) {
        Color.clear.frame(width: compact ? nil : width).allowsHitTesting(false)
          .popover(isPresented: details(!compact)) {
            SyncScroll(limit: 480) { content() }.frame(width: width)
              .background { ArrowlessPopover(above: true, gap: 10) }
          }
      }
    }
  }

  /// Gmail's pause, which hugs its clock and two lines.
  struct PausedCapsule: View {
    let scene: MobileScene
    let said: SyncSummary
    let compact: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .title3) private var phoneClock: CGFloat = 18

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let icon: CGFloat = compact ? 36 : 32
      Button {
        scene.syncDetails = true
      } label: {
        HStack(spacing: MailSpacing.s) {
          Image(systemName: "clock")
            .font((compact ? .system(size: phoneClock) : Font.callout).weight(.semibold))
            .foregroundStyle(colors.warning)
            .frame(minWidth: icon, minHeight: icon).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 0) {
            Text(said.label).fontWeight(.semibold).foregroundStyle(colors.primary)
            if let detail = said.detail { Text(detail).foregroundStyle(colors.ink) }
          }
          .font(compact ? .caption : .footnote)
        }
        .padding(.leading, compact ? 6 : MailSpacing.xs).padding(.trailing, compact ? 16 : 14)
        .padding(.vertical, type.isAccessibilitySize ? 10 : 0)
        .frame(minHeight: compact ? 48 : 40)
        .syncGlass(colors)
        .contentShape(.capsule)
        .touchTarget(height: compact ? 48 : 40)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(said.spoken(scene.catalog))
      .accessibilityHint(scene.catalog.text("syncStatus.showDetails"))
    }
  }

  extension View {
    /// Glass that is a capsule at one line and leaves room for taller text's corners.
    fileprivate func syncGlass(_ colors: MailColors) -> some View {
      glassEffect(.regular.tint(colors.glassTint), in: .rect(cornerRadius: 24))
    }
  }
#endif
