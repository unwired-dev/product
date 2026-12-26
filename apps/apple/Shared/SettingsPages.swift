#if REGISTRATION || PILOT_TESTING || os(macOS)
  import MailDomain
  import MailEngine
  import MailPresentation
  import SwiftUI

  struct Card<Content: View>: View {
    let title: String
    let regular: Bool
    var footer: String?
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      #if os(iOS)
        let spacing: CGFloat = regular ? 9.2 : 11
      #else
        let spacing = MailSpacing.s
      #endif
      VStack(alignment: .leading, spacing: spacing) {
        #if os(iOS)
          accountGroup(title, regular: regular) { content }
        #else
          Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(colors.secondary)
            .frame(height: 24, alignment: .bottom).padding(.leading, MailSpacing.m)
            .accessibilityAddTraits(.isHeader)
          VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, MailSpacing.m)
            .background(colors.quiet, in: .rect(cornerRadius: MailRadius.card))
        #endif
        if let footer {
          Text(footer).foregroundStyle(colors.secondary)
            #if os(iOS)
              .font(regular ? .footnote : .subheadline).padding(.horizontal, regular ? 14 : 16)
            #else
              .font(.subheadline).padding(.leading, MailSpacing.m)
            #endif
        }
      }
    }
  }

  private struct CardDivider: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      #if os(macOS)
        MailColors(scheme: scheme).separator.frame(height: 1)
      #else
        Divider()
      #endif
    }
  }

  private struct Choice: View {
    let title: String
    let regular: Bool
    var detail: String?
    var selected: Bool?
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      Button(action: action) {
        #if os(iOS)
          SettingsRow(title: title, detail: regular ? nil : detail, regular: regular) {
            if let selected {
              if selected {
                Image(systemName: "checkmark")
                  .font(regular ? .caption2.weight(.semibold) : .caption.weight(.semibold))
                  .accessibilityHidden(true)
              }
            } else {
              Disclosure(value: regular ? detail : nil, regular: regular)
            }
          }
        #else
          HStack {
            Text(title)
            Spacer()
            if let detail { Text(detail).foregroundStyle(MailColors(scheme: scheme).secondary) }
            if selected == nil {
              Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                .frame(width: 8).foregroundStyle(.tertiary).accessibilityHidden(true)
            } else if selected == true {
              Image(systemName: "checkmark")
                .foregroundStyle(MailColors(scheme: scheme).secondary).accessibilityHidden(true)
            }
          }.frame(minHeight: 40).contentShape(.rect)
        #endif
      }.buttonStyle(.plain).accessibilityAddTraits(selected == true ? .isSelected : [])
    }
  }

  struct AppearancePage: View {
    let catalog: InterfaceCatalog
    let regular: Bool
    let list: ListSettings?
    private func label(_ choice: PreferenceStore.Choice) -> String {
      switch choice {
      case .density(let value): catalog.text("listDensity." + value.rawValue)
      case .previewLines(0): catalog.text("previewLines.none")
      case .previewLines(let count): catalog.text("native.previewLines", count: count)
      default: ""
      }
    }

    @AppStorage("UnwiredAppearance") private var appearance = "system"
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      #if os(iOS)
        let detail = "appearance.iosDetail"
      #else
        let detail = "appearance.detail"
      #endif
      Card(title: catalog.text("appearance.title"), regular: regular, footer: catalog.text(detail))
      {
        ForEach(["light", "dark", "system"], id: \.self) { value in
          if value != "light" { CardDivider() }
          Choice(
            title: catalog.text("appearance." + value), regular: regular,
            selected: appearance == value
          ) {
            appearance = value
            #if os(macOS)
              UnwiredMac.applyAppearance(value)
            #endif
          }
        }
      }
      if let list {
        Group {
          #if os(iOS)
            Card(
              title: catalog.text("listDensity.title"), regular: regular,
              footer: catalog.text("listDensity.footer")
            ) {
              ForEach([PreferenceStore.Choice.Density.comfortable, .compact], id: \.self) { value in
                if value == .compact { Divider() }
                Choice(
                  title: catalog.text("listDensity." + value.rawValue), regular: regular,
                  selected: list.choice == .density(value)
                ) { list.choose(.density(value)) }
              }
            }
          #else
            Card(
              title: catalog.text("previewLines.group"), regular: regular,
              footer: catalog.text("previewLines.footer")
            ) {
              settingsChoice(
                catalog.text("previewLines.title"), value: label(.previewLines(list.previewLines)),
                selection: Binding(
                  get: { list.previewLines }, set: { list.choose(.previewLines($0)) }
                )
              ) {
                ForEach(0...3, id: \.self) { count in
                  Text(label(.previewLines(count))).tag(count)
                }
              }.frame(minHeight: 40)
            }
          #endif
        }.disabled(list.choice == nil || !list.conflicts.isEmpty || list.resolving)
          .task { await list.load() }
        ForEach(list.conflicts) { conflict in
          Card(title: conflict.name ?? catalog.text("appearance.title"), regular: regular) {
            Text(catalog.text("appearance.conflict"))
            Button(catalog.text("appearance.local", values: ["value": label(conflict.local)])) {
              Task { await list.resolve(conflict, keeping: conflict.local) }
            }
            Button(catalog.text("appearance.remote", values: ["value": label(conflict.remote)])) {
              Task { await list.resolve(conflict, keeping: conflict.remote) }
            }
          }.disabled(list.resolving)
        }
        if list.failed {
          Text(catalog.text("markRead.saveFailed"))
          Button(catalog.text("common.retry"), action: list.retry)
        } else if list.pending {
          Text(catalog.text("markRead.waiting")).foregroundStyle(
            MailColors(scheme: scheme).secondary)
        }
      }
    }
  }

  #if os(iOS)
    private func editorFont(regular: Bool) -> Font { regular ? .subheadline : .body }
    private let actionHeight: CGFloat = 32
    private let editorPadding: CGFloat = 16
    private let templateSpacing: CGFloat = 11
    private let subjectHeight: CGFloat = 34
    private let formatSpacing: CGFloat = 4.6
    private let formatWidth: CGFloat = 32.2
    private let formatHeight: CGFloat = 27.6
    private let actionInset: CGFloat = 15
    private let actionSpacing: CGFloat = 9.2
    private let stackSpacing = MailSpacing.xl
    private let bodyInset: CGFloat = 10
  #else
    private func editorFont(regular: Bool) -> Font { .body }
    private let actionHeight: CGFloat = 28
    private let editorPadding: CGFloat = 14
    private let templateSpacing: CGFloat = 10
    private let subjectHeight: CGFloat = 30
    private let formatSpacing: CGFloat = 4
    private let formatWidth: CGFloat = 28
    private let formatHeight: CGFloat = 28
    private let actionInset = MailSpacing.m
    private let actionSpacing = MailSpacing.s
    private let stackSpacing = MailSpacing.s
    private let bodyInset: CGFloat = 6
  #endif

  private struct FormatButton: ButtonStyle {
    let regular: Bool
    let colors: MailColors

    func makeBody(configuration: Configuration) -> some View {
      let height: CGFloat = regular ? formatHeight : 36
      configuration.label
        .font(regular ? .footnote : .subheadline)
        .foregroundStyle(colors.primary)
        .frame(width: regular ? formatWidth : 44, height: height)
        .background(regular ? Color.clear : colors.content, in: .rect(cornerRadius: 8))
        .opacity(configuration.isPressed ? 0.6 : 1)
        #if os(iOS)
          .touchTarget(height: height)
        #endif
    }
  }

  private struct EditorAction: ButtonStyle {
    let colors: MailColors
    var prominent = false
    var regular = true

    func makeBody(configuration: Configuration) -> some View {
      let height: CGFloat = regular ? actionHeight : 50
      configuration.label
        .fontWeight(prominent ? .semibold : .regular)
        .foregroundStyle(
          configuration.role == .destructive
            ? colors.destructive : prominent ? colors.accentOnFill : colors.primary
        )
        .padding(.horizontal, actionInset)
        .frame(maxWidth: regular ? nil : .infinity, minHeight: height)
        .background(
          prominent ? colors.accent : colors.quiet,
          in: .rect(cornerRadius: regular ? MailRadius.row : 25)
        )
        .opacity(configuration.isPressed ? 0.6 : 1)
        #if os(iOS)
          .touchTarget(height: height)
        #endif
    }
  }

  private struct EditorField: ViewModifier {
    let colors: MailColors
    let regular: Bool
    var signature = false

    func body(content: Content) -> some View {
      let shape = RoundedRectangle(cornerRadius: regular ? MailRadius.control : 12)
      content
        .background(regular || signature ? colors.content : .clear, in: shape)
        .overlay { if regular { shape.strokeBorder(colors.separator) } }
    }
  }

  private struct DocumentEditor: View {
    @Bindable var document: SettingsDocument
    let catalog: InterfaceCatalog
    let label: String
    let regular: Bool
    let signature: Bool
    @Binding var linking: Bool
    var commit: () -> Void = {}
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool

    private var minimumHeight: CGFloat {
      #if os(iOS)
        if regular { return signature ? 89 : 102 }
        return signature ? 86 : 158
      #else
        return signature ? 78 : 106
      #endif
    }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      if signature {
        HStack(spacing: regular ? formatSpacing : MailSpacing.s) {
          ForEach([Draft.Span.Mark.bold, .italic, .underline], id: \.self) { mark in
            Button(catalog.text("drafts.marks." + mark.rawValue), systemImage: mark.rawValue) {
              document.toggle(mark)
              commit()
            }
          }
          Button(catalog.text("drafts.link.add"), systemImage: "link") {
            document.beginLink()
            linking = true
          }.imageScale(regular ? .medium : .small)
          Spacer()
        }.labelStyle(.iconOnly).buttonStyle(FormatButton(regular: regular, colors: colors))
          .padding(.bottom, regular ? 12 : 10)
      }
      let font = editorFont(regular: regular)
      let inset: CGFloat = regular ? bodyInset : signature ? 9 : -5
      #if os(iOS)
        let extraTopInset: CGFloat = signature ? 0 : 3
      #else
        let extraTopInset: CGFloat = 10
      #endif
      // Size the editor from the formatted text, including wrapped lines at larger text sizes.
      Text(document.text)
        .font(font).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, inset + 5).padding(.vertical, signature ? 10 : 12)
        .padding(.top, extraTopInset)
        .frame(maxWidth: .infinity, minHeight: minimumHeight)
        .hidden()
        .overlay {
          TextEditor(text: $document.text, selection: $document.selection)
            .font(font).focused($focused)
            .scrollContentBackground(.hidden).accessibilityLabel(label)
            .padding(.horizontal, inset).padding(.vertical, 3)
            .padding(.top, extraTopInset)
        }
        .modifier(EditorField(colors: colors, regular: regular, signature: signature))
        .onChange(of: focused) { if !focused && !linking { commit() } }
        .alert(
          catalog.text(document.linked ? "drafts.link.edit" : "drafts.link.add"),
          isPresented: $linking
        ) {
          TextField(catalog.text("drafts.link.text"), text: $document.linkText)
          TextField(catalog.text("drafts.link.destination"), text: $document.destination)
          Button(catalog.text("drafts.link.apply")) {
            document.applyLink(); commit()
          }
          .disabled(!document.validLink)
          if document.linked {
            Button(catalog.text("drafts.link.remove"), role: .destructive) {
              document.applyLink(removing: true)
              commit()
            }
          }
          Button(catalog.text("common.cancel"), role: .cancel) {}
        }
    }
  }

  struct SignaturesPage: View {
    let model: WritingSettings
    let catalog: InterfaceCatalog
    let regular: Bool
    let identities: [WritingSettings.Identity]
    let perform: (SessionCoordinator.SyncCommand) async throws -> Void
    @State private var selected: WritingSettings.Identity?
    @Environment(\.colorScheme) private var scheme
    @State private var visible = false
    @State private var original: WritingSettings.Signature?
    @State private var document = SettingsDocument(Draft.paragraphs(""))
    @State private var linking = false
    /// The last edit that did not save. Retry saves it again.
    @State private var refused: SettingsDocument?
    @State private var failed = false
    @State private var saving = false

    var body: some View {
      Card(title: catalog.text("settings.destinations.signatures"), regular: regular) {
        if identities.isEmpty { Text(catalog.text("signatures.noIdentities")).padding(.vertical) }
        ForEach(identities) { identity in
          if identities.first?.id != identity.id { CardDivider() }
          let value = try? model.signature(identity)
          let preview = value?.body?.text.split(whereSeparator: \.isNewline).first.map(String.init)
          Choice(
            title: identity.address, regular: regular,
            detail: preview
              ?? catalog.text(value == nil ? "drafts.signature.unreadable" : "signatures.none")
          ) {
            save(selecting: identity)
          }
        }
      }.disabled(saving)
        .onChange(of: identities.map(\.id), initial: true) {
          if !identities.contains(where: { $0.id == selected?.id }) { select(identities.first) }
        }
        .onChange(of: model.signatureRevision) {
          if !saving && !dirty && !failed { select(selected) }
        }
      if let selected, original != nil {
        let title = catalog.text("signatures.edit", values: ["address": selected.address])
        Card(title: title, regular: regular) {
          VStack(spacing: 0) {
            DocumentEditor(
              document: document, catalog: catalog, label: title, regular: regular,
              signature: true, linking: $linking
            ) { save() }
            if regular {
              Button(catalog.text("signatures.delete"), role: .destructive, action: delete)
                .buttonStyle(EditorAction(colors: MailColors(scheme: scheme)))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.top, MailSpacing.m)
            }
          }.padding(.vertical, regular ? editorPadding : MailSpacing.m)
            .padding(.horizontal, regular ? 2 : 0)
        }.disabled(saving)
          .onAppear { visible = true }
          .onDisappear {
            visible = false
            save()
          }
        #if os(iOS)
          if !regular {
            accountGroup(nil, regular: false) {
              Button(role: .destructive, action: delete) {
                Text(catalog.text("signatures.deleteSignature"))
                  .foregroundStyle(MailColors(scheme: scheme).destructive)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .settingsRow(regular: false).contentShape(.rect)
              }.disabled(saving)
            }.padding(.top, -14)
          }
        #endif
      }
      if failed {
        Text(catalog.text("signatures.changeFailed"))
        Button(catalog.text("common.retry"), action: retry).disabled(saving)
      }
    }

    private func retry() {
      if !dirty {
        // Read the signature again, so the retry replaces its current revision.
        select(selected)
        if original != nil, let refused { document = refused }
      }
      save()
    }

    private func delete() {
      document = SettingsDocument(Draft.paragraphs(""), font: editorFont(regular: regular))
      save()
    }

    private func select(_ identity: WritingSettings.Identity?) {
      if identity?.id != selected?.id { refused = nil }
      selected = identity
      original = identity.flatMap { try? model.signature($0) }
      failed = identity != nil && original == nil
      document = SettingsDocument(
        original?.body ?? Draft.paragraphs(""), font: editorFont(regular: regular))
    }

    private var value: [Draft.Block]? {
      document.blocks.text.allSatisfy(\.isWhitespace) ? nil : document.blocks
    }
    private var dirty: Bool { original?.body != value }

    private func save(selecting next: WritingSettings.Identity? = nil) {
      guard !saving else { return }
      guard let selected, let original, dirty else {
        if let next { select(next) }
        return
      }
      saving = true
      let body = value
      Task {
        defer { saving = false }
        do {
          try await model.save(body, for: selected, replacing: original.revision, perform: perform)
          if let next {
            select(next)
          } else {
            self.original = try model.signature(selected)
            failed = false
          }
          refused = nil
        } catch {
          refused = document
          select(selected)
          failed = true
          if !visible { model.exitFailure = "signatures.changeFailed" }
        }
      }
    }
  }

  struct TemplateVariable: Identifiable {
    let id: String
    let label: String
  }

  #if os(iOS)
    private struct VariablePicker<Label: View>: View {
      let names: [TemplateVariable]
      let regular: Bool
      let insert: (String) -> Void
      @ViewBuilder let label: Label
      @State private var presented = false

      var body: some View {
        Button {
          presented = true
        } label: {
          label
        }
        .background(alignment: .topLeading) {
          // Anchor the popover to the leading edge of the action, above the button row.
          Color.clear.frame(width: 300, height: 1)
            .popover(isPresented: $presented, arrowEdge: .bottom) {
              // SwiftUI still centers the content above the 13pt arrow inset on iPad.
              let adjustment: CGFloat = regular ? 6.5 : 0
              ScrollView {
                VStack(spacing: 0) {
                  ForEach(names) { name in
                    Button {
                      presented = false
                      insert(name.id)
                    } label: {
                      Text(name.label).font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                        .padding(.horizontal, MailSpacing.l).contentShape(.rect)
                    }.buttonStyle(.plain)
                  }
                }
                .padding(.top, MailSpacing.s + adjustment)
                .padding(.bottom, MailSpacing.s - adjustment)
              }
              .scrollBounceBehavior(.basedOnSize)
              .frame(width: 300, height: 296)
              .attachPopoverAboveSource(regular)
              .presentationCompactAdaptation(.popover)
            }
            .padding(.leading, regular ? 0 : -MailSpacing.l)
        }
      }
    }
  #endif

  struct TemplatesPage: View {
    let model: WritingSettings
    let catalog: InterfaceCatalog
    let regular: Bool
    let profiles: [(id: String, name: String)]
    #if os(macOS)
      let host: DesktopWindow
      @State private var variableFrame = CGRect.zero
    #endif
    @State private var shelf: WritingSettings.Shelf?
    @State private var original: Draft.Template?
    @State private var document = SettingsDocument(Draft.paragraphs(""))
    @State private var subject = ""
    @State private var name = ""
    @State private var creating: WritingSettings.Shelf?
    @State private var linking = false
    @State private var saving = false
    @State private var visible = false
    @State private var next: (() -> Void)?
    @State private var removed = false
    @State private var recovery: WritingSettings.Shelf.Recovery?
    @State private var error: String?
    @Environment(\.colorScheme) private var scheme
    private var colors: MailColors { MailColors(scheme: scheme) }

    var body: some View {
      VStack(spacing: regular ? stackSpacing : MailSpacing.xxl) {
        ForEach(profiles, id: \.id) { profile in
          let local = model.shelf(profile.id)
          let title =
            profiles.count == 1 ? catalog.text("settings.destinations.templates") : profile.name
          Card(title: title, regular: regular) {
            ForEach(local.templates) { item in
              if item.id != local.templates.first?.id { CardDivider() }
              Choice(
                title: item.name, regular: regular,
                detail: item.pending ? catalog.text("markRead.waiting") : nil
              ) {
                leave { select(item, in: local) }
              }
            }
            if local.unavailable {
              Text(catalog.text("drafts.templates.unavailable"))
              Button(catalog.text("common.retry")) { Task { await local.load() } }
            } else if local.loaded && local.templates.isEmpty {
              Text(catalog.text("templates.none")).foregroundStyle(colors.secondary)
                .frame(minHeight: 44)
            }
            if local.loaded && (shelf !== local || original == nil) {
              newButton(local)
                #if os(iOS)
                  .foregroundStyle(colors.ink)
                #endif
                .frame(minHeight: 44)
            }
          }.disabled(saving)
        }
      }
      .onAppear { visible = true }
      .onDisappear { visible = false }
      .task(id: profiles.map(\.id)) {
        if let shelf, !profiles.contains(where: { model.shelf($0.id) === shelf }) {
          self.shelf = nil
          original = nil
          recovery = nil
        }
        for profile in profiles {
          let local = model.shelf(profile.id)
          await local.load()
          if let kept = local.unsaved.first, !dirty, recovery == nil {
            select(kept.original, in: local)
          } else if original == nil, let first = local.templates.first {
            select(first, in: local)
          }
        }
        for profile in profiles {
          guard !Task.isCancelled else { return }
          let local = model.shelf(profile.id)
          await local.refresh()
          if original == nil, let first = local.templates.first { select(first, in: local) }
        }
      }
      .onChange(of: shelf?.templates) {
        guard let original, let shelf, !dirty, recovery == nil, !saving else { return }
        select(shelf.templates.first { $0.id == original.id } ?? shelf.templates.first, in: shelf)
      }
      .alert(
        catalog.text("templates.new"),
        isPresented: Binding(
          get: { creating != nil }, set: { if !$0 { creating = nil } }
        ), presenting: creating
      ) { target in
        TextField(catalog.text("drafts.templates.name"), text: $name)
        Button(catalog.text("templates.new")) { create(in: target) }
          .disabled(name.allSatisfy(\.isWhitespace))
        Button(catalog.text("common.cancel"), role: .cancel) {}
      }
      if let original, let shelf {
        Card(
          title: catalog.text("templates.edit", values: ["name": original.name]), regular: regular,
          footer: regular ? nil : catalog.text("templates.hint")
        ) {
          VStack(alignment: .leading, spacing: regular ? templateSpacing : 0) {
            if regular {
              Text(catalog.text("templates.hint"))
                #if os(iOS)
                  .font(.footnote)
                #else
                  .font(.subheadline)
                #endif
                .foregroundStyle(colors.secondary)
            }
            HStack(spacing: regular ? MailSpacing.m : 11) {
              Text(catalog.text("templates.subject")).foregroundStyle(colors.secondary)
              TextField(catalog.text("templates.subject"), text: $subject)
                .textFieldStyle(.plain)
            }.padding(.horizontal, regular ? MailSpacing.m : 0).frame(
              minHeight: regular ? subjectHeight : 52
            )
            .modifier(EditorField(colors: colors, regular: regular))
            if !regular { Divider().padding(.trailing, -MailSpacing.l) }
            DocumentEditor(
              document: document, catalog: catalog,
              label: catalog.text("templates.body", values: ["name": original.name]),
              regular: regular, signature: false, linking: $linking)
            if regular {
              ViewThatFits(in: .horizontal) {
                HStack(spacing: actionSpacing) {
                  editingActions(shelf); Spacer(minLength: 0); saveButton()
                }.buttonStyle(EditorAction(colors: colors))
                #if os(iOS)
                  VStack(alignment: .trailing, spacing: MailSpacing.xl) {
                    HStack(spacing: actionSpacing) {
                      editingActions(shelf)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    saveButton()
                  }.buttonStyle(EditorAction(colors: colors))
                #endif
                VStack(spacing: stackSpacing) {
                  editingActions(shelf); saveButton()
                }.buttonStyle(EditorAction(colors: colors))
              }
            }
          }.padding(.vertical, regular ? editorPadding : 0)
            .padding(.horizontal, regular ? 2 : 0)
        }
        .disabled(saving)
        #if os(macOS)
          .onAppear { host.templateExit = pendingExit }
          .onDisappear {
            host.templateExit = nil
            // A temporary loss of the runtime can remove the page without asking to leave.
            guard let original = self.original, let shelf = self.shelf else { return }
            shelf.interrupted(
              original, subject: subject, body: document.blocks, replacing: recovery, saving: saving
            )
          }
        #else
          .onDisappear {
            guard dirty, !saving else { return }
            if let recovery {
              // An exit never authorizes replacing a peer edit or recreating a deletion.
              shelf.keep(original, subject: subject, body: document.blocks, replacing: recovery)
            } else {
              save(exiting: true)
            }
          }
        #endif
        .alert(
          catalog.text("templates.saveQuestion", values: ["name": original.name]),
          isPresented: Binding(get: { next != nil }, set: { if !$0 { next = nil } }),
          presenting: next
        ) { action in
          Button(catalog.text("drafts.saveAction")) { save(then: action) }
          Button(catalog.text("drafts.dontSave"), role: .destructive) {
            shelf.discard(recovery)
            select(shelf.templates.first { $0.id == original.id }, in: shelf)
            action()
          }
          Button(catalog.text("common.cancel"), role: .cancel) {}
        } message: { _ in
          Text(catalog.text("templates.saveQuestionDetail"))
        }
        #if os(iOS)
          if !regular {
            accountGroup(nil, regular: false) {
              variables
              Divider()
              link
              Divider()
              newButton(shelf)
            }.padding(.top, -12).disabled(saving)
            saveButton()
          }
        #endif
      }
      if let error { Text(catalog.text(error)).foregroundStyle(colors.destructive) }
    }

    @ViewBuilder private func editingActions(_ shelf: WritingSettings.Shelf) -> some View {
      newButton(shelf)
      link
      variables
    }

    private func saveButton() -> some View {
      Button(catalog.text("drafts.templates.save")) { save() }
        .buttonStyle(EditorAction(colors: colors, prominent: true, regular: regular))
        .disabled(saving)
    }

    @ViewBuilder private func actionLabel(_ key: String, icon: String) -> some View {
      let title = catalog.text(key)
      #if os(iOS)
        if regular {
          Text(title)
        } else {
          SettingsRow(title: title, icon: icon, regular: false) { EmptyView() }
            .foregroundStyle(colors.ink)
            .imageScale(icon == "plus" ? .large : .medium)
        }
      #else
        Text(title)
      #endif
    }

    private func newButton(_ target: WritingSettings.Shelf) -> some View {
      Button {
        leave {
          name = ""; creating = target
        }
      } label: {
        actionLabel("templates.new", icon: "plus")
      }
    }

    private var link: some View {
      Button {
        document.beginLink()
        linking = true
      } label: {
        actionLabel("templates.addLink", icon: "link")
      }
    }

    @ViewBuilder private var variables: some View {
      let names = [
        TemplateVariable(id: "First Name", label: catalog.text("templates.variables.firstName")),
        TemplateVariable(id: "Full Name", label: catalog.text("templates.variables.fullName")),
        TemplateVariable(id: "My Name", label: catalog.text("templates.variables.myName")),
        TemplateVariable(
          id: "Profile Email", label: catalog.text("templates.variables.profileEmail")),
        TemplateVariable(id: "Today’s Date", label: catalog.text("templates.variables.today")),
      ]
      #if os(iOS)
        VariablePicker(names: names, regular: regular, insert: document.insert) {
          actionLabel("templates.insertVariable", icon: "curlybraces")
        }
      #else
        let open = {
          UnwiredMac.shared.showVariables(names, for: document, in: host, above: variableFrame)
        }
        let title = catalog.text("templates.insertVariable")
        Button(title, action: open)
          .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
          } action: {
            variableFrame = $0
          }
          .accessibilityRepresentation {
            Menu(title) {
            } primaryAction: {
              open()
            }
          }
      #endif
    }

    private var dirty: Bool {
      guard let original else { return false }
      return original.subject != subject || original.body != document.blocks
    }

    private var needsDecision: Bool { dirty || recovery != nil }

    #if os(macOS)
      private func pendingExit() -> DesktopWindow.TemplateExit? {
        guard saving || needsDecision else { return nil }
        return leave
      }
    #endif

    private func leave(_ action: @escaping () -> Void) {
      guard !saving else { return }
      if needsDecision { next = action } else { action() }
    }

    private func select(_ item: Draft.Template?, in local: WritingSettings.Shelf) {
      shelf = local
      removed = false
      recovery = local.unsaved.first { $0.original.id == item?.id }
      if let kept = recovery {
        original = kept.original
        subject = kept.subject
        document = SettingsDocument(kept.body, font: editorFont(regular: regular))
        error = "templates.notSavedDetail"
        return
      }
      original = item
      subject = item?.subject ?? ""
      document = SettingsDocument(
        item?.body ?? Draft.paragraphs(""), font: editorFont(regular: regular))
      error = nil
    }

    private func create(in target: WritingSettings.Shelf) {
      saving = true
      let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
      Task {
        defer { saving = false }
        do {
          let id = try await target.save(
            name: title, subject: "", body: Draft.paragraphs(""),
            replacing: nil)
          select(target.templates.first { $0.id == id }, in: target)
        } catch {
          self.error = "templates.newNotSaved"
          if !visible { model.exitFailure = "templates.newNotSaved" }
        }
      }
    }

    private func save(then action: (() -> Void)? = nil, exiting: Bool = false) {
      guard !saving, let original, let shelf else { return }
      guard needsDecision else { action?(); return }
      saving = true
      let body = document.blocks
      let title = subject
      Task {
        defer { saving = false }
        let result = await model.saveTemplate(
          original, in: shelf, subject: title, body: body, removed: removed,
          replacing: recovery, exited: { exiting || !visible })
        switch result {
        case .saved(let id):
          select(shelf.templates.first { $0.id == id }, in: shelf)
          action?()
        case .failed(let kept, let conflict):
          recovery = kept
          if !conflict || shelf.unavailable {
            error = "templates.notSavedDetail"
          } else if let current = shelf.templates.first(where: { $0.id == original.id }) {
            self.original = current
            error = "templates.changedElsewhere"
          } else {
            removed = true
            error = "templates.removedElsewhere"
          }
        }
      }
    }
  }
#endif
