import Foundation
import MailDomain
import MailEngine
import Observation

/// All iPad windows share the system print controller and one Print or Save to Files session.
@Observable final class MessageOutput {
  static let shared = MessageOutput()
  private(set) var busy = false

  enum Destination {
    case printer(@MainActor (String) async throws -> Bool)
    case pdf(
      render: @MainActor (String) throws -> Data, save: MobileScene.SavePDF,
      present: @MainActor (URL) async throws -> Bool)
  }

  func present(
    _ destination: Destination, reader: MessageReader, plainTextOnly: Bool,
    isCurrent: @escaping @MainActor () -> Bool
  ) async throws -> Bool {
    // Files that load during the export can come with the message that a draft became.
    let isCurrent = { isCurrent() && reader.keepsBody }
    guard !busy, isCurrent() else { return false }
    busy = true
    defer { busy = false }
    return try await reader.printMessage(plainTextOnly: plainTextOnly) { page, subject in
      guard isCurrent() else { return false }
      switch destination {
      case .printer(let print):
        return try await print(page)
      case .pdf(let render, let save, let present):
        let data = try render(page)
        try await reader.requireCurrent()
        guard isCurrent() else { return false }
        return try await save(data, subject) { url in
          guard isCurrent() else { return false }
          return try await present(url)
        }
      }
    }
  }
}

extension InterfaceCatalog {
  /// Tells attachments that share a name apart by their size and position among them, `nil` for a
  /// name of its own. A menu shows rows that look the same as one row.
  func details(of files: [ReceivedAttachment]) -> [String?] {
    let named = Dictionary(grouping: files, by: \.name).mapValues(\.count)
    var positions: [String: Int] = [:]
    return files.map { file in
      guard let total = named[file.name], total > 1 else { return nil }
      let position = positions[file.name, default: 0] + 1
      positions[file.name] = position
      return text(
        "attachment.repeated",
        values: [
          "size": size(file.size),
          "position": position.formatted(.number.locale(locale)),
          "total": total.formatted(.number.locale(locale)),
        ])
    }
  }

  private func size(_ bytes: Int) -> String {
    func amount(_ unit: Int) -> [String: String] {
      [
        "size": (Double(bytes) / Double(unit)).formatted(
          .number.precision(.fractionLength(0...1)).rounded(rule: .toNearestOrAwayFromZero)
            .locale(locale))
      ]
    }
    if bytes < 1024 { return text("attachment.bytes", count: bytes, values: amount(1)) }
    return bytes < 1024 * 1024
      ? text("attachment.kilobytes", values: amount(1024))
      : text("attachment.megabytes", values: amount(1024 * 1024))
  }
}

#if os(iOS)
  import SwiftUI

  struct ReaderResponses: View {
    let scene: MobileScene

    var body: some View {
      Group {
        Button(scene.catalog.text("message.reply"), systemImage: "arrowshape.turn.up.left") {
          scene.respond(.reply)
        }
        Button(scene.catalog.text("message.replyAll"), systemImage: "arrowshape.turn.up.left.2") {
          scene.respond(.replyAll)
        }
        Button(scene.catalog.text("message.forward"), systemImage: "arrowshape.turn.up.right") {
          scene.respond(.forward)
        }
      }.disabled(!scene.canRespond)
    }
  }

  /// Opens the Move picker for the open message, as V and the palette's Move to… do.
  struct ReaderMove: View {
    let scene: MobileScene

    var body: some View {
      Button(scene.catalog.text("commands.move"), systemImage: "folder") {
        scene.openMovePicker()
      }
      .disabled(!scene.offersMove)
    }
  }

  /// iPhone's way to the messages above and below without returning to the list.
  struct ReaderSteps: View {
    let scene: MobileScene
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let neighbors = scene.readerNeighbors
      let colors = MailColors(scheme: scheme)
      // Tinted buttons of a system group part, so this draws the pair's one capsule.
      // Two 44pt targets with 8pt between them are wider than the frames' 88pt capsule, so the
      // first starts before it. The bar ignores touches outside its item.
      HStack(spacing: 0) {
        step("native.previousMessage", symbol: "chevron.up", to: \.previous, in: neighbors)
          .buttonStyle(StepStyle(color: colors.primary, outer: .leading, inset: 20))
        // Without a view here, the nearest button takes the touch.
        Color.clear.frame(width: MailSpacing.s, height: 44).contentShape(.rect).onTapGesture {}
          .accessibilityHidden(true)
        step("native.nextMessage", symbol: "chevron.down", to: \.next, in: neighbors)
          .buttonStyle(StepStyle(color: colors.primary, outer: .trailing, inset: 4))
      }
      .glassEffect(.regular.tint(colors.glassTint).interactive(), in: StepCapsule())
      // The glass casts a shadow of its own, so this adds less than the frames' whole shadow.
      .shadow(
        color: colors.smallGlassShadow.opacity(scheme == .light ? 0.7 : 1), radius: 3, y: 1)
    }

    private func step(
      _ key: String, symbol: String,
      to neighbor: KeyPath<MobileScene.ReaderNeighbors, MailboxProjection.ID?>,
      in neighbors: MobileScene.ReaderNeighbors
    ) -> some View {
      Button(scene.catalog.text(key), systemImage: symbol) {
        // The list can change between drawing the button and its tap.
        scene.step(to: neighbor)
      }
      .disabled(neighbors[keyPath: neighbor] == nil)
    }

    private nonisolated struct StepCapsule: Shape {
      func path(in rect: CGRect) -> Path {
        Capsule().path(
          in: CGRect(
            x: rect.minX + MailSpacing.s, y: rect.minY, width: rect.width - MailSpacing.s,
            height: rect.height))
      }
    }

    private struct StepStyle: ButtonStyle {
      let color: Color
      /// The target's outer edge. The inset puts the chevron 24pt from the capsule's end.
      let outer: Edge.Set
      let inset: CGFloat
      @Environment(\.isEnabled) private var enabled

      func makeBody(configuration: Configuration) -> some View {
        configuration.label.labelStyle(.iconOnly).font(.footnote).foregroundStyle(
          color
        )
        .padding(outer, inset).frame(width: 44, height: 44).contentShape(.rect)
        .opacity(enabled ? configuration.isPressed ? 0.5 : 1 : 0.35)
        .dynamicTypeSize(.large)
      }
    }
  }

  struct ReaderPin: View {
    let scene: MobileScene
    let row: MailboxProjection.Row
    let pinned: Bool

    init?(scene: MobileScene) {
      guard let row = scene.inbox.selected, let pinned = scene.pins.state(row) else { return nil }
      self.scene = scene
      self.row = row
      self.pinned = pinned
    }

    var body: some View {
      Button(
        scene.catalog.text(pinned ? "contextMenu.unpin" : "contextMenu.pin"),
        systemImage: pinned ? "pin.slash" : "pin"
      ) { scene.setPin(row, pinned: !pinned) }
      .disabled(scene.composer != nil)
    }
  }

  /// iPad's toolbar menu of times, and iPhone's way to its sheet.
  struct ReaderSnooze: View {
    let scene: MobileScene
    let row: MailboxProjection.Row
    let anchor: UIView?

    init?(scene: MobileScene, anchor: UIView? = nil) {
      guard scene.pins.snoozes, let row = scene.inbox.selected else { return nil }
      self.scene = scene
      self.row = row
      self.anchor = anchor
    }

    var body: some View {
      Group {
        if UIDevice.current.userInterfaceIdiom == .phone {
          Button(scene.catalog.text("snooze.action"), systemImage: "clock") {
            scene.snoozing = SnoozeRequest(row: row)
          }
        } else {
          Menu(scene.catalog.text("snooze.action"), systemImage: "clock") {
            SnoozeMenuItems(scene: scene, row: row)
          }
          .menuOrder(.fixed)
          .popover(
            isPresented: Binding(
              get: { scene.snoozesInReader }, set: { if !$0 { scene.snoozing = nil } })
          ) {
            if let request = scene.snoozing {
              SnoozePopover(scene: scene, request: request, anchor: anchor)
            }
          }
        }
      }
      .disabled(!scene.canSnooze(row))
    }
  }

  struct MessagePrintActions: View {
    let scene: MobileScene
    let print: (() -> Void)?
    let export: (() -> Void)?

    var body: some View {
      Section {
        Button(scene.catalog.text("reading.print"), systemImage: "printer") { print?() }
          .disabled(print == nil || MessageOutput.shared.busy)
        if scene.savePDF != nil {
          Button(scene.catalog.text("reading.exportPDF"), systemImage: "doc.richtext") { export?() }
            .disabled(export == nil || MessageOutput.shared.busy)
        }
      }
    }
  }

  struct ReaderActionAnchor: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
  }

  private struct NoticeAlert: ViewModifier {
    @Binding var notice: String?
    let catalog: InterfaceCatalog
    let undo: (() -> Void)?

    func body(content: Content) -> some View {
      content.alert(
        notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })
      ) {
        if let undo { Button(catalog.text("native.undo"), action: undo) }
        Button(catalog.text("common.ok")) {}
      }
    }
  }

  struct MobileMessageActions: View {
    let scene: MobileScene
    let reader: MessageReader
    @Binding var fallback: Bool
    let showsDelete: Bool
    let anchor: UIView
    @Environment(\.colorScheme) private var scheme
    @State private var busy = false
    @State private var notice: String?
    @State private var secondAlert = false
    @State private var confirm = false
    @State private var request: OutboxEntry?

    private var canMarkRead: Bool {
      guard let row = scene.inbox.selected else { return false }
      return !scene.inbox.readOnly && scene.inbox.canMarkRead(row)
    }

    private var canDelete: Bool {
      showsDelete && scene.inbox.selected.map(scene.inbox.canTrash) == true
    }

    @ViewBuilder private var actions: some View {
      if let row = scene.inbox.selected, canMarkRead || canDelete || scene.inbox.canRestore(row) {
        Section {
          if canMarkRead {
            Button(
              scene.catalog.text(
                row.message.unread ? "message.markRead" : "message.markUnread"),
              systemImage: row.message.unread ? "envelope" : "envelope.badge"
            ) {
              scene.inbox.change(.toggleRead, row.id, unread: row.message.unread)
            }
          }
          if scene.inbox.canSpam(row) {
            Button(scene.catalog.text("contextMenu.spam"), systemImage: "xmark.bin") {
              guard scene.composer == nil, scene.inbox.presentation === reader.current,
                scene.inbox.selection == row.id
              else { return }
              scene.inbox.change(.spam, row.id)
            }.disabled(scene.composer != nil)
          }
          if scene.inbox.canRestore(row) {
            let spam = scene.inbox.snapshot?.removed(row) == .spam
            Button(
              scene.catalog.text(spam ? "contextMenu.notSpam" : "contextMenu.restore"),
              systemImage: "tray.and.arrow.down"
            ) {
              scene.moveToInbox(row.id, from: spam ? .spam : .trash)
            }.disabled(scene.composer != nil)
          }
          if canDelete {
            Button(
              scene.catalog.text("native.delete"), systemImage: "trash", role: .destructive
            ) {
              scene.inbox.change(.trash, row.id)
            }
            .tint(MailColors(scheme: scheme).destructive)
          }
        }
      }
      if reader.unsubscribe != nil {
        Button(scene.catalog.text("unsubscribe.action")) { confirm = true }
      }
      let details = scene.catalog.details(of: reader.attachments)
      ForEach(reader.attachments.enumerated(), id: \.element.locator) { i, attachment in
        Button {
          perform {
            _ = try await reader.exportAttachment(at: i) { url, _ in try await share(url) }
          }
        } label: {
          Label(attachment.name, systemImage: "square.and.arrow.up")
          if let detail = details[i] { Text(detail) }
        }.disabled(!attachment.downloadable)
      }
    }

    var body: some View {
      Group {
        if UIDevice.current.userInterfaceIdiom == .phone {
          Menu(scene.catalog.text("message.reply"), systemImage: "arrowshape.turn.up.left") {
            ReaderResponses(scene: scene)
            ReaderPin(scene: scene)
            ReaderSnooze(scene: scene)
            actions
          }
        } else {
          ReaderMore(
            scene: scene, anchor: anchor, formatted: scene.inbox.body?.rich != nil && !fallback
          ) {
            MessagePrintActions(
              scene: scene,
              print: {
                output(.printer(printPage), failure: scene.catalog.text("reading.printFailed"))
              },
              export: exportPDF)
            actions
          }
        }
      }
      .disabled(busy)
      .confirmationDialog(scene.catalog.text("unsubscribe.question"), isPresented: $confirm) {
        Button(scene.catalog.text("unsubscribe.confirmAction")) {
          guard let address = scene.readerMailbox?.address else { return }
          perform {
            guard let outbox = scene.outbox else { return }
            let result = try await outbox.unsubscribe(reader) { offer, recipient in
              reader.unsubscribe == offer && recipient == address
                && scene.inbox.presentation === reader.current
            }
            switch result {
            case .sent: show(scene.catalog.text("unsubscribe.requestSent"))
            case .waiting(let entry):
              request = entry
              show(scene.catalog.text("unsubscribe.requestWaiting"))
            case .cancelled: break
            case .uncertain: show(scene.catalog.text("unsubscribe.requestUncertain"))
            case .failed, .receiveOnly:
              show(scene.catalog.text("unsubscribe.requestFailed"))
            }
          }
        }
      } message: {
        Text(confirmation)
      }
      .modifier(NoticeAlert(notice: shown(second: false), catalog: scene.catalog, undo: undo))
      .modifier(NoticeAlert(notice: shown(second: true), catalog: scene.catalog, undo: undo))
    }

    /// Two alerts take turns. An action of one alert can fail before SwiftUI draws that alert
    /// closed, and an alert that closes and opens in one update stays closed.
    private func show(_ text: String) {
      secondAlert.toggle()
      notice = text
    }

    private func shown(second: Bool) -> Binding<String?> {
      Binding {
        secondAlert == second ? notice : nil
      } set: {
        if secondAlert == second { notice = $0 }
      }
    }

    private var undo: (() -> Void)? {
      guard let entry = request, entry.state == .waiting else { return nil }
      return {
        perform {
          do {
            try await scene.outbox?.undoRequest(entry, profile: scene.connection.profile)
          } catch {
            // Until the request is sent, a failed Undo can be tried again.
            if Date.now.timeIntervalSince1970 < entry.sendAt / 1000 { request = entry }
            throw error
          }
        }
      }
    }

    private func exportPDF() {
      guard let save = scene.savePDF else { return }
      output(
        .pdf(render: { try MessagePages().render($0) }, save: save, present: saveCopy),
        failure: scene.catalog.text("reading.exportPDFFailed"))
    }

    private func output(
      _ destination: MessageOutput.Destination, failure: String
    ) {
      let plainTextOnly = fallback
      perform(failure: failure) {
        _ = try await MessageOutput.shared.present(
          destination, reader: reader, plainTextOnly: plainTextOnly
        ) {
          scene.inbox.presentation === reader.current && fallback == plainTextOnly
        }
      }
    }

    private var confirmation: String {
      guard let offer = reader.unsubscribe, let mailbox = scene.readerMailbox else { return "" }
      switch offer.method {
      case .oneClick(let url):
        return scene.catalog.text(
          "unsubscribe.requestLink", values: ["host": url.host() ?? offer.list])
      case .mail(let address, _, _):
        return scene.catalog.text(
          "unsubscribe.requestMail", values: ["to": address, "address": mailbox.address])
      }
    }

    private func perform(
      failure: String? = nil, _ action: @escaping () async throws -> Void
    ) {
      guard !busy, scene.inbox.presentation === reader.current else { return }
      busy = true
      // Only the notice of a waiting request offers its Undo.
      request = nil
      Task {
        defer { busy = false }
        do { try await action() } catch {
          if scene.inbox.presentation === reader.current {
            show(failure ?? scene.catalog.text("message.actionFailed"))
          }
        }
      }
    }

    private func share(_ url: URL) async throws -> Bool {
      guard scene.inbox.presentation === reader.current,
        let controller = anchor.window?.rootViewController,
        controller.presentedViewController == nil
      else { throw CancellationError() }
      let panel = UIActivityViewController(activityItems: [url], applicationActivities: nil)
      panel.popoverPresentationController?.sourceView = anchor
      panel.popoverPresentationController?.sourceRect = anchor.bounds
      return try await withCheckedThrowingContinuation { result in
        panel.completionWithItemsHandler = { _, completed, _, error in
          if let error {
            result.resume(throwing: error)
          } else {
            result.resume(returning: completed)
          }
        }
        controller.present(panel, animated: true)
      }
    }

    private func saveCopy(_ file: URL) async throws -> Bool {
      guard scene.inbox.presentation === reader.current else { throw CancellationError() }
      return try await saveToFiles(file, from: anchor.window?.rootViewController)
    }

    private func printPage(_ page: String) async throws -> Bool {
      guard scene.inbox.presentation === reader.current, anchor.window != nil,
        UIPrintInteractionController.isPrintingAvailable
      else { throw CancellationError() }
      let panel = UIPrintInteractionController.shared
      panel.printFormatter = UIMarkupTextPrintFormatter(markupText: page)
      defer { panel.printFormatter = nil }
      return try await withCheckedThrowingContinuation { result in
        let shown = panel.present(from: anchor.bounds, in: anchor, animated: true) {
          _, completed, error in
          if let error {
            result.resume(throwing: error)
          } else {
            result.resume(returning: completed)
          }
        }
        if !shown { result.resume(returning: false) }
      }
    }
  }

  // Use the same passive document and formatter as Print. The PDF stays in memory
  // until the host stages a protected copy for Save to Files.
  private nonisolated final class MessagePages: UIPrintPageRenderer {
    override var paperRect: CGRect { CGRect(x: 0, y: 0, width: 612, height: 792) }
    override var printableRect: CGRect { paperRect.insetBy(dx: 36, dy: 36) }

    @MainActor func render(_ page: String) throws -> Data {
      addPrintFormatter(UIMarkupTextPrintFormatter(markupText: page), startingAtPageAt: 0)
      let count = numberOfPages
      guard count > 0 else { throw MailboxFailure.unavailable }
      return UIGraphicsPDFRenderer(bounds: paperRect).pdfData { context in
        for index in 0..<count {
          context.beginPage()
          drawPage(at: index, in: printableRect)
        }
      }
    }
  }

  /// Shows the system's Save to Files picker. Returns whether the person saved a copy.
  @MainActor public func saveToFiles(
    _ file: URL, from controller: UIViewController?
  ) async throws -> Bool {
    guard UIApplication.shared.isProtectedDataAvailable,
      let controller, controller.presentedViewController == nil
    else { throw CancellationError() }
    return await withCheckedContinuation { result in
      let picker = SavePicker(forExporting: [file], asCopy: true)
      picker.completion = result
      picker.delegate = picker
      controller.present(picker, animated: true)
    }
  }

  private final class SavePicker: UIDocumentPickerViewController, UIDocumentPickerDelegate {
    var completion: CheckedContinuation<Bool, Never>?

    private func finish(_ saved: Bool) {
      let result = completion
      completion = nil
      result?.resume(returning: saved)
    }

    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      finish(!urls.isEmpty)
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(false) }
    // The picker leaves the screen before it reports a saved copy, so only its release means that no
    // report will follow.
    isolated deinit { finish(false) }
  }
#endif
