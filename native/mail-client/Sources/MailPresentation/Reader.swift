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
  let connections: [InboxConnection]
  let message: InboxMessage
  @Bindable var open: ThreadMessage
  let compact, narrow: Bool
  let catalog: InterfaceCatalog
  @State private var place = ReadingPlace()
  @State private var showsEarlier = false
  // A reply that arrives leaves on the screen what the person could already read.
  @State private var disclosed = Set<ThreadMessage.ID>()
  @Environment(\.colorScheme) private var scheme
  private var colors: MailColors { MailColors(scheme: scheme) }
  #if os(iOS)
    @Environment(MobileScene.self) private var mobile: MobileScene?
    @State private var actionAnchor = UIView()
    // The compact subject's 44pt command target starts 4pt under the bar, as its text sits in the frames.
    private var topInset: CGFloat { compact ? -4 : 28 }
    private var inset: CGFloat { compact ? 24 : narrow ? 23 : 46 }
    @ScaledMetric private var subjectSize: CGFloat = 23
    // From a message to the line under it, and from there to the next header. The first message on
    // iPad and Mac sits closer to its line.
    private func gap(leads: Bool) -> CGFloat { compact ? 14 : leads ? 13.8 : 18.4 }
    private var separatorGap: CGFloat { compact ? 22 : 18.4 }
  #else
    private let topInset: CGFloat = 21
    private let inset: CGFloat = 40
    private let subjectSize: CGFloat = 20
    private func gap(leads: Bool) -> CGFloat { leads ? 12 : 16 }
    private let separatorGap: CGFloat = 16
  #endif

  // iPhone opens with the newest three, and with the open message if that is an older one. A
  // narrow iPad shows every message, as the wide one does.
  private var shown: ArraySlice<ThreadMessage> {
    #if os(iOS)
      if compact, UIDevice.current.userInterfaceIdiom == .phone, !showsEarlier {
        let place = model.thread.lastIndex { $0 === open || disclosed.contains($0.id) } ?? 0
        return model.thread.prefix(max(3, place + 1))
      }
    #endif
    return model.thread[...]
  }

  var body: some View {
    let shown = shown
    return VStack(spacing: 0) {
      // On iPhone the subject stays below the bar. Elsewhere it scrolls with the Thread.
      if compact { subject.padding(.horizontal, inset).padding(.top, topInset) }
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if compact {
            RowsAboveText(apart: true) { distance in
              if let anchor = place.anchor { place.hold(distance, in: anchor) }
            } rows: {
              count
            }
          } else {
            subject.padding(.top, topInset)
          }
          ForEach(shown) { thread in
            let leads = thread === shown.first
            if !leads {
              colors.separator.frame(height: 1).padding(.horizontal, compact ? -16 : 0)
                .padding(.bottom, separatorGap)
            }
            ThreadMessageView(
              render: render, model: model,
              connection: connections.first { $0.id == thread.id.thread.scope }, message: thread,
              compact: compact, leads: leads, catalog: catalog
            ) {
              place.moved(thread.id, to: $0)
            }
            .padding(.bottom, gap(leads: leads))
          }
          if shown.count < model.thread.count { earlier }
        }
        .padding(.horizontal, inset)
        // A frame taller than the Thread offers it that height. Its stacks would share it out and
        // cut texts short instead of wrapping them.
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: place.floor, alignment: .top)
        .coordinateSpace(.named(ReadingPlace.content))
      }
      .scrollPosition($place.position)
      .onScrollGeometryChange(for: CGRect.self) { geometry in
        CGRect(
          x: 0, y: geometry.contentOffset.y + geometry.contentInsets.top, width: 0,
          height: geometry.containerSize.height - geometry.contentInsets.top
            - geometry.contentInsets.bottom)
      } action: { _, screen in
        place.scrolled(to: screen)
      }
      .onScrollPhaseChange { _, phase in place.scrolling = phase != .idle }
    }
    .onChange(of: shown.map(ObjectIdentifier.init), initial: true) {
      disclosed.formUnion(shown.map(\.id))
      place.follow(shown)
    }
    .onAppear { place.anchor = open.id }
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
        if !phoneBar {
          ToolbarItem(placement: compact ? .bottomBar : narrow ? .topBarLeading : .topBarTrailing) {
            archive
          }
        }
        if let steps {
          ToolbarItem(placement: .topBarTrailing) { ReaderSteps(scene: steps) }
          .sharedBackgroundVisibility(.hidden)
        }
        if phoneBar, let mobile {
          // The system's own glass takes no tint, so the bar draws the Inbox bar's glass. The
          // negative padding undoes the system's item inset, so both bars share their edges.
          ToolbarItem(placement: .bottomBar) {
            HStack(spacing: MailSpacing.s) {
              archive
              ReaderMove(scene: mobile)
              response(mobile)
              more(mobile)
            }
            .menuStyle(.button).buttonStyle(ReaderBarStyle())
            .padding(.horizontal, MailSpacing.xs)
            .glassEffect(.regular.tint(colors.glassTint).interactive())
            .shadow(color: colors.smallGlassShadow, radius: 4, y: 2)
            .padding(.leading, -MailSpacing.xs)
          }
          .sharedBackgroundVisibility(.hidden)
          ToolbarSpacer(.flexible, placement: .bottomBar)
          ToolbarItem(placement: .bottomBar) {
            NewMessage(scene: mobile).buttonStyle(ReaderBarStyle())
            .glassEffect(.regular.tint(colors.glassTint).interactive(), in: .circle)
            .shadow(color: colors.smallGlassShadow, radius: 4, y: 2)
            .padding(.trailing, -MailSpacing.xs)
          }
          .sharedBackgroundVisibility(.hidden)
        } else if let mobile {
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
              response(mobile)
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
          if UIDevice.current.userInterfaceIdiom == .pad, !compact, !narrow {
            // As three items they are wider than the pane, and the system hides the last two.
            ToolbarItem(placement: .topBarTrailing) {
              HStack(spacing: MailSpacing.s) {
                ReaderPin(scene: mobile)
                ReaderSnooze(scene: mobile, anchor: actionAnchor)
                more(mobile)
              }
            }
          } else {
            if UIDevice.current.userInterfaceIdiom == .pad {
              ToolbarItem(placement: compact ? .bottomBar : .topBarTrailing) {
                ReaderPin(scene: mobile)
              }
              ToolbarItem(placement: compact ? .bottomBar : .topBarTrailing) {
                ReaderSnooze(scene: mobile, anchor: actionAnchor)
              }
            }
            ToolbarItem(placement: compact ? .bottomBar : .topBarTrailing) {
              more(mobile)
            }
          }
          if compact && !mobile.searching {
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

  private var subject: some View {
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
  }

  // A message alone gives this row to its notices or its invitation.
  @ViewBuilder private var count: some View {
    let asks = model.asksForImages(open) || open.attachmentFailure != nil
    if model.thread.count > 1 || !asks && open.presentation?.invitation == nil {
      Text(catalog.text("message.count", count: model.thread.count)).font(.subheadline)
        .foregroundStyle(colors.secondary)
        .padding(.top, 16).padding(.bottom, 28)
    } else if !asks {
      Color.clear.frame(height: 26)
    }
  }

  private var earlier: some View {
    Button {
      showsEarlier = true
    } label: {
      Text(catalog.text("message.earlier", count: model.thread.count - shown.count))
        .font(.subheadline.weight(.semibold)).foregroundStyle(colors.secondary)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(colors.quiet, in: .capsule)
        #if os(iOS)
          .touchTarget(height: 34)
        #endif
    }
    .buttonStyle(.plain)
    .frame(maxWidth: .infinity).padding(.top, 14).padding(.bottom, 22)
    .overlay(alignment: .top) {
      colors.separator.frame(height: 1).padding(.horizontal, -16)
    }
  }

  #if os(iOS)
    private var phoneBar: Bool { compact && UIDevice.current.userInterfaceIdiom == .phone }

    @ViewBuilder private func response(_ mobile: MobileScene) -> some View {
      if UIDevice.current.userInterfaceIdiom == .phone, let reader = model.presentation {
        MobileMessageActions(
          scene: mobile, reader: reader, fallback: $open.fallback,
          showsDelete: true, anchor: actionAnchor)
      } else {
        let pin =
          UIDevice.current.userInterfaceIdiom == .phone ? ReaderPin(scene: mobile) : nil
        Menu(catalog.text("message.reply"), systemImage: "arrowshape.turn.up.left") {
          ReaderResponses(scene: mobile)
          pin
          if pin != nil { ReaderSnooze(scene: mobile) }
        }
        .disabled(!mobile.canRespond && pin == nil)
      }
    }

    @ViewBuilder private func more(_ mobile: MobileScene) -> some View {
      if UIDevice.current.userInterfaceIdiom == .pad, let reader = model.presentation {
        MobileMessageActions(
          scene: mobile, reader: reader, fallback: $open.fallback,
          showsDelete: compact || narrow,
          anchor: actionAnchor)
      } else {
        ReaderMore(
          scene: mobile, anchor: actionAnchor,
          formatted: model.body?.rich != nil && !open.fallback
        ) {
          if UIDevice.current.userInterfaceIdiom == .pad {
            MessagePrintActions(scene: mobile, print: nil, export: nil)
          }
        }
      }
    }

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
  private struct ReaderBarStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
      configuration.label.labelStyle(.iconOnly).font(.system(size: 19)).imageScale(.medium)
        .foregroundStyle(MailColors(scheme: scheme).primary)
        .frame(width: 48, height: 48).contentShape(Rectangle())
        .opacity(enabled ? configuration.isPressed ? 0.5 : 1 : 0.35)
        .dynamicTypeSize(.large)
    }
  }
#endif

/// Keeps the message a person reads in place while the messages above it change.
@Observable final class ReadingPlace {
  nonisolated static let content = "thread"
  var position = ScrollPosition()
  /// Leaves room below a short Thread to scroll as far down as the message in place needs.
  private(set) var floor: CGFloat = 0
  // The open message, until the person scrolls to another one.
  @ObservationIgnored var anchor: ThreadMessage.ID?
  @ObservationIgnored var scrolling = false {
    didSet { if !scrolling, floor > screen.maxY { floor = screen.maxY } }
  }
  @ObservationIgnored private var screen = CGRect.zero
  @ObservationIgnored private var thread: ArraySlice<ThreadMessage> = []
  // Where each body is. A message ends with its body.
  @ObservationIgnored private var bodies = [ThreadMessage.ID: CGRect]()

  func moved(_ id: ThreadMessage.ID, to body: CGRect) {
    let previous = bodies.updateValue(body, forKey: id)
    if let previous { hold(body.minY - previous.minY, in: id) }
  }

  func hold(_ distance: CGFloat, in message: ThreadMessage.ID) {
    guard message == anchor, distance != 0 else { return }
    screen.origin.y += distance
    floor = screen.maxY
    position.scrollTo(y: screen.minY)
  }

  func scrolled(to next: CGRect) {
    screen = next
    guard scrolling, !thread.isEmpty else { return }
    // The topmost message on the screen, unless its body is still to come and would push one that
    // is there already.
    // The messages end in order, so a long Thread takes no walk on every frame.
    var low = thread.startIndex, high = thread.endIndex - 1
    while low < high {
      let middle = (low + high) / 2
      if bodies[thread[middle].id]?.maxY ?? .infinity > next.minY {
        high = middle
      } else {
        low = middle + 1
      }
    }
    let visible = thread[low...].prefix { bodies[$0.id]?.minY ?? .infinity < next.maxY }
    anchor = (visible.first { $0.body != nil } ?? thread[low]).id
  }

  /// When the message in place leaves the Thread, the one after it takes over, or the one before.
  func follow(_ next: ArraySlice<ThreadMessage>) {
    let previous = thread.map(\.id), kept = Set(next.map(\.id))
    thread = next
    // The message must not keep its Thread, which holds images, after the reader closes.
    for message in next {
      message.viewport.hold = { [weak self, id = message.id] in self?.hold($0, in: id) }
    }
    bodies = bodies.filter { kept.contains($0.key) }
    guard let anchor, !kept.contains(anchor), let index = previous.firstIndex(of: anchor)
    else { return }
    self.anchor =
      previous[index...].first(where: kept.contains)
      ?? previous[..<index].last(where: kept.contains)
  }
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
      if let count {
        back.image = disk(count, traits: controller.traitCollection)
        if UIDevice.current.userInterfaceIdiom == .phone {
          back.setBackButtonBackgroundImage(
            TopBarGlass.shade(outset: UIEdgeInsets(top: 0, left: 9, bottom: 0, right: 14)),
            for: .normal, barMetrics: .default)
        }
      }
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
