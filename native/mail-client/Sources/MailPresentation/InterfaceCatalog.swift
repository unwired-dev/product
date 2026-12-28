import Foundation

// Same bundled JSON and device override as the maintained hosts. Look up only interface keys.
public final class InterfaceCatalog {
  public struct Language: Decodable {
    public let code, name: String
  }

  private let defaults: UserDefaults
  private let preferred: () -> [String]
  private let catalogs: [String: [String: Any]]
  private let key = "interfaceLanguage"
  public let languages: [Language]

  public init(
    directory: URL? = Bundle.main.url(forResource: "catalogs", withExtension: "bundle"),
    defaults: UserDefaults = .standard,
    preferred: @escaping () -> [String] = { Locale.preferredLanguages }
  ) {
    self.defaults = defaults
    self.preferred = preferred
    let tables = directory.map(Self.tables) ?? Tables(catalogs: [:], languages: [])
    catalogs = tables.catalogs
    languages = tables.languages
  }

  private struct Tables {
    let catalogs: [String: [String: Any]]
    let languages: [Language]
  }

  // Every window and scene shares one read of a catalog directory, so constructing a catalog on
  // the main actor reads no file after the first.
  private static var loaded: [URL: Tables] = [:]

  private static func tables(_ directory: URL) -> Tables {
    if let tables = loaded[directory] { return tables }
    func data(_ name: String) -> Data? {
      try? Data(contentsOf: directory.appending(path: name + ".json"))
    }
    let manifest =
      data("languages").flatMap { try? JSONDecoder().decode([Language].self, from: $0) } ?? []
    var catalogs = [String: [String: Any]]()
    for code in Set(manifest.map(\.code) + ["en"]) {
      if let json = data(code) {
        catalogs[code] = try? JSONSerialization.jsonObject(with: json) as? [String: Any]
      }
    }
    let tables = Tables(
      catalogs: catalogs, languages: manifest.filter { catalogs[$0.code] != nil })
    loaded[directory] = tables
    return tables
  }

  public var override: String? {
    get {
      let value = defaults.string(forKey: key)
      return languages.contains { $0.code == value } ? value : nil
    }
    set {
      if let newValue {
        if languages.contains(where: { $0.code == newValue }) {
          defaults.set(newValue, forKey: key)
        }
      } else {
        defaults.removeObject(forKey: key)
      }
    }
  }

  public var language: String {
    override ?? Bundle.preferredLocalizations(
      from: languages.map(\.code), forPreferences: preferred()
    ).first ?? "en"
  }

  public var locale: Locale { override.map { Locale(identifier: $0) } ?? .autoupdatingCurrent }

  // A literal in `text` would be parsed again for every string that a list row shows.
  private static let placeholder = /\{\{([a-zA-Z0-9_]+)(?:, number)?\}\}(\.(?=\s|$))?/

  public func text(
    _ key: String, count: Int? = nil, ordinal: Bool = false,
    values: [String: String] = [:]
  ) -> String {
    var arguments = values
    if let count { arguments["count"] = count.formatted(.number.locale(locale)) }
    func lookup(_ code: String) -> String? {
      var keys = [key]
      if let count {
        // English is the shipped catalog. German length fixtures share its cardinal forms.
        if ordinal {
          let n = count.magnitude
          let suffix =
            code == "en" && !(11...13).contains(n % 100)
            ? [1: "one", 2: "two", 3: "few"][Int(n % 10)] : nil
          keys.insert(key + "_ordinal_" + (suffix ?? "other"), at: 0)
        } else {
          keys.insert(key + (count.magnitude == 1 ? "_one" : "_other"), at: 0)
          if count == 0 { keys.insert(key + "_zero", at: 0) }
        }
      }
      for candidate in keys {
        let value = candidate.split(separator: ".").reduce(catalogs[code] as Any?) {
          ($0 as? [String: Any])?[String($1)]
        }
        if let string = value as? String { return string }
      }
      return nil
    }
    let template = lookup(language) ?? lookup("en") ?? key
    return template.replacing(Self.placeholder) { match in
      let value = arguments[String(match.1)] ?? "{{\(match.1)}}"
      // Some regions end a short date with the period that also ends the sentence.
      return match.2 == nil || value.hasSuffix(".") ? value : value + "."
    }
  }
}
