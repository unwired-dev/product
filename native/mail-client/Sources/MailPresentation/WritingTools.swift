import MailDomain
import MailEngine
import MessageDocument
import SwiftUI

enum WritingCommand: nonisolated Hashable {
  case generate, edit(WritingTool), reply, translate

  static let groups: [[Self]] = [
    [.generate, .edit(.rewrite), .reply], [.edit(.proofread), .edit(.paragraphs)],
    [.translate], [.edit(.expand), .edit(.shorten)], [.edit(.friendly), .edit(.neutral)],
  ]

  /// The command's name in the slash menu.
  var id: String {
    switch self {
    case .generate: "generate"
    case .edit(let tool): tool.rawValue
    case .reply: "reply"
    case .translate: "translate"
    }
  }

  init?(id: String) {
    guard let command = Self.groups.joined().first(where: { $0.id == id }) else { return nil }
    self = command
  }

  func title(_ catalog: InterfaceCatalog) -> String {
    switch self {
    case .generate: catalog.text("assistance.generate")
    case .reply: catalog.text("assistance.suggestReply")
    case .translate: catalog.text("drafts.slashMenu.translate")
    case .edit(let tool): catalog.text("assistance." + tool.rawValue)
    }
  }

  func symbol(in scheme: ColorScheme) -> String {
    switch self {
    case .generate: "square.and.pencil"
    case .reply: "arrowshape.turn.up.left"
    case .translate: "translate"
    case .edit(.rewrite): "pencil"
    case .edit(.proofread): "text.badge.checkmark"
    case .edit(.paragraphs): "text.alignleft"
    case .edit(.expand): "arrow.up.and.down.text.horizontal"
    case .edit(.shorten): "arrow.down.and.line.horizontal.and.arrow.up"
    // The filled and outlined faces swap appearances in Dark Mode.
    case .edit(.friendly): scheme == .dark ? "face.smiling" : "face.smiling.inverse"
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

  func allows(_ command: WritingCommand) -> Bool {
    switch command {
    case .generate, .reply: true
    case .translate: selectedText == true
    case .edit: selectedText ?? hasVisibleText(draft.body.text)
    }
  }

  func write(_ command: WritingCommand, slash: Bool = false) {
    guard let assistance, assistance.enabled, let selection = editor.selection else { return }
    #if os(iOS)
      editor.slash = nil
    #endif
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

#if os(iOS)
  struct WritingTools: View {
    let model: ComposerModel
    let catalog: InterfaceCatalog
    @Binding var promptText: String
    let regular: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      if model.offersWriting {
        Menu {
          ForEach(WritingCommand.groups, id: \.self) { group in
            Section {
              ForEach(group, id: \.self) { command in
                if command != .reply || model.offersReply {
                  Button(command.title(catalog), systemImage: command.symbol(in: scheme)) {
                    model.write(command)
                  }.disabled(!model.allows(command))
                }
              }
            }
          }
        } label: {
          if regular {
            Label(catalog.text("drafts.writingTools"), systemImage: "sparkles")
          } else {
            Image(systemName: "sparkles").font(.system(size: 15.5))
              .foregroundStyle(scheme == .light ? colors.ink : colors.primary)
              .frame(width: 52, height: 52).contentShape(.circle)
              .glassEffect(.regular.tint(colors.glassTint).interactive(), in: .circle)
              .accessibilityLabel(catalog.text("drafts.writingTools"))
          }
        }
        .menuOrder(.fixed)
        // A menu draws its label without the label's own shadow.
        .shadow(color: regular ? .clear : colors.smallGlassShadow, radius: 4, y: 2)
        .background(alignment: .trailing) {
          // Align the popover's trailing edge with the Writing tools button.
          Color.clear.frame(width: regular ? 420 : nil, height: regular ? 20 : nil)
            .allowsHitTesting(false)
            .popover(item: prompt, arrowEdge: .top) { review in
              GeneratePrompt(
                model: model, catalog: catalog, review: review, regular: regular, text: $promptText
              )
              .background { if regular { ArrowlessPopover(above: false) } }
            }
        }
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
    let regular: Bool
    @Binding var text: String
    @FocusState private var focused: Bool
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var scheme

    private func generate() {
      guard hasVisibleText(text) else { return }
      model.assistance?.continueDraft(model.draft, from: review, prompt: text)
    }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      // The compact sheet scales its contents down inside the system's side insets.
      ScrollView {
        VStack(spacing: regular ? MailSpacing.s : 10) {
          HStack {
            Label {
              Text(catalog.text("assistance.generatePromptTitle"))
                .foregroundStyle(colors.primary)
            } icon: {
              Image(systemName: "sparkles").imageScale(.small)
                .foregroundStyle(scheme == .light ? colors.ink : colors.primary)
            }
            .font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            Button {
              model.respond(to: review, with: .close)
            } label: {
              Image(systemName: "xmark")
                .font(regular ? .caption : .title3).foregroundStyle(colors.primary)
                .frame(width: 32, height: 32)
                .background(colors.quiet, in: .circle)
                .padding(6).contentShape(.rect).padding(-6)
                .accessibilityLabel(catalog.text("assistance.closeGenerate"))
            }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
          }
          ZStack(alignment: .leading) {
            if text.isEmpty {
              Text(catalog.text("assistance.generatePrompt"))
                .foregroundStyle(colors.secondary).fixedSize(horizontal: false, vertical: true)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            TextField(text: $text, prompt: Text(verbatim: "")) {
              Text(catalog.text("assistance.generatePromptLabel"))
            }
            .focused($focused).submitLabel(.done).onSubmit(generate)
            .accessibilityHint(catalog.text("assistance.generatePrompt"))
          }
          .font(.subheadline).frame(minHeight: 44)
          Button(action: generate) {
            Text(catalog.text("assistance.generateAction"))
              .font(.subheadline.weight(.semibold)).foregroundStyle(colors.accentOnFill)
              .padding(.horizontal, 18).frame(minWidth: regular ? 104 : 108, minHeight: 36)
              .background(colors.accent, in: .capsule).touchTarget(height: 36)
          }.buttonStyle(.plain)
            .disabled(!hasVisibleText(text))
            .frame(maxWidth: .infinity, alignment: .trailing)
        }.padding(.horizontal, MailSpacing.l).padding(.vertical, 14)
      }
      .frame(idealWidth: 420, idealHeight: type.isAccessibilitySize ? 320 : 156)
      .presentationCompactAdaptation(.sheet)
      .presentationDetents(type.isAccessibilitySize ? [.medium, .large] : [.height(156)])
      .onAppear { focused = true }
      .onDisappear {
        if model.review?.phase != .prompt { model.editor.focus() }
      }
    }
  }
#endif
