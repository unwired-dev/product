import MailDomain
import MailEngine
import MessageDocument
import MessageEditor
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  /// The Format menu's list commands, which reach the focused body through the responder chain.
  public typealias ListIndentCommands = MessageEditor.ListIndentCommands
#endif

extension View {
  /// Install once on the window, outside branches that change with the size class. The app target
  /// supplies the platform presenters: `focus` gives the body's editor the focus, and
  /// `sheetGuard` returns a view that sits in a presented sheet and calls `close` when a downward
  /// swipe tries to dismiss it.
  public func composer<Guard: View>(
    _ model: Binding<ComposerModel?>, readerWidth: CGFloat, catalog: InterfaceCatalog,
    focus: @escaping (DocumentEditor) -> Void,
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
      focus: @escaping (DocumentEditor) -> Void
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
  let focus: (DocumentEditor) -> Void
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
        // The whole window, which continues under the toolbar.
        let window = area.size.height + area.top
        #if os(macOS)
          let (least, share) = (420.0, 0.7)
        #else
          // A docked keyboard leaves less, which the fields still need.
          let (least, share) = (340.0, 0.677)
        #endif
        let dockHeight = min(area.size.height, min(720, max(least, window * share)))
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
            // The frames give a blur, twice this radius.
            .shadow(color: colors.cardShadow.opacity(card ? 1 : 0), radius: 40.25, y: 25.3)
            .overlay(alignment: .top) {
              colors.rule.frame(height: dock ? 1 : 0)
            }
            #if os(macOS)
              .shadow(color: colors.dockShadow.opacity(dock ? 1 : 0), radius: 5, y: -2)
            #else
              .shadow(color: colors.dockShadow.opacity(dock ? 1 : 0), radius: 9.2, y: -6.9)
            #endif
            .padding(.top, card ? 30 : 0).padding(.bottom, card ? 36 : 0)
            .frame(
              maxWidth: .infinity, maxHeight: .infinity, alignment: dock ? .bottomTrailing : .center
            )
        }
        #if os(iOS)
          // Below the expanded composer, only its background reaches the window's edge.
          .ignoresSafeArea(.container, edges: card || dock ? .bottom : [])
          .background(card || dock ? .clear : colors.content)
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
        .interactiveDismissDisabled().presentationDragIndicator(.visible)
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
        set: {
          // The end of editing writes the shown text back, which may be older than the Draft's.
          guard $0 != text else { return }
          // Until the view updates, the shown text still starts with what became recipients.
          let new = $0.hasPrefix(taken) ? String($0.dropFirst(taken.count)) : $0
          text = $0
          if model.enter(new, in: role), new.hasSuffix(entry) {
            taken = String($0.dropLast(entry.count))
          }
        }),
      prompt: prompt
    )
    // The prompt names the field only while it has no recipients.
    .accessibilityLabel(name)
    .focused($field, equals: role)
    .onChange(of: [text, entry], initial: true) {
      text = entry
      taken = ""
    }
    .onSubmit {
      // Return ends editing on iPhone and iPad. After an address, the next one may follow.
      if !entry.isEmpty { field = role }
      model.enter(entry, in: role, finish: true)
      // The next key replaces the text on Mac, and waits for the focus on iPhone and iPad.
      taken = ""
    }
  }
}

/// What the body leads into: the signature, the offer to replace it, and the quoted message.
struct ComposerSignature: View {
  let model: ComposerModel
  let catalog: InterfaceCatalog
  @State private var quoted = false
  @Environment(\.colorScheme) private var scheme
  private var draft: Draft { model.draft }
  private func label(_ name: String) -> String { catalog.text("drafts." + name) }

  var body: some View {
    if let signature = draft.signature {
      let title =
        draft.signatureEdit == .unedited
        ? catalog.text("signatures.signature", values: ["address": draft.from])
        : label("signature.edited")
      Label(title, systemImage: "signature")
        .font(.caption).foregroundStyle(MailColors(scheme: scheme).secondary)
      TextField(
        title,
        text: Binding(
          get: { signature.text },
          set: { text in
            model.edit {
              $0.signature =
                text.allSatisfy(\.isWhitespace) ? nil : try signature.editing(text)
              if $0.signatureEdit != .kept { $0.signatureEdit = .edited }
            }
          }), axis: .vertical
      )
      .accessibilityLabel(title)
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

/// What the Link Editor opened on, which stays the same while it is open.
struct LinkTarget: Identifiable {
  let id = UUID()
  let link: MessageLink
  let source: [Draft.Block]
}

/// The Link Editor's fields. It opens on the link at the caret, or on selected text to link.
struct LinkEntry {
  let link: MessageLink
  let source: [Draft.Block]
  var text: String
  var destination: String
  /// Whether to say why the destination cannot be applied.
  var checked = false

  init(_ target: LinkTarget) {
    link = target.link
    source = target.source
    text = link.text
    destination = link.destination
  }

  var target: String? {
    MessageLink.accepts(text: text) ? MessageLink.destination(destination) : nil
  }
  var invalid: Bool {
    checked && !destination.allSatisfy(\.isWhitespace)
      && MessageLink.destination(destination) == nil
  }
}

extension InterfaceCatalog {
  private func fileSize(_ bytes: Int) -> String {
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

  /// "PDF · 291 KB", or why the file is not there yet.
  func detail(_ file: DraftAsset) -> String {
    guard file.state == .complete, let size = file.size else {
      let status =
        file.state == .importing
        ? "importing" : file.reason == "too-large" ? "tooLarge" : "notAdded"
      return text("drafts.assets.status." + status)
    }
    let type = URL(filePath: file.name).pathExtension.uppercased()
    let bytes = fileSize(size)
    return type.isEmpty
      ? bytes : text("drafts.assets.typeSize", values: ["type": type, "size": bytes])
  }
}

/// Wraps its views to new lines. With `lastWidth`, the last one fills the rest of its line and
/// wraps when less than that is left.
struct FlowLayout: Layout {
  let spacing, lineSpacing: CGFloat
  var lastWidth: CGFloat?

  private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
    var frames = [CGRect]()
    var origin = CGPoint.zero
    var line: CGFloat = 0
    for (index, view) in subviews.enumerated() {
      let last = index == subviews.count - 1 ? lastWidth : nil
      var size = view.sizeThatFits(.init(width: last ?? width, height: nil))
      if origin.x > 0, origin.x + min(size.width, width) > width {
        origin = CGPoint(x: 0, y: origin.y + line + lineSpacing)
        line = 0
      }
      if last != nil { size.width = width - origin.x }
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
