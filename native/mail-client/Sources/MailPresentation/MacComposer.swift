#if os(macOS)
  import MailDomain
  import MailEngine
  import SwiftUI

  /// The Mac composer: the overlay docked under the reader, or a New Message window, whose title
  /// bar holds its header.
  struct MacComposeForm: View {
    @Bindable var model: ComposerModel
    let catalog: InterfaceCatalog
    let placement: ComposerModel.Placement
    let focus: (ComposerTextView) -> Void
    @Environment(\.colorScheme) private var scheme
    @FocusState private var field: Draft.Field?
    @State private var linking: LinkTarget?
    private var colors: MailColors { MailColors(scheme: scheme) }
    private func label(_ name: String) -> String { catalog.text("drafts." + name) }
    private func perform(_ action: ComposerModel.Action) { Task { await model.perform(action) } }

    var body: some View {
      VStack(spacing: 0) {
        if placement == .window {
          titleBar
          rule
        } else {
          header
        }
        MacFormatBar(model: model, catalog: catalog, linking: $linking)
          .padding(.leading, placement == .window ? 17 : MailSpacing.xxl)
        if placement == .window { rule }
        MacComposerBody(
          model: model, catalog: catalog, inset: placement == .window ? 20 : 12, linking: $linking
        ) { focus(model.editor.view) }
        MacComposerFields(model: model, catalog: catalog, field: $field)
          .padding(.bottom, placement == .window ? 6 : 0)
        if placement != .window {
          rule
          HStack {
            MacSenderMenu(model: model, catalog: catalog)
            Spacer()
            MacSendButton(model: model, catalog: catalog)
          }
          .padding(.leading, MailSpacing.xxl).padding(.trailing, MailSpacing.l)
          .padding(.top, MailSpacing.s).padding(.bottom, MailSpacing.m)
        }
      }
      .font(.body).foregroundStyle(colors.primary)
      .disabled(model.busy)
      .background(colors.content)
      .onExitCommand { if placement == .dock { perform(.close) } }
      .accessibilityAction(.escape) { if placement == .dock { perform(.close) } }
      .onAppear { if model.needsRecipient { field = .to } else { focus(model.editor.view) } }
      .onChange(of: field) { previous, _ in
        if let previous { model.enter(model.draft[entry: previous], in: previous, finish: true) }
      }
      .alert(
        label("saveQuestion"),
        isPresented: Binding(
          get: { model.question }, set: { if !$0 { model.dismissQuestion() } })
      ) {
        Button(label("saveAction")) { perform(.save) }
        Button(label("dontSave"), role: .destructive) { perform(.discard) }
        Button(catalog.text("common.cancel"), role: .cancel) { model.keepEditing() }
      } message: {
        Text(label("saveQuestionDetail"))
      }
      .confirmationDialog(label("discardConfirm"), isPresented: $model.confirmingDiscard) {
        Button(label("discardDraft"), role: .destructive) { perform(.discard) }
      }
      .dropDestination(for: URL.self) { urls, _ in
        guard model.accepts(dropped: urls) else { return false }
        Task { await model.attach(urls) }
        return true
      }
      .fileImporter(isPresented: $model.picking, allowedContentTypes: [.data]) { result in
        Task { await model.imported(result) }
      }
    }

    private var rule: some View { colors.separator.frame(height: 1) }

    private var title: some View {
      Text(model.title(in: placement, catalog: catalog)).fontWeight(.semibold).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
    }

    private var header: some View {
      HStack(spacing: MailSpacing.s) {
        title
        if model.canExpand {
          MacBarButton(label("openInWindow"), symbol: "arrow.up.left.and.arrow.down.right") {
            perform(.expand)
          }
        }
        MacBarButton(label("discardDraft"), symbol: "trash") { model.confirmingDiscard = true }
      }
      .padding(.leading, 32).padding(.trailing, MailSpacing.l).padding(.top, 10).padding(.bottom, 2)
    }

    private var titleBar: some View {
      HStack(spacing: 10) {
        title
        if let commands = model.commands {
          MacCommandButton(catalog: catalog, compact: true, action: commands)
        }
        MacSenderMenu(model: model, catalog: catalog).layoutPriority(1)
        Menu {
          Button(label("discard"), role: .destructive) { model.confirmingDiscard = true }
        } label: {
          Image(systemName: "ellipsis").font(.system(size: 14)).accessibilityHidden(true)
            .frame(width: 32, height: 28).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(label("actions")).help(label("actions"))
        MacSendButton(model: model, catalog: catalog)
      }
      // The window controls sit in the leading space.
      .padding(.leading, 98).padding(.trailing, 17).padding(.top, 2).frame(height: 52)
    }
  }

  private struct MacBarButton: View {
    let title, symbol: String
    let size: CGFloat
    let action: () -> Void

    init(_ title: String, symbol: String, size: CGFloat = 14, action: @escaping () -> Void) {
      self.title = title
      self.symbol = symbol
      self.size = size
      self.action = action
    }

    var body: some View {
      Button(action: action) { Image(systemName: symbol).accessibilityHidden(true) }
        .buttonStyle(MacBarStyle(on: false, size: size)).accessibilityLabel(title).help(title)
    }
  }

  private struct MacBarStyle: ButtonStyle {
    let on: Bool
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
      let colors = MailColors(scheme: scheme)
      configuration.label.font(.system(size: size)).foregroundStyle(colors.primary)
        .frame(width: 32, height: 28)
        .background(
          on || configuration.isPressed ? colors.selection : hovered ? colors.quiet : .clear,
          in: .rect(cornerRadius: MailRadius.control)
        )
        // Not by fill alone, so that a control that is on also shows without color.
        .overlay {
          if on {
            RoundedRectangle(cornerRadius: MailRadius.control)
              .strokeBorder(colors.ink, lineWidth: 2)
          }
        }
        .opacity(enabled ? 1 : 0.35).contentShape(Rectangle())
        .onHover { hovered = enabled && $0 }
    }
  }

  private struct MacBarToggle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
      Button {
        configuration.isOn.toggle()
      } label: {
        configuration.label.labelStyle(.iconOnly)
      }
      .buttonStyle(MacBarStyle(on: configuration.isOn, size: 17))
    }
  }

  /// Text style, marks, lists, link and files. Every control follows the body's selection.
  private struct MacFormatBar: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    @Binding var linking: LinkTarget?
    @Environment(\.colorScheme) private var scheme
    private var editor: BodyEditor { model.editor }
    private func label(_ name: String) -> String { catalog.text("drafts." + name) }

    private static let marks: [(Draft.Span.Mark, String)] = [
      (.bold, "bold"), (.italic, "italic"), (.underline, "underline"),
      (.strikethrough, "strikethrough"),
    ]
    private static let lists: [(Draft.Block.Kind, String)] = [
      (.bulleted, "list.bullet"), (.numbered, "list.number"),
    ]

    var body: some View {
      HStack(spacing: MailSpacing.xs) {
        Group {
          MacTextStyleMenu(model: model, catalog: catalog)
          separator
          ForEach(Self.marks, id: \.0) { mark, symbol in
            toggle(label("marks." + mark.rawValue), symbol, on: model.format.marks.contains(mark)) {
              editor.toggle(mark)
            }
          }
          separator
          ForEach(Self.lists, id: \.0) { kind, symbol in
            toggle(label("blocks." + kind.rawValue), symbol, on: model.format.kind == kind) {
              editor.toggle(kind)
            }
          }
          MacBarButton(
            label(model.format.link?.destination == "" ? "link.add" : "link.edit"), symbol: "link"
          ) {
            guard let link = model.format.link else { return }
            editor.show(link)
            linking = LinkTarget(link: link, source: model.draft.body)
          }
          .disabled(model.format.link == nil)
        }
        .disabled(!model.draft.body.supportsNativeEditing)
        Spacer(minLength: 0)
        MacBarButton(label("assets.attachFile"), symbol: "paperclip") { model.picking = true }
          .keyboardShortcut("a", modifiers: [.command, .shift])
        if !model.templates.isEmpty { templates }
      }
      .padding(.trailing, MailSpacing.l).padding(.vertical, MailSpacing.xs)
      .accessibilityElement(children: .contain).accessibilityLabel(label("formatting"))
    }

    private var separator: some View {
      MailColors(scheme: scheme).separator.frame(width: 1, height: 16)
    }

    private func toggle(
      _ title: String, _ symbol: String, on: Bool, action: @escaping () -> Void
    ) -> some View {
      Toggle(title, systemImage: symbol, isOn: Binding(get: { on }, set: { _ in action() }))
        .toggleStyle(MacBarToggle()).help(title)
    }

    private var templates: some View {
      Menu {
        ForEach(model.templates) { template in
          Button(template.name) { model.insert(template) }
        }
      } label: {
        Image(systemName: "doc.on.doc").font(.system(size: 14)).accessibilityHidden(true)
          .frame(width: 32, height: 28).contentShape(Rectangle())
      }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel(label("templates.menu")).help(label("templates.menu"))
    }
  }

  private struct MacTextStyleMenu: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    @Environment(\.colorScheme) private var scheme

    private func name(_ kind: Draft.Block.Kind) -> String {
      catalog.text("drafts.blocks." + (kind == .paragraph ? "body" : kind.rawValue))
    }

    var body: some View {
      let kind = model.format.kind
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
        HStack(spacing: 6) {
          Image(systemName: "textformat").font(.system(size: 11)).accessibilityHidden(true)
          // A table has no text style. A list is body text, whose own button shows it, so that the
          // bar keeps its place under the pointer.
          Text(kind == .table ? "" : name(kind.isList ? .paragraph : kind)).lineLimit(1)
          Image(systemName: "chevron.up.chevron.down").font(.system(size: 9))
            .foregroundStyle(MailColors(scheme: scheme).secondary).accessibilityHidden(true)
        }
        .padding(.leading, MailSpacing.s).padding(.trailing, 6).frame(height: 28)
        .contentShape(Rectangle())
      }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
      .accessibilityLabel(catalog.text("drafts.textStyle")).accessibilityValue(name(kind))
      .help(catalog.text("drafts.textStyle"))
    }
  }

  /// What the Link Editor opened on, which stays the same while it is open.
  private struct LinkTarget: Identifiable {
    let id = UUID()
    let link: DraftLink
    let source: [Draft.Block]
  }

  /// Opens on the link at the caret, or on selected text to link.
  private struct MacLinkEditor: View {
    let link: DraftLink
    let source: [Draft.Block]
    let model: ComposerModel
    let catalog: InterfaceCatalog
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @State private var text: String
    @State private var destination: String
    @State private var checked = false

    init(
      link: DraftLink, source: [Draft.Block], model: ComposerModel, catalog: InterfaceCatalog,
      close: @escaping () -> Void
    ) {
      self.link = link
      self.source = source
      self.model = model
      self.catalog = catalog
      self.close = close
      _text = State(initialValue: link.text)
      _destination = State(initialValue: link.destination)
    }

    private func label(_ name: String) -> String { catalog.text("drafts.link." + name) }
    /// The Light frame draws the labels and the hint in the primary color, the Dark one does not.
    private var caption: Color {
      let colors = MailColors(scheme: scheme)
      return scheme == .dark ? colors.secondary : colors.primary
    }
    private var target: String? {
      DraftLink.accepts(text: text) ? DraftLink.destination(destination) : nil
    }

    private func finish(_ text: String, _ destination: String?) {
      model.editor.link(link, of: source, text: text, to: destination)
      close()
    }

    private func apply() {
      checked = true
      if let target { finish(text, target) }
    }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let invalid =
        checked && !destination.allSatisfy(\.isWhitespace)
        && DraftLink.destination(destination) == nil
      VStack(alignment: .leading, spacing: 10) {
        row("text", $text)
        row("destination", $destination, prompt: label("placeholder")).focused($focused)
        Text(label(invalid ? "invalid" : "hint")).font(.subheadline)
          .foregroundStyle(invalid ? colors.destructive : caption)
          .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: MailSpacing.s) {
          Spacer()
          if !link.destination.isEmpty {
            Button(label("remove"), role: .destructive) { finish(link.text, nil) }
              .buttonStyle(MacFilledStyle(tone: .destructive))
          }
          Button(label("apply"), action: apply).keyboardShortcut(.defaultAction)
            .buttonStyle(MacFilledStyle(tone: .primary)).disabled(target == nil)
        }
      }
      .font(.body).padding(14).frame(width: 340)
      .background(colors.panel.opacity(0.92))
      .onSubmit(apply).onExitCommand(perform: close)
      .onAppear { focused = true }
      .onChange(of: focused) { if !focused { checked = true } }
      .onChange(of: invalid) {
        if invalid { AccessibilityNotification.Announcement(label("invalid")).post() }
      }
    }

    private func row(_ name: String, _ value: Binding<String>, prompt: String = "") -> some View {
      let colors = MailColors(scheme: scheme)
      return HStack(spacing: MailSpacing.s) {
        Text(label(name)).foregroundStyle(caption).frame(width: 36, alignment: .leading)
          .accessibilityHidden(true)
        TextField(
          label(name), text: value, prompt: Text(prompt).foregroundStyle(colors.secondary)
        )
        .textFieldStyle(.plain).padding(.horizontal, MailSpacing.s).frame(height: 26)
        .background(colors.quiet, in: .rect(cornerRadius: MailRadius.control))
      }
    }
  }

  private struct MacComposerBody: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    /// The space above the first line.
    let inset: CGFloat
    @Binding var linking: LinkTarget?
    let focusBody: () -> Void
    @State private var height: CGFloat = 0

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          if !model.draft.body.supportsNativeEditing {
            Text(catalog.text("drafts.unsupportedBody"))
          }
          NativeBody(
            editor: model.editor, label: catalog.text("drafts.body"),
            minHeight: extras ? 100 : max(22, height - inset - 12)
          )
          .popover(
            item: $linking,
            attachmentAnchor: .rect(
              .rect(linking == nil ? .zero : model.editor.selectedRect)),
            arrowEdge: .bottom
          ) { target in
            MacLinkEditor(
              link: target.link, source: target.source, model: model, catalog: catalog
            ) {
              linking = nil
              focusBody()
            }
          }
          .onChange(of: model.draft.body) { linking = nil }
          ComposerSignature(model: model, catalog: catalog)
          ComposerNotice(model: model, catalog: catalog)
        }
        .textFieldStyle(.plain)
        .padding(.horizontal, 32).padding(.top, inset).padding(.bottom, MailSpacing.m)
      }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        height = $0
      }
      .frame(minHeight: 60)
    }

    /// Whether anything follows the body in its page.
    private var extras: Bool {
      let draft = model.draft
      return draft.signature != nil || draft.quoted != nil || model.offered != nil
        || model.notice != nil || !draft.body.supportsNativeEditing
    }
  }

  /// Attachments, Subject and the recipients, at the bottom of the composer.
  private struct MacComposerFields: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    @FocusState.Binding var field: Draft.Field?
    @Environment(\.colorScheme) private var scheme
    @State private var height: CGFloat = 0
    private var draft: Draft { model.draft }
    private func label(_ name: String) -> String { catalog.text("drafts." + name) }

    var body: some View {
      // Many files or recipients scroll, so that the body keeps its place.
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if let files = draft.attachments, !files.isEmpty {
            MacFlow(spacing: MailSpacing.s, lineSpacing: MailSpacing.s) {
              ForEach(files, id: \.id) { file in
                MacAttachment(file: file, catalog: catalog) { model.remove(file) }
              }
            }
            .padding(.bottom, MailSpacing.m)
          }
          MacFieldRow(title: label("subject"), catalog: catalog) {
            TextField(
              label("subject"),
              text: Binding(
                get: { draft.subject }, set: { text in model.edit { $0.subject = text } }),
              prompt: Text(verbatim: "")
            )
            .textFieldStyle(.plain).frame(height: 35)
          }
          ForEach(Draft.Field.allCases, id: \.self) { role in
            if role != .bcc || model.copies {
              MacRecipients(role: role, model: model, catalog: catalog, field: $field)
            }
          }
          if model.needsRecipient {
            Text(label("recipient.required")).font(.subheadline)
              .foregroundStyle(MailColors(scheme: scheme).secondary)
              .padding(.leading, 72).padding(.bottom, MailSpacing.s)
          }
        }
        .padding(.horizontal, MailSpacing.xxl)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          height = $0
        }
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(maxHeight: height).fixedSize(horizontal: false, vertical: height <= 240)
      .layoutPriority(height <= 240 ? 1 : 0)
    }
  }

  /// A rule, then a label in the right-aligned column beside its value.
  private struct MacFieldRow<Content: View>: View {
    let title: String
    let catalog: InterfaceCatalog
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      VStack(spacing: 0) {
        colors.separator.frame(height: 1)
        HStack(alignment: .top, spacing: MailSpacing.s) {
          Text(catalog.text("drafts.fieldLabel", values: ["field": title]))
            .foregroundStyle(colors.secondary).lineLimit(1).minimumScaleFactor(0.8)
            .frame(width: 64, height: 35, alignment: .trailing).accessibilityHidden(true)
          content.frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
  }

  private struct MacRecipients: View {
    let role: Draft.Field
    let model: ComposerModel
    let catalog: InterfaceCatalog
    @FocusState.Binding var field: Draft.Field?
    @State private var chosen: String?
    @State private var hovered = false
    @FocusState private var copying: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    private var people: [Draft.Recipient] { model.draft[keyPath: role.recipients] }
    private func label(_ name: String) -> String { catalog.text("drafts." + name) }

    private func remove(_ person: Draft.Recipient) {
      model.edit { $0[keyPath: role.recipients].removeAll { $0 == person } }
      chosen = nil
      field = role
    }

    /// The field keeps the focus, so that Delete never reaches the mail behind the composer.
    private func choose(_ person: Draft.Recipient) {
      chosen = person.address
      field = role
    }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let name = label("fields." + role.rawValue.lowercased())
      MacFieldRow(title: name, catalog: catalog) {
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: MailSpacing.s) {
            MacFlow(spacing: MailSpacing.s, lineSpacing: MailSpacing.s, fillsLast: true) {
              ForEach(people, id: \.address) { token($0, field: name) }
              entry(name)
            }
            .padding(.vertical, 7.5)
            if role == .cc, !model.copies {
              Button(label("fields.bcc")) {
                model.showCopies()
                field = .bcc
              }
              .buttonStyle(.plain).focused($copying)
              // The frames show no control here, so it appears with the pointer or the focus.
              // Clear, not transparent, which would also hide it from VoiceOver.
              .foregroundStyle(hovered || copying || field == .cc ? colors.secondary : .clear)
            }
          }
          if let notice = model.notices[role] {
            Text(label(notice == .duplicate ? "recipient.duplicate" : "recipient.invalid"))
              .font(.subheadline).foregroundStyle(colors.secondary).padding(.bottom, MailSpacing.s)
          }
        }
      }
      .contentShape(Rectangle()).onHover { hovered = $0 }
      .onChange(of: field) { if field != role { chosen = nil } }
      .onChange(of: model.draft[entry: role]) { chosen = nil }
      // A caret or selection that moves takes Delete back to the text. The selection that the
      // focus brings arrives before the field has it, so a click on a recipient keeps its choice.
      .onReceive(
        NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)
      ) { _ in if field == role { chosen = nil } }
    }

    private func entry(_ name: String) -> some View {
      TextField(
        name,
        text: Binding(get: { model.draft[entry: role] }, set: { model.enter($0, in: role) }),
        prompt: Text(people.isEmpty ? label("addRecipients") : "")
          .foregroundStyle(MailColors(scheme: scheme).secondary)
      )
      .textFieldStyle(.plain).autocorrectionDisabled().frame(height: 20)
      .focused($field, equals: role)
      .onSubmit { model.enter(model.draft[entry: role], in: role, finish: true) }
      // Delete removes the chosen recipient, or chooses the last one when there is no text.
      // The key sends U+007F, where SwiftUI's `.delete` is U+0008.
      .onKeyPress(phases: [.down, .repeat]) { press in
        guard press.key == .delete || press.key == "\u{7f}" else {
          chosen = nil
          return .ignored
        }
        // Delete belongs to an input method while it composes.
        let editor = NSApp.currentEvent?.window?.firstResponder as? NSTextView
        if editor?.hasMarkedText() == true { return .ignored }
        if let person = people.first(where: { $0.address == chosen }) {
          remove(person)
        } else if model.draft[entry: role].isEmpty, let last = people.last {
          chosen = last.address
        } else {
          return .ignored
        }
        return .handled
      }
    }

    private func token(_ person: Draft.Recipient, field name: String) -> some View {
      let colors = MailColors(scheme: scheme)
      let selected = chosen == person.address
      let wraps = typeSize.isAccessibilitySize
      return Button {
        choose(person)
      } label: {
        Text(person.name ?? (wraps ? person.address.wrappable : person.address))
          .lineLimit(wraps ? nil : 1).truncationMode(.middle)
          .foregroundStyle(selected ? colors.accentOnFill : colors.primary)
          .padding(.horizontal, MailSpacing.s).frame(minHeight: 20)
          .background(
            selected ? colors.accent : colors.quiet, in: .rect(cornerRadius: MailRadius.control)
          )
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain).focusable(false).help(person.address)
      .contextMenu { Button(label("removeRecipient")) { remove(person) } }
      .accessibilityAddTraits(selected ? .isSelected : [])
      .accessibilityLabel(
        catalog.text(
          "drafts.recipientLabel",
          values: [
            "field": name,
            "recipient": person.name.map {
              catalog.text("drafts.namedAddress", values: ["name": $0, "address": person.address])
            } ?? person.address,
          ])
      )
      .accessibilityAction(named: label("removeRecipient")) { remove(person) }
    }
  }

  private extension InterfaceCatalog {
    func fileSize(_ bytes: Int) -> String {
      func size(_ unit: Int) -> [String: String] {
        let number = Double(bytes) / Double(unit)
        return [
          "size": number.formatted(.number.precision(.fractionLength(0...1)).locale(locale))
        ]
      }
      if bytes < 1024 { return text("attachment.bytes", count: bytes, values: size(1)) }
      return bytes < 1024 * 1024
        ? text("attachment.kilobytes", values: size(1024))
        : text("attachment.megabytes", values: size(1024 * 1024))
    }
  }

  private struct MacAttachment: View {
    let file: DraftAsset
    let catalog: InterfaceCatalog
    let remove: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    /// "PDF · 291 KB", or why the file is not there yet.
    private var detail: String {
      guard file.state == .complete, let size = file.size else {
        return catalog.text(
          "drafts.assets.status." + (file.state == .importing ? "importing" : "notAdded"))
      }
      let type = URL(filePath: file.name).pathExtension.uppercased()
      let bytes = catalog.fileSize(size)
      return type.isEmpty
        ? bytes : catalog.text("drafts.assets.typeSize", values: ["type": type, "size": bytes])
    }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      HStack(spacing: MailSpacing.s) {
        HStack(spacing: MailSpacing.s) {
          Image(systemName: "doc").font(.system(size: 12)).foregroundStyle(colors.secondary)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: typeSize.isAccessibilitySize ? file.name.breakable : file.name)
              .fontWeight(.semibold).truncationMode(.middle).frame(minHeight: 16)
            Text(detail).font(.subheadline).foregroundStyle(colors.secondary)
              .frame(height: 14)
          }
          .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        }
        .accessibilityElement(children: .combine)
        MacBarButton(
          catalog.text("drafts.assets.removeLabel", values: ["name": file.name]),
          symbol: "xmark", size: 16, action: remove)
      }
      .padding(.leading, 10).padding(.trailing, MailSpacing.xs).frame(minHeight: 42)
      .background(colors.quiet, in: .rect(cornerRadius: MailRadius.card))
    }
  }

  private struct MacSenderMenu: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    @State private var anchor = NSView()
    // The menu keeps only weak references to its target and delegate.
    @State private var choices: MacSenderChoices?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let draft = model.draft
      let name = catalog.text("drafts.sendFrom", values: ["address": draft.from])
      let open = {
        let choices = MacSenderChoices(model: model, detail: NSColor(colors.secondary))
        self.choices = choices
        // AppKit draws the menu 5pt above this point. The frame leaves 2pt below From. Where
        // AppKit would cut the menu off, it opens above if there is more room.
        let height = choices.menu.size.height
        var top: CGFloat = -7
        if let window = anchor.window, let screen = window.screen?.visibleFrame {
          let from = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
          let below = from.minY - screen.minY
          if below < height + 2, screen.maxY - from.maxY > below {
            top = anchor.bounds.maxY + 2 + height - 5
          }
        }
        choices.menu.popUp(positioning: nil, at: NSPoint(x: 0, y: top), in: anchor)
      }
      Button(action: open) {
        HStack(spacing: 6) {
          Text(catalog.text("drafts.fromLabel")).foregroundStyle(colors.secondary)
          Text(verbatim: typeSize.isAccessibilitySize ? draft.from.wrappable : draft.from)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1).truncationMode(.middle)
          Image(systemName: "chevron.up.chevron.down").font(.system(size: 10))
            .foregroundStyle(colors.secondary).accessibilityHidden(true)
        }
        .padding(.leading, 10).padding(.trailing, MailSpacing.s).frame(minHeight: 28)
        .background(colors.quiet, in: .rect(cornerRadius: MailRadius.control))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .background { MenuAnchor(view: anchor) }
      // VoiceOver announces a control that opens a menu, not a plain button.
      .accessibilityRepresentation {
        Menu(name) {
        } primaryAction: {
          open()
        }
      }
    }
  }

  private struct MenuAnchor: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
  }

  /// The From menu. SwiftUI's menu ignores a color on its heading and keeps a second line's on the
  /// highlighted row, and `NSMenuItem.subtitle` takes none, so attributed titles draw both.
  final class MacSenderChoices: NSObject, NSMenuDelegate {
    let menu = NSMenu()
    private let model: ComposerModel
    private let detail: NSColor

    init(model: ComposerModel, detail: NSColor) {
      self.model = model
      self.detail = detail
      super.init()
      menu.delegate = self
      menu.minimumWidth = 240
      let profile = model.senderMenu?.profile() ?? ""
      let heading = NSMenuItem.sectionHeader(title: profile)
      heading.attributedTitle = NSAttributedString(
        string: profile,
        attributes: [
          .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: detail,
        ])
      menu.addItem(heading)
      for sender in model.senders {
        let item = menu.addItem(
          withTitle: sender.address, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = sender
        item.state =
          model.draft.connection == sender.connection && model.draft.from == sender.address
          ? .on : .off
        item.onStateImage = Self.check
        item.attributedTitle = title(sender, highlighted: false)
      }
    }

    /// The frame's thin check. AppKit draws a symbol in its own heavier weight, so this is an image.
    /// Its 7pt width, without the symbol's margins, also starts the text where the frame does.
    private static let check: NSImage = {
      let symbol = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 8.5, weight: .regular))
      let image = NSImage(size: NSSize(width: 7, height: 10), flipped: false) { _ in
        guard let symbol else { return false }
        symbol.draw(
          in: NSRect(origin: NSPoint(x: -1, y: (10 - symbol.size.height) / 2), size: symbol.size))
        return true
      }
      image.isTemplate = true
      return image
    }()

    private func title(_ sender: Draft.Sender, highlighted: Bool) -> NSAttributedString {
      // The frame's rows are 40pt, and the addresses start 4pt after the heading.
      func paragraph(_ height: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = 4
        style.headIndent = 4
        style.minimumLineHeight = height
        return style
      }
      let title = NSMutableAttributedString(
        string: sender.address,
        attributes: [.font: NSFont.menuFont(ofSize: 13), .paragraphStyle: paragraph(18)])
      if let line = model.senderMenu?.detail(sender) {
        title.append(
          NSAttributedString(
            string: "\n" + line,
            attributes: [
              .font: NSFont.systemFont(ofSize: 11),
              .foregroundColor: highlighted ? .selectedMenuItemTextColor : detail,
              .paragraphStyle: paragraph(16), .baselineOffset: 1,
            ]))
      }
      return title
    }

    // AppKit turns only text without its own color white on the highlight.
    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
      for row in menu.items {
        guard let sender = row.representedObject as? Draft.Sender else { continue }
        row.attributedTitle = title(sender, highlighted: row === item)
      }
    }

    @objc private func choose(_ item: NSMenuItem) {
      guard let sender = item.representedObject as? Draft.Sender else { return }
      model.choose(sender)
    }
  }

  /// Send and Apply, or Remove Link when not prominent.
  struct MacFilledStyle: ButtonStyle {
    enum Tone { case primary, secondary, destructive }
    let tone: Tone
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
      let colors = MailColors(scheme: scheme)
      let foreground =
        switch tone {
        case .primary: colors.accentOnFill
        case .secondary: colors.primary
        case .destructive: colors.destructive
        }
      configuration.label.fontWeight(tone == .primary ? .semibold : .regular)
        .foregroundStyle(foreground)
        .padding(.horizontal, MailSpacing.m).frame(height: 28)
        .background(
          tone == .primary ? colors.accent : colors.quiet,
          in: .rect(cornerRadius: MailRadius.control)
        )
        .compositingGroup().opacity(!enabled ? 0.4 : configuration.isPressed ? 0.8 : 1)
        .contentShape(Rectangle()).fixedSize()
    }
  }

  private struct MacSendButton: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog

    var body: some View {
      let refusal = model.sendProblem
      Button(catalog.text("drafts.send")) { Task { await model.perform(.send) } }
        .buttonStyle(MacFilledStyle(tone: .primary))
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(refusal != nil || model.question)
        .help(refusal?.reason(catalog) ?? "")
        .accessibilityHint(refusal?.reason(catalog) ?? "")
    }
  }

  /// Wraps its views to new lines. `fillsLast` gives the last one the rest of its line.
  private struct MacFlow: Layout {
    let spacing, lineSpacing: CGFloat
    var fillsLast = false

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
      var frames = [CGRect]()
      var origin = CGPoint.zero
      var line: CGFloat = 0
      for (index, view) in subviews.enumerated() {
        let fills = fillsLast && index == subviews.count - 1
        var size = view.sizeThatFits(.init(width: fills ? 120 : width, height: nil))
        if origin.x > 0, origin.x + min(size.width, width) > width {
          origin = CGPoint(x: 0, y: origin.y + line + lineSpacing)
          line = 0
        }
        if fills { size.width = width - origin.x }
        frames.append(CGRect(origin: origin, size: size))
        origin.x += size.width + spacing
        line = max(line, size.height)
      }
      return frames
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
      let width = proposal.width ?? 400
      return CGSize(width: width, height: frames(width, subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(
      in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
      for (view, frame) in zip(subviews, frames(bounds.width, subviews)) {
        view.place(
          at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
          proposal: .init(frame.size))
      }
    }
  }
#endif
