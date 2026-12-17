#if os(iOS)
  import SwiftUI

  struct FilterControl: View {
    @Bindable var scene: MobileScene
    let compact: Bool
    @Environment(\.colorScheme) private var scheme

    private var summary: String {
      if scene.filter.unread && scene.filter.today {
        return scene.catalog.text("filters.several", count: 2)
      }
      return scene.catalog.text(scene.filter.today ? "filters.today" : "filters.unread")
    }

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let diameter: CGFloat = compact ? 48 : 46
      let activeSize: CGFloat = compact ? 36 : 32
      HStack(spacing: 0) {
        Button {
          scene.filtering.toggle()
        } label: {
          Image(systemName: "line.3.horizontal.decrease")
            .font(scene.filtering ? .callout : .title3)
            .foregroundStyle(scene.filtering ? .white : colors.primary)
            .frame(width: activeSize, height: activeSize)
            .background(scene.filtering ? colors.accent : .clear, in: Circle())
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .accessibilityLabel(scene.catalog.text("filters.filter"))
        .accessibilityAddTraits(scene.filtering ? .isSelected : [])
        if scene.filtering {
          Button {
            scene.editingFilters = true
          } label: {
            VStack(alignment: .leading, spacing: 0) {
              Text(scene.catalog.text("filters.filteredBy")).fontWeight(.semibold)
              HStack(spacing: 4) {
                Text(summary)
                Image(systemName: "chevron.down").font(.caption2).accessibilityHidden(true)
              }
            }
            .font(compact ? .caption : .footnote)
            .padding(.leading, compact ? 2 : 0).padding(.trailing, compact ? 16 : 12)
            .frame(minHeight: diameter)
            .contentShape(Rectangle())
          }
          .accessibilityLabel(scene.catalog.text("filters.filteredByLabel", values: ["label": summary]))
          .accessibilityHint(scene.catalog.text("filters.openHint"))
        }
      }
      .glassEffect()
      .popover(isPresented: $scene.editingFilters) {
        FilterChoices(scene: scene, compact: compact, draft: scene.filter)
          .presentationCompactAdaptation(.sheet)
      }
    }
  }

  private struct FilterChoices: View {
    let scene: MobileScene
    let compact: Bool
    @State var draft: InboxFilter
    @Environment(\.colorScheme) private var scheme

    var body: some View {
      let colors = MailColors(scheme: scheme)
      let catalog = scene.catalog
      VStack(spacing: 0) {
        Text(catalog.text("filters.title")).font(.headline).accessibilityAddTraits(.isHeader)
          .frame(maxWidth: .infinity, minHeight: 44)
          .overlay(alignment: .trailing) {
            Button {
              scene.applyFilter(draft)
            } label: {
              Image(systemName: "checkmark").foregroundStyle(.white)
                .frame(width: 44, height: 44).background(colors.accent, in: Circle())
            }.accessibilityLabel(catalog.text("filters.apply"))
          }
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
            // Each mobile Inbox observes one mailbox. Only All Inboxes offers a mailbox checklist.
            Text(catalog.text("filters.include")).font(.footnote.weight(.semibold))
              .foregroundStyle(colors.secondary).padding(.horizontal, 16).padding(.top, 24)
            Button {
              draft.unread.toggle()
            } label: {
              HStack(spacing: 12) {
                Image(systemName: "envelope.badge").frame(width: 20).accessibilityHidden(true)
                Text(catalog.text("filters.unread"))
                Spacer()
                if draft.unread { Image(systemName: "checkmark").foregroundStyle(colors.ink) }
              }.padding(.horizontal, 16).frame(minHeight: 48).contentShape(Rectangle())
            }
            .background(colors.filterRow, in: .rect(cornerRadius: 20))
            .accessibilityAddTraits(draft.unread ? .isSelected : [])
            Toggle(isOn: $draft.today) {
              HStack(spacing: 12) {
                Image(systemName: "calendar").frame(width: 20).accessibilityHidden(true)
                Text(catalog.text("filters.onlyToday"))
              }
            }
            .padding(.horizontal, 16).frame(minHeight: 57)
            .background(colors.filterRow, in: .rect(cornerRadius: 20))
          }
        }.fixedSize(horizontal: false, vertical: !compact)
      }
      .buttonStyle(.plain).foregroundStyle(colors.primary)
      .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 16)
      .frame(width: compact ? nil : 420)
      .background(colors.filterSheet.ignoresSafeArea())
    }
  }
#endif
