#if os(macOS)
  import MailDomain
  import MailEngine
  import SwiftUI

  extension MacInbox {
    func announceRecoveryChanges() {
      for source in model.recoverySources {
        let visible = Set(source.changes.map(\.id))
        announcedRecoveries = announcedRecoveries.filter {
          $0.key.scope != source.scope || visible.contains($0.key)
        }
        for change in source.changes where change.recovery != .discard {
          let text = recoveryText(change)
          guard announcedRecoveries[change.id] != text.title else { continue }
          announcedRecoveries[change.id] = text.title
          AccessibilityNotification.Announcement(text.announcement).post()
        }
      }
    }

    func recoverySubtitle(unread: String) -> String {
      let changes = model.blockedChanges
      let waiting = changes.count { $0.recovery != .retry }
      let status =
        waiting == 0
        ? catalog.text("inbox.recovery.retrying", count: changes.count)
        : catalog.text("inbox.recovery.attention", count: waiting)
      return catalog.text("inbox.statusUpdated", values: ["status": unread, "updated": status])
    }

    struct RecoveryText {
      let title, detail, announcement, retryLabel, discardLabel: String
    }

    func recoveryText(_ change: BlockedChange) -> RecoveryText {
      let source = connections.first { $0.id == change.scope }
      let retrying = change.recovery == .retry
      var values = [
        "mailbox": source?.title(catalog) ?? catalog.text("inbox.title"),
        "provider": source?.providerName(catalog) ?? catalog.text("inbox.title"),
        "subject": change.subject.isEmpty
          ? catalog.text("notifications.noSubject") : change.subject,
      ]
      func folder(_ name: String) -> String { name == "INBOX" ? catalog.text("inbox.title") : name }
      let title, detail: String
      switch change.operation {
      case .archive:
        if retrying {
          title = "retryArchive"
          detail = "inbox.recovery.retryArchiveDetail"
        } else if change.failed {
          title = "failedArchive"
          detail = "inbox.recovery.failedArchiveDetail"
        } else {
          title = "archive"
          detail = "inbox.recovery.archiveDetail"
        }
      case .change(let kind):
        title = "change"
        detail = "gmailActions.blocked_" + kind
        values["provider"] = values["mailbox"]
      case .unconfirmed(let from, let to):
        title = "unconfirmed"
        detail = "inbox.recovery.unconfirmedDetail"
        values["from"] = folder(from)
        values["folder"] = folder(to)
      case .transfer(let id, let epoch, let name):
        title = "transfer"
        detail = "inbox.recovery.transferDetail"
        let target = connections.first {
          $0.id?.connection.id == id && $0.id?.connection.epoch == epoch
        }
        let fallback = catalog.text("inbox.recovery.otherMailbox")
        values["target"] = target?.providerName(catalog) ?? fallback
        values["destination"] = target?.title(catalog) ?? fallback
        let folders = model.recoverySources.first { $0.scope == target?.id }?.destinations
        values["folder"] = folders?.first { $0.id == name }?.name ?? folder(name)
      }
      var heading = title
      if change.operation != .archive {
        if retrying { heading = "retryChange" } else if change.failed { heading = "failedChange" }
      }
      let headline = catalog.text("inbox.recovery." + heading, values: values)
      let message = catalog.text(detail, values: values)
      return RecoveryText(
        title: headline, detail: message,
        announcement: catalog.text(
          "inbox.recovery.announcement", values: ["title": headline, "detail": message]),
        retryLabel: catalog.text("inbox.recovery.retryLabel", values: values),
        discardLabel: catalog.text("inbox.recovery.discardLabel", values: values))
    }
  }

  struct RecoveryNotice: View {
    let inbox: MacInbox
    let change: BlockedChange
    let colors: MailColors
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
      let text = inbox.recoveryText(change)
      let retrying = change.recovery == .retry
      VStack(alignment: .leading, spacing: MailSpacing.xs) {
        HStack(alignment: .firstTextBaseline, spacing: MailSpacing.xs) {
          if retrying {
            ProgressView().controlSize(.small).accessibilityHidden(true)
          } else {
            Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
          }
          Text(text.title).fontWeight(.medium).accessibilityAddTraits(.isHeader)
        }
        .foregroundStyle(retrying ? colors.primary : colors.warning)
        Text(text.detail).foregroundStyle(colors.secondary)
        ViewThatFits(in: .horizontal) {
          HStack(spacing: MailSpacing.s) { actions(text) }.fixedSize()
          VStack(alignment: .leading, spacing: MailSpacing.s) { actions(text) }
        }
        .disabled(!inbox.model.canRecover(change))
      }
      .font(Font(NSFont.preferredFont(forTextStyle: type > .large ? .title2 : .body)))
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, MailSpacing.m).padding(.top, type > .large ? MailSpacing.m : 9)
      .padding(.bottom, MailSpacing.m)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        retrying ? colors.quiet : colors.warning.opacity(0.12),
        in: .rect(cornerRadius: MailRadius.card)
      )
    }

    @ViewBuilder private func actions(_ text: MacInbox.RecoveryText) -> some View {
      Button(inbox.catalog.text("inbox.recovery.retry")) { inbox.model.recover(change, .retry) }
        .accessibilityLabel(text.retryLabel)
        .buttonStyle(RecoveryButton(colors: colors))
      Button(inbox.catalog.text("inbox.recovery.discard")) { inbox.model.recover(change, .discard) }
        .accessibilityLabel(text.discardLabel)
        .buttonStyle(RecoveryButton(colors: colors))
    }
  }

  /// The approved banner capsule on the Mac.
  struct RecoveryButton: ButtonStyle {
    let colors: MailColors
    var label: Color?
    var fill: Color?
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
      configuration.label.fontWeight(.semibold)
        .foregroundStyle(enabled ? label ?? colors.primary : colors.disabledText)
        .padding(.horizontal, MailSpacing.m).padding(.vertical, 6)
        .frame(minHeight: 28)
        .background(enabled ? fill ?? colors.track : colors.disabledFill, in: .capsule)
        .contentShape(.capsule)
        .opacity(configuration.isPressed ? 0.6 : 1)
    }
  }
#endif
