import SwiftUI

private struct LocalizationKey: EnvironmentKey {
  static let defaultValue = LocalizationStore(language: .systemDefault)
}

extension EnvironmentValues {
  var localization: LocalizationStore {
    get { self[LocalizationKey.self] }
    set { self[LocalizationKey.self] = newValue }
  }
}
