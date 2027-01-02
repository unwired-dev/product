#if REGISTRATION || PILOT_TESTING
  import MailPresentation
  import SwiftUI

  // The parts that the iPhone and iPad Settings pages share. `regular` is the iPad layout.

  func accountGroup<Content: View>(
    _ key: String?, regular: Bool, @ViewBuilder content: () -> Content
  ) -> some View {
    let colors = AccountColors()
    return VStack(alignment: .leading, spacing: regular ? 8 : 10) {
      if let key {
        Text(key).font(regular ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
          .foregroundStyle(colors.secondary).frame(minHeight: regular ? 16 : 20)
          .padding(.leading, regular ? 14 : 16).accessibilityAddTraits(.isHeader)
      }
      VStack(alignment: .leading, spacing: 0, content: content)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, regular ? 14 : 16)
        .foregroundStyle(colors.primary)
        .background(colors.quiet, in: .rect(cornerRadius: regular ? 12 : 16))
    }
  }

  /// The height of a settings row. One with a detail line pads it instead.
  extension View {
    func settingsRow(detail: Bool = false, regular: Bool) -> some View {
      padding(.vertical, detail ? (regular ? 10 : 13) : 0)
        .frame(minHeight: detail ? (regular ? 61 : 68) : (regular ? 46 : 52))
    }
  }

  /// A title, with an optional icon and detail, and one trailing control or value.
  struct SettingsRow<Value: View>: View {
    let title: String
    var icon: String?
    var detail: String?
    let regular: Bool
    @ViewBuilder let value: Value
    private let colors = AccountColors()

    private var iconFont: Font {
      guard regular else { return .body }
      return icon == "paperclip" || icon == "person.crop.rectangle.stack" ? .caption2 : .subheadline
    }

    var body: some View {
      LabeledContent {
        value.foregroundStyle(colors.secondary)
      } label: {
        HStack(spacing: regular ? 12 : 14) {
          if let icon {
            Image(systemName: icon)
              .font(iconFont).imageScale(icon == "plus" ? .large : .medium)
              .foregroundStyle(colors.ink).frame(width: regular ? 20 : 22)
              // The icon keeps its size while the name grows, as in Mailboxes.
              .dynamicTypeSize(.large).accessibilityHidden(true)
          }
          VStack(alignment: .leading, spacing: 2) {
            Text(title).lineHeight(regular ? nil : .multiple(factor: 22 / 17))
            if let detail {
              if regular {
                Text(detail).font(.footnote).foregroundStyle(colors.secondary)
              } else {
                FilledText(
                  text: detail, style: .footnote, lineHeight: 18, color: colors.secondary)
              }
            }
          }
          .fixedSize(horizontal: false, vertical: true)
          // A detail fills the width its value leaves. A title alone leaves a long value more.
          .frame(maxWidth: detail == nil ? nil : .infinity, alignment: .leading)
        }
      }
      .settingsRow(detail: detail != nil, regular: regular)
      .contentShape(.rect)
    }
  }

  /// Ends a row that opens a page, after the value it shows.
  /// The iPhone frames bind the chevron to `labelTertiary`, which the system tints.
  struct Disclosure: View {
    var value: String?
    let regular: Bool
    private let colors = AccountColors()

    var body: some View {
      HStack(spacing: regular ? 10 : 8) {
        if let value {
          Text(value).fontWeight(regular ? .medium : nil)
            .foregroundStyle(regular ? colors.secondary : colors.rowValue)
        }
        Image(systemName: "chevron.right")
          .font(regular ? .footnote.weight(.semibold) : .body.weight(.semibold))
          .foregroundStyle(regular ? colors.secondary : colors.rowChevron)
          .accessibilityHidden(true)
      }
    }
  }

  /// The frames draw a pop-up value with their own chevron disc.
  struct PopUp<Value: Hashable, Options: View>: View {
    let title: String
    let value: String
    let selection: Binding<Value>
    let regular: Bool
    @ViewBuilder let options: Options
    var body: some View {
      SettingsMenu(title: title, value: value, regular: regular) {
        Picker(title, selection: selection) { options }
      }
    }
  }

  /// A choice with a detail line uses menu actions because Picker drops the detail.
  struct SettingsMenu<Options: View>: View {
    let title: String
    let value: String
    let regular: Bool
    @ViewBuilder let options: Options
    @Environment(\.isEnabled) private var enabled
    private let colors = AccountColors()

    var body: some View {
      Menu {
        options
      } label: {
        HStack(spacing: regular ? 14 : 12) {
          Text(value).font(regular ? .subheadline.weight(.semibold) : .body)
          Image(systemName: "chevron.up.chevron.down")
            .font(regular ? .caption2.weight(.semibold) : .system(size: 12.3, weight: .light))
            .opacity(regular ? 1 : 0.885)
            .frame(width: regular ? 18 : 22, height: regular ? 18 : 22)
            .background(colors.control, in: .circle)
            .dynamicTypeSize(.large).accessibilityHidden(true)
        }
        .foregroundStyle(enabled ? colors.primary : colors.secondary)
        .frame(minHeight: 44).contentShape(.rect)
      }
      .buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(value)
    }
  }
#endif
