import Foundation
import SwiftUI

enum GearGimmickKind: String, Equatable, Sendable {
  case topBarRoll = "topbar"
  case windowPerimeter = "perimeter"

  static let perimeterProbability: Double = 0.01

  var duration: TimeInterval {
    switch self {
    case .topBarRoll: 4.2
    case .windowPerimeter: 4.8
    }
  }

  static func pick(roll: Double) -> GearGimmickKind {
    roll < perimeterProbability ? .windowPerimeter : .topBarRoll
  }
}

struct GearGimmickRun: Equatable {
  let id: UUID
  let kind: GearGimmickKind
  let startedAt: Date

  var duration: TimeInterval { kind.duration }
}

struct GearGimmickPolicy: Equatable, Sendable {
  static let defaultDwellSeconds: TimeInterval = 5.0

  let dwellSeconds: TimeInterval
  let forcedKind: GearGimmickKind?

  static var live: GearGimmickPolicy {
    resolve(isIsolated: StateDir.isIsolated, env: ProcessInfo.processInfo.environment)
  }

  static func resolve(isIsolated: Bool, env: [String: String]) -> GearGimmickPolicy {
    guard isIsolated else {
      return GearGimmickPolicy(dwellSeconds: defaultDwellSeconds, forcedKind: nil)
    }

    let dwell: TimeInterval
    if let raw = env["ORBE_GEAR_DWELL_SECONDS"]?.trimmingCharacters(in: .whitespacesAndNewlines),
      let parsed = Double(raw), parsed.isFinite, parsed > 0
    {
      dwell = parsed
    } else {
      dwell = defaultDwellSeconds
    }

    let forcedKind = env["ORBE_GEAR_GIMMICK"]
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
      .flatMap(GearGimmickKind.init(rawValue:))

    return GearGimmickPolicy(dwellSeconds: dwell, forcedKind: forcedKind)
  }
}

@Observable final class GearGimmickController {
  private(set) var activeRun: GearGimmickRun?

  var isActive: Bool { activeRun != nil }

  func trigger(
    policy: GearGimmickPolicy, now: Date = Date(), roll: Double = Double.random(in: 0..<1)
  ) {
    guard activeRun == nil else { return }
    let kind = policy.forcedKind ?? GearGimmickKind.pick(roll: roll)
    activeRun = GearGimmickRun(id: UUID(), kind: kind, startedAt: now)
  }

  func finish(id: UUID) {
    guard activeRun?.id == id else { return }
    activeRun = nil
  }

  func cancel() {
    guard activeRun != nil else { return }
    activeRun = nil
  }
}

struct TopBarSettingsAnchor: PreferenceKey {
  static let defaultValue: Anchor<CGRect>? = nil

  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = nextValue() ?? value
  }
}

private struct GearGimmickControllerKey: EnvironmentKey {
  static let defaultValue: GearGimmickController? = nil
}

private struct HasActiveOverlayKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  var gearGimmick: GearGimmickController? {
    get { self[GearGimmickControllerKey.self] }
    set { self[GearGimmickControllerKey.self] = newValue }
  }

  var hasActiveOverlay: Bool {
    get { self[HasActiveOverlayKey.self] }
    set { self[HasActiveOverlayKey.self] = newValue }
  }
}

struct GearGimmickOverlay: View {
  let controller: GearGimmickController
  let anchor: Anchor<CGRect>?

  var body: some View {
    if let run = controller.activeRun, let anchor {
      GeometryReader { proxy in
        GearGimmickStage(
          controller: controller,
          run: run,
          geometry: GearGimmickGeometry(
            windowSize: proxy.size,
            originRect: proxy[anchor]))
      }
      .allowsHitTesting(false)
    }
  }
}

private struct GearGimmickStage: View {
  let controller: GearGimmickController
  let run: GearGimmickRun
  let geometry: GearGimmickGeometry

  @Environment(\.windowIsMain) private var windowIsMain
  @Environment(\.hasActiveOverlay) private var hasActiveOverlay
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var anchorGeometry: GearGimmickGeometry?

  var body: some View {
    let base = anchorGeometry ?? geometry
    TimelineView(.animation) { context in
      let elapsed = min(max(0, context.date.timeIntervalSince(run.startedAt)), run.duration)
      let pose = GearGimmickTrack.pose(kind: run.kind, elapsed: elapsed, geometry: base)
      ZStack(alignment: .topLeading) {
        Color.clear
        if pose.opacity > 0 {
          GearGlyph(
            size: GearGimmickTrack.gearSize, color: Color.theme.textPrimary, fillOpacity: 0.27
          )
          .rotationEffect(.degrees(pose.angle))
          .opacity(pose.opacity)
          .position(pose.center)
        }
      }
    }
    .onAppear { anchorGeometry = geometry }
    .onChange(of: run.id) { _, _ in anchorGeometry = geometry }
    .onChange(of: windowIsMain) { _, isMain in
      if !isMain { controller.cancel() }
    }
    .onChange(of: hasActiveOverlay) { _, active in
      if active { controller.cancel() }
    }
    .onChange(of: reduceMotion) { _, reduced in
      if reduced { controller.cancel() }
    }
    .onChange(of: geometry) { _, current in
      if let initial = anchorGeometry, Self.exceedsGeometryTolerance(initial, current) {
        controller.cancel()
      }
    }
    .task(id: run.id) {
      guard windowIsMain, !hasActiveOverlay, !reduceMotion else {
        controller.cancel()
        return
      }
      try? await Task.sleep(for: .seconds(run.duration))
      guard !Task.isCancelled else { return }
      controller.finish(id: run.id)
    }
  }

  private static func exceedsGeometryTolerance(
    _ lhs: GearGimmickGeometry, _ rhs: GearGimmickGeometry
  ) -> Bool {
    abs(lhs.windowSize.width - rhs.windowSize.width) > 0.5
      || abs(lhs.windowSize.height - rhs.windowSize.height) > 0.5
      || abs(lhs.originRect.minX - rhs.originRect.minX) > 0.5
      || abs(lhs.originRect.minY - rhs.originRect.minY) > 0.5
      || abs(lhs.originRect.width - rhs.originRect.width) > 0.5
      || abs(lhs.originRect.height - rhs.originRect.height) > 0.5
  }
}
