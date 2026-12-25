import MailDomain
import SwiftUI

/// Each blank line takes the 16pt that the frames, and rich messages, leave between paragraphs.
nonisolated func paragraphed(_ plain: String) -> AttributedString {
  var text = AttributedString()
  var start = plain.startIndex
  var blank = false
  var afterNewline = false
  func append(upTo end: String.Index) {
    var part = AttributedString(plain[start..<end])
    if blank { part.lineHeight = .multiple(factor: 16 / 17) }
    text += part
    start = end
  }
  for index in plain.indices {
    let newline = plain[index].isNewline
    if (newline && afterNewline) != blank {
      append(upTo: index)
      blank.toggle()
    }
    afterNewline = newline
  }
  append(upTo: plain.endIndex)
  return text
}

struct Reader<Document: View>: View {
  let render: (ReaderBody.Rich, Binding<Bool>) -> Document
  let model: InboxModel
  let message: InboxMessage
  let compact, narrow: Bool
  let timestamp: String
  let catalog: InterfaceCatalog
  @State private var fallback = false
  @Environment(\.colorScheme) private var scheme
  private var colors: MailColors { MailColors(scheme: scheme) }
  #if os(iOS)
    @Environment(MobileScene.self) private var mobile: MobileScene?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var height
    @State private var actionAnchor = UIView()
    @AppStorage("UnwiredMessageZoom") private var storedZoom = 100
    private var zoom: MessageZoom { model.messageZoom ?? MessageZoom(storedZoom) }
    // The compact subject's 44pt command target starts 4pt under the bar, as its text sits in the frames.
    private var topInset: CGFloat { compact ? -4 : 28 }
    private var inset: CGFloat { compact ? 24 : narrow ? 23 : 46 }
    @ScaledMetric private var subjectSize: CGFloat = 23
    private var metadataSpacing: CGFloat { compact ? 2 : 4 }
    private let bodyInset: CGFloat = 18
    private var caption: Font { .footnote }
    private var sender: Font { compact ? .body : .subheadline }
  #else
    private let topInset: CGFloat = 21
    private let inset: CGFloat = 40
    private let subjectSize: CGFloat = 20
    private let metadataSpacing: CGFloat = 2
    private let bodyInset: CGFloat = 16
    private var caption: Font { .subheadline }
    private var sender: Font { .body }
  #endif

  private var hasInvitation: Bool {
    #if os(iOS)
      model.presentation?.invitation != nil
    #else
      false
    #endif
  }

  private var asksForImages: Bool {
    #if os(iOS)
      guard let images = model.remoteImages, !fallback else { return false }
      return images.policy == .ask && !images.consent
    #else
      false
    #endif
  }

  // An invitation scrolls with the prompt where a pinned one could leave it no room.
  private var pinsImagePrompt: Bool {
    #if os(iOS)
      compact && asksForImages
        && !(hasInvitation && (typeSize.isAccessibilitySize || height == .compact))
    #else
      false
    #endif
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(message.subject)
        .font(compact ? .headline : .system(size: subjectSize, weight: .bold))
        .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
        .accessibilityAddTraits(.isHeader)
        #if os(iOS)
          // A toolbar Menu can discard its background before its action presents a panel.
          .background(alignment: .trailing) {
            ReaderActionAnchor(view: actionAnchor).frame(width: 1, height: 1).allowsHitTesting(
              false)
          }
          .commandHeader(mobile, inset: compact ? 0 : 8)
        #endif
      #if os(iOS)
        if pinsImagePrompt {
          imagePrompt.padding(.horizontal, -16).padding(.top, 12).padding(.bottom, 22)
        }
      #endif
      if compact && !hasInvitation && !pinsImagePrompt {
        Text(catalog.text("message.count", count: 1)).font(.subheadline).foregroundStyle(
          colors.secondary
        )
        .padding(.top, 16).padding(.bottom, 28)
      }
      HStack(alignment: compact ? .center : .top, spacing: 10) {
        if compact {
          Text(message.initials)
            .font(.caption.weight(.semibold)).foregroundStyle(colors.secondary)
            .frame(width: 36, height: 36)
            .background(colors.avatar, in: Circle())
            .overlay(Circle().strokeBorder(colors.avatarEdge))
            .accessibilityHidden(true)
        }
        VStack(alignment: .leading, spacing: metadataSpacing) {
          HStack {
            Text(message.sender).fontWeight(.semibold)
            if !compact { Text(message.address).foregroundStyle(colors.secondary) }
          }
          .frame(minHeight: compact ? 22 : nil)
          if let addressLine {
            Text(addressLine)
              .font(caption).foregroundStyle(colors.secondary)
              .frame(minHeight: compact ? 18 : nil)
          }
        }
        Spacer()
        Text(timestamp).font(caption).foregroundStyle(colors.secondary)
      }
      .font(sender)
      #if os(iOS)
        .padding(.top, compact ? (hasInvitation && !pinsImagePrompt ? 26 : 0) : 20)
        .padding(.bottom, compact ? 10 : 15)
      #else
        .padding(.top, 16).padding(.bottom, 13)
      #endif
      if !compact {
        colors.rule.frame(height: 1)
          .padding(.bottom, bodyInset)
      }
      if let body = model.body {
        #if os(iOS)
          if let reader = model.presentation, reader.invitation != nil, let mobile,
            let mailbox = mobile.readerMailbox
          {
            ScrollView {
              VStack(alignment: .leading, spacing: compact ? 10 : 20) {
                MobileInvitation(reader: reader, scene: mobile, mailbox: mailbox, compact: compact)
                  .id(ObjectIdentifier(reader))
                if let rich = body.rich, !fallback {
                  if !pinsImagePrompt { imagePrompt }
                  document(rich).containerRelativeFrame(.vertical)
                } else {
                  plain(body)
                }
              }
            }
          } else {
            messageBody(body)
          }
        #else
          MessageSummary(model: model, id: message.id, colors: colors, catalog: catalog)
          messageBody(body)
        #endif
      } else if model.readerFailed {
        Button(catalog.text("common.retry")) { model.select(model.selection) }
      } else {
        ProgressView()
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, inset)
    .padding(.top, topInset)
    .foregroundStyle(colors.primary)
    .background(colors.content.ignoresSafeArea())
    #if os(iOS)
      .background {
        if let mobile, UIDevice.current.userInterfaceIdiom == .pad,
          !mobile.palette, !mobile.account, !mobile.draftList, !mobile.editingFilters,
          !mobile.searchFocused, !mobile.failure,
          mobile.composer == nil, !mobile.opening, let row = model.selected
        {
          if model.canArchive {
            Button(catalog.text("native.archive")) { model.archive() }
            .keyboardShortcut("e", modifiers: []).hiddenShortcut()
          }
          if mobile.canRespond {
            Button(catalog.text("message.reply")) { mobile.respond(.reply) }
            .keyboardShortcut("r", modifiers: []).hiddenShortcut()
            Button(catalog.text("message.replyAll")) { mobile.respond(.replyAll) }
            .keyboardShortcut("r", modifiers: .shift).hiddenShortcut()
            Button(catalog.text("message.forward")) { mobile.respond(.forward) }
            .keyboardShortcut("f", modifiers: []).hiddenShortcut()
          }
          if model.canMarkRead(row) {
            Button(catalog.text(row.message.unread ? "message.markRead" : "message.markUnread")) {
              model.change(.toggleRead, row.id, unread: row.message.unread)
            }
            .keyboardShortcut("u", modifiers: [.command, .shift]).hiddenShortcut()
          }
          if let pinned = mobile.pins.state(row) {
            Button(mobile.catalog.text(pinned ? "contextMenu.unpin" : "contextMenu.pin")) {
              mobile.setPin(row, pinned: !pinned)
            }
            .keyboardShortcut("l", modifiers: .shift).hiddenShortcut()
          }
          if model.canTrash(row) {
            Button(catalog.text("native.delete"), role: .destructive) {
              model.change(.trash, row.id)
            }
            .keyboardShortcut(.delete, modifiers: []).hiddenShortcut()
          }
        }
      }
      .background { if compact { ReaderBack(label: backLabel, count: unreadCount) } }
      .task(id: steps?.readerNeighbors.older) {
        if let page = steps?.readerNeighbors.older { await model.showOlder(page) }
      }
      .toolbar {
        ToolbarItem(placement: compact ? .bottomBar : narrow ? .topBarLeading : .topBarTrailing) {
          archive
        }
        if let steps {
          ToolbarItemGroup(placement: .topBarTrailing) { ReaderSteps(scene: steps) }
        }
        if let mobile {
          if compact || narrow || UIDevice.current.userInterfaceIdiom == .phone {
            ToolbarItem(
              placement: compact ? .bottomBar : narrow ? .topBarLeading : .topBarTrailing
            ) {
              ReaderMove(scene: mobile)
            }
            if compact && UIDevice.current.userInterfaceIdiom == .pad {
              ToolbarItem(placement: .principal) {
                CommandInput(scene: mobile, compactReader: true)
              }
            }
            ToolbarItem(placement: compact ? .bottomBar : .topBarTrailing) {
              if UIDevice.current.userInterfaceIdiom == .phone, let reader = model.presentation {
                MobileMessageActions(
                  scene: mobile, reader: reader, fallback: $fallback,
                  showsDelete: true, anchor: actionAnchor)
              } else {
                let pin =
                  UIDevice.current.userInterfaceIdiom == .phone ? ReaderPin(scene: mobile) : nil
                Menu(catalog.text("message.reply"), systemImage: "arrowshape.turn.up.left") {
                  ReaderResponses(scene: mobile)
                  pin
                }
                .disabled(!mobile.canRespond && pin == nil)
              }
            }
          } else {
            if let row = model.selected, !model.readOnly, model.snapshot?.canTrash(row) == true {
              ToolbarItem(placement: .topBarTrailing) {
                Button(catalog.text("native.delete"), systemImage: "trash", role: .destructive) {
                  model.change(.trash, row.id)
                }.disabled(mobile.composer != nil || model.saving)
              }
            }
            ToolbarItem(placement: .topBarTrailing) { ReaderMove(scene: mobile) }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItemGroup(placement: .topBarTrailing) {
              ReaderResponses(scene: mobile)
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
          }
          if UIDevice.current.userInterfaceIdiom == .pad {
            ToolbarItem(placement: compact ? .bottomBar : .topBarTrailing) {
              ReaderPin(scene: mobile)
            }
          }
          ToolbarItem(placement: compact ? .bottomBar : .topBarTrailing) {
            if UIDevice.current.userInterfaceIdiom == .pad, let reader = model.presentation {
              MobileMessageActions(
                scene: mobile, reader: reader, fallback: $fallback, showsDelete: compact || narrow,
                anchor: actionAnchor)
            } else {
              ReaderMore(
                scene: mobile, anchor: actionAnchor, formatted: model.body?.rich != nil && !fallback
              ) {
                if UIDevice.current.userInterfaceIdiom == .pad {
                  MessagePrintActions(scene: mobile, print: nil, export: nil)
                }
              }
            }
          }
          if compact && (!mobile.searching || UIDevice.current.userInterfaceIdiom == .phone) {
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) { NewMessage(scene: mobile) }
          }
        }
      }
    #endif
  }

  #if os(iOS)
    /// The compact iPad reader has the Command input in place of Previous and Next.
    private var steps: MobileScene? {
      compact && UIDevice.current.userInterfaceIdiom == .phone ? mobile : nil
    }

    private var unreadCount: String? {
      let unread = model.unread
      return unread == 0
        ? nil
        : unread > 99
          ? catalog.text("message.unreadOver", count: 99)
          : unread.formatted(.number.locale(catalog.locale))
    }

    private var backLabel: String {
      model.unread == 0
        ? catalog.text("message.back") : catalog.text("message.backUnread", count: model.unread)
    }
  #endif

  @ViewBuilder private func messageBody(_ body: ReaderBody) -> some View {
    if let rich = body.rich, !fallback {
      #if os(iOS)
        VStack(alignment: .leading, spacing: compact ? 10 : 20) {
          if !pinsImagePrompt { imagePrompt }
          document(rich)
        }
      #else
        document(rich)
      #endif
    } else {
      ScrollView { plain(body) }
    }
  }

  private func document(_ rich: ReaderBody.Rich) -> some View {
    render(rich, $fallback)
      #if os(iOS)
        .environment(\.receivedMessageScale, CGFloat(zoom.percent) / 100)
        .environment(\.remoteImageAccess, model.remoteImages)
        .environment(\.remoteImageLabel, mobile?.catalog.text("messageBody.imageNotLoaded") ?? "")
      #endif
  }

  #if os(iOS)
    // Ask explains what loading reveals before it offers to load.
    @ViewBuilder private var imagePrompt: some View {
      if asksForImages, let images = model.remoteImages, let mobile {
        let inset: CGFloat = compact ? 12 : 13.8
        VStack(alignment: .leading, spacing: 4) {
          HStack(alignment: .firstTextBaseline, spacing: 4.5) {
            Image(systemName: "photo").imageScale(.small).accessibilityHidden(true)
            Text(mobile.catalog.text("messageBody.remoteImages"))
              .lineHeight(.multiple(factor: 16 / 13))
              .fixedSize(horizontal: false, vertical: true)
          }
          .foregroundStyle(colors.secondary)
          Button {
            model.loadImages(for: images.reader)
          } label: {
            Text(mobile.catalog.text("messageBody.loadImages")).fontWeight(.semibold)
          }
          .buttonStyle(BannerButton(compact: compact, colors: colors))
        }
        .font(compact ? .footnote : .subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(inset)
        .background(colors.quiet, in: .rect(cornerRadius: compact ? 10 : 11.5))
      }
    }
  #endif

  private func plain(_ body: ReaderBody) -> some View {
    Text(plainText(body))
      #if os(iOS)
        .lineHeight(.multiple(factor: compact ? 22 / 17 : 25 / 17))
      #endif
      .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
  }

  private func plainText(_ body: ReaderBody) -> AttributedString {
    #if os(iOS)
      if !compact { return paragraphed(body.plainText) }
    #endif
    return AttributedString(body.plainText)
  }

  private var addressLine: String? {
    let recipients = message.recipients.map {
      catalog.text(
        compact ? "message.summaryTo" : "message.to",
        values: ["recipients": $0.joined(separator: ", ")])
    }
    #if os(iOS)
      if let id = model.selection, let label = mobile?.mailboxLabel(for: id) {
        guard let recipients else { return label }
        return catalog.text(
          compact ? "message.mailboxRecipients" : "message.recipientsMailbox",
          values: ["recipients": recipients, "mailbox": label])
      }
    #endif
    return recipients
  }

  #if os(iOS)
    @ViewBuilder private var archive: some View {
      if let row = model.selected, model.snapshot?.removed(row) == .trash {
        Button(catalog.text("contextMenu.restore"), systemImage: "tray.and.arrow.down") {
          mobile?.moveToInbox(row.id, from: .trash)
        }
        .disabled(mobile?.composer != nil || !model.canRestore(row))
      } else {
        Button(catalog.text("native.archive"), systemImage: "archivebox") { model.archive() }
          .disabled(mobile?.composer != nil || !model.canArchive)
      }
    }
  #endif
}

#if os(iOS)
  extension View {
    /// Extends a control of this size to a 44pt touch target without changing the layout: equally
    /// above and below it, or on one `edge` alone, away from a control that is close to the other.
    public func touchTarget(
      width: CGFloat = 44, height: CGFloat, edge: VerticalEdge? = nil
    ) -> some View {
      let (x, y) = (max(0, (44 - width) / 2), max(0, 44 - height))
      let top = edge == .top ? y : edge == .bottom ? 0 : y / 2
      return padding(.horizontal, x).padding(.top, top).padding(.bottom, y - top)
        .contentShape(.rect)
        .padding(.horizontal, -x).padding(.top, -top).padding(.bottom, top - y)
    }
  }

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

#if os(iOS)
  /// Shows the mailbox's unread count on a disk beside the system Back's chevron, as Mail does. A
  /// toolbar button in its place would end the swipe back, which UIKit offers only with its own Back.
  private struct ReaderBack: UIViewControllerRepresentable {
    let label: String
    let count: String?

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
      let typeSize = context.environment.dynamicTypeSize
      guard controller.back.accessibilityLabel != label || controller.typeSize != typeSize
      else { return }
      controller.typeSize = typeSize
      // The bar does not redraw an item whose image changes, so each change takes a new one.
      let back = UIBarButtonItem(title: "", style: .plain, target: nil, action: nil)
      back.accessibilityLabel = label
      back.image = count.map { disk($0, traits: controller.traitCollection) }
      controller.back = back
    }

    /// Drawn in its own colors, because the bar would tint a template and its glass would show
    /// through the number. The disk grows with the text size until it fills the bar's 44pt button.
    private func disk(_ count: String, traits: UITraitCollection) -> UIImage {
      let scale = min(
        UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 15, compatibleWith: traits) / 15,
        1.6)
      let font = UIFont.monospacedDigitSystemFont(ofSize: 15 * scale, weight: .semibold)
      let text = count.size(withAttributes: [.font: font])
      let height = (22 * scale).rounded()
      let size = CGSize(width: max(height, ceil(text.width + 10 * scale)), height: height)
      let asset = UIImageAsset()
      for (scheme, style) in [(ColorScheme.light, UIUserInterfaceStyle.light), (.dark, .dark)] {
        let colors = MailColors(scheme: scheme)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
          UIColor(colors.primary).setFill()
          UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: height / 2)
            .fill()
          count.draw(
            at: CGPoint(x: (size.width - text.width) / 2, y: (size.height - text.height) / 2),
            withAttributes: [.font: font, .foregroundColor: UIColor(colors.content)])
        }
        asset.register(
          image.withRenderingMode(.alwaysOriginal),
          with: traits.modifyingTraits { $0.userInterfaceStyle = style })
      }
      return asset.image(with: traits)
    }

    final class Controller: UIViewController {
      var typeSize: DynamicTypeSize?
      var back = UIBarButtonItem() {
        didSet { if beneath?.backBarButtonItem === oldValue { beneath?.backBarButtonItem = back } }
      }
      private weak var beneath: UINavigationItem?

      override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        // Back belongs to the screen beneath.
        guard let screens = navigationController?.viewControllers, screens.count > 1 else { return }
        beneath = screens[screens.count - 2].navigationItem
        beneath?.backBarButtonItem = back
      }

      // The list also leads to Settings, whose Back shows no count.
      override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // A reader that replaced this one has already set its own.
        if beneath?.backBarButtonItem === back { beneath?.backBarButtonItem = nil }
        beneath = nil
      }
    }
  }
#endif
