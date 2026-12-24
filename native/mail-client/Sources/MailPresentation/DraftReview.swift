import MailDomain
import MailEngine
import SwiftUI

extension AssistanceSession.Review {
  var translates: Bool {
    if case .translation = kind { return true }
    return false
  }

  func marker(_ catalog: InterfaceCatalog) -> String {
    let name: String
    switch kind {
    case .edit(let tool): name = catalog.text("assistance." + tool.rawValue + "Marker")
    case .generate: name = catalog.text("assistance.generateMarker")
    case .reply: name = catalog.text("assistance.replyMarker")
    case .translation:
      guard let target else { return catalog.text("translation.target") }
      name = catalog.text("translation.title", values: ["language": target.name])
    }
    return catalog.text("common.onDeviceMarker", values: ["kind": name])
  }

  func message(_ catalog: InterfaceCatalog) -> String {
    switch phase {
    case .prompt: return catalog.text("assistance.generatePromptTitle")
    case .choosing:
      return catalog.text(languages.isEmpty ? "translation.noLanguages" : "translation.target")
    case .working:
      switch kind {
      #if os(macOS)
        case .edit(.proofread), .edit(.paragraphs): return catalog.text("assistance.generating")
        case .edit: return catalog.text("assistance.rewriting_mac")
      #else
        case .edit:
          return catalog.text(
            UIDevice.current.userInterfaceIdiom == .pad
              ? "assistance.rewriting_ipad" : "assistance.rewriting_iphone")
      #endif
      case .translation:
        return catalog.text(target == nil ? "translation.loading" : "translation.translating")
      default: return catalog.text("assistance.generating")
      }
    case .dropped: return catalog.text("assistance.dropped")
    case .applied:
      return switch kind {
      case .edit: catalog.text("assistance.rewriteApplied")
      case .generate: catalog.text("assistance.generateApplied")
      case .reply: catalog.text("assistance.replyApplied")
      case .translation: catalog.text("assistance.translationApplied")
      }
    case .failed(let reason):
      return catalog.text(failureKey(reason))
    case .preview(let preview):
      return preview.text
    }
  }

  private func failureKey(_ reason: AssistanceFailure) -> String {
    if case .translation(let body) = kind {
      switch reason {
      case .notInstalled, .unsupportedPair, .sameLanguage, .unidentified:
        return "translation." + reason.rawValue
      case .tooLong: return "translation.selectionTooLong"
      case .image: return body ? "translation.bodyHasImage" : "translation.selectionHasImage"
      default: return target == nil ? "translation.languagesFailed" : "translation.failed"
      }
    }
    switch reason {
    case .ineligible, .disabled, .notReady, .locale, .language, .refused:
      return "assistance." + reason.rawValue
    case .clarification:
      #if os(macOS)
        return "assistance.clarification"
      #else
        return "assistance.clarifyDraft"
      #endif
    case .empty: return kind == .reply ? "assistance.replyNoContext" : "assistance.failed"
    case .image, .tooLong:
      let suffix = reason == .image ? "HasImage" : "TooLong"
      switch kind {
      case .edit(let tool): return "assistance." + tool.rawValue + suffix
      case .generate:
        return reason == .tooLong ? "assistance.generateTooLong" : "assistance.failed"
      case .reply: return "assistance.reply" + suffix
      case .translation: return "translation.failed"
      }
    default: return "assistance.failed"
    }
  }

  var acceptKey: String {
    switch kind {
    case .edit:
      if case .preview(let preview) = phase, preview.details?.changes.isEmpty == false {
        return "assistance.replaceWithChanges"
      }
      return "assistance.replace"
    case .generate: return "assistance.insert"
    case .reply: return "assistance.useReply"
    case .translation(let body): return body ? "translation.replaceBody" : "translation.replace"
    }
  }

  /// What VoiceOver hears when this review replaces the one before it.
  func announcement(_ catalog: InterfaceCatalog) -> String? {
    switch phase {
    case .working, .prompt: return nil
    case .preview(let preview):
      #if os(macOS)
        let title =
          switch kind {
          case .edit(let tool): catalog.text("assistance." + tool.rawValue + "Title")
          case .generate: catalog.text("assistance.generateTitle")
          case .reply: catalog.text("assistance.replyTitle")
          case .translation:
            catalog.text("translation.title", values: ["language": target?.name ?? ""])
          }
        let changes = preview.details?.changes.count ?? 0
        guard changes > 0 else {
          return catalog.text(
            "assistance.announcement", values: ["title": title, "text": preview.text])
        }
        let warning = catalog.text("assistance.detailsDiffer", count: changes)
        return catalog.text(
          "assistance.announcementWithWarning",
          values: ["title": title, "text": preview.text, "warning": warning])
      #else
        return marker(catalog)
      #endif
    default: return message(catalog)
    }
  }

  func announce(_ catalog: InterfaceCatalog) {
    guard let announcement = announcement(catalog) else { return }
    var text = AttributedString(announcement)
    #if os(macOS)
      // A result waits for current speech.
      if case .preview = phase { text.accessibilitySpeechAnnouncementPriority = .low }
    #endif
    AccessibilityNotification.Announcement(text).post()
  }

  func disclaimer(_ preview: AssistanceSession.Preview, catalog: InterfaceCatalog) -> String? {
    guard let source = preview.source, let target else { return nil }
    let name =
      languages.first { $0.code == source }?.name
      ?? catalog.locale.localizedString(forIdentifier: source) ?? source
    return catalog.text(
      "translation.disclaimer", values: ["source": name, "target": target.name])
  }
}

#if os(iOS)
  extension DynamicTypeSize {
    /// The accessibility frames specify the marker and actions relative to 28pt body text.
    var reviewScale: CGFloat {
      let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(self))
      return UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize / 28
    }
  }

  /// In the same scroll view as the editor, so the final action always follows the final line.
  struct DraftReview: View {
    let model: ComposerModel
    let review: AssistanceSession.Review
    let catalog: InterfaceCatalog
    let regular: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var type
    private var colors: MailColors { MailColors(scheme: scheme) }

    var body: some View {
      if review.phase == .applied {
        applied
      } else {
        VStack(alignment: .leading, spacing: regular ? 11.5 : 10) {
          if !review.languages.isEmpty { languages }
          if !review.translates || review.target != nil {
            HStack(spacing: MailSpacing.xs) {
              Image(systemName: "cpu").font(.caption)
                .dynamicTypeSize(...DynamicTypeSize.large)
                .frame(width: regular && type.isAccessibilitySize ? 10.8 : nil)
                .accessibilityHidden(true)
              Text(review.marker(catalog))
            }
            .font(type.isAccessibilitySize ? .system(size: 18 * type.reviewScale) : .caption)
            .fontWeight(regular ? .medium : .semibold)
            .lineHeight(
              .multiple(factor: type.isAccessibilitySize ? 23 / 18 : regular ? 15 / 12 : 16 / 12)
            )
            .foregroundStyle(colors.onDevice)
            .accessibilityAddTraits(.isHeader)
          }
          content
          ReviewActions(model: model, review: review, catalog: catalog, regular: regular)
            .padding(.top, regular ? 0 : MailSpacing.xs)
        }
        .padding(.vertical, 14).padding(.horizontal, regular ? 16.1 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(colors.onDeviceSurface, in: .rect(cornerRadius: regular ? 13.8 : 18))
        .foregroundStyle(colors.primary)
      }
    }

    private var applied: some View {
      HStack(spacing: MailSpacing.s) {
        if !regular {
          Image(systemName: "checkmark.circle.fill")
            .font(.caption).foregroundStyle(colors.secondary).accessibilityHidden(true)
        }
        Text(review.message(catalog)).frame(maxWidth: .infinity, alignment: .leading)
        Button {
          model.respond(to: review, with: .undo)
        } label: {
          HStack(spacing: 6) {
            if !regular {
              Image(systemName: "arrow.uturn.backward")
                .font(.caption).foregroundStyle(colors.ink).accessibilityHidden(true)
            }
            Text(catalog.text("drafts.undo"))
          }
          .fontWeight(regular ? .regular : .semibold).padding(
            .horizontal, regular ? 13.8 : MailSpacing.l
          )
          .frame(minWidth: regular ? nil : 93.2, minHeight: regular ? 32.2 : 36)
          .background(colors.quiet, in: .rect(cornerRadius: regular ? 6.9 : 22))
          .touchTarget(height: regular ? 32.2 : 36)
        }.buttonStyle(.plain)
      }
      .font(.subheadline).foregroundStyle(colors.primary)
      .padding(.leading, 14).padding(.trailing, regular ? 14 : 6)
      .padding(.vertical, regular ? 13.8 : 6)
      .background(colors.quiet, in: .rect(cornerRadius: MailRadius.menu))
    }

    private var languageLabel: AttributedString {
      guard let target = review.target else {
        return AttributedString(catalog.text("translation.target"))
      }
      var label = AttributedString(
        catalog.text("translation.targetLabel", values: ["language": target.name]))
      if let language = label.range(of: target.name) {
        label.foregroundColor = colors.secondary
        label[language].foregroundColor = colors.primary
        // Widen the ordinary space before the value without fixing the word order.
        if language.lowerBound > label.startIndex {
          let previous = label.characters.index(before: language.lowerBound)
          if label.characters[previous] == " " {
            label[previous..<language.lowerBound].kern = regular ? 2.9 : 2
          }
        }
      }
      return label
    }

    private var languages: some View {
      Menu {
        ForEach(review.languages, id: \.code) { language in
          Button {
            model.assistance?.continueDraft(model.draft, from: review, language: language)
          } label: {
            if review.target == language {
              Label(language.name, systemImage: "checkmark")
            } else {
              Text(verbatim: language.name)
            }
          }.disabled(review.target == language)
        }
      } label: {
        HStack(spacing: regular ? 6.9 : 6) {
          Text(languageLabel)
          Image(systemName: "chevron.up.chevron.down")
            .font(.caption).foregroundStyle(colors.secondary).accessibilityHidden(true)
        }
        .font(.subheadline).padding(.horizontal, MailSpacing.m)
        .frame(minHeight: regular ? 32.2 : 34)
        .background(colors.quiet, in: .rect(cornerRadius: regular ? 6.9 : MailRadius.control))
        .touchTarget(height: regular ? 32.2 : 34)
      }
      .menuOrder(.fixed).buttonStyle(.plain)
    }

    @ViewBuilder private var content: some View {
      if review.phase == .working {
        HStack(spacing: regular ? 9.2 : MailSpacing.s) {
          ProgressView().controlSize(.small).accessibilityHidden(true)
            .frame(width: regular ? 18 : 16, height: 18)
          Text(review.message(catalog))
        }
        .font(regular ? .subheadline : .footnote)
        .lineHeight(.multiple(factor: regular ? 18 / 15 : 18 / 13))
        .foregroundStyle(colors.secondary)
      } else if review.phase != .choosing || review.languages.isEmpty {
        Text(verbatim: review.message(catalog))
          .font(.body)
          .lineHeight(
            .multiple(factor: type.isAccessibilitySize ? 34 / 28 : regular ? 25 / 17 : 22 / 17)
          )
          .fixedSize(horizontal: false, vertical: true)
        if case .preview(let preview) = review.phase {
          if let details = preview.details {
            RewriteDetails(details: details, catalog: catalog, regular: regular)
          }
          if preview.omitted {
            Text(catalog.text("assistance.omitted")).font(.footnote).foregroundStyle(
              colors.secondary)
          }
          if let text = review.disclaimer(preview, catalog: catalog) {
            ReviewNote(symbol: "info.circle", text: text, regular: regular)
          }
        }
      }
    }
  }
#endif
