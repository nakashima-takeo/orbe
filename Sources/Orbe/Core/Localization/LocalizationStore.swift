import SwiftUI

@Observable final class LocalizationStore {
  var language: Language

  init(language: Language) {
    self.language = language
  }

  func string(_ key: L10nKey) -> String {
    L10n.string(key, language)
  }

  func format(_ key: L10nKey, _ args: CVarArg...) -> String {
    String(format: string(key), arguments: args)
  }

  func plural(_ count: Int, one: L10nKey, other: L10nKey) -> String {
    format(count == 1 ? one : other, count)
  }
}

private struct LocalizationKey: EnvironmentKey {
  static let defaultValue = LocalizationStore(language: .systemDefault)
}

extension EnvironmentValues {
  var localization: LocalizationStore {
    get { self[LocalizationKey.self] }
    set { self[LocalizationKey.self] = newValue }
  }
}
