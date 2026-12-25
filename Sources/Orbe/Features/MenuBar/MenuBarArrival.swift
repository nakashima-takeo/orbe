import Foundation
import SwiftUI

enum MenuBarArrival {
  static let expand: TimeInterval = 0.84
  static let glossDelay: TimeInterval = 1.2
  static let glossDuration: TimeInterval = 1.1
  static let collapse: TimeInterval = 0.6
  static let collapseQuick: TimeInterval = 0.18

  enum Curve {
    static let text = UnitCurve.bezier(
      startControlPoint: UnitPoint(x: 0.2, y: 0.8), endControlPoint: UnitPoint(x: 0.3, y: 1))
    static let background = UnitCurve.easeInOut
    static let count = UnitCurve.bezier(
      startControlPoint: UnitPoint(x: 0.25, y: 0.1), endControlPoint: UnitPoint(x: 0.25, y: 1))
    static let glyph = UnitCurve.easeInOut
    static let gloss = UnitCurve.bezier(
      startControlPoint: UnitPoint(x: 0.35, y: 0.1), endControlPoint: UnitPoint(x: 0.25, y: 1))
  }

  struct Phase: Equatable {
    var openness: Double
    var gloss: Double?
    var closing: Bool = false

    static let closed = Phase(openness: 0, gloss: nil)
    static let open = Phase(openness: 1, gloss: nil)
  }
}

final class MenuBarArrivalDriver {
  var reduceMotion = false

  private(set) var phase = MenuBarArrival.Phase.closed

  private var openingSince: Date?
  private var closingSince: Date?
  private var glossSince: Date?
  private var collapseCompleted = false

  var isAnimating: Bool { openingSince != nil || closingSince != nil || glossSince != nil }

  var isCollapsing: Bool { closingSince != nil }

  private var expandDuration: TimeInterval { reduceMotion ? 0 : MenuBarArrival.expand }
  private var collapseDuration: TimeInterval = MenuBarArrival.collapse

  func arrived(at now: Date) {
    closingSince = nil
    collapseCompleted = false
    phase.closing = false
    glossSince = reduceMotion ? nil : now
    if phase.openness < 1 {
      openingSince = now.addingTimeInterval(-phase.openness * expandDuration)
    }
    advance(to: now)
  }

  func expired(at now: Date) {
    beginCollapse(at: now, over: MenuBarArrival.collapse)
  }

  func dismissed(at now: Date) {
    beginCollapse(at: now, over: MenuBarArrival.collapseQuick)
  }

  func closedOut() {
    openingSince = nil
    closingSince = nil
    glossSince = nil
    collapseCompleted = false
    phase = .closed
  }

  private func beginCollapse(at now: Date, over duration: TimeInterval) {
    openingSince = nil
    glossSince = nil
    collapseDuration = reduceMotion ? 0 : duration
    closingSince = now.addingTimeInterval(-(1 - phase.openness) * collapseDuration)
    advance(to: now)
  }

  @discardableResult func tick(now: Date) -> Bool {
    advance(to: now)
    guard collapseCompleted else { return false }
    collapseCompleted = false
    return true
  }

  private func advance(to now: Date) {
    if let since = closingSince {
      let p = progress(since: since, now: now, over: collapseDuration)
      phase.openness = 1 - p
      phase.closing = p > 0 && p < 1
      if p >= 1 {
        closingSince = nil
        collapseCompleted = true
      }
    } else if let since = openingSince {
      let p = progress(since: since, now: now, over: expandDuration)
      phase.openness = p
      phase.closing = false
      if p >= 1 { openingSince = nil }
    }
    guard let since = glossSince else {
      phase.gloss = nil
      return
    }
    let elapsed = now.timeIntervalSince(since)
    if elapsed > MenuBarArrival.glossDelay + MenuBarArrival.glossDuration {
      phase.gloss = nil
      glossSince = nil
    } else if elapsed < MenuBarArrival.glossDelay {
      phase.gloss = nil
    } else {
      phase.gloss = (elapsed - MenuBarArrival.glossDelay) / MenuBarArrival.glossDuration
    }
  }

  private func progress(since: Date, now: Date, over duration: TimeInterval) -> Double {
    guard duration > 0 else { return 1 }
    return min(1, max(0, now.timeIntervalSince(since) / duration))
  }
}
