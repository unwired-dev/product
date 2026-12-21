#if os(iOS)
  import MailDomain
  import MailEngine
  import SwiftUI

  enum WritingCommand: Hashable {
    case generate, edit(WritingTool), reply, translate

    static let groups: [[Self]] = [
      [.generate, .edit(.rewrite), .reply], [.edit(.proofread), .edit(.paragraphs)],
      [.translate], [.edit(.expand), .edit(.shorten)], [.edit(.friendly), .edit(.neutral)],
    ]

    func title(_ catalog: InterfaceCatalog, slash: Bool = false) -> String {
      switch self {
      case .generate: catalog.text("assistance.generate")
      case .reply: catalog.text("assistance.suggestReply")
      case .translate: catalog.text(slash ? "drafts.slashMenu.translate" : "translation.translate")
      case .edit(let tool): catalog.text("assistance." + tool.rawValue)
      }
    }

    var symbol: String {
      switch self {
      case .generate: "square.and.pencil"
      case .reply: "arrowshape.turn.up.left"
      case .translate: "translate"
      case .edit(.rewrite): "pencil"
      case .edit(.proofread): "text.badge.checkmark"
      case .edit(.paragraphs): "text.alignleft"
      case .edit(.expand): "arrow.up.and.down.text.horizontal"
      case .edit(.shorten): "arrow.down.and.line.horizontal.and.arrow.up"
      case .edit(.friendly): "face.smiling"
      case .edit(.neutral): "face.dashed"
      }
    }
  }

  extension ComposerModel {
    var offersWriting: Bool {
      draft.body.supportsNativeEditing && assistance?.authorized == true
    }

    var offersReply: Bool {
      guard let response = draft.response else { return false }
      return response.kind != .forward && draft.quoted != nil
    }

    func writingCommands(removing query: SlashQuery) -> [WritingCommand] {
      guard offersWriting else { return [] }
      var body = draft.body
      do { try query.apply(to: &body, kind: nil) } catch { return [] }
      let text = body.text
      let visible = hasVisibleText(text)
      return WritingCommand.groups.joined().filter {
        switch $0 {
        case .edit: visible
        case .translate: visible && text.utf16.count <= 6000
        case .reply: offersReply
        case .generate: true
        }
      }
    }

    func write(_ command: WritingCommand, slash: Bool = false) {
      guard let assistance, assistance.enabled, let selection = editor.selection else { return }
      self.slash = nil
      switch command {
      case .generate: assistance.prompt(at: selection)
      case .edit(let tool): assist(.edit(tool))
      case .reply:
        if offersReply { assist(.reply) }
      case .translate:
        let range = slash ? 0..<draft.body.text.utf16.count : selection
        guard !range.isEmpty else { return }
        assistance.chooseLanguage(selection: range, body: slash)
      }
    }
  }

  struct WritingTools: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    @Binding var promptText: String
    let regular: Bool

    var body: some View {
      if model.offersWriting {
        Menu {
          ForEach(WritingCommand.groups, id: \.self) { group in
            Section {
              ForEach(group, id: \.self) { command in
                if command != .reply || model.offersReply {
                  Button(command.title(catalog), systemImage: command.symbol) {
                    model.write(command)
                  }.disabled(!available(command))
                }
              }
            }
          }
        } label: {
          Image(systemName: "sparkles")
            .frame(width: regular ? 44 : 34, height: regular ? 44 : 34)
            .contentShape(.rect)
            .accessibilityLabel(catalog.text("drafts.writingTools"))
        }
        .menuOrder(.fixed)
        .popover(item: prompt, arrowEdge: .top) { review in
          GeneratePrompt(model: model, catalog: catalog, review: review, text: $promptText)
        }
      }
    }

    private func available(_ command: WritingCommand) -> Bool {
      switch command {
      case .generate, .reply: true
      case .translate: model.selectedText == true
      case .edit: model.selectedText ?? hasVisibleText(model.draft.body.text)
      }
    }

    private var prompt: Binding<AssistanceSession.Review?> {
      let prompt = model.review.flatMap { $0.phase == .prompt ? $0 : nil }
      return Binding(
        get: { prompt },
        set: { value in
          if value == nil, let prompt { model.respond(to: prompt, with: .close) }
        })
    }
  }

  private struct GeneratePrompt: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    let review: AssistanceSession.Review
    @Binding var text: String
    @FocusState private var focused: Bool
    @Environment(\.dynamicTypeSize) private var type

    private func generate() {
      guard hasVisibleText(text) else { return }
      model.assistance?.continueDraft(model.draft, from: review, prompt: text)
    }

    var body: some View {
      ScrollView {
        VStack(spacing: MailSpacing.s) {
          HStack {
            Label(catalog.text("assistance.generatePromptTitle"), systemImage: "sparkles")
              .font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            Button(catalog.text("assistance.closeGenerate"), systemImage: "xmark") {
              model.respond(to: review, with: .close)
            }.labelStyle(.iconOnly).buttonStyle(.glass).keyboardShortcut(.cancelAction)
          }
          ZStack(alignment: .leading) {
            if text.isEmpty {
              Text(catalog.text("assistance.generatePrompt"))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            TextField(text: $text, prompt: Text(verbatim: "")) {
              Text(catalog.text("assistance.generatePromptLabel"))
            }
            .focused($focused).submitLabel(.done).onSubmit(generate)
            .accessibilityHint(catalog.text("assistance.generatePrompt"))
          }
          .font(.subheadline).frame(minHeight: 44)
          Button(catalog.text("assistance.generateAction"), action: generate)
            .font(.subheadline.weight(.semibold)).buttonStyle(.borderedProminent)
            .disabled(!hasVisibleText(text))
            .frame(maxWidth: .infinity, alignment: .trailing)
        }.padding(.horizontal, MailSpacing.l).padding(.vertical, MailSpacing.m)
      }
      .frame(idealWidth: 420, idealHeight: type.isAccessibilitySize ? 320 : 156)
      .presentationCompactAdaptation(.sheet)
      .presentationDetents(type.isAccessibilitySize ? [.medium, .large] : [.height(156), .large])
      .onAppear { focused = true }
      .onDisappear {
        if model.review?.phase != .prompt { model.editor.view.becomeFirstResponder() }
      }
    }
  }
#endif
