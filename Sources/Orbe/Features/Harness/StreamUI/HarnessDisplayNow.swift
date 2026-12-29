import SwiftUI

private struct HarnessDisplayNowKey: EnvironmentKey {
  static let defaultValue: Date? = nil
}

extension EnvironmentValues {
  var harnessDisplayNow: Date? {
    get { self[HarnessDisplayNowKey.self] }
    set { self[HarnessDisplayNowKey.self] = newValue }
  }
}

struct HarnessDisplayTextView: View {
  let text: HarnessDisplayText

  @Environment(\.localization) private var localization
  @Environment(\.harnessDisplayNow) private var displayNow

  var body: some View {
    if let displayNow {
      HarnessSearchableText(string: text.resolve(with: localization, now: displayNow))
    } else if text.dependsOnTime {
      TimelineView(.periodic(from: .now, by: 30)) { context in
        HarnessSearchableText(string: text.resolve(with: localization, now: context.date))
      }
    } else {
      HarnessSearchableText(string: text.resolve(with: localization))
    }
  }
}
