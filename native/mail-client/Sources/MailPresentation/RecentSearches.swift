import Foundation
import MailDomain
import SwiftUI

/// The searches that each Mail Profile ran last on this device, newest first. One per signed-in
/// runtime, shared by its windows. The offline pilot keeps them in memory.
@Observable public final class RecentSearches {
  static let limit = 50

  private struct Document: Codable { var profiles = [String: [String]]() }

  private let store: (any RecentSearchOperations)?
  private var document: Document?
  /// What this device holds, as last read or saved.
  @ObservationIgnored private var saved: Document?
  private var pending = 0
  @ObservationIgnored private(set) var work: Task<Void, Never>?

  public init(_ profiles: [String: [String]] = [:]) {
    store = nil
    document = Document(profiles: profiles)
  }

  public init(store: any RecentSearchOperations) {
    self.store = store
    read()
  }

  /// Reads the saved searches again as long as they could not be read.
  func read() {
    guard let store, document == nil, pending == 0 else { return }
    enqueue { try await Self.read(store).document }
  }

  /// Nil while this device's searches are read. None when they cannot be read.
  subscript(profile: String) -> [String]? {
    guard let document else { return pending > 0 ? nil : [] }
    return document.profiles[profile] ?? []
  }

  func add(_ query: String, in profile: String) {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return }
    change(profile) { searches in
      searches.removeAll { Self.same($0, query) }
      searches = [query] + searches.prefix(Self.limit - 1)
    }
  }

  func remove(_ query: String, in profile: String) {
    change(profile) { $0.removeAll { Self.same($0, query) } }
  }

  private static func same(_ first: String, _ second: String) -> Bool {
    first.caseInsensitiveCompare(second) == .orderedSame
  }

  /// Shows the change at once and then saves it.
  private func change(_ profile: String, _ edit: @escaping (inout [String]) -> Void) {
    if document != nil { edit(&document!.profiles[profile, default: []]) }
    guard let store else { return }
    enqueue {
      var (document, revision) = try await Self.read(store)
      edit(&document.profiles[profile, default: []])
      _ = try await store.saveRecentSearches(
        String(decoding: JSONEncoder().encode(document), as: UTF8.self), expected: revision)
      return document
    }
  }

  /// Steps run in order. The last one shows what this device holds, so a change that could not be
  /// saved is undone.
  private func enqueue(_ step: @escaping () async throws -> Document) {
    let previous = work
    pending += 1
    work = Task {
      await previous?.value
      if let result = try? await step() { saved = result }
      pending -= 1
      if pending == 0 { document = saved }
    }
  }

  // A document that does not decode throws, so a new search never replaces the saved ones.
  private static func read(_ store: any RecentSearchOperations) async throws
    -> (document: Document, revision: Int)
  {
    let stored = try await store.recentSearches()
    let document = try stored.document.map {
      try JSONDecoder().decode(Document.self, from: Data($0.utf8))
    }
    return (document ?? Document(), stored.revision)
  }
}

#if os(iOS)
  /// What Search shows with nothing typed: the recent searches, or Search Mail without any.
  struct SearchStart: View {
    let scene: MobileScene
    let compact: Bool
    let colors: MailColors
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 0
    @State private var top: CGFloat = 0

    private var text: MailType { compact ? .standard : .ipadList }
    private var inset: CGFloat { compact ? MailSpacing.l : 6 * MailScale.ipadList }

    var body: some View {
      ZStack {
        if let searches = scene.recentSearches {
          if searches.isEmpty {
            ViewThatFits(in: .vertical) {
              if !compact, !type.isAccessibilitySize, let line = scene.emptyReaderLine {
                ZStack(alignment: .init(horizontal: .center, vertical: .firstLine)) {
                  Color.clear.alignmentGuide(.firstLine) { [top] _ in line - top }
                  start
                }
              } else {
                start
              }
              ScrollView { start }
            }
            // The iPhone frames center it between the scope control and the search bar.
            .padding(.bottom, compact ? scene.listEnd + MailSpacing.xs : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
          } else {
            list(searches).transition(.opacity)
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: {
        (width, top) = ($0.width, $0.minY)
      }
    }

    private var start: some View {
      SearchMessage(
        title: scene.catalog.text("search.start"),
        detail: scene.catalog.text("search.startDetail"), colors: colors, compact: compact)
    }

    private func list(_ searches: [String]) -> some View {
      ScrollView {
        VStack(spacing: 0) {
          SearchHeading(
            title: scene.catalog.text("search.recent"), colors: colors, compact: compact
          )
          // The iPad frames give the heading more room at the largest text sizes.
          .padding(.top, !compact && type.isAccessibilitySize ? 5 : 0)
          .padding(.bottom, compact ? 6 : type.isAccessibilitySize ? 2 : 0)
          // The iPad frames stop its growth here, at 27pt.
          .dynamicTypeSize(...(compact ? .accessibility5 : .accessibility2))
          ForEach(searches, id: \.self) { row($0).transition(.opacity) }
        }
        .padding(.horizontal, inset)
      }
      .swipeActionsContainer()
      .contentMargins(.bottom, scene.listEnd, for: .scrollContent)
    }

    private func row(_ search: String) -> some View {
      Button {
        scene.runSearch(search)
      } label: {
        label(search).contentShape(.rect)
      }
      .buttonStyle(.plain)
      .contentShape(.contextMenuPreview, .rect(cornerRadius: 8))
      .contextMenu {
        Button(scene.catalog.text("search.remove"), systemImage: "trash", role: .destructive) {
          remove(search)
        }
        .tint(colors.destructive)
      } preview: {
        // The system cuts a preview wider than the row's width divided by 1.1.
        label(search).frame(width: (width - 2 * inset) / 1.1).background(colors.avatar)
      }
      // A destructive role would replace the frames' red with the system's.
      .swipeActions {
        Button {
          remove(search)
        } label: {
          let title = Text(scene.catalog.text("search.remove"))
          let symbol = Image(systemName: "trash").accessibilityLabel(title).foregroundStyle(.white)
            .environment(\.symbolVariants, .none)
          // From this size a row is tall enough that the system puts the word under the symbol.
          if type >= .accessibility3 {
            Label {
              title.foregroundStyle(colors.secondary)
            } icon: {
              symbol
            }
            .dynamicTypeSize(.large)
          } else {
            symbol
          }
        }
        .tint(colors.destructiveFill)
      }
    }

    private func label(_ search: String) -> some View {
      HStack(alignment: .firstLine, spacing: 0) {
        Image(systemName: "magnifyingglass").font(.body).foregroundStyle(colors.ink)
          .dynamicTypeSize(.large).frame(width: 28, alignment: .leading)
          .accessibilityHidden(true)
        Text(search).font(text.body).foregroundStyle(colors.primary)
          .lineLimit(type.isAccessibilitySize ? nil : 1)
          .multilineTextAlignment(.leading)
          // The symbol keeps to the first line of a search that wraps.
          .alignmentGuide(.firstLine) {
            ($0.height - $0[.lastTextBaseline] + $0[.firstTextBaseline]) / 2
          }
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.leading, compact ? 18 : MailSpacing.s * MailScale.ipadList)
      .padding(.trailing, MailSpacing.m)
      .padding(.vertical, compact ? MailSpacing.s : 8.5 * MailScale.ipadList)
      .frame(minHeight: 44)
    }

    private func remove(_ search: String) {
      withAnimation(reduceMotion ? nil : .search(opening: true)) { scene.removeSearch(search) }
    }
  }
#endif
