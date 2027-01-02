#if os(iOS)
  import SwiftUI

  private let filterPopoverWidth: CGFloat = 420

  struct FilterControl: View {
    @Bindable var scene: MobileScene
    let compact: Bool
    /// The control starts the bar at the window's edge.
    let leads: Bool
    @Environment(\.colorScheme) private var scheme

    private var summary: String {
      let filter = scene.filter
      let count = [filter.unread, filter.today, !filter.excluded.isEmpty].count { $0 }
      if count > 1 { return scene.catalog.text("filters.several", count: count) }
      if !filter.excluded.isEmpty {
        let included = scene.filterMailboxes.count { !filter.excluded.contains($0.worker.scope) }
        return included == 0
          ? scene.catalog.text("filters.none")
          : scene.catalog.text("filters.mailboxes", count: included)
      }
      return scene.catalog.text(scene.filter.today ? "filters.today" : "filters.unread")
    }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let diameter: CGFloat = compact ? 48 : 46
      let activeSize: CGFloat = compact ? 36 : 32
      let wideSummary = scene.filtering && !compact
      HStack(spacing: 0) {
        Button {
          scene.filtering.toggle()
        } label: {
          Image(systemName: "line.3.horizontal.decrease").accessibilityHidden(true)
            .font(scene.filtering ? .body.weight(.medium) : .title3)
            .scaleEffect(x: 1, y: 1.2)
            .foregroundStyle(scene.filtering ? colors.accentOnFill : colors.primary)
            .frame(width: activeSize, height: activeSize)
            .background(scene.filtering ? colors.accent : .clear, in: Circle())
            .padding(.trailing, wideSummary ? 4 : 0)
            .frame(width: wideSummary ? 44 : diameter, height: diameter)
            .contentShape(Circle())
            // The symbol keeps its size at every text size, because its circle does.
            .dynamicTypeSize(.large)
        }
        .accessibilityLabel(scene.catalog.text("filters.filter"))
        .accessibilityAddTraits(scene.filtering ? .isSelected : [])
        if scene.filtering {
          Button {
            scene.editingFilters = true
          } label: {
            VStack(alignment: .leading, spacing: 0) {
              Text(scene.catalog.text("filters.filteredBy")).fontWeight(.semibold).foregroundStyle(
                colors.primary)
              HStack(spacing: 4) {
                Text(summary)
                Image(systemName: "chevron.down").font(.caption2).accessibilityHidden(true)
              }
            }
            .font(compact ? .caption : .footnote)
            .lineLimit(1).minimumScaleFactor(0.65)
            // The capsule cannot grow, so its text stops where two lines fill it.
            .dynamicTypeSize(...(compact ? DynamicTypeSize.xxxLarge : .xLarge))
            .padding(.leading, compact ? 2 : 0).padding(.trailing, compact ? 16 : 12)
            .frame(minHeight: diameter)
            .contentShape(Rectangle())
          }
          .accessibilityLabel(
            scene.catalog.text("filters.filteredByLabel", values: ["label": summary])
          )
          .accessibilityHint(scene.catalog.text("filters.openHint"))
          // Touching and holding the summary shows it large.
          .accessibilityShowsLargeContentViewer {
            Text(scene.catalog.text("filters.filteredByLabel", values: ["label": summary]))
          }
        }
      }
      .frame(minWidth: wideSummary ? 126 : nil, alignment: .leading)
      .background {
        Color.clear.frame(height: wideSummary ? 40 : diameter)
          .glassEffect(.regular.tint(colors.glassTint))
      }
      .background(alignment: .leading) {
        // The system centers its popover on the source. Align their leading edges beside the sidebar
        // or the window's edge.
        Color.clear
          .frame(
            width: wideSummary && (leads || scene.sidebarWidth > 0) ? filterPopoverWidth : nil,
            height: wideSummary ? 40 : diameter
          )
          .allowsHitTesting(false)
          .popover(isPresented: $scene.editingFilters) {
            FilterChoices(scene: scene, compact: compact, draft: scene.filter)
              .background { if !compact { ArrowlessPopover(above: true) } }
              .presentationCompactAdaptation(.sheet)
          }
      }
    }
  }

  extension View {
    /// Place the iPad popover directly above its source, without a toolbar gap.
    public func attachPopoverAboveSource(_ enabled: Bool) -> some View {
      background { if enabled { ArrowlessPopover(above: true, gap: 0) } }
    }
  }

  // SwiftUI exposes the arrow edge but cannot hide the arrow. As in the Expo popover,
  // UIKit centers an arrowless presentation on its source rect beside the toolbar.
  struct ArrowlessPopover: UIViewControllerRepresentable {
    /// Nil takes the side of the source with more room in the window.
    let above: Bool?
    var gap: CGFloat = 13
    /// Stands at the source's left or right instead, where the window has more room.
    var beside = false
    /// How far right of the source's left edge it starts. Nil centers it on the source.
    var inset: CGFloat?
    var reader: UIView?
    func makeUIViewController(context: Context) -> PlacementController {
      let controller = PlacementController()
      controller.gap = gap
      controller.beside = beside
      controller.inset = inset
      controller.reader = reader
      controller.above = above
      return controller
    }
    func updateUIViewController(_ controller: PlacementController, context: Context) {
      controller.gap = gap
      controller.reader = reader
      controller.above = above
    }

    final class PlacementController: UIViewController {
      var gap: CGFloat = 13
      var beside = false
      var inset: CGFloat?
      weak var reader: UIView?
      var above: Bool? = true {
        didSet {
          guard above != oldValue, let popover = parent?.popoverPresentationController else {
            return
          }
          place(popover)
        }
      }
      private var observations: [NSKeyValueObservation] = []
      private var anchor = CGRect.null
      private var placed = CGRect.null
      private var placing = false
      private weak var toolbarItem: UIBarButtonItem?

      override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        var host: UIViewController = self
        while let parent = host.parent { host = parent }
        guard let popover = host.popoverPresentationController else { return }
        (host as? UIHostingController<AnyView>)?.safeAreaRegions = []
        place(popover)
        // SwiftUI resets the source when the split changes. The content can resize independently.
        observations = [
          host.observe(\.preferredContentSize) { [weak self, weak popover] _, _ in
            MainActor.assumeIsolated { if let popover { self?.place(popover) } }
          },
          popover.observe(\.sourceRect) { [weak self] popover, _ in
            MainActor.assumeIsolated { self?.place(popover) }
          },
        ]
      }

      override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        if reader != nil, let popover = parent?.popoverPresentationController {
          place(popover)
        }
      }

      private func place(_ popover: UIPopoverPresentationController) {
        guard !placing else { return }
        placing = true
        defer { placing = false }
        // SwiftUI promotes toolbar menus to bar items. UIKit ignores sourceRect for these.
        if let item = (popover.sourceItem as? UIBarButtonItem) ?? toolbarItem,
          let reader, reader.window != nil,
          let frame = item.frame(in: reader), !frame.isEmpty
        {
          toolbarItem = item
          anchor = frame
          if popover.sourceItem != nil {
            popover.sourceItem = nil
            popover.sourceView = reader
          }
        } else if popover.sourceRect != placed {
          anchor = popover.sourceRect
        }
        let size = popover.presentedViewController.preferredContentSize
        let height = size.height
        guard !anchor.isNull, height > 0 else { return }
        let source = popover.sourceView
        let middle = source?.convert(anchor, to: nil).midY ?? 0
        let above = above ?? (middle > (source?.window?.bounds.midY ?? 0))
        let window = source?.convert(anchor, to: nil).midX ?? 0
        let leading = window > (source?.window?.bounds.midX ?? 0)
        var rect = CGRect(origin: anchor.origin, size: CGSize(width: anchor.width, height: height))
        if beside {
          rect.size.width = size.width
          rect.origin.x = leading ? anchor.minX - gap - size.width : anchor.maxX + gap
          // The frames draw a week's details this much below the middle of their event.
          rect.origin.y = anchor.midY - height / 2 + 13.5
        } else {
          rect.origin.y = above ? anchor.minY - gap - height : anchor.maxY + gap
          if let inset {
            rect.origin.x += inset
            rect.size.width = size.width
          }
        }
        guard rect != popover.sourceRect || !popover.permittedArrowDirections.isEmpty else {
          return
        }
        popover.permittedArrowDirections = []
        popover.sourceRect = rect
        placed = popover.sourceRect
        // UIKit then leaves the content as narrow as it was beside an arrow at its left or right.
        let content = popover.presentedViewController.view
        DispatchQueue.main.async {
          guard let content, let width = content.superview?.bounds.width else { return }
          content.frame = CGRect(
            x: 0, y: content.frame.minY, width: width, height: content.frame.height)
        }
      }
    }
  }

  private struct FilterChoices: View {
    let scene: MobileScene
    let compact: Bool
    @State private var draft: InboxFilter
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size
    /// The icon column grows with its label, so a large symbol does not cover the text.
    @ScaledMetric(relativeTo: .body) private var icon: CGFloat = 20

    init(scene: MobileScene, compact: Bool, draft: InboxFilter) {
      self.scene = scene
      self.compact = compact
      _draft = State(initialValue: draft)
    }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let catalog = scene.catalog
      let inset: CGFloat = compact ? 16 : 14
      let corner: CGFloat = compact ? 20 : 10
      VStack(spacing: 0) {
        Text(catalog.text("filters.title")).font(.headline).accessibilityAddTraits(.isHeader)
          .frame(maxWidth: .infinity, minHeight: 44)
          .overlay(alignment: .trailing) {
            Button {
              scene.applyFilter(draft)
            } label: {
              Image(systemName: "checkmark").foregroundStyle(colors.accentOnFill)
                .frame(width: 44, height: 44).background(colors.accent, in: Circle())
            }.accessibilityLabel(catalog.text("filters.apply"))
          }
        ScrollView {
          VStack(alignment: .leading, spacing: compact ? 10 : 8) {
            let mailboxes = scene.filterMailboxes
            if mailboxes.count > 1 {
              Text(catalog.text("filters.includeFrom")).font(
                (compact ? Font.footnote : .subheadline).weight(.semibold)
              )
              .foregroundStyle(colors.secondary).padding(.horizontal, inset).padding(
                .top, compact ? 25 : 15)
              VStack(spacing: 0) {
                ForEach(mailboxes, id: \.worker.scope) { mailbox in
                  let scope = mailbox.worker.scope
                  let included = !draft.excluded.contains(scope)
                  if scope != mailboxes.first?.worker.scope {
                    colors.separator.frame(height: 1)
                  }
                  Button {
                    if included {
                      draft.excluded.insert(scope)
                    } else {
                      draft.excluded.remove(scope)
                    }
                  } label: {
                    HStack(spacing: compact ? 12 : 9) {
                      Image(systemName: "tray").foregroundStyle(colors.ink).frame(width: icon)
                        .accessibilityHidden(true)
                      Text(size.isAccessibilitySize ? mailbox.address.wrappable : mailbox.address)
                        .lineLimit(size.isAccessibilitySize ? nil : 1)
                        .truncationMode(.middle)
                      Spacer()
                      if included {
                        Image(systemName: "checkmark").accessibilityHidden(true).foregroundStyle(
                          colors.ink)
                      }
                    }.padding(.horizontal, inset).frame(minHeight: compact ? 48 : 47).contentShape(
                      Rectangle())
                  }
                  .accessibilityAddTraits(included ? .isSelected : [])
                }
              }.background(colors.filterRow, in: .rect(cornerRadius: corner))
            }
            Text(catalog.text("filters.include")).font(
              (compact ? Font.footnote : .subheadline).weight(.semibold)
            )
            .foregroundStyle(colors.secondary).padding(.horizontal, inset)
            .padding(.top, mailboxes.count > 1 ? (compact ? 18 : 9) : 24)
            Button {
              draft.unread.toggle()
            } label: {
              HStack(spacing: compact ? 12 : 9) {
                Image(systemName: "envelope.badge").foregroundStyle(colors.ink)
                  .font(.body).imageScale(compact ? .medium : .small).frame(width: icon)
                  .accessibilityHidden(true)
                Text(catalog.text("filters.unread"))
                Spacer()
                if draft.unread {
                  Image(systemName: "checkmark").accessibilityHidden(true).foregroundStyle(
                    colors.ink)
                }
              }.padding(.horizontal, inset).frame(minHeight: compact ? 48 : 47).contentShape(
                Rectangle())
            }
            .background(colors.filterRow, in: .rect(cornerRadius: corner))
            .accessibilityAddTraits(draft.unread ? .isSelected : [])
            Toggle(isOn: $draft.today) {
              HStack(spacing: compact ? 12 : 9) {
                Image(systemName: "calendar").foregroundStyle(colors.ink)
                  .font(compact ? .body : .system(size: 18)).frame(width: icon).accessibilityHidden(
                    true)
                Text(catalog.text("filters.onlyToday"))
              }
            }
            .padding(.horizontal, inset).frame(minHeight: compact ? 57 : 55)
            .background(colors.filterRow, in: .rect(cornerRadius: corner))
          }
        }.fixedSize(horizontal: false, vertical: !compact)
      }
      .buttonStyle(.plain).foregroundStyle(colors.primary)
      .padding(.horizontal, 16).padding(.top, compact ? 14 : 20).padding(.bottom, compact ? 16 : 11)
      .frame(width: compact ? nil : filterPopoverWidth)
      .background(colors.filterSheet.ignoresSafeArea())
    }
  }
#endif
