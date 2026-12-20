import Foundation
import SwiftUI

/// TopBar 設定歯車の長時間ホバー隠しギミックの種別。
enum GearGimmickKind: String, Equatable, Sendable {
  /// TopBar 下辺に沿って左外へ転がり消える（99%）。
  case topBarRoll
  /// ウィンドウ右枠→下枠に沿って左下外へ転がり消える（1%）。
  case windowPerimeter

  static let perimeterProbability: Double = 0.01

  var duration: TimeInterval {
    switch self {
    case .topBarRoll: 4.2
    case .windowPerimeter: 4.8
    }
  }

  /// `[0, 1)` の乱数値からギミック種別を決める。
  static func pick(roll: Double) -> GearGimmickKind {
    roll < perimeterProbability ? .windowPerimeter : .topBarRoll
  }
}

/// 実行中のギミック 1 件分の不変スナップショット。
struct GearGimmickRun: Equatable {
  let id: UUID
  let kind: GearGimmickKind
  let startedAt: Date

  var duration: TimeInterval { kind.duration }
}

/// 待機秒数と抽選上書きの解決結果。
/// 常用インスタンスでは環境変数を一切読まず既定値（10 秒・99%/1%）のみを返す。
struct GearGimmickPolicy: Equatable, Sendable {
  static let defaultDwellSeconds: TimeInterval = 10.0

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

    let forcedKind: GearGimmickKind?
    switch env["ORBE_GEAR_GIMMICK"]?
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    {
    case "a": forcedKind = .topBarRoll
    case "c": forcedKind = .windowPerimeter
    default: forcedKind = nil
    }

    return GearGimmickPolicy(dwellSeconds: dwell, forcedKind: forcedKind)
  }
}

/// 発動中ギミック 1 件だけの状態を保持するウィンドウ単位コントローラ（`AppShell` 所有）。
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

/// TopBar 設定歯車ボタンの矩形を `AppShell` オーバーレイ層へ運ぶアンカーキー。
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

  /// パレット・モーダル・メニュー等の前面オーバーレイが表示中か。
  var hasActiveOverlay: Bool {
    get { self[HasActiveOverlayKey.self] }
    set { self[HasActiveOverlayKey.self] = newValue }
  }
}

/// `AppShell` のオーバーレイ層。待機中（`activeRun == nil`）は何もマウントせず、発動中のみ描画と中断監視を行う。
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

/// 走行中のみ存在するステージ。純粋描画の `TimelineView`・単発終了タイマー・外部変化による中断監視を一元管理する。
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
