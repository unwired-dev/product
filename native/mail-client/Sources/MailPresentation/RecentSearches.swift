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
  @ObservationIgnored private var pending = 0
  @ObservationIgnored private(set) var work: Task<Void, Never>?

  public init(_ profiles: [String: [String]] = [:]) {
    store = nil
    document = Document(profiles: profiles)
  }

  public init(store: any RecentSearchOperations) {
    self.store = store
    enqueue { try await Self.read(store).document }
  }

  /// Nil until this device's searches are read.
  subscript(profile: String) -> [String]? { document.map { $0.profiles[profile] ?? [] } }

  func add(_ query: String, in profile: String) {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return }
    change(profile) { searches in
      searches.removeAll { $0.caseInsensitiveCompare(query) == .orderedSame }
      searches = [query] + searches.prefix(Self.limit - 1)
    }
  }

  func remove(_ query: String, in profile: String) {
    change(profile) { $0.removeAll { $0 == query } }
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

  /// Steps run in order. The last one shows what this device holds, also after a failed save.
  private func enqueue(_ step: @escaping () async throws -> Document) {
    let previous = work
    pending += 1
    work = Task {
      await previous?.value
      var saved = try? await step()
      if saved == nil, let store { saved = try? await Self.read(store).document }
      pending -= 1
      if pending == 0, let saved { document = saved }
    }
  }

  // A document that does not decode holds nothing worth keeping, so the next search replaces it.
  private static func read(_ store: any RecentSearchOperations) async throws
    -> (document: Document, revision: Int)
  {
    let stored = try await store.recentSearches()
    let document = stored.document.flatMap {
      try? JSONDecoder().decode(Document.self, from: Data($0.utf8))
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

    private var text: MailType { compact ? .standard : .ipadList }

    var body: some View {
      ZStack {
        if let searches = scene.recentSearches {
          if searches.isEmpty {
            ViewThatFits(in: .vertical) {
              start
              ScrollView { start }
            }
            // The iPhone frames center it between the scope control and the search bar.
            .padding(.bottom, compact ? scene.listEnd + MailSpacing.m : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
          } else {
            list(searches).transition(.opacity)
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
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
          .padding(.bottom, compact ? 6 : 0)
          ForEach(searches, id: \.self) { row($0).transition(.opacity) }
        }
        .padding(.horizontal, compact ? MailSpacing.l : 6 * MailScale.ipadList)
      }
      .swipeActionsContainer()
      .contentMargins(.bottom, scene.listEnd, for: .scrollContent)
    }

    private func row(_ search: String) -> some View {
      Button {
        scene.runSearch(search)
      } label: {
        HStack(spacing: 0) {
          Image(systemName: "magnifyingglass").font(.body).foregroundStyle(colors.ink)
            .dynamicTypeSize(.large).frame(width: 28, height: 28, alignment: .leading)
            .accessibilityHidden(true)
          Text(search).font(text.body).foregroundStyle(colors.primary)
            .lineLimit(type.isAccessibilitySize ? nil : 1)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, compact ? 18 : MailSpacing.s * MailScale.ipadList)
        .padding(.trailing, MailSpacing.m)
        .padding(.vertical, MailSpacing.s)
        .frame(minHeight: 44)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .contextMenu { remove(search, role: .destructive).tint(colors.destructive) }
      // A destructive role would replace the frames' red with the system's.
      .swipeActions {
        remove(search).labelStyle(.iconOnly).foregroundStyle(.white).tint(colors.destructiveFill)
      }
    }

    private func remove(_ search: String, role: ButtonRole? = nil) -> some View {
      Button(scene.catalog.text("search.remove"), systemImage: "trash", role: role) {
        withAnimation(reduceMotion ? nil : .search(opening: true)) { scene.removeSearch(search) }
      }
    }
  }
#endif
