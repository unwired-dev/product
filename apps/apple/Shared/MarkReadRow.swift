#if os(macOS) || REGISTRATION || PILOT_TESTING
  import MailPresentation
  import SwiftUI

  struct MarkReadFooter: View {
    let rows: [MarkReadSettings.Row]
    let catalog: InterfaceCatalog

    var body: some View {
      VStack(alignment: .leading, spacing: MailSpacing.xs) {
        Text(catalog.text("markRead.footer"))
        if rows.contains(where: \.waiting) { Text(catalog.text("markRead.waiting")) }
      }.fixedSize(horizontal: false, vertical: true)
    }
  }

  struct MarkReadRow: View {
    let name: String
    let row: MarkReadSettings.Row
    let catalog: InterfaceCatalog
    var regular = true

    #if os(iOS)
      private func title(_ choice: MarkReadSettings.Reading) -> String {
        let suffix = !regular && choice == .afterTwoSeconds ? "_iphone" : ""
        return catalog.text("markRead." + choice.rawValue + suffix)
      }

      private var options: some View {
        ForEach(
          [MarkReadSettings.Reading.immediately, .afterTwoSeconds, .manually], id: \.self
        ) { choice in
          let detail = catalog.text("markRead." + choice.rawValue + "Detail")
          Toggle(
            isOn: Binding(get: { row.choice == choice }, set: { if $0 { row.choose(choice) } })
          ) {
            Text(title(choice))
            Text(detail)
          }
        }
      }
    #endif

    var body: some View {
      let label = catalog.text("markRead.profile", values: ["name": name])
      VStack(alignment: .leading, spacing: 0) {
        #if os(iOS)
          SettingsRow(title: name, regular: regular) {
            SettingsMenu(title: label, value: title(row.choice), regular: regular) {
              options
            }.menuOrder(.fixed).disabled(!row.loaded)
          }
        #else
          HStack {
            Text(name).accessibilityHidden(true)
            Spacer()
            MacMarkReadMenu(label: label, row: row, catalog: catalog).disabled(!row.loaded)
          }.frame(minHeight: 40)
        #endif
        if row.failed || row.unavailable {
          let message = catalog.text(
            row.failed ? "markRead.saveFailed" : "mailAssistance.unavailable")
          VStack(alignment: .leading, spacing: MailSpacing.s) {
            Text(message).onAppear { AccessibilityNotification.Announcement(message).post() }
            Button(catalog.text("common.retry"), action: row.retry)
              .accessibilityHint(label)
              #if os(iOS)
                .buttonStyle(QuietButton(colors: AccountColors(), regular: regular))
              #endif
          }.padding(.bottom, MailSpacing.m)
        }
      }
      .task(id: ObjectIdentifier(row)) { await row.load() }
    }
  }
#endif
