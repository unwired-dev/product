import MailDomain
import SwiftUI

struct Reader<Document: View>: View {
  let render: (ReaderBody.Rich, Binding<Bool>) -> Document
  let model: InboxModel
  let message: InboxMessage
  let compact, narrow: Bool
  @State private var fallback = false
  @Environment(\.colorScheme) private var scheme
  private var colors: MailColors { MailColors(scheme: scheme) }
  #if os(iOS)
    @Environment(MobileScene.self) private var mobile: MobileScene?
    @State private var actionAnchor = UIView()
    @AppStorage("UnwiredMessageZoom") private var storedZoom = 100
    private var zoom: MessageZoom { model.messageZoom ?? MessageZoom(storedZoom) }
    private var topInset: CGFloat { compact ? 8 : 28 }
    private var inset: CGFloat { compact ? 24 : narrow ? 23 : 46 }
    @ScaledMetric private var subjectSize: CGFloat = 23
    private var metadataSpacing: CGFloat { compact ? 2 : 4 }
    private let bodyInset: CGFloat = 19
    private var caption: Font { .footnote }
    private var sender: Font { compact ? .body : .subheadline }
  #else
    private let topInset: CGFloat = 21
    private let inset: CGFloat = 40
    private let subjectSize: CGFloat = 20
    private let metadataSpacing: CGFloat = 2
    private let bodyInset: CGFloat = 16
    private var caption: Font { .subheadline }
    private var sender: Font { .body }
  #endif

  private var hasInvitation: Bool {
    #if os(iOS)
      model.presentation?.invitation != nil
    #else
      false
    #endif
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(message.subject)
        .font(compact ? .headline : .system(size: subjectSize, weight: .bold))
        .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
        .accessibilityAddTraits(.isHeader)
        #if os(iOS)
          // A toolbar Menu can discard its background before its action presents a panel.
          .background(alignment: .trailing) {
            ReaderActionAnchor(view: actionAnchor).frame(width: 1, height: 1).allowsHitTesting(
              false)
          }
          .commandHeader(mobile, inset: compact ? 0 : 8)
        #endif
      if compact && !hasInvitation {
        Text("1 Message").font(.subheadline).foregroundStyle(colors.secondary)
          .padding(.top, 28).padding(.bottom, 30)
      }
      HStack(alignment: compact ? .center : .top, spacing: 10) {
        if compact {
          Text(
            message.sender.split(separator: " ").prefix(2).compactMap(\.first).map(String.init)
              .joined()
          )
          .font(.caption.weight(.semibold)).foregroundStyle(colors.secondary)
          .frame(width: 36, height: 36)
          .background(colors.avatar, in: Circle())
          .overlay(Circle().strokeBorder(colors.avatarEdge))
          .accessibilityHidden(true)
        }
        VStack(alignment: .leading, spacing: metadataSpacing) {
          HStack {
            Text(message.sender).fontWeight(.semibold)
            if !compact { Text(message.address).foregroundStyle(colors.secondary) }
          }
          .frame(minHeight: compact ? 22 : nil)
          if let addressLine {
            Text(addressLine)
              .font(caption).foregroundStyle(colors.secondary)
              .frame(minHeight: compact ? 18 : nil)
          }
        }
        Spacer()
        Text(message.time).font(caption).foregroundStyle(colors.secondary)
      }
      .font(sender)
      #if os(iOS)
        .padding(.top, compact ? (hasInvitation ? 36 : 0) : 20)
        .padding(.bottom, compact ? 10 : 16)
      #else
        .padding(.top, 16).padding(.bottom, 13)
      #endif
      if !compact {
        colors.rule.frame(height: 1)
          .padding(.bottom, bodyInset)
      }
      if let body = model.body {
        #if os(iOS)
          if let reader = model.presentation, reader.invitation != nil, let mobile,
            let mailbox = mobile.readerMailbox
          {
            ScrollView {
              VStack(alignment: .leading, spacing: compact ? 10 : 20) {
                MobileInvitation(reader: reader, scene: mobile, mailbox: mailbox, compact: compact)
                  .id(ObjectIdentifier(reader))
                if let rich = body.rich, !fallback {
                  imagePrompt
                  document(rich).containerRelativeFrame(.vertical)
                } else {
                  plain(body)
                }
              }
            }
          } else {
            messageBody(body)
          }
        #else
          messageBody(body)
        #endif
      } else if model.readerFailed {
        Button("Try Again") { model.select(model.selection) }
      } else {
        ProgressView()
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, inset)
    .padding(.top, topInset)
    .foregroundStyle(colors.primary)
    .background(colors.content.ignoresSafeArea())
    #if os(iOS)
      .background {
        if let mobile, UIDevice.current.userInterfaceIdiom == .pad,
          !mobile.palette, !mobile.account, !mobile.draftList, !mobile.editingFilters,
          !mobile.searchFocused, !mobile.failure,
          mobile.composer == nil, !mobile.opening, let row = model.selected
        {
          if model.canArchive {
            Button("Archive") { model.archive() }.keyboardShortcut("e", modifiers: [])
            .hiddenShortcut()
          }
          if mobile.canRespond {
            Button("Reply") { mobile.respond(.reply) }.keyboardShortcut("r", modifiers: [])
            .hiddenShortcut()
            Button("Reply All") { mobile.respond(.replyAll) }.keyboardShortcut(
              "r", modifiers: .shift
            ).hiddenShortcut()
            Button("Forward") { mobile.respond(.forward) }.keyboardShortcut("f", modifiers: [])
            .hiddenShortcut()
          }
          if model.canMarkRead(row) {
            Button(row.message.unread ? "Mark as Read" : "Mark as Unread") {
              model.change(.toggleRead, row.id)
            }
            .keyboardShortcut("u", modifiers: [.command, .shift]).hiddenShortcut()
          }
          if let pinned = mobile.pins.state(row) {
            Button(mobile.catalog.text(pinned ? "contextMenu.unpin" : "contextMenu.pin")) {
              mobile.setPin(row, pinned: !pinned)
            }
            .keyboardShortcut("l", modifiers: .shift).hiddenShortcut()
          }
          if !model.saving, !model.readOnly, model.snapshot?.canTrash(row) == true {
            Button("Delete", role: .destructive) { model.change(.trash, row.id) }
            .keyboardShortcut(.delete, modifiers: []).hiddenShortcut()
          }
        }
      }
    #endif
    .toolbar {
      #if os(iOS)
        if compact {
          ToolbarItem(placement: .topBarLeading) {
            Text(model.unread.formatted()).font(.subheadline.weight(.semibold))
              .foregroundStyle(colors.content).frame(minWidth: 22, minHeight: 22)
              .background(colors.primary, in: Capsule())
              .accessibilityLabel("\(model.unread) unread")
          }
        }
        ToolbarItem(placement: compact ? .bottomBar : narrow ? .topBarLeading : .topBarTrailing) {
          archive
        }
        if let mobile {
          if compact || narrow || UIDevice.current.userInterfaceIdiom == .phone {
            if compact && UIDevice.current.userInterfaceIdiom == .pad {
              ToolbarItem(placement: .topBarLeading) {
                CommandInput(scene: mobile, compactReader: true)
              }
            }
            ToolbarItem(placement: compact ? .bottomBar : .topBarTrailing) {
              if UIDevice.current.userInterfaceIdiom == .phone, let reader = model.presentation {
                MobileMessageActions(
                  scene: mobile, reader: reader, fallback: $fallback,
                  showsDelete: true, anchor: actionAnchor)
              } else {
                let pin =
                  UIDevice.current.userInterfaceIdiom == .phone ? ReaderPin(scene: mobile) : nil
                Menu("Reply", systemImage: "arrowshape.turn.up.left") {
                  ReaderResponses(scene: mobile)
                  pin
                }
                .disabled(!mobile.canRespond && pin == nil)
              }
            }
          } else {
            if let row = model.selected, !model.readOnly, model.snapshot?.canTrash(row) == true {
              ToolbarItem(placement: .topBarTrailing) {
                Button("Delete", systemImage: "trash", role: .destructive) {
                  model.change(.trash, row.id)
                }.disabled(mobile.composer != nil || model.saving)
              }
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItemGroup(placement: .topBarTrailing) {
              ReaderResponses(scene: mobile)
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
          }
          if UIDevice.current.userInterfaceIdiom == .pad {
            ToolbarItem(placement: compact ? .bottomBar : .topBarTrailing) {
              ReaderPin(scene: mobile)
            }
          }
          ToolbarItem(placement: compact ? .bottomBar : .topBarTrailing) {
            if UIDevice.current.userInterfaceIdiom == .pad, let reader = model.presentation {
              MobileMessageActions(
                scene: mobile, reader: reader, fallback: $fallback, showsDelete: compact || narrow,
                anchor: actionAnchor)
            } else {
              ReaderMore(
                scene: mobile, anchor: actionAnchor, formatted: model.body?.rich != nil && !fallback
              ) {
                if UIDevice.current.userInterfaceIdiom == .pad {
                  MessagePrintActions(scene: mobile, print: nil, export: nil)
                }
              }
            }
          }
          if compact && (!mobile.searching || UIDevice.current.userInterfaceIdiom == .phone) {
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) { NewMessage(scene: mobile) }
          }
        }
      #else
        ToolbarItem { archive }
      #endif
    }
  }

  @ViewBuilder private func messageBody(_ body: ReaderBody) -> some View {
    if let rich = body.rich, !fallback {
      #if os(iOS)
        VStack(alignment: .leading, spacing: compact ? 10 : 20) {
          imagePrompt
          document(rich)
        }
      #else
        document(rich)
      #endif
    } else {
      ScrollView { plain(body) }
    }
  }

  private func document(_ rich: ReaderBody.Rich) -> some View {
    render(rich, $fallback)
      #if os(iOS)
        .environment(\.receivedMessageScale, CGFloat(zoom.percent) / 100)
        .environment(\.remoteImageAccess, model.remoteImages)
      #endif
  }

  #if os(iOS)
    // Ask explains what loading reveals before it offers to load.
    @ViewBuilder private var imagePrompt: some View {
      if let images = model.remoteImages, images.policy == .ask, !images.consent, let mobile {
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: "photo").foregroundStyle(colors.secondary).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 8) {
            Text(mobile.catalog.text("messageBody.remoteImages"))
              .fixedSize(horizontal: false, vertical: true)
            Button(mobile.catalog.text("messageBody.loadImages")) {
              model.loadImages(for: images.reader)
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
            .tint(colors.ink)
          }
        }
        .font(compact ? .body : .subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(colors.quiet, in: .rect(cornerRadius: 10))
      }
    }
  #endif

  private func plain(_ body: ReaderBody) -> some View {
    Text(body.plainText).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
  }

  private var addressLine: String? {
    let recipients = message.recipients.map {
      (compact ? "to " : "To: ") + $0.joined(separator: ", ")
    }
    #if os(iOS)
      if let id = model.selection, let label = mobile?.mailboxLabel(for: id) {
        guard let recipients else { return label }
        return compact ? label + "\n" + recipients : recipients + " · " + label
      }
    #endif
    return recipients
  }

  private var archive: some View {
    Button("Archive", systemImage: "archivebox") { model.archive() }
      #if os(iOS)
        .disabled(mobile?.composer != nil)
      #else
        .keyboardShortcut("e", modifiers: [])
      #endif
      .disabled(!model.canArchive)
  }
}
