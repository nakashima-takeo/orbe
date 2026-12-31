import Foundation

struct HarnessRewindSelection: Equatable, Sendable {
  let point: HarnessRewindPoint
  let position: Int
  let stepsBack: Int
  let settings: HarnessRewindSettings
  let isRestorable: Bool
  var failure: HarnessRewindFailure?

  var hasFailed: Bool { failure == .notConnected }

  static func last(in histories: [HarnessSessionHistory]) -> Self? {
    let points = points(in: histories)
    return Self(position: points.count - 1, of: points, in: histories)
  }

  static func at(position: Int, in histories: [HarnessSessionHistory]) -> Self? {
    Self(position: position, of: points(in: histories), in: histories)
  }

  static func at(entryIndex: Int, in histories: [HarnessSessionHistory]) -> Self? {
    let points = points(in: histories)
    return points.firstIndex { $0.entryIndex == entryIndex }
      .flatMap { Self(position: $0, of: points, in: histories) }
  }

  private static func points(in histories: [HarnessSessionHistory]) -> [HarnessRewindPoint] {
    histories.first.map { HarnessRewindPoint.all(in: $0.entries) } ?? []
  }

  private init?(
    position: Int, of points: [HarnessRewindPoint], in histories: [HarnessSessionHistory]
  ) {
    guard let root = histories.first, points.indices.contains(position) else { return nil }
    point = points[position]
    self.position = position
    stepsBack = points.count - position
    settings = HarnessRewindSettings(rewinding: root, to: point.entryIndex)
    isRestorable = HarnessRewindPlan(to: point.entryIndex, in: histories) != nil
  }
}
