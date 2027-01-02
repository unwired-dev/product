import MailDomain
import SwiftUI

/// One message of the open Thread: who sent it and when, then its body. The Thread scrolls, and
/// the body takes its whole height.
struct ThreadMessageView<Document: View>: View {
  let render: (ReaderBody.Rich, Binding<Bool>) -> Document
  let model: InboxModel
  let connection: InboxConnection?
  @Bindable var message: ThreadMessage
  let compact: Bool
  /// Whether the message comes first, below the subject. On iPad and Mac a line then follows its
  /// header.
  let leads: Bool
  let catalog: InterfaceCatalog
  /// Tells the Thread where the body is, below a header that can change its height.
  let moved: (CGRect) -> Void
  // What the message took below its header, which stays while its body is away.
  @State private var bodyHeight: CGFloat?
  @AppStorage(MessageZoom.defaultKey) private var storedZoom = 100
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var type
  private var colors: MailColors { MailColors(scheme: scheme) }
  private var opened: Bool { message === model.open }
  // Message Zoom acts on the open message. The others keep this device's zoom.
  private var zoom: MessageZoom { (opened ? model.messageZoom : nil) ?? MessageZoom(storedZoom) }
  private var content: InboxMessage {
    opened ? model.selected?.message ?? message.row.message : message.row.message
  }
  #if os(iOS)
    @Environment(MobileScene.self) private var mobile: MobileScene?
    private var metadataSpacing: CGFloat { compact ? 2 : 4 }
    private let bodyInset: CGFloat = 18
    private let noticeInset: CGFloat = 18
    private let noticeGap: CGFloat = 16
    private var caption: Font { .footnote }
    private var sender: Font { compact ? .body : .subheadline }
    // Above and below the header. A Thread's first header sits closer to the subject.
    private var headerInsets: (top: CGFloat, bottom: CGFloat) {
      compact ? (0, 10) : leads ? (model.thread.count > 1 ? 15 : 20, 15) : (0, 14)
    }
    private var promptInset: CGFloat { compact ? 12 : 13.8 }
    private var promptRadius: CGFloat { compact ? 10 : 11.5 }
    private var promptFont: Font { compact ? .footnote : .subheadline }
    private var promptFill: Color { colors.quiet }
  #else
    @Environment(MacInbox.self) private var desktop: MacInbox?
    private let metadataSpacing: CGFloat = 2
    private let bodyInset: CGFloat = 16
    private let noticeInset: CGFloat = 12
    private let noticeGap: CGFloat = 12
    private var caption: Font { .subheadline }
    private var sender: Font { .body }
    private var headerInsets: (top: CGFloat, bottom: CGFloat) {
      leads ? (model.thread.count > 1 ? 12 : 16, 13) : (0, 12)
    }
    private let promptInset: CGFloat = 12
    private let promptRadius: CGFloat = 10
    private var promptFont: Font { .body }
    private var promptFill: Color { colors.banner }
  #endif

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if compact {
        RowsAboveText(apart: true, hold: hold) {
          if snoozed || message.attachmentFailure != nil || promptLeads {
            VStack(spacing: MailSpacing.s) {
              snoozeNotice
              attachmentNotice
              if promptLeads { imagePrompt }
            }
            .padding(.horizontal, -16).padding(.top, snoozed && leads ? -12 : 12)
            .padding(.bottom, snoozed ? 21 : 22)
          }
        }
      }
      header
      if !compact && leads {
        colors.rule.frame(height: 1).padding(.bottom, bodyInset)
      }
      content(of: message)
        .onGeometryChange(for: CGRect.self) {
          $0.frame(in: .named(ReadingPlace.content))
        } action: {
          moved($0)
        }
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          if message.body != nil { bodyHeight = $0 }
        }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: ThreadMessage.Distance.self) { proxy in
      guard let screen = proxy.bounds(of: .scrollView(axis: .vertical)) else { return .away }
      func reaches(_ margin: CGFloat) -> Bool {
        screen.minY - margin < proxy.size.height && screen.maxY + margin > 0
      }
      return reaches(0) ? .visible : reaches(screen.height) ? .near : .away
    } action: {
      model.approach(message, to: $0)
    }
    .onChange(of: message.fallback) { model.followFallback(of: message) }
    .onChange(of: model.remoteImages(for: message)) { model.follow($1) }
    // The notice is gone once the files load, so a message on the screen says so.
    .onChange(of: message.loadingAttachments) {
      guard message.visible, message.body != nil else { return }
      let key =
        $1 ? "listLoading" : message.attachmentFailure == nil ? "listLoaded" : "listFailed"
      AccessibilityNotification.Announcement(catalog.text("attachment." + key)).post()
    }
    .modifier(LinkDetails(choice: message.links, catalog: catalog))
  }

  // The Thread is snoozed as a whole, so its open message says so.
  private var snoozed: Bool { opened && model.selected?.snooze != nil }
  @ViewBuilder private var snoozeNotice: some View {
    if snoozed, let snooze = model.selected?.snooze {
      #if os(iOS)
        if let mobile, let row = model.selected {
          SnoozeNotice(
            snooze: snooze, compact: compact, colors: colors, catalog: catalog,
            end: { mobile.snooze(row, nil) }
          ) {
            Group {
              if compact {
                Button(catalog.text("snooze.change")) { mobile.snoozing = SnoozeRequest(row: row) }
              } else {
                Menu(catalog.text("snooze.change")) { SnoozeMenuItems(scene: mobile, row: row) }
              }
            }
            .disabled(!mobile.canSnooze(row))
          }
          .font(compact ? .footnote : .subheadline)
          .buttonStyle(BannerButton(compact: compact, colors: colors))
          .padding(.bottom, compact ? 0 : 20)
        }
      #else
        if let desktop {
          SnoozeNotice(
            snooze: snooze, compact: false, colors: colors, catalog: catalog,
            end: { desktop.snooze(nil) }
          ) { MacSnoozeChange(inbox: desktop) }
          .buttonStyle(SnoozeButton(colors: colors))
          .padding(.bottom, MailSpacing.l)
        }
      #endif
    }
  }

  private func hold(_ distance: CGFloat) { message.viewport.hold?(distance) }

  @ViewBuilder private var attachmentNotice: some View {
    if let failure = model.attachmentFailure(of: message) {
      AttachmentNotice(
        model: model, connection: connection, message: message, failure: failure,
        compact: compact, catalog: catalog)
    }
  }

  private func content(of message: ThreadMessage) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if let body = message.body {
        RowsAboveText(apart: false, hold: hold) {
          if !compact {
            snoozeNotice
            attachmentNotice
              .padding(.top, leads ? noticeInset - bodyInset : 0).padding(.bottom, noticeGap)
          }
          #if os(iOS)
            Group {
              if opened, let reader = message.presentation, reader.showsInvitation, let mobile,
                let mailbox = mobile.readerMailbox
              {
                InvitationCard(reader: reader, host: mobile, mailbox: mailbox, compact: compact)
                  .id(reader.invitation).id(message.id)
              }
              if !promptLeads { imagePrompt }
            }
            .padding(.bottom, compact ? 10 : 20)
          #else
            if opened, let reader = message.presentation, reader.showsInvitation, let desktop,
              let mailbox = desktop.readerMailbox
            {
              InvitationCard(reader: reader, host: desktop, mailbox: mailbox, compact: false)
                .id(reader.invitation).id(message.id).padding(.bottom, 16)
            }
          #endif
        }
        #if os(iOS)
          text(body)
        #else
          if opened {
            MessageSummary(model: model, id: content.id, colors: colors, catalog: catalog)
          }
          RowsAboveText(apart: false, hold: hold) { imagePrompt.padding(.bottom, 16) }
          text(body)
        #endif
      } else if message.failed {
        VStack(alignment: .leading, spacing: 8) {
          Text(catalog.text("messageBody.unavailable")).foregroundStyle(colors.secondary)
          Button(catalog.text("common.retry")) { model.retry(message) }
        }
      } else if let bodyHeight {
        Color.clear.frame(height: bodyHeight)
      } else {
        ProgressView()
      }
    }
  }

  // iPhone's header wraps its text at both widths. These rules are for iPad and Mac.
  private var phone: Bool {
    #if os(iOS)
      UIDevice.current.userInterfaceIdiom == .phone
    #else
      false
    #endif
  }
  private var regular: Bool { !phone && !compact }
  private var oneLine: Bool { regular && !type.isAccessibilitySize }
  // At accessibility sizes the address takes the line under the name, as in the maintained iPad app.
  private var stacked: Bool { regular && type.isAccessibilitySize }
  // A sender without a name shows its address in place of one.
  private var unnamed: Bool { !phone && content.sender == content.address }
  private var identity: AnyLayout {
    stacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout())
  }

  private var header: some View {
    HStack(alignment: compact ? .center : .top, spacing: 10) {
      if compact {
        Text(content.initials)
          .font(.caption.weight(.semibold)).foregroundStyle(colors.secondary)
          .frame(width: 36, height: 36)
          .background(colors.avatar, in: Circle())
          .overlay(Circle().strokeBorder(colors.avatarEdge))
          .accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: metadataSpacing) {
        identity {
          // The address gives way before the name.
          Text(content.sender).fontWeight(.semibold)
            .lineLimit(oneLine || unnamed ? 1 : nil).truncationMode(unnamed ? .middle : .tail)
            .layoutPriority(regular ? 1 : 0)
          if !compact, !unnamed {
            Text(content.address).foregroundStyle(colors.secondary)
              .lineLimit(regular ? 1 : nil).truncationMode(.middle)
          }
        }
        .frame(minHeight: compact ? 22 : nil)
        if let addressLine {
          Text(addressLine)
            .font(caption).foregroundStyle(colors.secondary)
            .frame(minHeight: compact ? 18 : nil)
        }
      }
      Spacer(minLength: regular ? 0 : nil)
      ViewThatFits(in: .horizontal) {
        Text(content.readerTime(catalog, short: compact))
        // The largest text leaves room beside the name only for the list's short date.
        if stacked { Text(content.readerTime(catalog, short: true)) }
      }
      .font(caption).foregroundStyle(colors.secondary)
      .lineLimit(regular ? 1 : nil).layoutPriority(oneLine ? 1 : 0)
      .accessibilityLabel(content.readerTime(catalog, short: compact))
    }
    .font(sender)
    .padding(.top, headerInsets.top).padding(.bottom, headerInsets.bottom)
  }

  var addressLine: String? {
    // Only Sent mail keeps its recipients in the list. Other messages name theirs once read.
    let (to, cc) = content.recipients.map { ($0, []) } ?? message.recipients ?? ([], [])
    let key: String? =
      switch (to.isEmpty, cc.isEmpty) {
      case (true, true): nil
      case (false, true): compact ? "message.summaryTo" : "message.to"
      case (true, false): compact ? "message.summaryCc" : "message.cc"
      case (false, false): compact ? "message.summaryToCc" : "message.toCc"
      }
    let line = key.map {
      catalog.text(
        $0,
        values: [
          "recipients": (to.isEmpty ? cc : to).joined(separator: ", "),
          "copied": cc.joined(separator: ", "),
        ])
    }
    // iPhone counts the Thread above its first message.
    guard !compact, leads, model.thread.count > 1 else { return line }
    return line.map {
      catalog.text(
        "message.recipientsThread", count: model.thread.count, values: ["recipients": $0])
    } ?? catalog.text("message.count", count: model.thread.count)
  }

  @ViewBuilder private func text(_ body: ReaderBody) -> some View {
    if let rich = body.rich, !message.fallback {
      // A document away from the screen leaves its height, but not its web view.
      Group {
        if message.near { document(rich).id(message.admissions) } else { Color.clear }
      }
      .frame(height: message.viewport.height ?? 1)
      .overlay(alignment: .topLeading) {
        if message.viewport.height == nil { ProgressView() }
      }
    } else {
      Text(plainText(body))
        #if os(iOS)
          .lineHeight(.multiple(factor: compact ? 22 / 17 : 25 / 17))
        #endif
        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        .onGeometryChange(for: Bool.self) {
          let top = $0.bounds(of: .scrollView(axis: .vertical))?.minY ?? 0
          return top > 0 && top < $0.size.height
        } action: {
          message.textCrossesTop = $0
          model.scrolled(message)
        }
    }
  }

  private func plainText(_ body: ReaderBody) -> AttributedString {
    #if os(iOS)
      if !compact { return paragraphed(body.plainText) }
    #endif
    return AttributedString(body.plainText)
  }

  private func document(_ rich: ReaderBody.Rich) -> some View {
    let viewport = message.viewport
    return render(rich, $message.fallback)
      .opacity(viewport.height == nil ? 0 : 1)
      .environment(\.documentViewport, viewport)
      .environment(\.linkChoice, message.links)
      .environment(\.receivedMessageScale, CGFloat(zoom.percent) / 100)
      .environment(\.remoteImageAccess, model.remoteImages(for: message))
      .environment(\.remoteImageLabel, catalog.text("messageBody.imageNotLoaded"))
      .environment(\.openLinkLabel, catalog.text("messageBody.openLink"))
      #if os(iOS)
        .environment(\.copyLinkLabel, catalog.text("messageBody.copyLink"))
      #endif
      .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
        let screen = proxy.bounds(of: .scrollView(axis: .vertical)) ?? .zero
        return screen.minY...screen.maxY
      } action: {
        viewport.visible = $0
        model.scrolled(message)
      }
  }

  // On iPhone the open message asks above its header.
  private var promptLeads: Bool { compact && opened && model.asksForImages(message) }

  // Ask explains what loading reveals before it offers to load.
  @ViewBuilder private var imagePrompt: some View {
    if model.asksForImages(message), let images = model.remoteImages(for: message) {
      VStack(alignment: .leading, spacing: 4) {
        #if os(iOS)
          HStack(alignment: .firstTextBaseline, spacing: 4.5) {
            Image(systemName: "photo").imageScale(.small).accessibilityHidden(true)
            promptText
          }
          .foregroundStyle(colors.secondary)
        #else
          HStack(alignment: .firstTextBaseline, spacing: MailSpacing.s) {
            Image(systemName: "photo").foregroundStyle(colors.secondary).accessibilityHidden(true)
            promptText.foregroundStyle(colors.primary)
          }
        #endif
        Button {
          model.loadImages(for: images.reader)
        } label: {
          Text(catalog.text("messageBody.loadImages")).fontWeight(.semibold)
        }
        #if os(iOS)
          .buttonStyle(BannerButton(compact: compact, colors: colors))
        #else
          .buttonStyle(
            RecoveryButton(colors: colors, label: colors.bannerLabel, fill: colors.bannerAction))
        #endif
      }
      .font(promptFont)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(promptInset)
      .background(promptFill, in: .rect(cornerRadius: promptRadius))
    }
  }

  private var promptText: some View {
    Text(catalog.text("messageBody.remoteImages"))
      .lineHeight(.multiple(factor: 16 / 13))
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// How tall the rows above a text are, and whether the screen starts below their top.
private nonisolated struct RowsPlace: Equatable {
  let height: CGFloat
  let above: Bool
}

/// Rows that come and go above a message's text. They move it only while they are on the screen
/// themselves. The body's place already follows those `apart` from it, above the header.
struct RowsAboveText<Rows: View>: View {
  let apart: Bool
  let hold: (CGFloat) -> Void
  @ViewBuilder let rows: Rows

  var body: some View {
    VStack(spacing: 0) { rows }
      .onGeometryChange(for: RowsPlace.self) {
        let screen = $0.bounds(of: .scrollView(axis: .vertical)) ?? .zero
        return RowsPlace(height: $0.size.height, above: screen.minY > 0)
      } action: { old, new in
        let change = new.height - old.height
        if old.above != apart { hold(apart ? -change : change) }
      }
  }
}

/// Says that a message's files could not be listed, and offers what can load them.
private struct AttachmentNotice: View {
  let model: InboxModel
  let connection: InboxConnection?
  let message: ThreadMessage
  let failure: MailboxFailure
  let compact: Bool
  let catalog: InterfaceCatalog
  @Environment(\.colorScheme) private var scheme
  @ScaledMetric(relativeTo: .footnote) private var scaledLine = 13.0
  private var titleLine: Double { small ? scaledLine : scaledLine * 1.15 }
  #if os(iOS)
    @Environment(MobileScene.self) private var mobile: MobileScene?
    private var small: Bool { compact }
    private var font: Font { compact ? .footnote : .subheadline }
  #else
    @Environment(MacInbox.self) private var desktop: MacInbox?
    private let small = true
    private let font = Font.body
  #endif
  private var colors: MailColors { MailColors(scheme: scheme) }
  private var imap: Bool { connection?.worker.provider == "imap" }

  /// Both titles take their room, so the notice keeps its size where only one of them wraps.
  private var title: some View {
    ZStack(alignment: .topLeading) {
      ForEach(["attachment.listFailed", "attachment.listLoading"], id: \.self) { key in
        let shown = message.loadingAttachments == (key == "attachment.listLoading")
        Text(catalog.text(key)).opacity(shown ? 1 : 0).accessibilityHidden(!shown)
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: small ? 4 : 4.6) {
      HStack(alignment: .top, spacing: small ? 4 : 4.6) {
        // The symbol is centered on the title's first line and adds no height to it. The spinner
        // takes its place, so the notice keeps its size.
        Image(systemName: "exclamationmark.triangle.fill")
          .frame(width: titleLine * 14.5 / 13, height: titleLine)
          .foregroundStyle(colors.warning).opacity(message.loadingAttachments ? 0 : 1)
          .overlay { if message.loadingAttachments { ProgressView().controlSize(.mini) } }
          .accessibilityHidden(true)
        // The glyphs stand at the bottom of a line this tight, so raise them to its middle.
        title.fontWeight(.medium).lineHeight(.multiple(factor: 1))
          .offset(y: -0.15 * titleLine)
          .accessibilityAddTraits(.isHeader)
      }
      .foregroundStyle(colors.primary)
      Text(detail).lineHeight(.multiple(factor: 16 / 13)).foregroundStyle(colors.secondary)
      action.buttonStyle(BannerButton(compact: small, colors: colors))
        .disabled(message.loadingAttachments)
    }
    .font(font)
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(small ? 12 : 13.8)
    .background(colors.quiet, in: .rect(cornerRadius: small ? 10 : 11.5))
  }

  private var detail: String {
    let key =
      failure == .authorizationRequired
      ? "attachment.listAuthentication" : "attachment.listUnavailable"
    return catalog.text(
      imap ? key + "_imap" : key, values: ["provider": connection?.providerName(catalog) ?? ""])
  }

  @ViewBuilder private var action: some View {
    #if os(iOS)
      if let mobile, let connection, mobile.offersSignIn(after: failure, to: connection) {
        signIn { mobile.signIn(to: connection) }
      } else {
        tryAgain
      }
    #else
      if let connection, let desktop, desktop.offersSignIn(after: failure, to: connection) {
        let id = connection.worker.scope.connection.id, running = desktop.signIn?.running()
        signIn { desktop.signIn?.start(id) }
          .disabled(running != nil)
          .pending(running == id, label: catalog.text("registration.connecting"))
      } else {
        tryAgain
      }
    #endif
  }

  private func signIn(action: @escaping () -> Void) -> some View {
    button(imap ? "mailboxes.enterPasswordAction" : "mailboxes.signIn", action: action)
  }

  private var tryAgain: some View {
    button("common.retry") { model.loadAttachments(of: message) }
  }

  private func button(_ key: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Text(catalog.text(key)).fontWeight(.semibold) }
  }
}

/// The approved banner capsule is 28pt tall, or 32pt on iPad. Its touch target stays 44pt.
private struct BannerButton: ButtonStyle {
  let compact: Bool
  let colors: MailColors
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(colors.primary)
      .padding(.horizontal, compact ? 12 : 13.8).padding(.vertical, 4)
      .frame(minHeight: compact ? 28 : 32)
      .background(colors.track, in: .capsule)
      .compositingGroup().opacity(!enabled ? 0.3 : configuration.isPressed ? 0.6 : 1)
      #if os(iOS)
        .touchTarget(height: compact ? 28 : 32)
      #endif
  }
}
