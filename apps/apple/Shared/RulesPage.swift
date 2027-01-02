#if REGISTRATION || PILOT_TESTING || os(macOS)
  import MailEngine
  import MailPresentation
  import SwiftUI

  /// The Mail Rules of each Profile, in the order they run.
  struct RulesPage: View {
    struct Profile: Identifiable {
      let id, name: String
      let connections: [InboxConnection]
    }

    let writing: WritingSettings
    let catalog: InterfaceCatalog
    let regular: Bool
    let profiles: [Profile]
    /// Owned above the regular and the compact layout, so that what is typed survives a change
    /// between the two.
    @Binding var editing: RuleEditor?

    var body: some View {
      VStack(alignment: .leading, spacing: regular ? MailSpacing.xl : MailSpacing.xxl) {
        ForEach(profiles) { profile in
          RuleList(
            model: writing.rules(profile.id), catalog: catalog, regular: regular,
            title: profiles.count == 1
              ? catalog.text("settings.destinations.rules") : profile.name
          ) { rule in
            editing = RuleEditor(
              rule, profile: profile.id, model: writing.rules(profile.id))
          }
        }
      }
      #if os(iOS)
        .navigationDestination(item: presented(regular: false)) { editor in
          RuleEditorPage(
            editor: editor, catalog: catalog,
            profile: profiles.first { $0.id == editor.profile })
        }
      #endif
      .sheet(item: presented(regular: true)) { editor in
        RuleSheet(
          editor: editor, catalog: catalog,
          profile: profiles.first { $0.id == editor.profile })
      }
    }

    private func presented(regular: Bool) -> Binding<RuleEditor?> {
      Binding(
        get: {
          // Another account has other rules.
          guard regular == self.regular, let editing,
            editing.model === writing.rules(editing.profile)
          else { return nil }
          return editing
        },
        set: { if regular == self.regular { editing = $0 } })
    }
  }

  private struct RuleList: View {
    let model: RuleSettings
    let catalog: InterfaceCatalog
    let regular: Bool
    let title: String
    let edit: (MailRule?) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      Card(
        title: title, regular: regular, footer: catalog.text("rules.footer"), footerGap: footerGap
      ) {
        ForEach(model.rules) { rule in
          if rule.id != model.rules.first?.id { RuleDivider(regular: regular) }
          Button {
            edit(rule)
          } label: {
            RuleRow(rule: rule, catalog: catalog, regular: regular)
          }
          .buttonStyle(.plain)
          .contextMenu { actions(rule) }
        }
        if model.unavailable {
          Text(catalog.text("rules.unavailable")).padding(.top, MailSpacing.m)
          Button(catalog.text("common.retry")) { Task { await model.load() } }
            .frame(minHeight: 44)
        } else if model.loaded && model.rules.isEmpty {
          Text(catalog.text("rules.none")).foregroundStyle(colors.secondary).frame(minHeight: 44)
        }
      }
      .task { await model.load() }
      if model.failed {
        Text(catalog.text("rules.changeFailed")).foregroundStyle(colors.destructive)
      }
      if model.loaded {
        #if os(iOS)
          if regular {
            newButton(colors)
          } else {
            accountGroup(nil, regular: false) {
              Button {
                edit(nil)
              } label: {
                SettingsRow(title: catalog.text("rules.new"), icon: "plus", regular: false) {}
                  .foregroundStyle(colors.ink)
              }.buttonStyle(.plain)
            }.padding(.top, -12)
          }
        #else
          newButton(colors)
        #endif
      }
    }

    #if os(iOS)
      private var footerGap: CGFloat { regular ? 4 : 0 }
      private let buttonGap: CGFloat = -4
    #else
      private let footerGap: CGFloat = 2
      private let buttonGap: CGFloat = -6
    #endif

    private func newButton(_ colors: MailColors) -> some View {
      Button(catalog.text("rules.new")) { edit(nil) }
        .buttonStyle(EditorAction(colors: colors)).padding(.top, buttonGap)
    }

    @ViewBuilder private func actions(_ rule: MailRule) -> some View {
      Button(catalog.text(rule.enabled ? "rules.turnOff" : "rules.turnOn")) { model.toggle(rule) }
      Divider()
      Button(catalog.text("mailboxes.moveUp")) { model.move(rule, earlier: true) }
        .disabled(rule.id == model.rules.first?.id)
      Button(catalog.text("mailboxes.moveDown")) { model.move(rule, earlier: false) }
        .disabled(rule.id == model.rules.last?.id)
      Divider()
      Button(catalog.text("rules.delete"), role: .destructive) { model.remove(rule) }
    }
  }

  /// The line that the frames draw as the first point of a row, so it adds no height.
  private struct RuleDivider: View {
    let regular: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      #if os(iOS)
        let height = regular ? MailScale.ipadList : 1
      #else
        let height: CGFloat = 1
      #endif
      MailColors(scheme: scheme).separator.frame(height: height).padding(.bottom, -height)
    }
  }

  private struct RuleRow: View {
    let rule: MailRule
    let catalog: InterfaceCatalog
    let regular: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let state = catalog.text(rule.enabled ? "rules.on" : "rules.off")
      #if os(iOS)
        SettingsRow(
          title: rule.name, icon: "arrow.triangle.branch", detail: rule.summary(catalog),
          regular: regular
        ) { Disclosure(value: state, regular: regular) }
      #else
        let colors = MailColors(scheme: scheme)
        HStack(spacing: MailSpacing.m) {
          Image(systemName: "arrow.triangle.branch").frame(width: 16).foregroundStyle(colors.ink)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            Text(rule.name)
            Text(rule.summary(catalog)).font(.subheadline).foregroundStyle(colors.secondary)
          }
          Spacer(minLength: 0)
          HStack(spacing: MailSpacing.s) {
            Text(state).fontWeight(.medium).foregroundStyle(colors.rowValue)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
              .imageScale(.small).frame(width: 8).foregroundStyle(colors.rowChevron)
              .accessibilityHidden(true)
          }
        }
        .frame(minHeight: 52).contentShape(.rect)
      #endif
    }
  }

  extension MailRule {
    /// What the rule looks for and does, in one line.
    fileprivate func summary(_ catalog: InterfaceCatalog) -> String {
      // Conditions that differ only in their text read as one.
      var groups = [(key: String, values: [String])]()
      for condition in conditions {
        let key = "rules.summary.\(condition.field.rawValue).\(condition.match.rawValue)"
        let value =
          [.from, .to].contains(condition.field)
          ? condition.value
          : catalog.text("rules.summary.quoted", values: ["value": condition.value])
        if groups.last?.key == key {
          groups[groups.count - 1].values.append(value)
        } else {
          groups.append((key, [value]))
        }
      }
      func joined(_ parts: [String]) -> String {
        parts.formatted(.list(type: all ? .and : .or).locale(catalog.locale))
      }
      let conditions = groups.map { catalog.text($0.key, values: ["value": joined($0.values)]) }
      let actions = actions.map { action in
        switch action {
        case .move(let name): catalog.text("rules.summary.move", values: ["name": name])
        case .label(let name): catalog.text("rules.summary.label", values: ["name": name])
        case .archive: catalog.text("rules.actions.archive")
        case .read: catalog.text("rules.actions.read")
        }
      }
      return catalog.text(
        "rules.summary.rule",
        values: [
          "conditions": joined(conditions),
          "actions": actions.formatted(
            .list(type: .and, width: .narrow).locale(catalog.locale)),
        ])
    }
  }

  extension MailRule.Action {
    enum Kind: String, CaseIterable { case move, label, archive, read }

    var kind: Kind {
      switch self {
      case .move: .move
      case .label: .label
      case .archive: .archive
      case .read: .read
      }
    }

    var name: String {
      switch self {
      case .move(let name), .label(let name): name
      case .archive, .read: ""
      }
    }

    init(_ kind: Kind, name: String = "") {
      switch kind {
      case .move: self = .move(to: name)
      case .label: self = .label(name)
      case .archive: self = .archive
      case .read: self = .read
      }
    }
  }

  /// The text of an open editor. Its lines keep their identity while their values change.
  @Observable final class RuleEditor {
    struct Line<Value>: Identifiable {
      let id = UUID()
      var value: Value
    }

    let profile: String
    let model: RuleSettings
    private let original: MailRule?
    private let rule: MailRule
    var name: String
    var all: Bool
    var mailbox: MailRule.Mailbox? {
      didSet { if mailbox != oldValue, !chosen.isEmpty { adapt() } }
    }
    var conditions: [Line<MailRule.Condition>]
    var actions: [Line<MailRule.Action>]
    private(set) var mailboxes = [RuleSettings.Mailbox]()
    private(set) var saving = false
    private(set) var failed = false

    /// Nil starts a new rule.
    init(_ original: MailRule?, profile: String, model: RuleSettings) {
      self.original = original
      self.profile = profile
      self.model = model
      let rule = original ?? MailRule()
      self.rule = rule
      name = rule.name
      all = rule.all
      mailbox = rule.mailbox
      conditions = rule.conditions.map { Line(value: $0) }
      actions = (original?.actions ?? [.move(to: "")]).map { Line(value: $0) }
    }

    var isNew: Bool { original == nil }

    private var edited: MailRule {
      var rule = rule
      rule.name = name
      rule.all = all
      rule.mailbox = mailbox
      rule.conditions = conditions.map(\.value)
      rule.actions = actions.map(\.value)
      return rule
    }

    var valid: Bool {
      edited.valid && (chosen.isEmpty || actions.allSatisfy { offers($0.value.kind) })
    }

    private var chosen: [RuleSettings.Mailbox] {
      mailboxes.filter { mailbox == nil || $0.id == mailbox }
    }

    /// The names an action can use in the mailboxes that the rule applies to, with its own.
    func names(for action: MailRule.Action) -> [String] {
      let offered = chosen.flatMap { action.kind == .label ? $0.labels : $0.folders }
      return Set(offered + [action.name]).subtracting([""])
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// What the mailboxes can do, with the action's own kind.
    func kinds(for action: MailRule.Action) -> [MailRule.Action.Kind] {
      MailRule.Action.Kind.allCases.filter { $0 == action.kind || offers($0) }
    }

    private func offers(_ kind: MailRule.Action.Kind) -> Bool {
      switch kind {
      case .read: true
      case .move: chosen.contains { !$0.folders.isEmpty }
      case .label: chosen.contains { !$0.labels.isEmpty }
      case .archive: chosen.contains(where: \.archives)
      }
    }

    func load(_ connections: [InboxConnection]) async {
      var found = [RuleSettings.Mailbox]()
      for connection in connections {
        if let mailbox = await RuleSettings.Mailbox(connection) { found.append(mailbox) }
      }
      guard !Task.isCancelled else { return }
      // The page and the sheet each load the same editor when the window changes between them.
      let first = mailboxes.isEmpty
      mailboxes = found
      if isNew, first, !offers(.move), actions.map(\.value) == [.move(to: "")] {
        actions[0].value = .read
      }
    }

    /// An action whose folder or label the chosen mailboxes lack waits for another name. One that
    /// they cannot do stays until the person replaces it.
    private func adapt() {
      for index in actions.indices {
        let action = actions[index].value
        if !chosen.contains(where: {
          (action.kind == .label ? $0.labels : $0.folders).contains(action.name)
        }) {
          actions[index].value = .init(action.kind)
        }
      }
    }

    func save() async -> Bool {
      guard !saving, valid else { return false }
      saving = true
      failed = false
      defer { saving = false }
      failed = await !model.save(edited, over: original)
      return !failed
    }

    func addCondition(after id: UUID? = nil) -> UUID {
      let line = Line(value: MailRule.Condition())
      let index = conditions.firstIndex { $0.id == id }
      conditions.insert(line, at: index.map { $0 + 1 } ?? conditions.endIndex)
      return line.id
    }

    func addAction(after id: UUID? = nil) -> UUID {
      let line = Line(value: MailRule.Action.read)
      let index = actions.firstIndex { $0.id == id }
      actions.insert(line, at: index.map { $0 + 1 } ?? actions.endIndex)
      return line.id
    }
  }

  extension RuleEditor: Hashable, Identifiable {
    static func == (one: RuleEditor, other: RuleEditor) -> Bool { one === other }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
  }

  /// The Mac and iPad editor. The iPad frame draws the Mac sheet 1.15 times larger.
  private struct RuleSheet: View {
    @Bindable var editor: RuleEditor
    let catalog: InterfaceCatalog
    let profile: RulesPage.Profile?
    @State private var height: CGFloat?
    @FocusState private var focus: Field?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    private enum Field: Hashable { case name, condition(UUID) }
    #if os(iOS)
      private let scale = MailScale.ipadList
      private let font = Font.subheadline
      private let stepperSize = 26 * MailScale.ipadList
      @State private var footerHeight: CGFloat = 39
    #else
      private let scale: CGFloat = 1
      private let font = Font.body
      private let stepperSize: CGFloat = 28
    #endif
    private var colors: MailColors { MailColors(scheme: scheme) }
    private var large: Bool { typeSize.isAccessibilitySize }

    private func row<Content: View>(_ spacing: CGFloat, @ViewBuilder content: () -> Content)
      -> some View
    {
      let layout =
        large
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing * scale))
        : AnyLayout(HStackLayout(spacing: spacing * scale))
      return layout(content)
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 12 * scale) {
        // Save and Cancel stay in reach below a long rule.
        ScrollView {
          fields.onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            height = $0
          }
        }
        .scrollBounceBehavior(.basedOnSize)
        #if os(iOS)
          // The keyboard leaves less room.
          .frame(idealHeight: fieldsHeight, maxHeight: fieldsHeight)
        #else
          .frame(height: fieldsHeight)
        #endif
        .disabled(editor.saving)
        #if os(iOS)
          footer.onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            footerHeight = $0
          }
        #else
          footer
        #endif
      }
      .font(font).foregroundStyle(colors.primary)
      .padding(24 * scale).frame(width: 600 * scale)
      .defaultFocus($focus, .name)
      .task { await editor.load(profile?.connections ?? []) }
      .interactiveDismissDisabled(editor.saving)
      #if os(macOS)
        .presentationBackground { colors.panel.overlay(colors.sheetGlassShade) }
      #else
        // The padding below the buttons holds the 20pt that the system adds to the sheet.
        .modifier(
          FormPresentation(
            regular: true, width: 600 * scale,
            height: (fieldsHeight ?? 292) + footerHeight + 60 * scale - 20))
      #endif
    }

    private var fieldsHeight: CGFloat? { height.map { min($0, 440 * scale) } }

    private var footer: some View {
      VStack(alignment: .leading, spacing: 12 * scale) {
        if editor.failed {
          Text(catalog.text("rules.saveFailed")).foregroundStyle(colors.destructive)
            .fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 8 * scale) {
          Spacer()
          Button(catalog.text("common.cancel")) { dismiss() }
            .buttonStyle(EditorAction(colors: colors, minWidth: 67 * scale))
            .keyboardShortcut(.cancelAction)
            .disabled(editor.saving)
          Button(catalog.text("rules.save")) {
            Task { if await editor.save() { dismiss() } }
          }
          .buttonStyle(EditorAction(colors: colors, prominent: true, minWidth: 87 * scale))
          .keyboardShortcut(.defaultAction).disabled(!editor.valid || editor.saving)
          .opacity(editor.valid ? 1 : 0.4)
        }.padding(.top, 6 * scale)
      }
    }

    private var fields: some View {
      // The words around the menu, in the order of the language.
      let sentence = catalog.text("rules.match.sentence", values: ["match": "\n"])
        .split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespaces) }
      return VStack(alignment: .leading, spacing: 12 * scale) {
        row(10) {
          Text(catalog.text("rules.description")).accessibilityHidden(true)
            .frame(minWidth: 71 * scale, alignment: .leading)
          field(catalog.text("rules.description"), text: $editor.name, .name)
        }
        row(6) {
          if let before = sentence.first, !before.isEmpty {
            Text(before).accessibilityHidden(true)
          }
          popUp(
            catalog.text("rules.match.title"),
            value: catalog.text(editor.all ? "rules.match.all" : "rules.match.any"),
            selection: $editor.all, width: 70
          ) {
            Text(catalog.text("rules.match.any")).tag(false)
            Text(catalog.text("rules.match.all")).tag(true)
          }
          if let after = sentence.dropFirst().first, !after.isEmpty {
            Text(after).accessibilityHidden(true)
          }
        }
        VStack(spacing: 8 * scale) {
          ForEach($editor.conditions) { $line in condition($line) }
        }.modifier(Clauses(scale: scale, colors: colors))
        Text(catalog.text("rules.perform")).accessibilityAddTraits(.isHeader)
        VStack(spacing: 8 * scale) {
          ForEach($editor.actions) { $line in action($line) }
        }.modifier(Clauses(scale: scale, colors: colors))
        row(6) {
          Text(catalog.text("rules.appliesTo")).foregroundStyle(colors.secondary)
            .accessibilityHidden(true).frame(minWidth: 62 * scale, alignment: .leading)
          popUp(
            catalog.text("rules.appliesTo"),
            value: editor.scope(catalog, profile: profile), selection: $editor.mailbox, width: 210
          ) { ScopeOptions(editor: editor, catalog: catalog, profile: profile) }
        }
      }
    }

    private func condition(_ line: Binding<RuleEditor.Line<MailRule.Condition>>) -> some View {
      let value = line.wrappedValue.value
      return row(8) {
        popUp(
          catalog.text("rules.field"), value: catalog.text("rules.fields." + value.field.rawValue),
          selection: line.value.field, width: 120
        ) { FieldOptions(catalog: catalog) }
        popUp(
          catalog.text("rules.comparison"),
          value: catalog.text("rules.matches." + value.match.rawValue),
          selection: line.value.match, width: 110
        ) { MatchOptions(catalog: catalog) }
        field(catalog.text("rules.value"), text: line.value.value, .condition(line.id))
        stepper(
          remove: "rules.removeCondition", add: "rules.addCondition",
          clause: value.spoken(catalog), only: editor.conditions.count == 1
        ) {
          editor.conditions.removeAll { $0.id == line.id }
        } add: {
          focus = .condition(editor.addCondition(after: line.id))
        }
      }
    }

    private func action(_ line: Binding<RuleEditor.Line<MailRule.Action>>) -> some View {
      let value = line.wrappedValue.value
      return row(8) {
        popUp(
          catalog.text("rules.action"), value: catalog.text("rules.actions." + value.kind.rawValue),
          selection: line.value.choice, width: 150
        ) { KindOptions(editor: editor, action: value, catalog: catalog, suffix: "") }
        if value.kind == .move || value.kind == .label {
          popUp(
            catalog.text(value.kind == .move ? "rules.folder" : "rules.label"),
            value: value.name.isEmpty ? catalog.text("rules.choose") : value.name,
            icon: value.kind == .move ? "folder" : "tag", selection: line.value.target
          ) { NameOptions(editor: editor, action: value) }
        } else if !large {
          Spacer(minLength: 0)
        }
        stepper(
          remove: "rules.removeAction", add: "rules.addAction", clause: value.spoken(catalog),
          only: editor.actions.count == 1
        ) {
          editor.actions.removeAll { $0.id == line.id }
        } add: {
          _ = editor.addAction(after: line.id)
        }
      }
    }

    private func stepper(
      remove: String, add: String, clause: String, only: Bool, removing: @escaping () -> Void,
      add adding: @escaping () -> Void
    ) -> some View {
      HStack(spacing: 8 * scale) {
        Button(catalog.text(remove), systemImage: "minus", action: removing).disabled(only)
          .accessibilityValue(clause)
        Button(catalog.text(add), systemImage: "plus", action: adding)
      }.buttonStyle(StepperButton(size: stepperSize, colors: colors))
    }

    private func field(_ label: String, text: Binding<String>, _ field: Field) -> some View {
      let focused = focus == field
      return TextField(label, text: text, axis: large ? .vertical : .horizontal)
        .textFieldStyle(.plain).labelsHidden()
        .accessibilityLabel(label).focused($focus, equals: field)
        .modifier(OneLine(text: text) { focus = nil })
        .padding(.horizontal, 9 * scale).frame(minHeight: 26 * scale)
        .background(colors.content, in: .rect(cornerRadius: MailRadius.control))
        .overlay {
          RoundedRectangle(cornerRadius: MailRadius.control)
            .strokeBorder(focused ? colors.accent : colors.separator, lineWidth: focused ? 2 : 1)
        }
        #if os(iOS)
          // The text field inside already has its own accessibility element.
          // swiftlint:disable:next accessibility_trait_for_button
          .touchTarget(height: 26 * scale).onTapGesture { focus = field }
        #endif
    }

    private func popUp<Value: Hashable, Options: View>(
      _ title: String, value: String, icon: String? = nil, selection: Binding<Value>,
      width: CGFloat? = nil, @ViewBuilder options: () -> Options
    ) -> some View {
      Menu {
        Picker(title, selection: selection, content: options).pickerStyle(.inline).labelsHidden()
      } label: {
        HStack(spacing: 6 * scale) {
          if let icon {
            Image(systemName: icon).font(.caption).foregroundStyle(colors.secondary)
              .accessibilityHidden(true)
          }
          Text(value).lineLimit(large ? nil : 1).frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "chevron.down").font(.caption2).foregroundStyle(colors.secondary)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 9 * scale)
        .frame(width: large ? nil : width.map { $0 * scale }).frame(minHeight: 26 * scale)
        .background(colors.content, in: .rect(cornerRadius: MailRadius.control))
        .overlay {
          RoundedRectangle(cornerRadius: MailRadius.control).strokeBorder(colors.separator)
        }
        #if os(iOS)
          .touchTarget(height: 26 * scale)
        #else
          .contentShape(.rect)
        #endif
      }
      .menuIndicator(.hidden).buttonStyle(.plain)
      .accessibilityLabel(title).accessibilityValue(value)
    }
  }

  /// Return adds a line to a vertical field, but no name or condition has one.
  private struct OneLine: ViewModifier {
    @Binding var text: String
    let end: () -> Void

    func body(content: Content) -> some View {
      content.onChange(of: text) {
        guard text.contains(where: \.isNewline) else { return }
        text.removeAll(where: \.isNewline)
        end()
      }
    }
  }

  private struct Clauses: ViewModifier {
    let scale: CGFloat
    let colors: MailColors

    func body(content: Content) -> some View {
      content.padding(12 * scale).frame(maxWidth: .infinity)
        .background(colors.quiet, in: .rect(cornerRadius: MailRadius.card))
    }
  }

  private struct StepperButton: ButtonStyle {
    let size: CGFloat
    let colors: MailColors
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
      configuration.label.labelStyle(.iconOnly).font(.caption.weight(.semibold))
        .foregroundStyle(enabled ? colors.secondary : colors.disabledText.opacity(0.5))
        .frame(width: size, height: size).background(colors.quiet, in: .circle)
        .opacity(configuration.isPressed ? 0.6 : 1)
        #if os(iOS)
          .touchTarget(width: size, height: size)
        #endif
    }
  }

  extension MailRule.Action {
    /// Another kind starts without a folder or label.
    fileprivate var choice: Kind {
      get { kind }
      set { if newValue != kind { self = Self(newValue) } }
    }
    fileprivate var target: String {
      get { name }
      set { self = Self(kind, name: newValue) }
    }
  }

  extension MailRule.Condition {
    fileprivate func title(_ catalog: InterfaceCatalog) -> String {
      catalog.text("rules.rows.\(field.rawValue).\(match.rawValue)")
    }
    fileprivate func spoken(_ catalog: InterfaceCatalog) -> String {
      catalog.text("rules.clause", values: ["part": title(catalog), "value": value])
    }
  }

  extension MailRule.Action {
    fileprivate func spoken(_ catalog: InterfaceCatalog) -> String {
      let title = catalog.text("rules.actions." + kind.rawValue)
      guard !name.isEmpty else { return title }
      return catalog.text("rules.clause", values: ["part": title, "value": name])
    }
  }

  extension RuleEditor {
    fileprivate func scope(_ catalog: InterfaceCatalog, profile: RulesPage.Profile?) -> String {
      guard let mailbox else {
        return catalog.text("rules.allMailboxes", values: ["profile": profile?.name ?? ""])
      }
      return mailboxes.first { $0.id == mailbox }?.address ?? catalog.text("rules.otherMailbox")
    }
  }

  private struct ScopeOptions: View {
    let editor: RuleEditor
    let catalog: InterfaceCatalog
    let profile: RulesPage.Profile?

    var body: some View {
      Text(catalog.text("rules.allMailboxes", values: ["profile": profile?.name ?? ""]))
        .tag(MailRule.Mailbox?.none)
      ForEach(editor.mailboxes) {
        // The iPhone's menu would break a long address with a hyphen.
        Text($0.address.replacing("@", with: "@\u{200B}")).accessibilityLabel($0.address)
          .tag(MailRule.Mailbox?.some($0.id))
      }
      if let mailbox = editor.mailbox, !editor.mailboxes.contains(where: { $0.id == mailbox }) {
        Text(catalog.text("rules.otherMailbox")).tag(MailRule.Mailbox?.some(mailbox))
      }
    }
  }

  private struct FieldOptions: View {
    let catalog: InterfaceCatalog
    var body: some View {
      ForEach(MailRule.Condition.Field.allCases, id: \.self) {
        Text(catalog.text("rules.fields." + $0.rawValue)).tag($0)
      }
    }
  }

  private struct MatchOptions: View {
    let catalog: InterfaceCatalog
    var body: some View {
      ForEach(MailRule.Condition.Match.allCases, id: \.self) {
        Text(catalog.text("rules.matches." + $0.rawValue)).tag($0)
      }
    }
  }

  private struct KindOptions: View {
    let editor: RuleEditor
    let action: MailRule.Action
    let catalog: InterfaceCatalog
    let suffix: String
    var body: some View {
      ForEach(editor.kinds(for: action), id: \.self) { kind in
        Text(catalog.text("rules.actions." + kind.rawValue + (kind == .move ? suffix : "")))
          .tag(kind)
      }
    }
  }

  private struct NameOptions: View {
    let editor: RuleEditor
    let action: MailRule.Action
    var body: some View {
      ForEach(editor.names(for: action), id: \.self) { Text($0).tag($0) }
    }
  }

  #if os(iOS)
    /// The iPhone editor. A condition or action opens its own page.
    private struct RuleEditorPage: View {
      enum Detail: Hashable { case condition(UUID), action(UUID) }

      @Bindable var editor: RuleEditor
      let catalog: InterfaceCatalog
      let profile: RulesPage.Profile?
      @State private var detail: Detail?
      @Environment(\.dismiss) private var dismiss
      @Environment(\.dynamicTypeSize) private var typeSize
      private let colors = AccountColors()

      var body: some View {
        let title = catalog.text(editor.isNew ? "rules.newTitle" : "rules.editTitle")
        ScrollView {
          VStack(alignment: .leading, spacing: MailSpacing.xxl) {
            accountGroup(nil, regular: false) {
              SettingsRow(title: catalog.text("rules.description"), regular: false) {
                TextField(catalog.text("rules.description"), text: $editor.name)
                  .multilineTextAlignment(.trailing)
              }
              RuleDivider(regular: false)
              SettingsRow(title: catalog.text("rules.appliesTo_iphone"), regular: false) {
                PopUp(
                  title: catalog.text("rules.appliesTo_iphone"),
                  value: editor.scope(catalog, profile: profile), selection: $editor.mailbox,
                  regular: false
                ) { ScopeOptions(editor: editor, catalog: catalog, profile: profile) }
              }
            }
            conditions
            actions
            if editor.failed {
              Text(catalog.text("rules.saveFailed_iphone")).foregroundStyle(colors.destructive)
                .padding(.horizontal, MailSpacing.l)
            }
          }
          .font(.body).padding(.horizontal, MailSpacing.l).padding(.vertical, MailSpacing.s)
        }
        .disabled(editor.saving)
        .background(colors.content.ignoresSafeArea()).privacySensitive()
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .principal) { MobileAccountTitle(title) }
          ToolbarItem(placement: .confirmationAction) {
            Button {
              Task { if await editor.save() { dismiss() } }
            } label: {
              // The prominent glass gives its label a color of its own.
              Text(catalog.text("rules.save_iphone"))
                .foregroundStyle(editor.valid ? colors.ink : colors.disabledText)
            }.topBarGlass().disabled(!editor.valid || editor.saving)
          }
        }
        .navigationDestination(item: $detail) { detail in
          switch detail {
          case .condition(let id): RuleConditionPage(editor: editor, id: id, catalog: catalog)
          case .action(let id): RuleActionPage(editor: editor, id: id, catalog: catalog)
          }
        }
        .task { await editor.load(profile?.connections ?? []) }
      }

      private var conditions: some View {
        accountGroup(catalog.text("rules.conditions"), regular: false) {
          SettingsRow(title: catalog.text("rules.match.if"), regular: false) {
            PopUp(
              title: catalog.text("rules.match.title"),
              value: catalog.text(
                editor.all ? "rules.match.all_iphone" : "rules.match.any_iphone"),
              selection: $editor.all, regular: false
            ) {
              Text(catalog.text("rules.match.any_iphone")).tag(false)
              Text(catalog.text("rules.match.all_iphone")).tag(true)
            }
          }
          ForEach(editor.conditions) { line in
            RuleDivider(regular: false)
            clause(
              line.value.title(catalog), value: line.value.value,
              spoken: line.value.spoken(catalog), remove: "rules.removeCondition",
              only: editor.conditions.count == 1
            ) {
              editor.conditions.removeAll { $0.id == line.id }
            } open: {
              detail = .condition(line.id)
            }
          }
          RuleDivider(regular: false)
          add("rules.addCondition") { detail = .condition(editor.addCondition()) }
        }
      }

      private var actions: some View {
        accountGroup(catalog.text("rules.perform_iphone"), regular: false) {
          ForEach(editor.actions) { line in
            if line.id != editor.actions.first?.id { RuleDivider(regular: false) }
            let kind = line.value.kind
            clause(
              catalog.text("rules.actions." + kind.rawValue + (kind == .move ? "_iphone" : "")),
              value: line.value.name, spoken: line.value.spoken(catalog),
              remove: "rules.removeAction",
              only: editor.actions.count == 1
            ) {
              editor.actions.removeAll { $0.id == line.id }
            } open: {
              detail = .action(line.id)
            }
          }
          RuleDivider(regular: false)
          add("rules.addAction") { detail = .action(editor.addAction()) }
        }
      }

      private func clause(
        _ title: String, value: String, spoken: String, remove: String, only: Bool,
        removing: @escaping () -> Void, open: @escaping () -> Void
      ) -> some View {
        HStack(spacing: 14) {
          Button(action: removing) {
            Image(systemName: "minus.circle").frame(width: 22).dynamicTypeSize(.large)
              .foregroundStyle(only ? colors.disabledText : colors.ink)
              .touchTarget(width: 22, height: 22)
          }
          .disabled(only)
          .accessibilityLabel(catalog.text(remove)).accessibilityValue(spoken)
          Button(action: open) {
            SettingsRow(title: title, regular: false) {
              Disclosure(value: value.isEmpty ? nil : value, regular: false)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            }
          }
        }.buttonStyle(.plain)
      }

      private func add(_ key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
          SettingsRow(title: catalog.text(key), icon: "plus", regular: false) {}
            .foregroundStyle(colors.ink)
        }.buttonStyle(.plain)
      }
    }

    private struct RuleConditionPage: View {
      @Bindable var editor: RuleEditor
      let id: UUID
      let catalog: InterfaceCatalog
      @FocusState private var focused: Bool
      @Environment(\.dynamicTypeSize) private var typeSize

      var body: some View {
        // The line leaves the editor when it is removed behind this page.
        if let index = editor.conditions.firstIndex(where: { $0.id == id }) {
          let condition = editor.conditions[index].value
          RuleDetailPage(title: catalog.text("rules.condition")) {
            SettingsRow(title: catalog.text("rules.field"), regular: false) {
              PopUp(
                title: catalog.text("rules.field"),
                value: catalog.text("rules.fields." + condition.field.rawValue),
                selection: $editor.conditions[index].value.field, regular: false
              ) { FieldOptions(catalog: catalog) }
            }
            RuleDivider(regular: false)
            SettingsRow(title: catalog.text("rules.comparison"), regular: false) {
              PopUp(
                title: catalog.text("rules.comparison"),
                value: catalog.text("rules.matches." + condition.match.rawValue),
                selection: $editor.conditions[index].value.match, regular: false
              ) { MatchOptions(catalog: catalog) }
            }
            RuleDivider(regular: false)
            SettingsRow(title: catalog.text("rules.value"), regular: false) {
              TextField(
                catalog.text("rules.value"), text: $editor.conditions[index].value.value,
                axis: typeSize.isAccessibilitySize ? .vertical : .horizontal
              )
              .modifier(OneLine(text: $editor.conditions[index].value.value) { focused = false })
              .multilineTextAlignment(.trailing).focused($focused)
              .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
          }
          .onAppear { focused = condition.value.isEmpty }
        }
      }
    }

    private struct RuleActionPage: View {
      @Bindable var editor: RuleEditor
      let id: UUID
      let catalog: InterfaceCatalog

      var body: some View {
        if let index = editor.actions.firstIndex(where: { $0.id == id }) {
          let action = editor.actions[index].value
          let suffix = action.kind == .move ? "_iphone" : ""
          RuleDetailPage(title: catalog.text("rules.action")) {
            SettingsRow(title: catalog.text("rules.action"), regular: false) {
              PopUp(
                title: catalog.text("rules.action"),
                value: catalog.text("rules.actions." + action.kind.rawValue + suffix),
                selection: $editor.actions[index].value.choice, regular: false
              ) {
                KindOptions(editor: editor, action: action, catalog: catalog, suffix: "_iphone")
              }
            }
            if action.kind == .move || action.kind == .label {
              let title = catalog.text(action.kind == .move ? "rules.folder" : "rules.label")
              RuleDivider(regular: false)
              SettingsRow(title: title, regular: false) {
                PopUp(
                  title: title,
                  value: action.name.isEmpty ? catalog.text("rules.choose") : action.name,
                  selection: $editor.actions[index].value.target, regular: false
                ) { NameOptions(editor: editor, action: action) }
              }
            }
          }
        }
      }
    }

    private struct RuleDetailPage<Content: View>: View {
      let title: String
      @ViewBuilder let content: Content

      var body: some View {
        ScrollView {
          accountGroup(nil, regular: false) { content }
            .font(.body).padding(.horizontal, MailSpacing.l).padding(.vertical, MailSpacing.s)
        }
        .background(AccountColors().content.ignoresSafeArea()).privacySensitive()
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .principal) { MobileAccountTitle(title) } }
      }
    }
  #endif
#endif
