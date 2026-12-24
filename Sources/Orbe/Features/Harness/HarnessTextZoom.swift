import SwiftUI

/// ハーネスの会話と入力欄の文字の倍率。アプリ全体で 1 つ（タブ・会話・workspace をまたいで同じ）で、app-state に永続化する。
@MainActor @Observable
final class HarnessTextZoom {
  enum Adjustment: Equatable {
    case increase
    case decrease
    case reset
  }

  private static let range = 80...200
  private static let step = 10

  /// 倍率（%）。範囲内の刻みの値だけを取る。
  private(set) var percent: Int
  @ObservationIgnored private let persists: Bool

  init(percent: Int = HarnessTextMetrics.standard.percent, persists: Bool = false) {
    self.percent = Self.normalized(percent)
    self.persists = persists
  }

  /// app-state から復元する（以後の変更は書き戻す）。読めない値は 100%、範囲外は近い方の端、刻みの間の値は最も近い刻み。
  static func loaded() -> HarnessTextZoom {
    HarnessTextZoom(
      percent: AppStatePersistence.load()?.harnessTextZoom?.percent
        ?? HarnessTextMetrics.standard.percent,
      persists: true)
  }

  var metrics: HarnessTextMetrics { HarnessTextMetrics(percent: percent) }

  func adjust(_ adjustment: Adjustment) {
    let next =
      switch adjustment {
      case .increase: Self.normalized(percent + Self.step)
      case .decrease: Self.normalized(percent - Self.step)
      case .reset: HarnessTextMetrics.standard.percent
      }
    guard next != percent else { return }
    percent = next
    guard persists else { return }
    AppStatePersistence.update { $0.harnessTextZoom = HarnessTextZoomRecord(percent: next) }
  }

  private static func normalized(_ percent: Int) -> Int {
    let clamped = min(max(percent, range.lowerBound), range.upperBound)
    return (clamped + step / 2) / step * step
  }
}

private struct HarnessTextZoomKey: EnvironmentKey {
  static let defaultValue: HarnessTextZoom? = nil
}

extension EnvironmentValues {
  /// 未注入（preview など）は 100% として扱う。
  var harnessTextZoom: HarnessTextZoom? {
    get { self[HarnessTextZoomKey.self] }
    set { self[HarnessTextZoomKey.self] = newValue }
  }
}
