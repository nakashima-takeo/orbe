import SwiftUI

private struct HarnessDisplayNowKey: EnvironmentKey {
  static let defaultValue: Date? = nil
}

extension EnvironmentValues {
  /// 残り時間の表示に使う固定時刻（静止画のプレビューだけが注入し、通常は描画時刻を使う）。
  var harnessDisplayNow: Date? {
    get { self[HarnessDisplayNowKey.self] }
    set { self[HarnessDisplayNowKey.self] = newValue }
  }
}

/// 表示文言を描画時刻で解決する `Text`（検索の一致も塗る）。残り時間を含む文言は、固定時刻の注入が無ければ 30 秒ごとに描き直す。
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
