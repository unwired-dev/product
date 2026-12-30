#if os(macOS)
  import MailDomain
  import MailEngine
  import SwiftUI

  extension MacInbox {
    var syncRows: [SyncRow] { model.syncRows(connections) }
    var syncSummary: SyncSummary? { SyncSummary(model.syncStatus, catalog: catalog) }

    /// Whether signing in can help after `failure`. Otherwise its notice offers Try Again.
    func offersSignIn(after failure: MailboxFailure, to mailbox: InboxConnection) -> Bool {
      failure == .authorizationRequired
        && signIn?.offers(mailbox.worker.scope.connection.id) == true
    }

    /// Sync Status above the search bar, centered over the list.
    public var syncStatus: some View {
      MacSyncStatus(inbox: self)
        .frame(width: 340).padding(.leading, sidebarShown ? 252 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(ObjectIdentifier(model))
    }
  }

  /// Asks a refused mailbox's provider for its permission, or the person for its password.
  @MainActor public struct MacSignIn {
    /// Whether signing in alone can repair the mailbox.
    let offers: (MailboxScope.Connection.ID) -> Bool
    /// The mailbox that is signing in.
    let running: () -> MailboxScope.Connection.ID?
    let start: (MailboxScope.Connection.ID) -> Void

    public init(
      offers: @escaping (MailboxScope.Connection.ID) -> Bool,
      running: @escaping () -> MailboxScope.Connection.ID?,
      start: @escaping (MailboxScope.Connection.ID) -> Void
    ) {
      self.offers = offers
      self.running = running
      self.start = start
    }
  }

  private struct MacSyncStatus: View {
    let inbox: MacInbox
    @State private var waited = false
    @State private var details = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var signIn: (() -> Void)? {
      guard let signIn = inbox.signIn, let refused = inbox.syncRows.refused,
        refused.allSatisfy({ signIn.offers($0.id.connection.id) })
      else { return nil }
      return {
        // Several accounts each have their own action in the details.
        if refused.count == 1 { signIn.start(refused[0].id.connection.id) } else { details = true }
      }
    }

    var body: some View {
      let status = inbox.outgoing?.folder == nil ? inbox.syncSummary : nil
      // The shown sidebar reports Gmail's pause in the capsule's place.
      let said = status.flatMap {
        switch $0.kind {
        case .progress: waited || !inbox.model.asking.isEmpty ? $0 : nil
        case .attention: $0
        case .paused: inbox.sidebarShown ? nil : $0
        }
      }
      VStack(spacing: 0) {
        if let said {
          let failing = inbox.syncRows.retryable
          Group {
            if said.kind == .paused {
              MacPausedStatus(said: said, catalog: inbox.catalog, sidebar: false) { details = true }
                .padding(.horizontal, MailSpacing.l).frame(maxWidth: .infinity, alignment: .leading)
            } else {
              SyncCapsuleContent(
                said: said, catalog: inbox.catalog,
                tryAgain: failing.isEmpty
                  ? nil : { Task { await inbox.model.tryAgain(failing) } },
                signIn: signIn, signingIn: inbox.signIn?.running() != nil,
                showDetails: { details = true })
            }
          }
          .frame(maxWidth: 300).modifier(MacControlGlass())
          .syncDetails(inbox, shown: $details, edge: .top)
          // 12pt above the toast, or above Search, whose bar has 16pt of its own.
          .padding(.bottom, inbox.showsToast ? MailSpacing.m : -MailSpacing.xs)
          .transition(.syncCapsule(reduceMotion: reduceMotion))
        }
      }
      .animation(.easeOut(duration: 0.2), value: said == nil)
      .syncProgress(status, waited: $waited)
      .announcing(status, inbox.catalog)
      .onChange(of: said == nil) { if said == nil { details = false } }
    }
  }

  /// Gmail's pause at the sidebar's foot, which opens Sync Status beside the sidebar.
  struct MacSyncWarning: View {
    let inbox: MacInbox
    let colors: MailColors
    @State private var details = false

    var body: some View {
      let said = inbox.syncSummary.flatMap { $0.kind == .paused ? $0 : nil }
      VStack(spacing: 0) {
        if let said {
          MacPausedStatus(said: said, catalog: inbox.catalog, sidebar: true) { details = true }
            .padding(.horizontal, MailSpacing.s)
            .background(
              details ? colors.control : .clear, in: .rect(cornerRadius: MailRadius.control)
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, MailSpacing.xs)
        }
      }
      .syncDetails(inbox, shown: $details, edge: .trailing)
      .onChange(of: said == nil) { if said == nil { details = false } }
    }
  }

  private struct MacPausedStatus: View {
    let said: SyncSummary
    let catalog: InterfaceCatalog
    let sidebar: Bool
    let showDetails: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      Button(action: showDetails) {
        HStack(spacing: sidebar ? 6 : MailSpacing.s) {
          Image(systemName: "clock").font(.system(size: sidebar ? 12 : 16, weight: .semibold))
            .foregroundStyle(colors.warning)
          Text(said.label).foregroundStyle(colors.primary)
          if let detail = said.detail { Text(detail).foregroundStyle(colors.secondary) }
        }
        .font(sidebar ? .callout : .body).lineLimit(1)
        .frame(minHeight: sidebar ? 25 : 37).contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(said.spoken(catalog))
      .accessibilityHint(catalog.text("syncStatus.showDetails"))
    }
  }

  /// The frames' panel, which fills the popover's arrow too.
  private struct SyncPanel: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View { MailColors(scheme: scheme).panel }
  }

  extension View {
    /// The details beside or above this view, in the system's popover.
    fileprivate func syncDetails(_ inbox: MacInbox, shown: Binding<Bool>, edge: Edge) -> some View {
      popover(isPresented: shown, arrowEdge: edge) {
        let rows = inbox.syncRows
        SyncDetails(
          rows: rows, catalog: inbox.catalog,
          tryAgain: { row in Task { await inbox.model.tryAgain([row]) } },
          allowAccess: inbox.signIn.map { signIn in
            { row in
              shown.wrappedValue = false
              signIn.start(row.id.connection.id)
            }
          },
          offersAccess: { inbox.signIn?.offers($0.id.connection.id) == true },
          signingIn: inbox.signIn?.running()
        )
        .frame(width: SyncDetails.paused(rows) ? 320 : 340)
        .presentationBackground { SyncPanel() }
      }
    }
  }
#endif
