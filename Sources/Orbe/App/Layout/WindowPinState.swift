import AppKit
import SwiftUI

struct WindowPinState: Equatable {
  private(set) var isPinned = false
  private(set) var flashToken = 0
  var isFullScreen = false
  var isMiniaturized = false

  mutating func toggle() {
    guard !isFullScreen else { return }
    isPinned.toggle()
    if isPinned { flashToken += 1 }
  }

  var effectivePinned: Bool { isPinned && !isFullScreen }

  var windowLevel: NSWindow.Level { effectivePinned ? .floating : .normal }

  var windowCollectionBehavior: NSWindow.CollectionBehavior {
    isPinned ? [.managed, .participatesInCycle, .fullScreenPrimary] : []
  }

  var showsBorder: Bool { effectivePinned }

  func showsAura(parentIsVisible: Bool) -> Bool {
    effectivePinned && !isMiniaturized && parentIsVisible
  }
}

enum WindowPinFlash {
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
