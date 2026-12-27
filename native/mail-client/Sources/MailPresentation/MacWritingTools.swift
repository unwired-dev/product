#if os(macOS)
  import MailDomain
  import MailEngine
  import SwiftUI

  /// The format bar's Writing tools menu, and the Generate a Draft prompt it opens below itself.
  struct MacWritingTools: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    let focusBody: () -> Void
    @State private var anchor = NSView()
    @State private var menu: MacWritingMenu?
    @State private var choosing = false
    @Environment(\.colorScheme) private var scheme

    private func open() {
      guard let root = menu?.build(catalog: catalog, scheme: scheme) else { return }
      choosing = true
      defer { choosing = false }
      // The frame ends the menu 4pt after the button and 4pt below it. AppKit draws it 5pt above
      // this point.
      root.popUp(
        positioning: nil, at: NSPoint(x: anchor.bounds.maxX + 4 - root.size.width, y: -9),
        in: anchor)
    }

    var body: some View {
      let title = catalog.text("drafts.writingTools")
      let prompt = model.review.flatMap { $0.phase == .prompt ? $0 : nil }
      Button(action: open) { Image(systemName: "sparkles").accessibilityHidden(true) }
        .buttonStyle(MacBarStyle(on: false, size: 14, presenting: choosing || prompt != nil))
        .help(title)
        .background { MenuAnchor(view: anchor) }
        .background {
          MacPromptPopover(
            model: model, catalog: catalog, review: prompt, focusBody: focusBody)
        }
        // VoiceOver announces a control that opens a menu, not a plain button.
        .accessibilityRepresentation {
          Menu(title) {
          } primaryAction: {
            open()
          }
        }
        .task(id: ObjectIdentifier(model)) { menu = MacWritingMenu(model: model) }
    }
  }

  /// The items keep only a weak reference to this target, so its owner outlives an open menu.
  final class MacWritingMenu: NSObject {
    private let model: ComposerModel
    private var catalog: InterfaceCatalog?
    private var submenu = NSMenu()
    /// Nil while they load. Empty when this device has none.
    private var languages: Result<[TranslationLanguage], any Error>?
    private(set) var loading: Task<Void, Never>?

    init(model: ComposerModel) {
      self.model = model
      super.init()
      load(retried: false)
    }

    private func load(retried: Bool) {
      languages = nil
      loading = Task { [weak self, assistance = model.assistance] in
        let loaded: Result<[TranslationLanguage], any Error>
        do { loaded = .success(try await assistance?.availableLanguages() ?? []) } catch {
          loaded = .failure(error)
        }
        guard let self else { return }
        languages = loaded
        // The submenu can already be open.
        list()
        if retried, case .failure = loaded, let catalog {
          AccessibilityNotification.Announcement(catalog.text("translation.languagesFailed")).post()
        }
      }
    }

    func build(catalog: InterfaceCatalog, scheme: ColorScheme) -> NSMenu {
      self.catalog = catalog
      submenu = NSMenu()
      submenu.autoenablesItems = false
      submenu.minimumWidth = 190
      list()
      let root = NSMenu()
      root.autoenablesItems = false
      root.minimumWidth = 230
      for group in WritingCommand.groups {
        if root.numberOfItems > 0 { root.addItem(.separator()) }
        for command in group where command != .reply || model.offersReply {
          let translates = command == .translate
          let item = add(
            translates ? catalog.text("translation.translateTo") : command.title(catalog),
            to: root, choosing: command)
          item.image = NSImage(
            systemSymbolName: command.symbol(in: scheme), accessibilityDescription: nil)
          item.preferredImageVisibility = .visible
          item.isEnabled = model.allows(command)
          if translates { item.submenu = submenu }
        }
      }
      return root
    }

    private func list() {
      guard let catalog else { return }
      submenu.removeAllItems()
      func note(_ key: String) {
        add(catalog.text(key), to: submenu, choosing: nil).isEnabled = false
      }
      switch languages {
      case nil: note("translation.loading")
      case .success(let languages):
        if languages.isEmpty { note("translation.noLanguages") }
        for language in languages.sorted(using: KeyPathComparator(\.name)) {
          add(language.name, to: submenu, choosing: language)
        }
      case .failure:
        note("translation.languagesFailed")
        let retry = add(catalog.text("translation.tryAgain"), to: submenu, choosing: nil)
        retry.action = #selector(reload)
        retry.setAccessibilityLabel(catalog.text("translation.tryAgainLabel"))
      }
    }

    @objc private func reload() { load(retried: true) }

    @discardableResult
    private func add(_ title: String, to menu: NSMenu, choosing choice: Any?) -> NSMenuItem {
      let item = menu.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = choice
      // The frame's rows are 28pt, AppKit's 24pt.
      let line = NSMutableParagraphStyle()
      line.minimumLineHeight = 22
      // The frame starts a language where its check column would end. A menu of only plain rows
      // has none.
      if menu === submenu { line.firstLineHeadIndent = 12 }
      item.attributedTitle = NSAttributedString(
        string: title,
        attributes: [
          .font: NSFont.menuFont(ofSize: 13), .paragraphStyle: line, .baselineOffset: 3,
        ])
      return item
    }

    @objc private func choose(_ item: NSMenuItem) {
      switch item.representedObject {
      case let command as WritingCommand: model.write(command)
      case let language as TranslationLanguage: model.translate(to: language)
      default: break
      }
    }
  }

  /// SwiftUI's popover on the Mac always draws an arrow, which the frames do not.
  private struct MacPromptPopover: NSViewRepresentable {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    let review: AssistanceSession.Review?
    let focusBody: () -> Void

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.show(self) }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.popover?.close() }

    final class Anchor: NSView, NSPopoverDelegate {
      private static let width: CGFloat = 360
      private let edge = NSView()
      private(set) var popover: NSPopover?
      private var shown: MacPromptPopover?

      override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(edge)
      }
      required init?(coder: NSCoder) { nil }

      func show(_ prompt: MacPromptPopover) {
        guard shown?.review?.id != prompt.review?.id else { return }
        popover?.close()
        guard let review = prompt.review, window != nil else { return }
        let next = NSPopover()
        let content = NSHostingController(
          rootView: MacGeneratePrompt(model: prompt.model, catalog: prompt.catalog, review: review))
        // A resize would place the popover again and bring the arrow back.
        content.sizingOptions = []
        next.contentViewController = content
        next.contentSize = content.sizeThatFits(in: NSSize(width: Self.width, height: 600))
        next.behavior = .transient
        next.delegate = self
        popover = next
        shown = prompt
        // The frame ends the prompt 4pt after the button and opens it 6pt below. AppKit leaves 11pt.
        edge.frame = NSRect(
          x: bounds.maxX + 4 - Self.width, y: isFlipped ? bounds.maxY - 5 : 5, width: Self.width,
          height: 1)
        next.show(relativeTo: edge.bounds, of: edge, preferredEdge: .minY)
        // Without a rect to point at, the popover drops its arrow and stays where it opened.
        next.positioningRect = .zero
        content.view.window?.setAccessibilityLabel(
          prompt.catalog.text("assistance.generatePromptTitle"))
      }

      func popoverDidClose(_ notification: Notification) {
        guard notification.object as? NSPopover === popover, let shown else { return }
        popover = nil
        self.shown = nil
        // Escape or a click elsewhere closes only the popover. The prompt is never kept.
        if let review = shown.review { shown.model.respond(to: review, with: .close) }
        shown.focusBody()
      }
    }
  }

  private struct MacGeneratePrompt: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    let review: AssistanceSession.Review
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    private func close() { model.respond(to: review, with: .close) }
    private func generate() {
      guard hasVisibleText(text) else { return }
      model.assistance?.continueDraft(model.draft, from: review, prompt: text)
    }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      VStack(alignment: .leading, spacing: 9) {
        HStack(spacing: MailSpacing.s) {
          Image(systemName: "sparkles").font(.system(size: 11)).accessibilityHidden(true)
            .foregroundStyle(scheme == .light ? colors.ink : colors.primary)
          Text(catalog.text("assistance.generatePromptTitle")).fontWeight(.semibold)
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
          Button(action: close) {
            Image(systemName: "xmark").font(.system(size: 9)).frame(width: 22, height: 22)
              .background(
                scheme == .light ? .black.opacity(0.06) : .white.opacity(0.1), in: .circle)
          }
          .buttonStyle(.plain).accessibilityLabel(catalog.text("assistance.closeGenerate"))
          .help(catalog.text("assistance.closeGenerate"))
        }
        TextField(
          catalog.text("assistance.generatePromptLabel"), text: $text,
          prompt: Text(catalog.text("assistance.generatePrompt")).foregroundStyle(colors.secondary),
          axis: .vertical
        )
        .accessibilityLabel(catalog.text("assistance.generatePromptLabel"))
        .textFieldStyle(.plain).lineLimit(2, reservesSpace: true).font(.callout)
        .focused($focused).onSubmit(generate)
        Button(action: generate) { Text(catalog.text("assistance.generateAction")).font(.callout) }
          .buttonStyle(MacFilledStyle(tone: .primary)).disabled(!hasVisibleText(text))
          .frame(maxWidth: .infinity, alignment: .trailing)
      }
      .font(.body).foregroundStyle(colors.primary)
      .padding(.horizontal, MailSpacing.l).padding(.top, 14).padding(.bottom, 10).frame(width: 360)
      .background(colors.panel)
      .onExitCommand(perform: close)
      .onAppear { focused = true }
    }
  }
#endif
