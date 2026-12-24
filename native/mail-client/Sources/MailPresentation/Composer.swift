import MailDomain
import MailEngine
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  public typealias ComposerTextView = NSTextView
#else
  public typealias ComposerTextView = UITextView
#endif

extension View {
  /// Install once on the window, outside branches that change with the size class. The app target
  /// supplies the platform presenters: `focus` makes the body's text view the first responder, and
  /// `sheetGuard` returns a view that sits in a presented sheet and calls `close` when a downward
  /// swipe tries to dismiss it.
  public func composer<Guard: View>(
    _ model: Binding<ComposerModel?>, readerWidth: CGFloat, catalog: InterfaceCatalog,
    focus: @escaping (ComposerTextView) -> Void,
    sheetGuard: @escaping (_ close: @escaping () -> Void) -> Guard
  ) -> some View {
    modifier(
      ComposerHost(
        model: model, readerWidth: readerWidth, catalog: catalog, focus: focus,
        sheetGuard: sheetGuard))
  }

  #if os(macOS)
    /// The Mac presents no composer as a sheet, so it needs no guard.
    public func composer(
      _ model: Binding<ComposerModel?>, readerWidth: CGFloat, catalog: InterfaceCatalog,
      focus: @escaping (ComposerTextView) -> Void
    ) -> some View {
      composer(model, readerWidth: readerWidth, catalog: catalog, focus: focus) { _ in EmptyView() }
    }
  #endif
}

/// The space the composer overlay fills, and the window's top inset above it.
nonisolated private struct ComposerArea: Equatable {
  var size = CGSize.zero
  var top: CGFloat = 0
}

private struct ComposerHost<Guard: View>: ViewModifier {
  @Binding var model: ComposerModel?
  let readerWidth: CGFloat
  let catalog: InterfaceCatalog
  let focus: (ComposerTextView) -> Void
  let sheetGuard: (@escaping () -> Void) -> Guard
  @State private var area = ComposerArea()
  @Environment(\.colorScheme) private var scheme
  #if os(iOS)
    @Environment(\.horizontalSizeClass) private var size
    var compact: Bool { size == .compact }
  #else
    var compact: Bool { false }
  #endif

  func body(content: Content) -> some View {
    // Measured before a composer opens, so that a dock never lays out at zero size.
    content.onGeometryChange(for: ComposerArea.self) {
      ComposerArea(size: $0.size, top: $0.safeAreaInsets.top)
    } action: {
      area = $0
    }
    .overlay {
      if let model, !model.sheet {
        let colors = MailColors(scheme: scheme)
        let placement = model.placement(compact: compact)
        let dock = placement == .dock
        let card = placement == .card
        #if os(macOS)
          // 70% of the whole window, which continues under the toolbar.
          let window = area.size.height + area.top
          let dockHeight = min(area.size.height, min(720, max(420, window * 0.7)))
        #else
          let dockHeight = min(720, area.size.height * 2 / 3)
        #endif
        ZStack {
          if card { colors.scrim.ignoresSafeArea().allowsHitTesting(false) }
          form(model, placement: placement)
            .id(model.id)
            .frame(
              width: dock ? min(readerWidth, area.size.width) : nil,
              height: dock ? dockHeight : nil
            )
            .frame(maxWidth: card ? 874 : nil)
            .clipShape(.rect(cornerRadius: card ? MailRadius.window * MailScale.ipadList : 0))
            #if os(iOS)
              .overlay {
                if card {
                  RoundedRectangle(cornerRadius: MailRadius.window * MailScale.ipadList)
                  .strokeBorder(colors.rule, lineWidth: MailScale.ipadList)
                  .allowsHitTesting(false)
                }
              }
            #endif
            .shadow(color: colors.cardShadow.opacity(card ? 1 : 0), radius: 80.5, y: 25.3)
            #if os(macOS)
              .overlay(alignment: .top) {
                colors.rule.frame(height: dock ? 1 : 0)
              }
              .shadow(color: colors.dockShadow.opacity(dock ? 1 : 0), radius: 5, y: -2)
            #endif
            .padding(.top, card ? 30 : 0).padding(.bottom, card ? 36 : 0)
            .frame(
              maxWidth: .infinity, maxHeight: .infinity, alignment: dock ? .bottomTrailing : .center
            )
        }
        #if os(iOS)
          .ignoresSafeArea(.container, edges: card ? .bottom : [])
        #else
          // The window's title bar holds the composer's header.
          .ignoresSafeArea(.container, edges: placement == .window ? .top : [])
        #endif
      }
    }
    // Read-only on purpose: the sheet closes only when its composer closes. Swipes take the
    // guard's Close check, and `closed` then clears the model, which dismisses the sheet.
    .sheet(item: Binding(get: { model?.sheet == true ? model : nil }, set: { _ in })) { item in
      form(item, placement: .sheet)
        .interactiveDismissDisabled()
        // Downward swipes must pass the same final-edit check as the Close button.
        .background(sheetGuard { [weak item] in Task { await item?.perform(.close) } })
    }
    .onChange(of: model?.closed) { if model?.closed == true { model = nil } }
  }

  private func form(_ model: ComposerModel, placement: ComposerModel.Placement) -> some View {
    #if os(macOS)
      MacComposeForm(model: model, catalog: catalog, placement: placement, focus: focus)
    #else
      ComposeForm(model: model, catalog: catalog, placement: placement, focus: focus)
    #endif
  }
}

extension String {
  /// An address that wraps after "@" and "." instead of taking a hyphen it does not have.
  var wrappable: String { replacing("@", with: "@\u{200B}").replacing(".", with: ".\u{200B}") }
  /// A file name that wraps between any two characters instead of taking a hyphen.
  var breakable: String { map(String.init).joined(separator: "\u{200B}") }
}

/// The text after a field's recipients. `TextField` keeps showing what was typed when the value
/// changes inside its setter, so it edits a copy, which takes the model's text an update later.
struct RecipientEntry: View {
  let name: String
  let role: Draft.Field
  let model: ComposerModel
  let prompt: Text
  @FocusState.Binding var field: Draft.Field?
  @State private var text = ""
  @State private var taken = ""
  private var entry: String { model.draft[entry: role] }

  var body: some View {
    TextField(
      name,
      text: Binding(
        get: { text },
        // The end of editing writes the shown text back, which may be older than the Draft's.
        set: { if $0 != text { enter($0) } }),
      prompt: prompt
    )
    .focused($field, equals: role)
    .onChange(of: [text, entry], initial: true) {
      text = entry
      taken = ""
    }
    .onSubmit {
      // Return ends editing on iPhone and iPad. After an address, the next one may follow.
      if !entry.isEmpty { field = role }
      enter(text, finish: true)
      // The next key replaces the text on Mac, and waits for the focus on iPhone and iPad.
      taken = ""
    }
  }

  private func enter(_ shown: String, finish: Bool = false) {
    // Until the view updates, the shown text still starts with what became recipients.
    let new = shown.hasPrefix(taken) ? String(shown.dropFirst(taken.count)) : shown
    text = shown
    if model.enter(new, in: role, finish: finish), new.hasSuffix(entry) {
      taken = String(shown.dropLast(entry.count))
    }
  }
}

/// What the body leads into: the signature, the offer to replace it, and the quoted message.
struct ComposerSignature: View {
  let model: ComposerModel
  let catalog: InterfaceCatalog
  @State private var quoted = false
  private var draft: Draft { model.draft }
  private func label(_ name: String) -> String { catalog.text("drafts." + name) }

  var body: some View {
    if let signature = draft.signature {
      Label(
        draft.signatureEdit == .unedited
          ? catalog.text("signatures.signature", values: ["address": draft.from])
          : label("signature.edited"),
        systemImage: "signature"
      ).font(.caption).foregroundStyle(.secondary)
      TextField(
        label("signature.edited"),
        text: Binding(
          get: { signature.text },
          set: { text in
            model.edit {
              $0.signature =
                text.allSatisfy(\.isWhitespace) ? nil : try signature.editing(text)
              if $0.signatureEdit != .kept { $0.signatureEdit = .edited }
            }
          }), axis: .vertical)
    }
    if model.signatureUnavailable {
      Text(label("signature.unreadable"))
      Button(catalog.text("common.retry")) { model.retrySignature() }
        .accessibilityLabel(label("signature.retryLabel"))
    }
    if let offer = model.offered {
      Text(label("signature.kept"))
      Button(label(offer.signature == nil ? "signature.remove" : "signature.replace")) {
        model.answerSignature(replace: true)
      }
      Button(label("signature.keep")) { model.answerSignature(replace: false) }
    }
    if let quote = draft.quoted {
      DisclosureGroup(
        label(quoted ? "response.hideQuoted" : "response.showQuoted"), isExpanded: $quoted
      ) {
        Text(verbatim: quote.text).foregroundStyle(.secondary)
      }
    }
  }
}

/// Why the last command did not finish, with the way to try it again.
struct ComposerNotice: View {
  let model: ComposerModel
  let catalog: InterfaceCatalog
  private func label(_ name: String) -> String { catalog.text("drafts." + name) }
  private func perform(_ action: ComposerModel.Action) { Task { await model.perform(action) } }

  var body: some View {
    if let problem = model.notice {
      Text(problem.reason(catalog)).foregroundStyle(.secondary)
      switch problem {
      case .save(.discard):
        Button(label("retryDiscard"), role: .destructive) { perform(.discard) }
      case .save(.save): Button(label("saveDraft")) { Task { await model.retrySave() } }
      case .save(.close), .moved: Button(label("close")) { perform(.close) }
      default: EmptyView()
      }
    }
  }
}

extension ComposerModel.Problem {
  func reason(_ catalog: InterfaceCatalog) -> String {
    func label(_ name: String) -> String { catalog.text("drafts." + name) }
    return switch self {
    case .recipient: label("invalidRecipients")
    case .missing: label("recipient.required")
    case .address: label("sendRefused.addresses")
    case .attachment: label("sendRefused.assets")
    case .sender: label("sendRefused.sender")
    case .sentFolder: label("sendRefused.sent-folder")
    case .editor: label("save.failed")
    case .save(.discard): label("discardBlocked")
    case .moved: label("sendRefused.conflict")
    case .send, .save(.send): label("sendRefused.storage")
    case .save: label("saveBlocked")
    }
  }
}

#if os(iOS)
  private struct SheetCommands: ViewModifier {
    let scene: MobileScene?
    let sheet: Bool
    func body(content: Content) -> some View {
      if sheet, let scene { content.commandsOverlay(scene, sheet: true) } else { content }
    }
  }

  private struct ComposeForm: View {
    @Bindable var model: ComposerModel
    let catalog: InterfaceCatalog
    let placement: ComposerModel.Placement
    let focus: (ComposerTextView) -> Void
    @Environment(MobileScene.self) private var mobile: MobileScene?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var field: Draft.Field?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var promptText = ""
    @State private var scroll = ScrollPosition(edge: .top)

    private var regular: Bool { mobile?.compact == false && placement != .sheet }
    private var review: AssistanceSession.Review? {
      guard let review = model.review, review.phase != .prompt else { return nil }
      return review
    }

    private var reviewInset: CGFloat {
      guard let review else { return MailSpacing.m }
      if regular { return 23 }
      if case .preview(let preview) = review.phase, preview.details?.changes.isEmpty == false {
        return MailSpacing.s
      }
      return MailSpacing.m
    }

    private func reviewChanged() {
      guard let review else { return }
      switch review.phase {
      case .working, .prompt: break
      case .preview:
        AccessibilityNotification.Announcement(review.marker(catalog)).post()
      default:
        AccessibilityNotification.Announcement(review.message(catalog)).post()
      }
      if review.phase != .dropped { scroll.scrollTo(edge: .top) }
    }

    private var draft: Draft { model.draft }
    private var title: String { model.title(in: placement, catalog: catalog) }
    private func label(_ name: String) -> String { catalog.text("drafts." + name) }
    /// Addresses and file names wrap at the accessibility sizes instead of truncating.
    private var lines: Int? { typeSize.isAccessibilitySize ? nil : 1 }
    private func perform(_ action: ComposerModel.Action) { Task { await model.perform(action) } }

    private var close: some View {
      Button(label("close"), systemImage: "xmark") { perform(.close) }
        .buttonStyle(.glass)
        .confirmationDialog(label("saveQuestion"), isPresented: question) {
          Button(label("deleteDraft"), role: .destructive) { perform(.discard) }
          Button(label("saveDraft")) { perform(.save) }
          Button(label("keepEditing"), role: .cancel) { model.keepEditing() }
        }
    }

    private var writingTools: some View {
      WritingTools(model: model, catalog: catalog, promptText: $promptText, regular: regular)
    }

    @ViewBuilder private var tools: some View {
      if regular { writingTools }
      Button(label("assets.attachFile"), systemImage: "paperclip") { model.picking = true }
      Menu(label("actions"), systemImage: "ellipsis") {
        if !model.templates.isEmpty || model.shelf?.unavailable == true {
          Menu(label("templates.menu")) {
            if let shelf = model.shelf, shelf.unavailable {
              Section(label("templates.unavailable")) {
                Button(label("templates.tryAgain")) { Task { await shelf.load() } }
              }
            }
            ForEach(model.templates) { template in
              Button(template.name) { model.insert(template) }
            }
          }
        }
        Button(label("discard"), role: .destructive) { model.confirmingDiscard = true }
      }
      if placement != .sheet {
        Button(
          label(model.expanded ? "collapse" : "expand"),
          systemImage: model.expanded
            ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        ) { model.expanded.toggle() }
      }
    }

    private var standardHeader: some View {
      HStack {
        if placement != .window { close }
        if typeSize.isAccessibilitySize {
          // The controls leave no room for a title that grows. Like a system bar's, it keeps its
          // size, and touching and holding it shows it large.
          Text(title).font(.headline).lineLimit(2).minimumScaleFactor(0.65)
            .dynamicTypeSize(.large)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityShowsLargeContentViewer()
        } else {
          Text(title).font(.headline).lineLimit(1)
          Spacer()
        }
        if placement == .window { sender }
        tools
        send
      }
      .labelStyle(.iconOnly).padding(MailSpacing.m)
    }

    private struct CardTool: LabelStyle {
      func makeBody(configuration: Configuration) -> some View {
        Label(configuration).labelStyle(.iconOnly)
          .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
      }
    }

    /// At the accessibility sizes the card's header row has no room for a wrapped address, so
    /// From takes a fixed row of its own beneath it (ADR 0057, #2882). The card's menu keeps a
    /// one-line height, so the text sizes the row and an invisible menu over it opens the choices.
    private var cardFrom: some View {
      let colors = MailColors(scheme: scheme)
      return VStack(alignment: .leading) {
        Text(label("fromLabel")).foregroundStyle(colors.secondary)
        Text(draft.from.wrappable).foregroundStyle(colors.primary)
      }
      .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
      .padding(.horizontal, MailSpacing.xxl).padding(.vertical, 6)
      .accessibilityHidden(true)
      .overlay { senderMenu(card: true, cover: true).buttonStyle(.plain) }
    }

    private func cardHeader(_ scene: MobileScene) -> some View {
      let colors = MailColors(scheme: scheme)
      return VStack(spacing: 0) {
        HStack(spacing: 11.5) {
          // At the accessibility sizes the glass circle outgrows 40×44, so the row grows with it.
          close.labelStyle(.iconOnly).buttonBorderShape(.circle).controlSize(.large).frame(
            width: typeSize.isAccessibilitySize ? nil : 40,
            height: typeSize.isAccessibilitySize ? nil : 44)
          Text(title).fontWeight(.semibold).foregroundStyle(colors.primary).lineLimit(1)
            .frame(maxWidth: .infinity)
          CommandInput(scene: scene, composer: true).frame(width: 200)
          if !typeSize.isAccessibilitySize {
            senderMenu(card: true).buttonStyle(.plain).frame(maxWidth: 247.7).layoutPriority(1)
          }
          sendButton {
            Text(label("send")).fontWeight(.semibold).foregroundStyle(colors.accentOnFill)
              .padding(.horizontal, typeSize.isAccessibilitySize ? MailSpacing.m : 0)
              .frame(minWidth: 65.6, minHeight: 32.2)
              .background(colors.accent, in: .rect(cornerRadius: MailRadius.control))
              .frame(minHeight: 44).contentShape(Rectangle())
          }.buttonStyle(.plain).opacity(model.sendProblem == nil ? 1 : 0.5)
        }
        .font(.subheadline)
        .padding(.leading, MailSpacing.xxl).padding(.trailing, 17)
        .padding(.top, 6).frame(minHeight: 64)
        colors.rule.frame(height: 1)
        if typeSize.isAccessibilitySize {
          cardFrom
          colors.rule.frame(height: 1)
        }
        HStack(spacing: 0) {
          Spacer()
          tools
        }
        .labelStyle(CardTool()).buttonStyle(.plain).padding(.horizontal, 17)
        .frame(minHeight: 44)
      }
      // A short card (landscape, keyboard up) takes the space from the fields, which scroll.
      .fixedSize(horizontal: false, vertical: typeSize.isAccessibilitySize)
    }

    var body: some View {
      VStack(spacing: 0) {
        if let mobile, !mobile.compact, placement == .card || placement == .full {
          cardHeader(mobile)
        } else {
          standardHeader
          HStack {
            sender
            Spacer()
            if let mobile, UIDevice.current.userInterfaceIdiom == .pad {
              CommandInput(scene: mobile)
            }
          }.padding(.horizontal).frame(minHeight: 44)
            .offset(
              y: mobile?.compact == true && UIDevice.current.userInterfaceIdiom == .pad ? 3 : 0)
        }
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
            if !draft.body.supportsNativeEditing {
              Text(label("unsupportedBody"))
            }
            if let review {
              DraftReview(model: model, review: review, catalog: catalog, regular: regular)
                .transition(.opacity)
            }
            NativeBody(editor: model.editor, label: label("body"))
              .anchorPreference(key: BodyAnchor.self, value: .bounds) { $0 }
              .frame(minHeight: 100)
            ComposerSignature(model: model, catalog: catalog)
            ForEach(draft.attachments ?? [], id: \.id) { file in
              HStack {
                Label(
                  typeSize.isAccessibilitySize ? file.name.breakable : file.name,
                  systemImage: "paperclip"
                ).lineLimit(lines)
                if file.state != .complete {
                  Text(
                    label(
                      file.state == .importing
                        ? "assets.status.importing" : "assets.status.notAdded")
                  )
                }
                Spacer()
                Button(
                  catalog.text("drafts.assets.removeLabel", values: ["name": file.name]),
                  systemImage: "xmark"
                ) {
                  model.remove(file)
                }.labelStyle(.iconOnly)
              }
            }
            ComposerNotice(model: model, catalog: catalog)
            Divider()
            TextField(
              label("subject"),
              text: Binding(
                get: { draft.subject },
                set: { text in
                  model.edit { $0.subject = text }
                })
            ).frame(minHeight: rowHeight)
            ForEach(Draft.Field.allCases, id: \.self) { role in
              if role == .to || model.copies { recipients(role) }
            }
            if model.needsRecipient {
              Text(label("recipient.required")).foregroundStyle(.secondary)
            }
          }
          .textFieldStyle(.plain)
          .padding(.horizontal, regular && review != nil ? 38 : MailSpacing.xl)
          .padding(.top, reviewInset)
          .padding(.bottom, MailSpacing.m)
          .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: review?.id)
        }
        .safeAreaInset(edge: .bottom, alignment: .trailing, spacing: 0) {
          if !regular, model.slash == nil,
            review == nil || (review?.phase == .applied && model.editingBody),
            model.offersWriting
          {
            writingTools.buttonStyle(.glass).buttonBorderShape(.circle)
              .padding(.trailing, MailSpacing.xl).padding(.vertical, MailSpacing.s)
          }
        }
        .scrollPosition($scroll)
        .onChange(of: model.review?.phase == .prompt) {
          if model.review?.phase != .prompt { promptText = "" }
        }
        .onChange(of: review?.id) { reviewChanged() }
        .overlayPreferenceValue(BodyAnchor.self) { anchor in
          if let anchor, let menu = model.slash, !model.busy, !model.question {
            GeometryReader { proxy in
              SlashPanel(
                model: model, catalog: catalog, menu: menu, origin: proxy[anchor].origin,
                size: proxy.size)
            }
          }
        }
      }
      .disabled(model.busy)
      .background(MailColors(scheme: scheme).content)
      .tint(MailColors(scheme: scheme).primary)
      .modifier(SheetCommands(scene: mobile, sheet: placement == .sheet))
      .onAppear {
        focus(model.editor.view)
      }
      .onChange(of: field) { previous, _ in
        if let previous { model.enter(draft[entry: previous], in: previous, finish: true) }
      }
      .confirmationDialog(label("discardConfirm"), isPresented: $model.confirmingDiscard) {
        Button(label("discardDraft"), role: .destructive) { perform(.discard) }
      }
      .fileImporter(isPresented: $model.picking, allowedContentTypes: [.data]) { result in
        Task { await model.imported(result) }
      }
    }

    private var question: Binding<Bool> {
      Binding(get: { model.question }, set: { if !$0 { model.dismissQuestion() } })
    }

    private var rowHeight: CGFloat {
      44
    }

    private func recipients(_ role: Draft.Field) -> some View {
      let name = label("fields." + role.rawValue.lowercased())
      let large = typeSize.isAccessibilitySize
      return VStack(alignment: .leading) {
        Divider()
        ForEach(draft[keyPath: role.recipients], id: \.address) { person in
          Button {
            model.edit { $0[keyPath: role.recipients].removeAll { $0 == person } }
          } label: {
            Label {
              // Without a language, a part of an address longer than the line takes no hyphen.
              Text(person.name ?? (large ? person.address.wrappable : person.address))
                .typesettingLanguage(
                  .init(identifier: "zxx"), isEnabled: large && person.name == nil)
            } icon: {
              Image(systemName: "xmark.circle")
            }
          }
          .accessibilityLabel(
            catalog.text(
              "drafts.recipientLabel",
              values: [
                "field": name,
                "recipient": person.name.map {
                  catalog.text(
                    "drafts.namedAddress", values: ["name": $0, "address": person.address])
                } ?? person.address,
              ])
          )
          .accessibilityHint(label("removeRecipient"))
        }
        HStack {
          Text(name).foregroundStyle(.secondary)
          RecipientEntry(
            name: name, role: role, model: model, prompt: Text(""), field: $field
          )
          .autocorrectionDisabled()
          .textInputAutocapitalization(.never).keyboardType(.emailAddress)
          if role == .to && !model.copies {
            Button(label("ccBcc")) { model.showCopies() }.accessibilityLabel(label("showCcBcc"))
          }
        }.frame(minHeight: rowHeight)
        if let notice = model.notices[role] {
          Text(label(notice == .duplicate ? "recipient.duplicate" : "recipient.invalid"))
        }
      }
    }

    private var sender: some View {
      senderMenu(card: false)
    }

    private func senderMenu(card: Bool, cover: Bool = false) -> some View {
      let colors = MailColors(scheme: scheme)
      return Menu {
        if !model.senderAvailable { Text(ComposerModel.Problem.sender.reason(catalog)) }
        if let mobile {
          Section(mobile.senderProfileName) {
            ForEach(model.senders, id: \.choiceID) { sender in
              let selected = draft.connection == sender.connection && draft.from == sender.address
              Button {
                model.choose(sender)
              } label: {
                Text(sender.address.replacing("@", with: "@\u{200B}"))
                Text(mobile.senderDescription(sender))
                if selected { Image(systemName: "checkmark") }
              }
              .accessibilityAddTraits(selected ? .isSelected : [])
            }
          }
          if mobile.hasSettings {
            Section {
              Button {
                mobile.navigate(.sendingIdentities)
              } label: {
                Label(label("manageIdentities"), systemImage: "gearshape")
              }
            }
          }
        } else {
          senderButtons
        }
      } label: {
        if cover {
          Color.clear.contentShape(Rectangle())
            .accessibilityLabel(catalog.text("drafts.fromAddress", values: ["address": draft.from]))
        } else if card {
          HStack(spacing: 7) {
            Text(label("fromLabel")).foregroundStyle(colors.secondary)
            Text(draft.from).foregroundStyle(colors.primary).lineLimit(1).truncationMode(.middle)
              .minimumScaleFactor(0.9)
              .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(
              colors.secondary)
          }
          .padding(.leading, MailSpacing.m).padding(.trailing, 9).frame(minHeight: 32.2)
          .background(colors.commandField, in: .rect(cornerRadius: MailRadius.control))
          .frame(minHeight: 44).contentShape(Rectangle())
        } else if typeSize.isAccessibilitySize {
          // A menu label cuts a long line short, so the address gets its own lines.
          VStack(alignment: .leading) {
            Text(label("fromLabel"))
            Text(draft.from.wrappable)
          }
          .multilineTextAlignment(.leading)
        } else {
          // One string, so a translation can reorder it. Its two spaces draw the frames' gap.
          Text(catalog.text("drafts.fromMenu", values: ["address": draft.from])).lineLimit(1)
        }
      }
    }

    private var senderButtons: some View {
      ForEach(model.senders, id: \.choiceID) { sender in
        Button(sender.address) { model.choose(sender) }
      }
    }

    private var send: some View {
      sendButton { Label(label("send"), systemImage: "arrow.up") }.buttonStyle(.borderedProminent)
        .tint(MailColors(scheme: scheme).accent)
    }

    private func sendButton<Content: View>(@ViewBuilder label: () -> Content) -> some View {
      let refusal = model.sendProblem
      return Button {
        perform(.send)
      } label: {
        label()
      }
      .keyboardShortcut(
        mobile?.searchFocused == true || mobile?.palette == true
          ? nil : KeyboardShortcut(.return, modifiers: .command)
      )
      .disabled(refusal != nil || model.question)
      .accessibilityHint(refusal?.reason(catalog) ?? "")
    }
  }
#endif
