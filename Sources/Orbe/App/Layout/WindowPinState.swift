import AppKit
import SwiftUI

/// 主窓の最前面固定の状態と、そこから決まる窓の属性・装飾の有無。窓の操作は持たない。
struct WindowPinState: Equatable {
  private(set) var isPinned = false
  /// 固定した回数。
  private(set) var flashToken = 0
  /// ネイティブ・フルスクリーンへ入り始めてから、出終わるまで true。
  var isFullScreen = false
  var isMiniaturized = false

  /// フルスクリーン中は固定の装飾が出ず、切り替えても利用者に見えないので、何もしない。
  mutating func toggle() {
    guard !isFullScreen else { return }
    isPinned.toggle()
    if isPinned { flashToken += 1 }
  }

  var effectivePinned: Bool { isPinned && !isFullScreen }

  var windowLevel: NSWindow.Level { effectivePinned ? .floating : .normal }

  /// 通常の窓と同じ属性の明示。未指定のまま `.floating` にすると、AppKit が補助の窓の属性へ切り替え、フルスクリーンと
  /// Mission Control から外れる。
  var windowCollectionBehavior: NSWindow.CollectionBehavior {
    isPinned ? [.managed, .participatesInCycle, .fullScreenPrimary] : []
  }

  var showsBorder: Bool { effectivePinned }

  func showsAura(parentIsVisible: Bool) -> Bool {
    effectivePinned && !isMiniaturized && parentIsVisible
  }
}

/// 固定した瞬間の縁のフラッシュの曲線。
enum WindowPinFlash {
  /// 全体のうち、最も明るくなるまでの割合。
  private static let peak = 0.2
  private static let curve = UnitCurve.bezier(
    startControlPoint: UnitPoint(x: Theme.Motion.easing.p1.x, y: Theme.Motion.easing.p1.y),
    endControlPoint: UnitPoint(x: Theme.Motion.easing.p2.x, y: Theme.Motion.easing.p2.y))

  static func opacity(elapsed: TimeInterval) -> Double {
    let progress = elapsed / Theme.Motion.windowPinFlash
    guard progress > 0, progress < 1 else { return 0 }
    return progress < peak
      ? curve.value(at: progress / peak)
      : 1 - curve.value(at: (progress - peak) / (1 - peak))
  }
}
