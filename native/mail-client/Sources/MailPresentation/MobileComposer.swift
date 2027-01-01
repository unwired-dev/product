#if os(iOS)
  import MailDomain
  import MailEngine
  import MessageEditor
  import PhotosUI
  import SwiftUI

  private struct SheetCommands: ViewModifier {
    let scene: MobileScene?
    let sheet: Bool
    func body(content: Content) -> some View {
      if sheet, let scene { content.commandsOverlay(scene, sheet: true) } else { content }
    }
  }

  /// The iPhone and iPad composer: a sheet on iPhone and in a compact iPad window, and on a regular
  /// iPad a card for a new message, a dock under the reader for a reply, or the whole window.
  struct ComposeForm: View {
    @Bindable var model: ComposerModel
    let catalog: InterfaceCatalog
    let placement: ComposerModel.Placement
    let focus: (DocumentEditor) -> Void
    @Environment(MobileScene.self) private var mobile: MobileScene?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var size
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var field: Draft.Field?
    @FocusState private var subject: Bool
    /// The address of the recipient that the next Delete on a hardware keyboard removes.
    @State private var chosen: String?
    /// Counts the times that Send showed what it waits for, each of which scrolls to it.
    @State private var refusals = 0
    /// The fields are being replaced, which does not finish a recipient's entry.
    @State private var moving = false
    @State private var linking: LinkTarget?
    @State private var pickingPhoto = false
    @State private var photo: PhotosPickerItem?
    /// Kept here so that resizing the window keeps the prompt.
    @State private var promptText = ""
    /// An iPad's docked keyboard leaves the composer little height.
    @State private var short = false

    /// The iPad frames, which draw the Mac composer larger. Otherwise the iPhone ones.
    private var regular: Bool { size == .regular && placement != .sheet }
    /// The bars of a short composer stop growing, so that its fields and body keep some height.
    private var barSizes: PartialRangeThrough<DynamicTypeSize> {
      ...(short ? .xxxLarge : .accessibility5)
    }
    private func label(_ name: String) -> String { catalog.text("drafts." + name) }

    /// Resizing the window replaces the fields. The new one takes the old one's focus and selection.
    private func keepField() {
      let (field, subject) = (field, subject)
      guard field != nil || subject else { return }
      let window = model.editor.window
      let range = window?.editedField?.selectedRange
      moving = true
      Task {
        self.field = field
        self.subject = subject
        // The field takes the focus, and selects its end, in the next update.
        await Task.yield()
        window?.editedField?.selectedRange = range
        moving = false
      }
    }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      VStack(spacing: 0) {
        if !regular {
          SheetHeader(
            model: model, catalog: catalog, placement: placement, field: $field,
            refusals: $refusals)
          SheetSender(model: model, catalog: catalog)
        } else {
          if placement == .dock {
            DockHeader(model: model, catalog: catalog).dynamicTypeSize(barSizes)
          } else {
            CardHeader(model: model, catalog: catalog, placement: placement)
            colors.separator.frame(height: 1)
          }
          FormatBar(
            model: model, catalog: catalog, docked: placement == .dock, linking: $linking,
            pickingPhoto: $pickingPhoto, promptText: $promptText
          )
          .dynamicTypeSize(barSizes)
          // Its touch targets reach into the body's top margin.
          .zIndex(1)
          if placement != .dock { colors.separator.frame(height: 1) }
        }
        ComposerPage(
          model: model, catalog: catalog, regular: regular, docked: placement == .dock,
          linking: $linking, pickingPhoto: $pickingPhoto, promptText: $promptText, field: $field,
          subject: $subject, chosen: $chosen, refusals: refusals)
        if regular {
          PinnedFields(
            model: model, catalog: catalog,
            limit: short ? (model.editor.editing || linking != nil ? 88 : 132) : nil,
            field: $field, subject: $subject, chosen: $chosen
          )
          .padding(.bottom, placement == .dock ? 0 : 6 * MailScale.ipadList)
          if placement == .dock {
            colors.separator.frame(height: 1)
            HStack {
              SenderMenu(model: model, catalog: catalog, style: .fitting)
              Spacer()
              CardSend(model: model, catalog: catalog, edge: .bottom)
            }
            .padding(.leading, MailSpacing.xxl * MailScale.ipadList)
            .padding(.trailing, MailSpacing.l * MailScale.ipadList)
            .padding(.top, MailSpacing.s * MailScale.ipadList)
            .padding(.bottom, MailSpacing.m * MailScale.ipadList)
            .dynamicTypeSize(barSizes)
          }
        }
      }
      // The card's border.
      .padding(placement == .card ? MailScale.ipadList : 0)
      .onGeometryChange(for: Bool.self) {
        $0.size.height < 460
      } action: {
        short = $0
      }
      .disabled(model.busy)
      .overlay(alignment: .bottom) {
        if !regular, model.editor.formatting {
          FormatPanel(model: model, catalog: catalog, linking: $linking)
            .padding(MailSpacing.s).ignoresSafeArea(.container, edges: .bottom)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom))
        }
      }
      .animation(.snappy(duration: 0.25), value: model.editor.formatting)
      .onChange(of: model.review?.phase == .prompt) {
        if model.review?.phase != .prompt { promptText = "" }
      }
      .background(colors.content)
      .tint(colors.primary)
      .modifier(SheetCommands(scene: mobile, sheet: placement == .sheet))
      // The dock's frames draw no Close. VoiceOver's scrub closes it, as moving to other mail does.
      .accessibilityAction(.escape) { Task { await model.perform(.close) } }
      .onAppear { focus(model.editor) }
      .onChange(of: field) { previous, _ in
        guard !moving else { return }
        chosen = nil
        if let previous {
          model.enter(model.draft[entry: previous], in: previous, finish: true)
        }
      }
      .onChange(of: regular) {
        if regular { model.editor.showFormat(false) }
        keepField()
      }
      .fileImporter(isPresented: $model.picking, allowedContentTypes: [.data]) { result in
        Task { await model.imported(result) }
      }
      .photosPicker(isPresented: $pickingPhoto, selection: $photo, matching: .images)
      .onChange(of: photo) {
        guard let item = photo else { return }
        photo = nil
        let type = item.supportedContentTypes.first ?? .image
        let name = URL(filePath: label("assets.photo")).appendingPathExtension(for: type)
        Task {
          await model.attach(ComposerModel.asset(name)) {
            guard let photo = try await item.loadTransferable(type: PickedPhoto.self) else {
              throw DraftFailure.unavailable
            }
            guard let bytes = photo.bytes else { throw DraftFailure.tooLarge }
            return (photo.name, bytes)
          }
        }
      }
    }
  }

  private extension UIView {
    /// The text field with the keyboard.
    var editedField: UITextField? {
      if let field = self as? UITextField, field.isFirstResponder { return field }
      return subviews.lazy.compactMap(\.editedField).first
    }
  }

  private extension UITextField {
    var selectedRange: NSRange? {
      get {
        selectedTextRange.map {
          NSRange(
            location: offset(from: beginningOfDocument, to: $0.start),
            length: offset(from: $0.start, to: $0.end))
        }
      }
      set {
        guard let newValue,
          let start = position(from: beginningOfDocument, offset: newValue.location),
          let end = position(from: start, offset: newValue.length)
        else { return }
        selectedTextRange = textRange(from: start, to: end)
      }
    }
  }

  /// A photo with its file name, which the picker's data alone does not carry.
  private struct PickedPhoto: Transferable {
    let name: String
    /// Nothing for a photo over the limit, which is never read.
    let bytes: Data?
    static var transferRepresentation: some TransferRepresentation {
      FileRepresentation(importedContentType: .image) {
        let size = try $0.file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        return PickedPhoto(
          name: $0.file.lastPathComponent,
          bytes: (size ?? 0) > DraftAsset.limit ? nil : try Data(contentsOf: $0.file))
      }
    }
  }

  // MARK: - Headers

  /// The question that closing an edited Draft asks, from the control that asked it.
  private struct CloseQuestion: ViewModifier {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    private func label(_ name: String) -> String { catalog.text("drafts." + name) }

    func body(content: Content) -> some View {
      content.confirmationDialog(
        label("saveQuestion"),
        isPresented: Binding(
          get: { model.question }, set: { if !$0 { model.dismissQuestion() } })
      ) {
        Button(label("deleteDraft"), role: .destructive) {
          Task { await model.perform(.discard) }
        }
        Button(label("saveDraft")) { Task { await model.perform(.save) } }
        Button(label("keepEditing"), role: .cancel) { model.keepEditing() }
      }
    }
  }

  /// The question that Discard asks, from the control that asked it.
  private struct DiscardQuestion: ViewModifier {
    @Bindable var model: ComposerModel
    let catalog: InterfaceCatalog

    func body(content: Content) -> some View {
      content.confirmationDialog(
        catalog.text("drafts.discardConfirm"), isPresented: $model.confirmingDiscard
      ) {
        Button(catalog.text("drafts.discardDraft"), role: .destructive) {
          Task { await model.perform(.discard) }
        }
      }
    }
  }

  private struct CloseButton: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    let diameter: CGFloat

    var body: some View {
      Button {
        Task { await model.perform(.close) }
      } label: {
        GlassSymbol(symbol: "xmark", diameter: diameter)
      }
      .buttonStyle(.plain).accessibilityLabel(catalog.text("drafts.close"))
      .modifier(CloseQuestion(model: model, catalog: catalog))
    }
  }

  /// A symbol in a circle of the system's glass.
  struct GlassSymbol: View {
    let symbol: String
    let diameter: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      Image(systemName: symbol).font(.system(size: 17)).accessibilityHidden(true)
        .foregroundStyle(MailColors(scheme: scheme).primary)
        .frame(width: diameter, height: diameter).contentShape(.circle)
        .glassEffect(.regular.tint(MailColors(scheme: scheme).glassTint).interactive(), in: .circle)
        .shadow(color: MailColors(scheme: scheme).smallGlassShadow, radius: 4, y: 2)
        .touchTarget(width: diameter, height: diameter)
    }
  }

  /// Send, and the Link Editor's Apply, on iPhone.
  private struct FilledSymbol: View {
    let symbol: String
    let enabled: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      Image(systemName: symbol).font(.system(size: 17)).accessibilityHidden(true)
        .foregroundStyle(colors.accentOnFill)
        .frame(width: 44, height: 44).background(colors.accent, in: .circle)
        .contentShape(.circle).opacity(enabled ? 1 : 0.5)
    }
  }

  private struct SheetHeader: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    let placement: ComposerModel.Placement
    @FocusState.Binding var field: Draft.Field?
    @Binding var refusals: Int
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      let title = Text(model.title(in: placement, catalog: catalog)).font(.headline)
      HStack(spacing: MailSpacing.s) {
        CloseButton(model: model, catalog: catalog, diameter: 44)
        // Keeps the title centred beside the menu.
        Color.clear.frame(width: 44, height: 0)
        Group {
          if typeSize.isAccessibilitySize {
            // The controls leave no room for a title that grows. Like a system bar's, it keeps its
            // size, and touching and holding it shows it large.
            title.lineLimit(2).minimumScaleFactor(0.65).dynamicTypeSize(.large)
              .accessibilityShowsLargeContentViewer()
          } else {
            title.lineLimit(1)
          }
        }
        .foregroundStyle(MailColors(scheme: scheme).primary)
        .frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
        Menu {
          Button(catalog.text("drafts.discard"), systemImage: "trash", role: .destructive) {
            model.confirmingDiscard = true
          }
        } label: {
          Image(systemName: "ellipsis").font(.system(size: 17))
            .foregroundStyle(MailColors(scheme: scheme).primary)
            .frame(width: 44, height: 44).contentShape(.rect)
            .accessibilityLabel(catalog.text("drafts.actions"))
        }
        .buttonStyle(.plain)
        .modifier(DiscardQuestion(model: model, catalog: catalog))
        SendButton(model: model) {
          // The fields start below the fold, so Send shows which one it waits for.
          guard let waiting = model.waitingField else { return }
          model.enter(model.draft[entry: waiting], in: waiting, finish: true)
          field = waiting
          refusals += 1
        } label: { enabled in
          FilledSymbol(symbol: "arrow.up", enabled: enabled)
        }
        .accessibilityLabel(catalog.text("drafts.send"))
      }
      .padding(.horizontal, MailSpacing.l).padding(.top, placement == .sheet ? 17 : 6)
      .padding(.bottom, 6)
    }
  }

  private struct SheetSender: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    @Environment(MobileScene.self) private var mobile: MobileScene?

    var body: some View {
      HStack(alignment: .top) {
        SenderMenu(model: model, catalog: catalog, style: .compact)
        Spacer(minLength: 0)
        if let mobile, UIDevice.current.userInterfaceIdiom == .pad { CommandInput(scene: mobile) }
      }
      .padding(.horizontal, MailSpacing.xl).padding(.bottom, MailSpacing.xs)
    }
  }

  private struct CardHeader: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    let placement: ComposerModel.Placement
    @Environment(MobileScene.self) private var mobile: MobileScene?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let large = typeSize.isAccessibilitySize
      VStack(spacing: 0) {
        HStack(spacing: 11.5) {
          CloseButton(model: model, catalog: catalog, diameter: 40)
          Text(model.title(in: placement, catalog: catalog)).fontWeight(.semibold)
            .foregroundStyle(colors.primary).lineLimit(1)
            .frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
          if let mobile { CommandInput(scene: mobile, composer: true).frame(width: 200) }
          if !large {
            SenderMenu(model: model, catalog: catalog, style: .filling)
              .frame(maxWidth: 247.7).layoutPriority(1)
          }
          CardSend(model: model, catalog: catalog)
        }
        .font(.subheadline)
        .padding(.leading, MailSpacing.xl * MailScale.ipadList).padding(.trailing, 16)
        .padding(.top, 5).frame(minHeight: 63)
        if large {
          colors.separator.frame(height: 1)
          CardSender(model: model, catalog: catalog)
        }
      }
      // A short card (landscape, keyboard up) takes the space from the fields, which scroll.
      .fixedSize(horizontal: false, vertical: large)
    }
  }

  /// At the accessibility sizes the card's header row has no room for a wrapped address, so
  /// From takes a fixed row of its own beneath it (ADR 0057, #2882). The card's menu keeps a
  /// one-line height, so the text sizes the row and an invisible menu over it opens the choices.
  private struct CardSender: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      VStack(alignment: .leading) {
        Text(catalog.text("drafts.fromLabel")).foregroundStyle(colors.secondary)
        Text(model.draft.from.wrappable).foregroundStyle(colors.primary)
      }
      .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
      .padding(.horizontal, MailSpacing.xxl).padding(.vertical, 6)
      .accessibilityHidden(true)
      .overlay { SenderMenu(model: model, catalog: catalog, style: .cover) }
    }
  }

  private struct DockHeader: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      HStack(spacing: MailSpacing.s * MailScale.ipadList) {
        Text(model.title(in: .dock, catalog: catalog)).font(.subheadline.weight(.semibold))
          .foregroundStyle(MailColors(scheme: scheme).primary).lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
          .modifier(CloseQuestion(model: model, catalog: catalog))
        ExpandButton(model: model, catalog: catalog, edge: .top)
        DiscardButton(model: model, catalog: catalog, edge: .top)
      }
      .padding(.leading, 32 * MailScale.ipadList).padding(
        .trailing, MailSpacing.l * MailScale.ipadList
      )
      // With the format bar's margin, 8pt from its touch targets.
      .padding(.top, 10 * MailScale.ipadList).padding(.bottom, 3.3)
    }
  }

  private struct ExpandButton: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    var edge = VerticalEdge.bottom

    var body: some View {
      BarButton(
        catalog.text(model.expanded ? "drafts.collapse" : "drafts.expand"),
        symbol: model.expanded
          ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
        edge: edge
      ) { model.expanded.toggle() }
    }
  }

  private struct DiscardButton: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    var edge = VerticalEdge.bottom

    var body: some View {
      BarButton(catalog.text("drafts.discardDraft"), symbol: "trash", edge: edge) {
        model.confirmingDiscard = true
      }
      .modifier(DiscardQuestion(model: model, catalog: catalog))
    }
  }

  // MARK: - Send and From

  /// Send, or `explain` for what a field still needs.
  private struct SendButton<Content: View>: View {
    let model: ComposerModel
    let explain: (() -> Void)?
    @ViewBuilder let label: (_ enabled: Bool) -> Content
    @Environment(MobileScene.self) private var mobile: MobileScene?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
      model: ComposerModel, explain: (() -> Void)? = nil,
      @ViewBuilder label: @escaping (_ enabled: Bool) -> Content
    ) {
      self.model = model
      self.explain = explain
      self.label = label
    }

    var body: some View {
      let refusal = model.sendProblem
      let explains = explain != nil && model.waitingField != nil
      Button {
        if refusal == nil { Task { await model.perform(.send) } } else { explain?() }
      } label: {
        label(refusal == nil)
      }
      .buttonStyle(.plain)
      .keyboardShortcut(
        mobile?.searchFocused == true || mobile?.palette == true
          ? nil : KeyboardShortcut(.return, modifiers: .command)
      )
      .disabled((refusal != nil && !explains) || model.question)
      .accessibilityHint(
        refusal.flatMap { problem in mobile.map { problem.reason($0.catalog) } } ?? "")
    }
  }

  private struct CardSend: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    var edge: VerticalEdge?

    var body: some View {
      SendButton(model: model) { enabled in
        FilledLabel(title: catalog.text("drafts.send"), tone: .primary, edge: edge)
          .opacity(enabled ? 1 : 0.5)
      }
    }
  }

  /// The iPad frames' filled buttons: Send, and Apply and Remove Link in the Link Editor.
  private struct FilledLabel: View {
    enum Tone { case primary, destructive }
    let title: String
    let tone: Tone
    var edge: VerticalEdge?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      Text(title).font(.subheadline.weight(tone == .primary ? .semibold : .regular)).lineLimit(1)
        .foregroundStyle(tone == .primary ? colors.accentOnFill : colors.destructive)
        .padding(.horizontal, MailSpacing.m * MailScale.ipadList).frame(minHeight: 32.2)
        .background(
          tone == .primary ? colors.accent : colors.quiet,
          in: .rect(cornerRadius: MailRadius.control * MailScale.ipadList)
        )
        .touchTarget(height: 32.2, edge: edge)
    }
  }

  private struct SenderMenu: View {
    /// `filling` takes the width it is given, and `cover` is an invisible menu over other text.
    enum Style { case compact, fitting, filling, cover }
    let model: ComposerModel
    let catalog: InterfaceCatalog
    let style: Style
    @Environment(MobileScene.self) private var mobile: MobileScene?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    private func label(_ name: String) -> String { catalog.text("drafts." + name) }

    var body: some View {
      Menu {
        if !model.senderAvailable { Text(ComposerModel.Problem.sender.reason(catalog)) }
        if let mobile {
          Section(mobile.senderProfileName) {
            ForEach(model.senders, id: \.choiceID) { sender in
              let selected =
                model.draft.connection == sender.connection && model.draft.from == sender.address
              Button {
                model.choose(sender)
              } label: {
                Text(sender.address.replacing("@", with: "@\u{200B}"))
                Text(mobile.senderDescription(sender))
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
              }
              .accessibilityAddTraits(selected ? .isSelected : [])
            }
          }
          if mobile.hasSettings {
            Section {
              Button {
                mobile.navigate(.sendingIdentities())
              } label: {
                Label(label("manageIdentities"), systemImage: "gearshape")
              }
            }
          }
        } else {
          ForEach(model.senders, id: \.choiceID) { sender in
            Button(sender.address) { model.choose(sender) }
          }
        }
      } label: {
        if style == .cover {
          Color.clear.contentShape(.rect)
            .accessibilityLabel(
              catalog.text("drafts.fromAddress", values: ["address": model.draft.from]))
        } else {
          popUp
        }
      }
      .buttonStyle(.plain)
    }

    private var popUp: some View {
      let colors = MailColors(scheme: scheme)
      let compact = style == .compact
      let scale = compact ? 1 : MailScale.ipadList
      let large = typeSize.isAccessibilitySize
      let height: CGFloat = compact ? 34 : 32.2
      let stack =
        large
        ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 6 * scale))
      return HStack(spacing: 6 * scale) {
        stack {
          Text(label("fromLabel")).foregroundStyle(colors.secondary)
          // A menu label cuts a long line short, so a large address gets its own lines.
          Text(large ? model.draft.from.wrappable : model.draft.from)
            .foregroundStyle(colors.primary)
            .lineLimit(large ? nil : 1).truncationMode(.middle).minimumScaleFactor(0.9)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: style == .filling ? .infinity : nil, alignment: .leading)
        }
        Image(systemName: "chevron.up.chevron.down").font(.system(size: 10 * scale))
          .foregroundStyle(colors.secondary).accessibilityHidden(true)
      }
      .font(.subheadline)
      .padding(.leading, compact ? MailSpacing.m : 10 * scale)
      .padding(.trailing, compact ? 10 : MailSpacing.s * scale)
      .frame(minHeight: height)
      .background(colors.commandField, in: .rect(cornerRadius: MailRadius.control * scale))
      // The dock's From is close to the fields above it.
      .touchTarget(height: height, edge: style == .fitting ? .bottom : nil)
    }
  }

  // MARK: - Format controls

  private struct BarStyle: ButtonStyle {
    var on = false
    var size: CGFloat = 16
    /// The format bar's targets extend down, away from the header above it.
    var edge = VerticalEdge.bottom
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
      let colors = MailColors(scheme: scheme)
      let shape = RoundedRectangle(cornerRadius: MailRadius.control * MailScale.ipadList)
      configuration.label.labelStyle(.iconOnly).font(.system(size: size))
        .foregroundStyle(colors.primary).frame(width: 36.8, height: 32.2)
        .background(on || configuration.isPressed ? colors.selection : .clear, in: shape)
        // Not by fill alone, so that a control that is on also shows without color.
        .overlay { if on { shape.strokeBorder(colors.ink, lineWidth: 2) } }
        .opacity(enabled ? 1 : 0.35)
        .contentShape(.hoverEffect, shape).hoverEffect(.highlight, isEnabled: enabled)
        .touchTarget(height: 32.2, edge: edge)
    }
  }

  private struct BarButton: View {
    let title, symbol: String
    let edge: VerticalEdge
    let action: () -> Void

    init(
      _ title: String, symbol: String, edge: VerticalEdge = .bottom, action: @escaping () -> Void
    ) {
      self.title = title
      self.symbol = symbol
      self.edge = edge
      self.action = action
    }

    var body: some View {
      Button(title, systemImage: symbol, action: action).buttonStyle(BarStyle(edge: edge))
    }
  }

  /// A format control that shows whether the selection has its format.
  private struct FormatToggle<Style: ButtonStyle>: View {
    let title: String
    let on: Bool
    let style: Style
    let action: () -> Void
    let symbol: String

    var body: some View {
      Button(title, systemImage: symbol, action: action).buttonStyle(style)
        .accessibilityAddTraits(on ? [.isToggle, .isSelected] : .isToggle)
    }
  }

  private extension ComposerModel {
    func link(_ linking: Binding<LinkTarget?>) {
      guard let link = format.link else { return }
      editor.show(link)
      linking.wrappedValue = LinkTarget(link: link, source: draft.body)
    }

    var linkTitle: String {
      format.link?.destination == "" ? "drafts.link.add" : "drafts.link.edit"
    }
    var offersTemplates: Bool { !templates.isEmpty || shelf?.unavailable == true }
  }

  private struct TemplateItems: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog

    var body: some View {
      if let shelf = model.shelf, shelf.unavailable {
        Section(catalog.text("drafts.templates.unavailable")) {
          Button(catalog.text("drafts.templates.tryAgain")) { Task { await shelf.load() } }
        }
      }
      ForEach(model.templates) { template in
        Button(template.name) { model.insert(template) }
      }
    }
  }

  /// The iPad format bar: the Mac's, larger. Every control follows the body's selection.
  private struct FormatBar: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    let docked: Bool
    @Binding var linking: LinkTarget?
    @Binding var pickingPhoto: Bool
    @Binding var promptText: String
    @Environment(\.colorScheme) private var scheme
    private func label(_ name: String) -> String { catalog.text("drafts." + name) }
    /// The dock's frames leave no gaps, so that the bar fits one line.
    private var gap: CGFloat { docked ? 0 : 4.6 }

    /// The frames fit each symbol to an 18.4pt box.
    private static let marks: [(Draft.Span.Mark, String, CGFloat)] = [
      (.bold, "bold", 21.8), (.italic, "italic", 24), (.underline, "underline", 22.2),
      (.strikethrough, "strikethrough", 18.4),
    ]
    private static let lists: [(Draft.Block.Kind, String, CGFloat)] = [
      (.bulleted, "list.bullet", 19.4), (.numbered, "list.number", 18.6),
    ]

    var body: some View {
      let editable = model.draft.body.supportsNativeEditing
      // The reader beside a narrow window's list can leave the dock two lines, whose touch targets
      // stay 8pt apart.
      FlowLayout(spacing: gap, lineSpacing: 52 - 32.2, lastWidth: 0) {
        HStack(spacing: gap) {
          TextStyleMenu(model: model, catalog: catalog)
          separator
        }
        .disabled(!editable)
        // Large text can leave the marks no room beside the menu.
        HStack(spacing: gap) {
          ForEach(Self.marks, id: \.0) { mark, symbol, size in
            toggle(
              "marks." + mark.rawValue, symbol, size, on: model.format.marks.contains(mark)
            ) { model.editor.toggle(mark) }
          }
          separator
        }
        .disabled(!editable)
        HStack(spacing: gap) {
          ForEach(Self.lists, id: \.0) { kind, symbol, size in
            toggle("blocks." + kind.rawValue, symbol, size, on: model.format.kind == kind) {
              model.editor.toggle(kind)
            }
          }
          Button(catalog.text(model.linkTitle), systemImage: "link") { model.link($linking) }
            .buttonStyle(BarStyle(size: 14.72)).disabled(model.format.link == nil)
        }
        .disabled(!editable)
        HStack(spacing: gap) {
          if !docked {
            ExpandButton(model: model, catalog: catalog)
            DiscardButton(model: model, catalog: catalog)
            separator
          }
          if model.offersWriting {
            WritingTools(model: model, catalog: catalog, promptText: $promptText, regular: true)
              .buttonStyle(BarStyle())
            separator
          }
          BarButton(label("assets.attachFile"), symbol: "paperclip") { model.picking = true }
            .keyboardShortcut("a", modifiers: [.command, .shift])
          BarButton(label("assets.attachPhoto"), symbol: "photo.on.rectangle") {
            pickingPhoto = true
          }
          if model.offersTemplates {
            Menu(label("templates.menu"), systemImage: "doc.on.doc") {
              TemplateItems(model: model, catalog: catalog)
            }
            .buttonStyle(BarStyle())
          }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
      }
      .padding(.leading, MailSpacing.l * MailScale.ipadList)
      .padding(.trailing, (docked ? MailSpacing.s : MailSpacing.l) * MailScale.ipadList)
      .padding(.vertical, 4.7)
      .accessibilityElement(children: .contain).accessibilityLabel(label("formatting"))
    }

    private var separator: some View {
      MailColors(scheme: scheme).separator.frame(width: 1, height: 16 * MailScale.ipadList)
    }

    private func toggle(
      _ name: String, _ symbol: String, _ size: CGFloat, on: Bool, action: @escaping () -> Void
    ) -> some View {
      FormatToggle(
        title: label(name), on: on, style: BarStyle(on: on, size: size), action: action,
        symbol: symbol)
    }
  }

  private struct TextStyleMenu: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    @Environment(\.colorScheme) private var scheme

    private func name(_ kind: Draft.Block.Kind) -> String {
      catalog.text("drafts.blocks." + (kind == .paragraph ? "body" : kind.rawValue))
    }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let kind = model.format.kind
      // A table has no text style. A list is body text, whose own button shows it.
      let style = kind == .table ? "" : name(kind.isList ? .paragraph : kind)
      Menu {
        Picker(
          catalog.text("drafts.textStyle"),
          selection: Binding(get: { kind }, set: { model.editor.choose($0) })
        ) {
          ForEach(
            [Draft.Block.Kind.paragraph, .heading1, .heading2, .heading3, .quote, .code], id: \.self
          ) { Text(name($0)).tag($0) }
        }
        .pickerStyle(.inline).labelsHidden()
      } label: {
        HStack(spacing: 6.9) {
          Image(systemName: "textformat").font(.system(size: 12.65)).accessibilityHidden(true)
          Text(style).lineLimit(1)
          Image(systemName: "chevron.up.chevron.down").font(.system(size: 10.35))
            .foregroundStyle(colors.secondary).accessibilityHidden(true)
        }
        .font(.subheadline).foregroundStyle(colors.primary)
        .padding(.leading, MailSpacing.s * MailScale.ipadList).padding(.trailing, 6.9)
        .frame(minHeight: 32.2).touchTarget(height: 32.2, edge: .bottom)
      }
      .buttonStyle(.plain).fixedSize()
      .accessibilityLabel(catalog.text("drafts.textStyle")).accessibilityValue(style)
    }
  }

  /// iPhone's Format and Add files in one capsule, above the keyboard.
  private struct FormatPill: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    @Binding var pickingPhoto: Bool
    @Environment(\.colorScheme) private var scheme
    private func label(_ name: String) -> String { catalog.text("drafts." + name) }

    var body: some View {
      HStack(spacing: 0) {
        Button {
          model.editor.showFormat(true)
        } label: {
          Image(systemName: "textformat").font(.system(size: 19)).frame(width: 48, height: 48)
            .contentShape(.rect)
        }
        .accessibilityLabel(label("format")).disabled(!model.draft.body.supportsNativeEditing)
        Menu {
          Section {
            Button(label("assets.attachFile"), systemImage: "doc") { model.picking = true }
            Button(label("assets.attachPhoto"), systemImage: "photo") { pickingPhoto = true }
          }
          if model.offersTemplates {
            Menu(label("assets.insertTemplate"), systemImage: "doc.on.doc") {
              TemplateItems(model: model, catalog: catalog)
            }
          }
        } label: {
          Image(systemName: "paperclip").font(.system(size: 15.4)).frame(width: 48, height: 48)
            .contentShape(.rect).accessibilityLabel(label("assets.toolbar"))
        }
        .menuOrder(.fixed)
      }
      .buttonStyle(.plain).foregroundStyle(MailColors(scheme: scheme).primary)
      .padding(.horizontal, MailSpacing.xs).frame(height: 52)
      .glassEffect(.regular.tint(MailColors(scheme: scheme).glassTint).interactive(), in: .capsule)
      .shadow(color: MailColors(scheme: scheme).smallGlassShadow, radius: 4, y: 2)
    }
  }

  /// iPhone's format controls, which take the keyboard's place.
  private struct FormatPanel: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    @Binding var linking: LinkTarget?
    @Environment(\.colorScheme) private var scheme
    @State private var undoes = false
    @State private var redoes = false
    private var editor: DocumentEditor { model.editor }
    private func label(_ name: String) -> String { catalog.text("drafts." + name) }

    private static let styles: [(Draft.Block.Kind, String, Font)] = [
      (.heading1, "formatStyles.title", .system(size: 19, weight: .bold)),
      (.heading2, "formatStyles.heading", .system(size: 16, weight: .semibold)),
      (.heading3, "formatStyles.subheading", .system(size: 13, weight: .semibold)),
      (.paragraph, "blocks.body", .system(size: 15)),
    ]
    /// The frame fits each mark's symbol to 20pt.
    private static let marks: [(Draft.Span.Mark, String, CGFloat)] = [
      (.bold, "bold", 23), (.italic, "italic", 23), (.underline, "underline", 19),
      (.strikethrough, "strikethrough", 18),
    ]

    /// Four 44pt touch targets. The list buttons below align with them.
    private static let marksWidth: CGFloat = 176

    private func track() {
      undoes = editor.undoManager?.canUndo == true
      redoes = editor.undoManager?.canRedo == true
    }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      VStack(spacing: MailSpacing.m) {
        HStack(spacing: MailSpacing.xs) {
          Text(label("format")).font(.title3.weight(.semibold)).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
          command("undo", "arrow.uturn.backward", 17) { editor.undoManager?.undo() }
            .disabled(!undoes)
          command("redo", "arrow.clockwise", 16) { editor.undoManager?.redo() }
            .disabled(!redoes)
          command("closeFormat", "xmark", 20) { editor.showFormat(false) }
            .background(colors.quiet, in: .circle)
        }
        HStack(spacing: 2) {
          ForEach(Self.styles, id: \.0) { kind, name, font in
            choice(label(name), on: model.format.kind == kind, height: 40) {
              editor.choose(kind)
            } content: {
              Text(label(name)).font(font).lineLimit(1).minimumScaleFactor(0.7)
            }
          }
        }
        .padding(MailSpacing.xs)
        .background(colors.quiet, in: .rect(cornerRadius: MailRadius.mailboxGroup))
        HStack(spacing: MailSpacing.s) {
          group(minWidth: Self.marksWidth) {
            ForEach(Self.marks, id: \.0) { mark, symbol, size in
              choice(label("marks." + mark.rawValue), on: model.format.marks.contains(mark)) {
                editor.toggle(mark)
              } content: {
                Image(systemName: symbol).font(.system(size: size)).accessibilityHidden(true)
              }
            }
          }
          group {
            choice(label("marks.code"), on: model.format.marks.contains(.code)) {
              editor.toggle(.code as Draft.Span.Mark)
            } content: {
              glyph("</>")
            }
            choice(catalog.text(model.linkTitle), on: nil) {
              model.link($linking)
            } content: {
              Image(systemName: "link").font(.system(size: 16))
            }
            .disabled(model.format.link == nil)
          }
        }
        HStack(spacing: MailSpacing.s) {
          group(minWidth: Self.marksWidth) {
            block(.bulleted) { Image(systemName: "list.bullet").font(.system(size: 16)) }
            block(.numbered) { Image(systemName: "list.number").font(.system(size: 16)) }
          }
          group {
            block(.quote) { glyph("❝") }
            block(.code) { glyph("{ }") }
          }
        }
      }
      .foregroundStyle(colors.primary)
      .disabled(!model.draft.body.supportsNativeEditing)
      .padding(MailSpacing.l)
      // The panel cannot grow, so its text stops where its rows are full.
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      .glassEffect(.regular.tint(colors.glassTint), in: .rect(cornerRadius: 34))
      .accessibilityElement(children: .contain).accessibilityLabel(label("formatting"))
      .accessibilityAction(.escape) { editor.showFormat(false) }
      .onAppear(perform: track)
      .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidCloseUndoGroup)) { _ in
        track()
      }
      .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange)) { _ in
        track()
      }
      .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange)) { _ in
        track()
      }
    }

    private func glyph(_ text: String) -> some View { Text(verbatim: text).font(.system(size: 17)) }

    private func command(
      _ name: String, _ symbol: String, _ size: CGFloat, action: @escaping () -> Void
    ) -> some View {
      Button(label(name), systemImage: symbol, action: action)
        .buttonStyle(PanelStyle(on: false, height: 44, width: 44)).font(.system(size: size))
        .accessibilityShowsLargeContentViewer { Text(label(name)) }
    }

    private func group<Content: View>(
      minWidth: CGFloat = 0, @ViewBuilder _ content: () -> Content
    ) -> some View {
      HStack(spacing: 0, content: content).frame(minWidth: minWidth)
        .background(
          MailColors(scheme: scheme).quiet, in: .rect(cornerRadius: MailRadius.mailboxGroup))
    }

    private func block<Content: View>(
      _ kind: Draft.Block.Kind, @ViewBuilder content: () -> Content
    ) -> some View {
      choice(
        label("blocks." + kind.rawValue), on: model.format.kind == kind,
        action: { editor.toggle(kind) }, content: content)
    }

    /// A format that is on or off, or without `on` a plain action.
    private func choice<Content: View>(
      _ title: String, on: Bool?, height: CGFloat = 44, action: @escaping () -> Void,
      @ViewBuilder content: () -> Content
    ) -> some View {
      Button(action: action, label: content).buttonStyle(PanelStyle(on: on == true, height: height))
        .accessibilityLabel(title)
        .accessibilityAddTraits(on == nil ? [] : on == true ? [.isToggle, .isSelected] : .isToggle)
        // The panel's text cannot grow, so touching and holding a control shows it large.
        .accessibilityShowsLargeContentViewer { Text(title) }
    }
  }

  private struct PanelStyle: ButtonStyle {
    let on: Bool
    let height: CGFloat
    var width: CGFloat?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
      let colors = MailColors(scheme: scheme)
      let shape = RoundedRectangle(cornerRadius: MailRadius.mailboxGroup - MailSpacing.xs)
      configuration.label.labelStyle(.iconOnly)
        .foregroundStyle(on ? colors.accentOnFill : colors.primary)
        .frame(width: width, height: height).frame(maxWidth: width == nil ? .infinity : nil)
        .background(
          on ? colors.accent : configuration.isPressed ? colors.selection : .clear, in: shape
        )
        .opacity(enabled ? 1 : 0.35).contentShape(.rect).touchTarget(height: height)
    }
  }

  // MARK: - Link Editor

  /// A popover under the link on iPad and a sheet on iPhone.
  private struct LinkEditor: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    let regular: Bool
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var focused: Bool
    @FocusState private var naming: Bool
    @State private var entry: LinkEntry
    static let width = 340 * MailScale.ipadList
    private func label(_ name: String) -> String { catalog.text("drafts.link." + name) }

    init(
      _ target: LinkTarget, model: ComposerModel, catalog: InterfaceCatalog, regular: Bool,
      close: @escaping () -> Void
    ) {
      self.model = model
      self.catalog = catalog
      self.regular = regular
      self.close = close
      _entry = State(initialValue: LinkEntry(target))
    }

    private func finish(_ text: String, _ destination: String?) {
      model.editor.link(entry.link, of: entry.source, text: text, to: destination)
      close()
    }

    private func apply() {
      entry.checked = true
      if let target = entry.target { finish(entry.text, target) }
    }

    var body: some View {
      Group { if regular { popover } else { sheet } }
        .onSubmit(apply)
        .onAppear { focused = true }
        .onChange(of: focused) { if !focused { entry.checked = true } }
        .onChange(of: entry.invalid) {
          if entry.invalid { AccessibilityNotification.Announcement(label("invalid")).post() }
        }
    }

    private var hint: some View {
      let colors = MailColors(scheme: scheme)
      return Text(label(entry.invalid ? "invalid" : "hint")).font(.footnote)
        .foregroundStyle(entry.invalid ? colors.destructive : colors.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func input(_ name: String, _ text: Binding<String>, prompt: String = "") -> some View {
      let colors = MailColors(scheme: scheme)
      return TextField(
        label(name), text: text, prompt: Text(prompt).foregroundStyle(colors.secondary)
      )
      .textFieldStyle(.plain).foregroundStyle(colors.primary)
    }

    private var name: some View { input("text", $entry.text).focused($naming) }

    /// A touch beside the text edits the field. VoiceOver reaches the field itself.
    private func target(_ select: @escaping () -> Void) -> some View {
      Button(action: select) { Color.clear.contentShape(.rect) }
        .buttonStyle(.plain).accessibilityHidden(true)
    }

    private var address: some View {
      input("destination", $entry.destination, prompt: label("placeholder")).focused($focused)
        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
    }

    private var popover: some View {
      let colors = MailColors(scheme: scheme)
      return VStack(alignment: .leading, spacing: 11.5) {
        row("text", edge: .top, select: { naming = true }) { name }
        row("destination", edge: .bottom, select: { focused = true }) { address }
        hint
        HStack(spacing: MailSpacing.s * MailScale.ipadList) {
          Spacer()
          if !entry.link.destination.isEmpty {
            Button(role: .destructive) {
              finish(entry.link.text, nil)
            } label: {
              FilledLabel(title: label("remove"), tone: .destructive)
            }
          }
          Button(action: apply) { FilledLabel(title: label("apply"), tone: .primary) }
            .keyboardShortcut(.defaultAction).disabled(entry.target == nil)
            .opacity(entry.target == nil ? 0.4 : 1)
        }
        .buttonStyle(.plain)
      }
      .font(.subheadline).foregroundStyle(colors.primary)
      .padding(14 * MailScale.ipadList).frame(width: Self.width)
      .background { ArrowlessPopover(above: false, gap: 0) }
      // The system still takes the hidden arrow's height from the content, which would center it.
      .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
    }

    /// The rows are close together, so each one's touch target extends away from the other.
    private func row<Content: View>(
      _ name: String, edge: VerticalEdge, select: @escaping () -> Void,
      @ViewBuilder content: () -> Content
    ) -> some View {
      let colors = MailColors(scheme: scheme)
      return HStack(spacing: MailSpacing.s * MailScale.ipadList) {
        Text(label(name)).foregroundStyle(colors.secondary).lineLimit(1)
          .frame(minWidth: 41.4, alignment: .leading).accessibilityHidden(true)
          .allowsHitTesting(false)
        content().padding(.horizontal, MailSpacing.s * MailScale.ipadList)
          .frame(minHeight: 29.9)
          .background {
            RoundedRectangle(cornerRadius: MailRadius.control * MailScale.ipadList)
              .fill(colors.quiet).allowsHitTesting(false)
          }
      }
      .background { target(select).padding(edge == .top ? .top : .bottom, 29.9 - 44) }
    }

    private var sheet: some View {
      let colors = MailColors(scheme: scheme)
      let group = RoundedRectangle(cornerRadius: MailRadius.mailboxGroup)
      return ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          HStack(spacing: MailSpacing.s) {
            Button(action: close) { GlassSymbol(symbol: "xmark", diameter: 44) }
              .accessibilityLabel(catalog.text("common.cancel"))
            Text(label(entry.link.destination.isEmpty ? "add" : "edit")).font(.headline)
              .lineLimit(1).minimumScaleFactor(0.65)
              .frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
            Button(action: apply) {
              FilledSymbol(symbol: "checkmark", enabled: entry.target != nil)
            }
            .disabled(entry.target == nil).accessibilityLabel(label("apply"))
          }
          VStack(spacing: 0) {
            line("text", select: { naming = true }) { name }
            colors.separator.frame(height: 1).padding(.leading, MailSpacing.l)
            line("destination", select: { focused = true }) { address }
          }
          .background(colors.content, in: group)
          hint.padding(.horizontal, MailSpacing.l)
          if !entry.link.destination.isEmpty {
            Button(role: .destructive) {
              finish(entry.link.text, nil)
            } label: {
              Text(label("remove")).foregroundStyle(colors.destructive)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .padding(.horizontal, MailSpacing.l).background(colors.content, in: group)
            }
          }
        }
        .buttonStyle(.plain).foregroundStyle(colors.primary)
        .padding(.horizontal, MailSpacing.l).padding(.top, 29).padding(.bottom, MailSpacing.l)
      }
      .scrollBounceBehavior(.basedOnSize)
      .presentationDetents(typeSize.isAccessibilitySize ? [.medium, .large] : [.height(327)])
      .presentationDragIndicator(.visible)
    }

    private func line<Content: View>(
      _ name: String, select: @escaping () -> Void, @ViewBuilder content: () -> Content
    ) -> some View {
      HStack(spacing: MailSpacing.m) {
        Text(label(name)).lineLimit(1).frame(minWidth: 48, alignment: .leading)
          .accessibilityHidden(true).allowsHitTesting(false)
        content()
      }
      .padding(.horizontal, MailSpacing.l).frame(minHeight: 48)
      .background { target(select) }
    }
  }

  // MARK: - Page

  /// The body and what follows it. On iPhone the files and fields follow too, below the fold.
  private struct ComposerPage: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    let regular, docked: Bool
    @Binding var linking: LinkTarget?
    @Binding var pickingPhoto: Bool
    @Binding var promptText: String
    @FocusState.Binding var field: Draft.Field?
    @FocusState.Binding var subject: Bool
    @Binding var chosen: String?
    let refusals: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var scroll = ScrollPosition(idType: Draft.Field.self, edge: .top)
    @State private var height: CGFloat = 0
    /// From the page's top to the screen's bottom or the keyboard.
    @State private var room: CGFloat = 0
    @State private var filesHeight: CGFloat = 0
    /// From an attachment to the bottom of iPhone's page: 12pt, the pill and its margin.
    private static let pill: CGFloat = 74
    /// The Format panel and its margin.
    private static let panel: CGFloat = 256

    private var review: AssistanceSession.Review? {
      model.review.flatMap { $0.phase == .prompt ? nil : $0 }
    }

    /// The last field shows more than an empty Cc's prompt. VoiceOver adds the Bcc button to it.
    private var fillsLastField: Bool {
      voiceOver || model.copies || !model.draft.cc.isEmpty || !model.draft[entry: .cc].isEmpty
    }

    private var top: CGFloat {
      guard let review else {
        return regular ? (docked ? 12 : 20) * MailScale.ipadList : MailSpacing.m
      }
      if regular { return 23 }
      if case .preview(let preview) = review.phase, preview.details?.changes.isEmpty == false {
        return MailSpacing.s
      }
      return MailSpacing.m
    }

    /// The system centers a popover on its anchor. One of the same width aligns their leading edges.
    private var linkAnchor: CGRect {
      guard linking != nil else { return .zero }
      let link = model.editor.selectedRect
      return CGRect(x: link.minX - 8.5, y: link.minY, width: LinkEditor.width, height: link.height)
    }

    private var bodyHeight: CGFloat {
      let draft = model.draft
      let extras =
        review != nil || model.signatureUnavailable || draft.signature != nil
        || draft.quoted != nil || model.offered != nil || model.notice != nil
        || !draft.body.supportsNativeEditing
      if extras { return 100 }
      return max(44, height - top - (regular ? MailSpacing.m : filesHeight + Self.pill))
    }

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          VStack(alignment: .leading, spacing: 10) {
            if !model.draft.body.supportsNativeEditing {
              Text(catalog.text("drafts.unsupportedBody"))
            }
            if let review {
              DraftReview(model: model, review: review, catalog: catalog, regular: regular)
                .transition(.opacity)
            }
            // swiftlint:disable:next accessibility_trait_for_button
            DocumentView(
              editor: model.editor, label: catalog.text("drafts.body"), regular: regular,
              minHeight: bodyHeight
            )
            // The body keeps focus under the Format panel, so a tap brings the keyboard back.
            .simultaneousGesture(TapGesture().onEnded { model.editor.showFormat(false) })
            .popover(
              item: $linking, attachmentAnchor: .rect(.rect(linkAnchor)), arrowEdge: .top
            ) { target in
              LinkEditor(target, model: model, catalog: catalog, regular: regular) {
                linking = nil
                model.editor.focus()
              }
              .presentationCompactAdaptation(.sheet)
            }
            .onChange(of: model.draft.body) { linking = nil }
            .anchorPreference(key: BodyAnchor.self, value: .bounds) { $0 }
            ComposerSignature(model: model, catalog: catalog)
            ComposerNotice(model: model, catalog: catalog)
          }
          .textFieldStyle(.plain)
          .padding(.horizontal, regular ? 32 * MailScale.ipadList : 20)
          .padding(.top, top).padding(.bottom, regular ? MailSpacing.m : 0)
          if !regular {
            Spacer(minLength: 0)
            Attachments(model: model, catalog: catalog, regular: false)
              .padding(.horizontal, MailSpacing.xl)
              .onGeometryChange(for: CGFloat.self) {
                $0.size.height
              } action: {
                filesHeight = $0
              }
            // The panel is shorter than the keyboard. The fields stay below it all the same.
            Color.clear.frame(
              height: Self.pill + (model.editor.formatting ? max(0, room - Self.panel - height) : 0)
            )
          }
        }
        .frame(minHeight: regular ? nil : height, alignment: .top)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: review?.id)
        if !regular {
          ComposerFields(
            model: model, catalog: catalog, regular: false, field: $field, subject: $subject,
            chosen: $chosen
          )
          // The frames let the floating buttons cover the end of an empty Cc, but not a recipient.
          .padding(.horizontal, MailSpacing.l)
          .padding(.bottom, field != nil ? 0 : fillsLastField ? 62 : 41.3)
        }
      }
      // The floating buttons leave the recipient entry and Bcc clear.
      .safeAreaPadding(.bottom, regular || field == nil ? 0 : 62)
      .modifier(FollowEntry(field: field, refusals: refusals, scroll: $scroll))
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        // The Format panel takes the keyboard's place, so the page keeps its length.
        if !model.editor.formatting { height = $0 }
      }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height + $0.safeAreaInsets.bottom
      } action: {
        room = $0
      }
      .onChange(of: review?.id) {
        guard let review else { return }
        review.announce(catalog)
        if review.phase != .dropped { scroll.scrollTo(edge: .top) }
      }
      .contentMargins(
        .bottom, !regular && model.editor.formatting ? Self.panel : 0, for: .scrollContent
      )
      .overlay(alignment: .bottomTrailing) {
        if !regular, model.editor.slash == nil, !model.editor.formatting,
          review == nil || (review?.phase == .applied && model.editor.editing)
        {
          HStack(spacing: 10) {
            FormatPill(model: model, catalog: catalog, pickingPhoto: $pickingPhoto)
            WritingTools(model: model, catalog: catalog, promptText: $promptText, regular: false)
              .buttonStyle(.plain)
          }
          .padding(.trailing, MailSpacing.l).padding(.bottom, 10)
        }
      }
      .overlayPreferenceValue(BodyAnchor.self) { anchor in
        if let anchor, let menu = model.editor.slash, !model.busy, !model.question {
          GeometryReader { proxy in
            SlashPanel(
              editor: model.editor, catalog: catalog, menu: menu, origin: proxy[anchor].origin,
              size: proxy.size)
          }
        }
      }
      // Large text can leave a short dock room for only the field with the keyboard.
      .frame(minHeight: regular && (field != nil || subject) ? 0 : 60)
    }
  }

  /// Keeps the recipient entry in view as its row or the keyboard grows, and when Send waits for it.
  private struct FollowEntry: ViewModifier {
    let field: Draft.Field?
    var refusals = 0
    @Binding var scroll: ScrollPosition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
      content
        .scrollPosition($scroll)
        .onChange(of: field) { follow() }
        .onChange(of: refusals) { follow() }
        .onScrollGeometryChange(for: [CGFloat].self) {
          [$0.contentSize.height, $0.visibleRect.height]
        } action: { _, _ in
          follow()
        }
    }

    private func follow() {
      guard let field else { return }
      withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { scroll.scrollTo(id: field) }
    }
  }

  // MARK: - Files and fields

  /// The iPad's files and fields, at the bottom of the composer. Many of them scroll, so that the
  /// body keeps its place.
  private struct PinnedFields: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    /// The height to scroll in, which leaves the body some lines.
    let limit: CGFloat?
    @FocusState.Binding var field: Draft.Field?
    @FocusState.Binding var subject: Bool
    @Binding var chosen: String?
    @State private var scroll = ScrollPosition(idType: Draft.Field.self)
    @State private var height: CGFloat = 0

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          Attachments(model: model, catalog: catalog, regular: true)
            .padding(.bottom, model.draft.attachments?.isEmpty == false ? 13.8 : 0)
          ComposerFields(
            model: model, catalog: catalog, regular: true, field: $field, subject: $subject,
            chosen: $chosen)
        }
        .padding(.horizontal, MailSpacing.xxl * MailScale.ipadList)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          height = $0
        }
      }
      .scrollBounceBehavior(.basedOnSize)
      .modifier(FollowEntry(field: field, scroll: $scroll))
      // At most: a short dock gives the fields what its bars leave.
      .frame(maxHeight: min(height, limit ?? height))
      .layoutPriority(limit != nil || height <= 240 ? 1 : 0)
    }
  }

  private struct Attachments: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    let regular: Bool

    var body: some View {
      FlowLayout(spacing: MailSpacing.s, lineSpacing: MailSpacing.s) {
        ForEach(model.draft.attachments ?? [], id: \.id) { file in
          AttachmentChip(file: file, catalog: catalog, regular: regular) { model.remove(file) }
        }
      }
    }
  }

  private struct AttachmentChip: View {
    let file: DraftAsset
    let catalog: InterfaceCatalog
    let regular: Bool
    let remove: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let large = typeSize.isAccessibilitySize
      HStack(spacing: regular ? 9.2 : 10) {
        HStack(spacing: regular ? 9.2 : 10) {
          Image(systemName: "doc").font(.system(size: regular ? 13.8 : 15))
            .foregroundStyle(colors.secondary).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: large ? file.name.breakable : file.name)
              .font(.subheadline.weight(.semibold)).foregroundStyle(colors.primary)
              .truncationMode(.middle)
            Text(catalog.detail(file)).font(.footnote).foregroundStyle(colors.secondary)
          }
          .lineLimit(large ? nil : 1)
        }
        .accessibilityElement(children: .combine)
        Button(action: remove) {
          Image(systemName: "xmark").font(.system(size: regular ? 18.4 : 19))
            .foregroundStyle(colors.primary)
            .frame(width: regular ? 36.8 : 34, height: 34)
            .touchTarget(width: regular ? 36.8 : 34, height: 34)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(catalog.text("drafts.assets.removeLabel", values: ["name": file.name]))
      }
      .padding(.leading, regular ? 11.5 : MailSpacing.m).padding(.trailing, regular ? 4.6 : 6)
      .padding(.vertical, large ? MailSpacing.s : 0).frame(minHeight: regular ? 49.8 : 50)
      .background(
        colors.quiet,
        in: .rect(cornerRadius: MailRadius.card * (regular ? MailScale.ipadList : 1)))
    }
  }

  /// Subject, then To, Cc and Bcc.
  private struct ComposerFields: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    let regular: Bool
    @FocusState.Binding var field: Draft.Field?
    @FocusState.Binding var subject: Bool
    @Binding var chosen: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    private func label(_ name: String) -> String { catalog.text("drafts." + name) }

    /// The frames show no way to Bcc, so it appears while Cc is edited, and for VoiceOver.
    private var offersBcc: Bool { !model.copies && (field == .cc || voiceOver) }

    /// Rows with something to touch in two of them keep their touch targets 8pt apart: a 52pt
    /// pitch, with the rule.
    private var recipientsHeight: CGFloat {
      let touched = Draft.Field.allCases.filter {
        !model.draft[keyPath: $0.recipients].isEmpty || ($0 == .cc && offersBcc)
      }
      return touched.count > 1 ? 51 : regular ? 40.4 : 43
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        FieldRow(
          title: label("subject"), catalog: catalog, regular: regular, height: regular ? 40.4 : 43
        ) {
          TextField(
            label("subject"),
            text: Binding(
              get: { model.draft.subject },
              set: { text in model.edit { $0.subject = text } }),
            prompt: Text(verbatim: "")
          )
          .accessibilityLabel(label("subject"))
          .focused($subject).frame(minHeight: regular ? 40.4 : 43)
        } select: {
          subject = true
        }
        ForEach(Draft.Field.allCases, id: \.self) { role in
          if role != .bcc || model.copies {
            Recipients(
              role: role, model: model, catalog: catalog, regular: regular,
              rowHeight: recipientsHeight, offersBcc: role == .cc && offersBcc, field: $field,
              chosen: $chosen)
          }
        }
        if model.needsRecipient {
          Text(label("recipient.required")).font(.footnote)
            .foregroundStyle(MailColors(scheme: scheme).secondary)
            // Clear of iPhone's floating buttons.
            .padding(.leading, regular ? 82.8 : 90).padding(.bottom, regular ? MailSpacing.s : 33)
        }
      }
      .textFieldStyle(.plain).font(regular ? .subheadline : .body)
      .foregroundStyle(MailColors(scheme: scheme).primary)
    }
  }

  /// A rule, then a label in the right-aligned column beside its value. At the accessibility sizes
  /// the label goes above the value, which then has the whole width.
  private struct FieldRow<Content: View>: View {
    let title: String
    let catalog: InterfaceCatalog
    let regular: Bool
    let height: CGFloat
    @ViewBuilder let content: Content
    /// A tap beside the text edits the field, as a tap in the text does.
    let select: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let large = typeSize.isAccessibilitySize
      let layout =
        large
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
        : AnyLayout(HStackLayout(alignment: .top, spacing: regular ? 9.2 : 10))
      VStack(spacing: 0) {
        colors.separator.frame(height: 1)
        layout {
          Text(catalog.text("drafts.fieldLabel", values: ["field": title]))
            .foregroundStyle(colors.secondary).lineLimit(1).minimumScaleFactor(0.8)
            .frame(
              width: large ? nil : regular ? 73.6 : 80, height: large ? nil : height,
              alignment: .trailing
            )
            .padding(.top, large ? MailSpacing.s : 0).accessibilityHidden(true)
            .allowsHitTesting(false)
          content.frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .background {
        // VoiceOver reaches the field itself.
        Button(action: select) { Color.clear.contentShape(.rect) }
          .buttonStyle(.plain).accessibilityHidden(true)
      }
    }
  }

  private struct Recipients: View {
    let role: Draft.Field
    let model: ComposerModel
    let catalog: InterfaceCatalog
    let regular: Bool
    let rowHeight: CGFloat
    let offersBcc: Bool
    @FocusState.Binding var field: Draft.Field?
    @Binding var chosen: String?
    @Environment(\.colorScheme) private var scheme
    private var people: [Draft.Recipient] { model.draft[keyPath: role.recipients] }
    private var height: CGFloat { regular ? 23.6 : 28 }
    private func label(_ name: String) -> String { catalog.text("drafts." + name) }

    private func remove(_ person: Draft.Recipient) {
      model.edit { $0[keyPath: role.recipients].removeAll { $0 == person } }
      chosen = nil
    }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let name = label("fields." + role.rawValue.lowercased())
      let gap = MailSpacing.s * (regular ? MailScale.ipadList : 1)
      FieldRow(title: name, catalog: catalog, regular: regular, height: rowHeight) {
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: gap) {
            // The entry takes a line of its own only to type in.
            let typing = field == role || !model.draft[entry: role].isEmpty
            // The lines keep the tokens' touch targets 8pt apart, as a tap removes a recipient.
            FlowLayout(spacing: gap, lineSpacing: 52 - height, lastWidth: typing ? 120 : 1) {
              ForEach(people, id: \.address) { person in
                RecipientToken(
                  person: person, field: name, catalog: catalog, regular: regular,
                  chosen: chosen == person.address, invalid: model.cannotCarry(person)
                ) { remove(person) }
              }
              entry(name)
            }
            .scrollTargetLayout()
            .padding(.vertical, (rowHeight - height) / 2)
            if offersBcc {
              Button {
                model.showCopies()
                field = .bcc
              } label: {
                Text(label("fields.bcc")).foregroundStyle(colors.secondary)
                  .frame(minWidth: 44, minHeight: height).touchTarget(height: height)
              }
              .buttonStyle(.plain)
            }
          }
          if let notice = model.notices[role] {
            Text(label(notice == .duplicate ? "recipient.duplicate" : "recipient.invalid"))
              .font(.footnote).foregroundStyle(colors.secondary).padding(.bottom, MailSpacing.s)
          }
        }
      } select: {
        field = role
      }
      .onChange(of: model.draft[entry: role]) { chosen = nil }
    }

    private func entry(_ name: String) -> some View {
      RecipientEntry(
        name: name, role: role, model: model,
        prompt: Text(people.isEmpty ? label("addRecipients") : "")
          .foregroundStyle(MailColors(scheme: scheme).secondary), field: $field
      )
      .autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(.emailAddress)
      .frame(minHeight: height).id(role)
      // Delete in an empty field chooses the last recipient, then removes it.
      .onKeyPress(phases: [.down, .repeat]) { press in
        guard press.key == .delete || press.key == "\u{7f}", model.draft[entry: role].isEmpty,
          let last = people.last
        else {
          chosen = nil
          return .ignored
        }
        if chosen == last.address { remove(last) } else { chosen = last.address }
        return .handled
      }
    }
  }

  private struct RecipientToken: View {
    let person: Draft.Recipient
    let field: String
    let catalog: InterfaceCatalog
    let regular, chosen, invalid: Bool
    let remove: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let large = typeSize.isAccessibilitySize
      let height: CGFloat = regular ? 23.6 : 28
      let style = colors.recipientToken(chosen: chosen, invalid: invalid)
      Button(action: remove) {
        // Without a language, a part of an address longer than the line takes no hyphen.
        Text(person.name ?? (large ? person.address.wrappable : person.address))
          .typesettingLanguage(.init(identifier: "zxx"), isEnabled: large && person.name == nil)
          .lineLimit(large ? nil : 1).truncationMode(.middle)
          .foregroundStyle(style.text)
          .padding(.horizontal, regular ? 9.2 : 10).frame(minWidth: 44, minHeight: height)
          .background(
            style.fill,
            in: .rect(cornerRadius: MailRadius.control * (regular ? MailScale.ipadList : 1))
          )
          .touchTarget(height: height)
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(chosen ? .isSelected : [])
      .accessibilityLabel(
        catalog.text(
          "drafts.recipientLabel",
          values: [
            "field": field,
            "recipient": person.name.map {
              catalog.text("drafts.namedAddress", values: ["name": $0, "address": person.address])
            } ?? person.address,
          ])
      )
      .accessibilityValue(invalid ? catalog.text("drafts.sendRefused.addresses") : "")
      .accessibilityHint(catalog.text("drafts.removeRecipient"))
    }
  }
#endif
