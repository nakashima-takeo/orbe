import AppKit
import XCTest

@testable import Orbe

final class FrontHandoverTests: OrbeTestCase {
  func testTheFrontCanBeHandedOverOnlyToAnAppInTheDock() {
    let orbe = RunningAppFake(.regular, isCurrent: true)
    let finder = RunningAppFake(.regular)
    let launching = RunningAppFake(.regular, isFinishedLaunching: false)
    let hidden = RunningAppFake(.regular, isHidden: true)
    let accessory = RunningAppFake(.accessory)
    typealias Situation = (front: NSRunningApplication?, others: [NSRunningApplication])
    let possible: [String: Situation] = [
      "別のアプリが前面": (finder, []),
      "自分が前面・起動の済んだアプリ": (orbe, [launching, hidden, finder]),
    ]
    let impossible: [String: Situation] = [
      "前面なし": (nil, [finder]),
      "Dock に出ないアプリが前面": (accessory, [finder]),
      "自分が前面・ほかに無い": (orbe, []),
      "自分が前面・起動中のアプリ": (orbe, [launching]),
      "自分が前面・隠れたアプリ": (orbe, [hidden]),
      "自分が前面・Dock に出ないアプリ": (orbe, [accessory]),
    ]
    for (situations, isPossible) in [(possible, true), (impossible, false)] {
      for (name, (front, others)) in situations {
        XCTAssertEqual(
          FrontHandover.isPossible(from: front, among: [orbe] + others), isPossible, name)
      }
    }
  }
}

private final class RunningAppFake: NSRunningApplication, @unchecked Sendable {
  private let policy: NSApplication.ActivationPolicy
  private let isCurrent: Bool
  private let hasFinishedLaunching: Bool
  private let isAppHidden: Bool

  init(
    _ policy: NSApplication.ActivationPolicy, isCurrent: Bool = false,
    isFinishedLaunching: Bool = true, isHidden: Bool = false
  ) {
    self.policy = policy
    self.isCurrent = isCurrent
    hasFinishedLaunching = isFinishedLaunching
    isAppHidden = isHidden
    super.init()
  }

  override var activationPolicy: NSApplication.ActivationPolicy { policy }
  override var isFinishedLaunching: Bool { hasFinishedLaunching }
  override var isHidden: Bool { isAppHidden }

  override func isEqual(_ object: Any?) -> Bool {
    isCurrent ? NSRunningApplication.current.isEqual(object) : super.isEqual(object)
  }
}
