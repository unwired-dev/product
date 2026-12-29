import MailDomain
import SwiftUI

/// One message of the open Thread: who sent it and when, then its body. The Thread scrolls, and
/// the body takes its whole height.
struct ThreadMessageView<Document: View>: View {
  let render: (ReaderBody.Rich, Binding<Bool>) -> Document
  let model: InboxModel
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
    private let metadataSpacing: CGFloat = 2
    private let bodyInset: CGFloat = 16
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
      #if os(iOS)
        if promptLeads {
          imagePrompt.padding(.horizontal, -16).padding(.top, 12).padding(.bottom, 22)
        }
      #endif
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
    .modifier(LinkConfirmation(choice: message.links, catalog: catalog))
  }

  private func content(of message: ThreadMessage) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if let body = message.body {
        #if os(iOS)
          VStack(alignment: .leading, spacing: compact ? 10 : 20) {
            if opened, let reader = message.presentation, reader.invitation != nil, let mobile,
              let mailbox = mobile.readerMailbox
            {
              MobileInvitation(reader: reader, scene: mobile, mailbox: mailbox, compact: compact)
                .id(ObjectIdentifier(reader))
            }
            if !promptLeads { imagePrompt }
            text(body)
          }
        #else
          if opened {
            MessageSummary(model: model, id: content.id, colors: colors, catalog: catalog)
          }
          imagePrompt.padding(.bottom, 16)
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
      #if os(iOS)
        .environment(\.openLinkLabel, catalog.text("messageBody.openLink"))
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

  #if os(iOS)
    // On iPhone the open message asks above its header.
    private var promptLeads: Bool { compact && opened && model.asksForImages(message) }
  #endif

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

#if os(iOS)
  /// The approved banner capsule is 28pt tall, or 32pt on iPad. Its touch target stays 44pt.
  private struct BannerButton: ButtonStyle {
    let compact: Bool
    let colors: MailColors

    func makeBody(configuration: Configuration) -> some View {
      configuration.label
        .foregroundStyle(colors.primary)
        .padding(.horizontal, compact ? 12 : 13.8).padding(.vertical, 4)
        .frame(minHeight: compact ? 28 : 32)
        .background(colors.track, in: .capsule)
        .opacity(configuration.isPressed ? 0.6 : 1)
        .touchTarget(height: compact ? 28 : 32)
    }
  }
#endif
