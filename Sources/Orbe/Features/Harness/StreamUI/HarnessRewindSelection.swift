import Foundation

struct HarnessRewindSelection: Equatable, Sendable {
  let point: HarnessRewindPoint
  let position: Int
  let stepsBack: Int
  let settings: HarnessRewindSettings
  let isRestorable: Bool
  var failure: HarnessRewindFailure?

  var hasFailed: Bool { failure == .notConnected }

  static func last(in source: HarnessRewindSource) -> Self? {
    let points = points(in: source)
    return Self(position: points.count - 1, of: points, in: source)
  }

  static func at(position: Int, in source: HarnessRewindSource) -> Self? {
    Self(position: position, of: points(in: source), in: source)
  }

  static func at(entryIndex: Int, in source: HarnessRewindSource) -> Self? {
    let points = points(in: source)
    return points.firstIndex { $0.entryIndex == entryIndex }
      .flatMap { Self(position: $0, of: points, in: source) }
  }

  private static func points(in source: HarnessRewindSource) -> [HarnessRewindPoint] {
    source.histories.first.map { HarnessRewindPoint.all(in: $0.entries) } ?? []
  }

  private init?(
    position: Int, of points: [HarnessRewindPoint], in source: HarnessRewindSource
  ) {
    guard let root = source.histories.first, points.indices.contains(position) else { return nil }
    point = points[position]
    self.position = position
    stepsBack = points.count - position
    settings = HarnessRewindSettings(
      rewinding: root, to: point.entryIndex, effortPolicy: source.effortPolicy)
    isRestorable = HarnessRewindPlan(to: point.entryIndex, in: source) != nil
  }
}
