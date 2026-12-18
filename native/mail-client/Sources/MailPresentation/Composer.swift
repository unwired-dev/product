import MailDomain
import MailEngine
import SwiftUI
import UniformTypeIdentifiers

extension View {
  /// Install once on the window, outside branches that change with the size class.
  public func composer(
    _ model: Binding<ComposerModel?>, readerWidth: CGFloat, catalog: InterfaceCatalog
  ) -> some View {
    modifier(ComposerHost(model: model, readerWidth: readerWidth, catalog: catalog))
  }
}

private struct ComposerHost: ViewModifier {
  @Binding var model: ComposerModel?
  let readerWidth: CGFloat
  let catalog: InterfaceCatalog
  @Environment(\.colorScheme) private var scheme
  #if os(iOS)
    @Environment(\.horizontalSizeClass) private var size
    var compact: Bool { size == .compact }
  #else
    var compact: Bool { false }
  #endif

  func body(content: Content) -> some View {
    content.overlay {
      if let model, !model.sheet {
        GeometryReader { bounds in
          let placement = model.placement(compact: compact)
          let dock = placement == .dock
          let card = placement == .card
          let height = bounds.size.height
          #if os(macOS)
            // 70% of the whole window, which continues under the toolbar.
            let window = height + bounds.safeAreaInsets.top
            let dockHeight = min(height, min(720, max(420, window * 0.7)))
          #else
            let dockHeight = min(720, height * 2 / 3)
          #endif
          if card {
            #if os(iOS)
              Color.black.opacity(scheme == .dark ? 0.4 : 0.22).ignoresSafeArea()
                .allowsHitTesting(false)
            #else
              Color.black.opacity(0.22).allowsHitTesting(false)
            #endif
          }
          ComposeForm(model: model, catalog: catalog, placement: placement)
            .id(model.id)
            .frame(
              width: dock ? min(readerWidth, bounds.size.width) : nil,
              height: dock ? dockHeight : nil
            )
            .frame(maxWidth: card ? 874 : nil)
            .clipShape(.rect(cornerRadius: card ? 18.4 : 0))
            #if os(iOS)
              .overlay {
                if card {
                  RoundedRectangle(cornerRadius: 18.4)
                  .strokeBorder(MailColors(scheme: scheme).rule, lineWidth: 1.15)
                  .allowsHitTesting(false)
                }
              }
            #endif
            .shadow(color: .black.opacity(card ? 0.22 : 0), radius: 80.5, y: 25.3)
            #if os(macOS)
              .overlay(alignment: .top) {
                MailColors(scheme: scheme).rule.frame(height: dock ? 1 : 0)
              }
              .shadow(color: .black.opacity(dock ? 0.08 : 0), radius: 5, y: -2)
            #endif
            .padding(.top, card ? 30 : 0).padding(.bottom, card ? 36 : 0)
            .frame(
              maxWidth: .infinity, maxHeight: .infinity, alignment: dock ? .bottomTrailing : .center
            )
        }
        #if os(iOS)
          .ignoresSafeArea(
            .container, edges: model.placement(compact: compact) == .card ? .bottom : [])
        #endif
      }
    }
    .sheet(item: Binding(get: { model?.sheet == true ? model : nil }, set: { _ in })) { item in
      ComposeForm(model: item, catalog: catalog, placement: .sheet)
        .interactiveDismissDisabled()
        #if os(iOS)
          .background(SheetGuard(model: item))
        #endif
    }
    .onChange(of: model?.closed) { if model?.closed == true { model = nil } }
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

  // Downward swipes must pass the same final-edit check as the Close button.
  private struct SheetGuard: UIViewControllerRepresentable {
    let model: ComposerModel

    final class GuardController: UIViewController, UIAdaptivePresentationControllerDelegate {
      weak var model: ComposerModel?
      override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        parent?.presentationController?.delegate = self
      }
      func presentationControllerShouldDismiss(_ controller: UIPresentationController) -> Bool {
        false
      }
      func presentationControllerDidAttemptToDismiss(_ controller: UIPresentationController) {
        Task { await model?.perform(.close) }
      }
    }

    func makeUIViewController(context: Context) -> GuardController {
      let controller = GuardController()
      controller.model = model
      return controller
    }
    func updateUIViewController(_ controller: GuardController, context: Context) {}
  }
#endif

private struct ComposeForm: View {
  @Bindable var model: ComposerModel
  let catalog: InterfaceCatalog
  let placement: ComposerModel.Placement
  #if os(iOS)
    @Environment(MobileScene.self) private var mobile: MobileScene?
  #endif
  @Environment(\.colorScheme) private var scheme
  @FocusState private var field: Draft.Field?
  @State private var quoted = false
  private var draft: Draft { model.draft }
  private var missing: Bool {
    draft.to.isEmpty && draft.cc.isEmpty && draft.bcc.isEmpty && draft.entries == nil
  }
  private var title: String {
    #if os(iOS)
      if let response = draft.response { return catalog.text("message." + response.kind.rawValue) }
      if placement == .card || placement == .full { return label("newMessage") }
    #endif
    return draft.subject.isEmpty ? label("newMessage") : draft.subject
  }
  private func label(_ name: String) -> String { catalog.text("drafts." + name) }
  private func perform(_ action: ComposerModel.Action) { Task { await model.perform(action) } }

  private var close: some View {
    Button(label("close"), systemImage: "xmark") { perform(.close) }
      .buttonStyle(.glass)
      #if os(iOS)
        .confirmationDialog(label("saveQuestion"), isPresented: question) {
          Button(label("deleteDraft"), role: .destructive) { perform(.discard) }
          Button(label("saveDraft")) { perform(.save) }
          Button(label("keepEditing"), role: .cancel) { model.keepEditing() }
        }
      #endif
  }

  @ViewBuilder private var tools: some View {
    Button(label("assets.attachFile"), systemImage: "paperclip") { model.picking = true }
      #if os(macOS)
        .keyboardShortcut("a", modifiers: [.command, .shift])
      #endif
    Menu(label("actions"), systemImage: "ellipsis") {
      if !model.templates.isEmpty {
        Menu(label("templates.menu")) {
          ForEach(model.templates.indices, id: \.self) { i in
            Button(model.templates[i].name) { model.insert(model.templates[i]) }
          }
        }
      }
      Button(label("discard"), role: .destructive) { model.confirmingDiscard = true }
    }
    #if os(iOS)
      if placement != .sheet {
        Button(
          label(model.expanded ? "collapse" : "expand"),
          systemImage: model.expanded
            ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        ) { model.expanded.toggle() }
      }
    #elseif os(macOS)
      if model.canExpand && placement != .window {
        Button(label("expand"), systemImage: "arrow.up.left.and.arrow.down.right") {
          perform(.expand)
        }
      }
    #endif
  }

  private var standardHeader: some View {
    HStack {
      if placement != .window { close }
      Text(placement == .window ? label("newMessage") : title).font(.headline).lineLimit(1)
      Spacer()
      #if os(macOS)
        if placement == .window, let commands = model.commands {
          MacCommandButton(catalog: catalog, compact: true, action: commands)
        }
      #endif
      if placement == .window { sender }
      tools
      #if os(iOS)
        send
      #else
        if placement == .window { send }
      #endif
    }
    .labelStyle(.iconOnly).padding(12)
  }

  #if os(iOS)
    private struct CardTool: LabelStyle {
      func makeBody(configuration: Configuration) -> some View {
        Label(configuration).labelStyle(.iconOnly)
          .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
      }
    }

    private func cardHeader(_ scene: MobileScene) -> some View {
      let colors = MailColors(scheme: scheme)
      return VStack(spacing: 0) {
        HStack(spacing: 11.5) {
          close.labelStyle(.iconOnly).buttonBorderShape(.circle).controlSize(.large).frame(
            width: 40, height: 44)
          Text(title).fontWeight(.semibold).foregroundStyle(colors.primary).lineLimit(1)
            .frame(maxWidth: .infinity)
          CommandInput(scene: scene, composer: true).frame(width: 200)
          senderMenu(card: true).buttonStyle(.plain).frame(maxWidth: 247.7).layoutPriority(1)
          sendButton {
            Text(label("send")).fontWeight(.semibold).foregroundStyle(.white)
              .frame(minWidth: 65.6, minHeight: 32.2)
              .background(colors.accent, in: .rect(cornerRadius: 6))
              .frame(minHeight: 44).contentShape(Rectangle())
          }.buttonStyle(.plain).opacity(model.sendProblem == nil ? 1 : 0.5)
        }
        .font(.subheadline)
        .padding(.leading, 24).padding(.trailing, 17)
        .padding(.top, 6).frame(minHeight: 64)
        colors.rule.frame(height: 1)
        HStack(spacing: 0) {
          Spacer()
          tools
        }
        .labelStyle(CardTool()).buttonStyle(.plain).padding(.horizontal, 17)
        .frame(minHeight: 44)
      }
    }
  #endif

  var body: some View {
    VStack(spacing: 0) {
      #if os(iOS)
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
          }.padding(.horizontal)
            .offset(
              y: mobile?.compact == true && UIDevice.current.userInterfaceIdiom == .pad ? 3 : 0)
        }
      #else
        standardHeader
      #endif
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          if !draft.body.supportsNativeEditing {
            Text(
              "This message contains a table or inline image. Open it in the full editor to edit or send it."
            )
          }
          NativeBody(editor: model.editor)
            #if os(iOS)
              .anchorPreference(key: BodyAnchor.self, value: .bounds) { $0 }
            #endif
            .frame(minHeight: 100)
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
          ForEach(draft.attachments ?? [], id: \.id) { file in
            HStack {
              Label(file.name, systemImage: "paperclip").lineLimit(1)
              if file.state != .complete {
                Text(
                  label(
                    file.state == .importing ? "assets.status.importing" : "assets.status.notAdded")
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
          if let problem = model.notice {
            Text(reason(problem)).foregroundStyle(.secondary)
            switch problem {
            case .save(.discard):
              Button(
                label("templates.tryAgain") + " — " + label("discardDraft"), role: .destructive
              ) { perform(.discard) }
            case .save(.save): Button(label("saveDraft")) { Task { await model.retrySave() } }
            case .save(.close), .moved: Button(label("close")) { perform(.close) }
            default: EmptyView()
            }
          }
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
          if missing { Text(label("recipient.required")).foregroundStyle(.secondary) }
        }
        .textFieldStyle(.plain)
        .padding(.horizontal, 20).padding(.vertical, 12)
      }
      #if os(iOS)
        .overlayPreferenceValue(BodyAnchor.self) { anchor in
          if let anchor, let menu = model.slash, !model.busy, !model.question {
            GeometryReader { proxy in
              SlashPanel(
                model: model, catalog: catalog, menu: menu, origin: proxy[anchor].origin,
                size: proxy.size)
            }
          }
        }
      #endif
      #if os(macOS)
        if placement != .window {
          Divider()
          HStack {
            sender; Spacer(); send
          }.padding(12)
        }
      #endif
    }
    .disabled(model.busy)
    .background(MailColors(scheme: scheme).content)
    .tint(MailColors(scheme: scheme).primary)
    #if os(iOS)
      .modifier(SheetCommands(scene: mobile, sheet: placement == .sheet))
    #endif
    .onAppear {
      #if os(macOS)
        if missing {
          field = .to
        } else {
          model.editor.view.window?.makeFirstResponder(model.editor.view)
        }
      #else
        model.editor.view.becomeFirstResponder()
      #endif
    }
    .onChange(of: field) { previous, _ in
      if let previous { model.enter(draft[entry: previous], in: previous, finish: true) }
    }
    #if os(macOS)
      .alert(label("saveQuestion"), isPresented: question) {
        Button(label("saveAction")) { perform(.save) }
        Button(label("dontSave"), role: .destructive) { perform(.discard) }
        Button("Cancel", role: .cancel) { model.keepEditing() }
      } message: {
        Text(label("saveQuestionDetail"))
      }
    #endif
    .confirmationDialog(label("discardConfirm"), isPresented: $model.confirmingDiscard) {
      Button(label("discardDraft"), role: .destructive) { perform(.discard) }
    }
    #if os(macOS)
      .dropDestination(for: URL.self) { urls, _ in
        guard !urls.isEmpty, urls.count <= 20, urls.allSatisfy(\.isFileURL),
          !model.busy, !model.question
        else { return false }
        attach(urls)
        return true
      }
    #endif
    .fileImporter(isPresented: $model.picking, allowedContentTypes: [.data]) { result in
      guard case .success(let url) = result else { return }
      attach([url])
    }
  }

  private func attach(_ urls: [URL]) {
    Task {
      for url in urls {
        let type =
          UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
          ?? "application/octet-stream"
        await model.attach(DraftAsset(name: url.lastPathComponent, type: type)) {
          try await model.session.pickedBytes(url)
        }
      }
    }
  }

  private var question: Binding<Bool> {
    Binding(get: { model.question }, set: { if !$0 { model.dismissQuestion() } })
  }

  private var rowHeight: CGFloat {
    #if os(iOS)
      44
    #else
      28
    #endif
  }

  private func recipients(_ role: Draft.Field) -> some View {
    let name = label("fields." + role.rawValue.lowercased())
    return VStack(alignment: .leading) {
      Divider()
      ForEach(draft[keyPath: role.recipients], id: \.address) { person in
        Button(person.name ?? person.address, systemImage: "xmark.circle") {
          model.edit { $0[keyPath: role.recipients].removeAll { $0 == person } }
        }
        .accessibilityLabel(
          catalog.text(
            "drafts.recipientLabel",
            values: [
              "field": name,
              "recipient": person.name.map { "\($0) <\(person.address)>" } ?? person.address,
            ])
        )
        .accessibilityHint(label("removeRecipient"))
      }
      HStack {
        Text(name).foregroundStyle(.secondary)
        TextField(
          name, text: Binding(get: { draft[entry: role] }, set: { model.enter($0, in: role) }),
          prompt: Text("")
        )
        .focused($field, equals: role)
        .autocorrectionDisabled()
        #if os(iOS)
          .textInputAutocapitalization(.never).keyboardType(.emailAddress)
        #endif
        .onSubmit { model.enter(draft[entry: role], in: role, finish: true) }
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

  private func senderMenu(card: Bool) -> some View {
    let colors = MailColors(scheme: scheme)
    return Menu {
      #if os(iOS)
        if !model.senderAvailable { Text(reason(.sender)) }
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
      #else
        senderButtons
      #endif
    } label: {
      if card {
        HStack(spacing: 7) {
          Text(label("fromLabel")).foregroundStyle(colors.secondary)
          Text(draft.from).foregroundStyle(colors.primary).lineLimit(1).truncationMode(.middle)
            .minimumScaleFactor(0.9)
            .frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(
            colors.secondary)
        }
        .padding(.leading, 12).padding(.trailing, 9).frame(minHeight: 32.2)
        .background(colors.commandField, in: .rect(cornerRadius: 6))
        .frame(minHeight: 44).contentShape(Rectangle())
      } else {
        Text(label("fromLabel") + "  " + draft.from).lineLimit(1)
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
      #if os(iOS)
        .tint(MailColors(scheme: scheme).accent)
      #endif
  }

  private func sendButton<Content: View>(@ViewBuilder label: () -> Content) -> some View {
    let refusal = model.sendProblem
    return Button {
      perform(.send)
    } label: {
      label()
    }
    #if os(iOS)
      .keyboardShortcut(
        mobile?.searchFocused == true || mobile?.palette == true
          ? nil : KeyboardShortcut(.return, modifiers: .command))
    #else
      .keyboardShortcut(.return, modifiers: .command)
    #endif
    .disabled(refusal != nil || model.question)
    .accessibilityHint(refusal.map(reason) ?? "")
  }

  private func reason(_ problem: ComposerModel.Problem) -> String {
    switch problem {
    case .recipient: label("invalidRecipients")
    case .missing: label("recipient.required")
    case .address: label("sendRefused.addresses")
    case .attachment: label("sendRefused.assets")
    case .sender: label("sendRefused.sender")
    case .editor: label("save.failed")
    case .save(.discard): label("discardBlocked")
    case .moved: label("sendRefused.conflict")
    case .send, .save(.send): label("sendRefused.storage")
    case .save: label("saveBlocked")
    }
  }
}
