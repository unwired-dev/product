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

#if os(iOS)
  import SwiftUI

  struct ReaderResponses: View {
    let scene: MobileScene

    var body: some View {
      Group {
        Button("Reply", systemImage: "arrowshape.turn.up.left") { scene.respond(.reply) }
        Button("Reply All", systemImage: "arrowshape.turn.up.left.2") { scene.respond(.replyAll) }
        Button("Forward", systemImage: "arrowshape.turn.up.right") { scene.respond(.forward) }
      }.disabled(!scene.canRespond)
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

  struct MobileMessageActions: View {
    let scene: MobileScene
    let reader: MessageReader
    @Binding var fallback: Bool
    let showsDelete: Bool
    let anchor: UIView
    @State private var busy = false
    @State private var notice: String?
    @State private var confirm = false
    @State private var request: OutboxEntry?

    private var canMarkRead: Bool {
      guard let row = scene.inbox.selected else { return false }
      return !scene.inbox.readOnly && scene.inbox.canMarkRead(row)
    }

    private var canDelete: Bool {
      guard showsDelete, !scene.inbox.readOnly, let row = scene.inbox.selected else { return false }
      return scene.inbox.snapshot?.canTrash(row) == true
    }

    @ViewBuilder private var actions: some View {
      if let row = scene.inbox.selected, canMarkRead || canDelete {
        Section {
          if canMarkRead {
            Button(
              row.message.unread ? "Mark as Read" : "Mark as Unread",
              systemImage: row.message.unread ? "envelope" : "envelope.badge"
            ) {
              scene.inbox.change(.toggleRead, row.id)
            }
          }
          if scene.inbox.canSpam(row) {
            Button(scene.catalog.text("contextMenu.spam"), systemImage: "xmark.bin") {
              guard scene.composer == nil, scene.inbox.presentation === reader,
                scene.inbox.selection == row.id
              else { return }
              scene.inbox.change(.spam, row.id)
            }.disabled(scene.composer != nil)
          }
          if canDelete {
            Button("Delete", systemImage: "trash", role: .destructive) {
              scene.inbox.change(.trash, row.id)
            }
          }
        }
      }
      if reader.unsubscribe != nil {
        Button("Unsubscribe…") { confirm = true }
      }
      ForEach(reader.attachments.indices, id: \.self) { i in
        Button(reader.attachments[i].name, systemImage: "square.and.arrow.up") {
          perform {
            _ = try await reader.exportAttachment(at: i) { url, _ in try await share(url) }
          }
        }.disabled(!reader.attachments[i].downloadable)
      }
    }

    var body: some View {
      Group {
        if UIDevice.current.userInterfaceIdiom == .phone {
          Menu("Reply", systemImage: "arrowshape.turn.up.left") {
            ReaderResponses(scene: scene)
            ReaderPin(scene: scene)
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
      .confirmationDialog("Unsubscribe?", isPresented: $confirm) {
        Button("Unsubscribe") {
          guard let address = scene.readerMailbox?.address else { return }
          perform {
            guard let outbox = scene.outbox else { return }
            let result = try await outbox.unsubscribe(reader) { offer, recipient in
              reader.unsubscribe == offer && recipient == address
                && scene.inbox.presentation === reader
            }
            switch result {
            case .sent: notice = "Request sent"
            case .waiting(let entry): request = entry; notice = "Request in Outbox"
            case .cancelled: break
            case .uncertain: notice = "Couldn’t confirm the request"
            case .failed, .receiveOnly: notice = "Couldn’t unsubscribe"
            }
          }
        }
      } message: {
        Text(confirmation)
      }
      .alert(
        notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })
      ) {
        if let entry = request, entry.state == .waiting {
          Button("Undo") {
            perform {
              try await scene.outbox?.undoRequest(entry, profile: scene.connection.profile)
            }
          }
        }
        Button("OK") { request = nil }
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
          scene.inbox.presentation === reader && fallback == plainTextOnly
        }
      }
    }

    private var confirmation: String {
      guard let offer = reader.unsubscribe, let mailbox = scene.readerMailbox else { return "" }
      switch offer.method {
      case .oneClick(let url): return "Send a request to \(url.host() ?? offer.list)?"
      case .mail(let address, _, _): return "Email \(address) from \(mailbox.address)?"
      }
    }

    private func perform(
      failure: String = "Couldn’t complete the action", _ action: @escaping () async throws -> Void
    ) {
      guard !busy, scene.inbox.presentation === reader else { return }
      busy = true
      Task {
        defer { busy = false }
        do { try await action() } catch {
          if scene.inbox.presentation === reader { notice = failure }
        }
      }
    }

    private func share(_ url: URL) async throws -> Bool {
      guard scene.inbox.presentation === reader, let controller = anchor.window?.rootViewController,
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
      guard scene.inbox.presentation === reader, UIApplication.shared.isProtectedDataAvailable,
        let controller = anchor.window?.rootViewController,
        controller.presentedViewController == nil
      else { throw CancellationError() }
      let picker = MessageSavePicker(forExporting: [file], asCopy: true)
      return await withCheckedContinuation { result in
        picker.completion = result
        picker.delegate = picker
        controller.present(picker, animated: true)
      }
    }

    private func printPage(_ page: String) async throws -> Bool {
      guard scene.inbox.presentation === reader, anchor.window != nil,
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

  private final class MessageSavePicker: UIDocumentPickerViewController, UIDocumentPickerDelegate {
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
    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      if isBeingDismissed || presentingViewController == nil { finish(false) }
    }
  }

  struct MobileInvitation: View {
    let reader: MessageReader
    let outbox: OutboxProcessor
    @State private var status: InvitationStatus?
    @State private var busy = false
    @State private var failed = false

    var body: some View {
      VStack(alignment: .leading) {
        Text(reader.invitation?.summary ?? "Invitation").font(.headline)
        if failed {
          Button("Try Again") { update() }
        } else if busy || status == nil {
          ProgressView()
        } else {
          switch status {
          case .unanswered, .updated:
            ViewThatFits {
              HStack { actions }
              VStack { actions }
            }
          case .unknown: Button("Check Again") { update(check: true) }
          case .sent(let answer): Text(answer.choice.rawValue.capitalized)
          case .pending: Text("Response in Outbox")
          case .older: Text("A newer invitation is available")
          default: Text("Can’t respond from this mailbox")
          }
        }
      }.buttonStyle(.bordered).padding(10).background(.quaternary, in: .rect(cornerRadius: 12))
        .onAppear { update() }
    }

    @ViewBuilder private var actions: some View {
      Button("Accept") { update(.accepted) }
      Button("Maybe") { update(.tentative) }
      Button("Decline") { update(.declined) }
    }

    private func update(_ choice: InvitationChoice? = nil, check: Bool = false) {
      guard !busy else { return }
      busy = true
      failed = false
      Task {
        defer { busy = false }
        do {
          if let choice {
            status = try await outbox.respond(choice, to: reader)
          } else if check {
            status = try await outbox.checkResponse(reader)
          } else {
            status = try await outbox.invitationStatus(reader)
          }
        } catch { failed = true }
      }
    }
  }
#endif
