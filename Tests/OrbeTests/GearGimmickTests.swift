import AppKit
import CoreGraphics
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// TopBar 設定歯車の長時間ホバー隠しギミックの境界契約（隔離限定ポリシー・軌道不変条件・
/// 発動中オーバーレイのクリック透過・外部変化による即中止・ホバー待機と消費規則）を守る。
///
/// 壊れると何が起きるか。非隔離の常用 Orbe で環境変数を読むと意図しない挙動変更が起きる。
/// 軌道のクランプや不可視ワープが壊れると初回フレームのチラつきや画面横断が起きる。
/// オーバーレイのクリック透過が外れると走行中に端末やタブが操作不能になる。
/// 外部変化（非アクティブ化・オーバーレイ表示・リサイズ）で中止されないと背面窓やパレット裏に
/// 演出が残り空間ワープする。ホバー消費が壊れると設定パレットを閉じた直後や完了直後に連続再発動する。
@MainActor
final class GearGimmickTests: OrbeTestCase {
  private let sampleGeometry = GearGimmickGeometry(
    windowSize: CGSize(width: 960, height: 640),
    originRect: CGRect(x: 932, y: 4, width: 22, height: 20))

  // MARK: - 隔離限定ポリシー

  /// 常用インスタンスでは環境変数を一切適用せず既定値を守り、隔離インスタンスでのみ有効な上書きを受け付け、
  /// 0・負数・非有限値・未知種別は既定値へ退避する。
  func testPolicyAppliesOverridesOnlyWhenIsolatedAndRejectsInvalidValues() {
    XCTAssertEqual(GearGimmickPolicy.defaultDwellSeconds, 5.0, accuracy: 1e-9)

    let overrideEnv = ["ORBE_GEAR_DWELL_SECONDS": "1.5", "ORBE_GEAR_GIMMICK": "perimeter"]
    let production = GearGimmickPolicy.resolve(isIsolated: false, env: overrideEnv)
    XCTAssertEqual(production.dwellSeconds, GearGimmickPolicy.defaultDwellSeconds)
    XCTAssertNil(production.forcedKind)

    let isolatedPerimeter = GearGimmickPolicy.resolve(
      isIsolated: true,
      env: ["ORBE_GEAR_DWELL_SECONDS": "1.5", "ORBE_GEAR_GIMMICK": " PERIMETER "])
    XCTAssertEqual(isolatedPerimeter.dwellSeconds, 1.5, accuracy: 1e-9)
    XCTAssertEqual(isolatedPerimeter.forcedKind, .windowPerimeter)

    let isolatedTopBar = GearGimmickPolicy.resolve(
      isIsolated: true, env: ["ORBE_GEAR_DWELL_SECONDS": "0", "ORBE_GEAR_GIMMICK": "TopBar"])
    XCTAssertEqual(isolatedTopBar.dwellSeconds, GearGimmickPolicy.defaultDwellSeconds)
    XCTAssertEqual(isolatedTopBar.forcedKind, .topBarRoll)

    for raw in ["-1", "nan", "inf"] {
      let invalid = GearGimmickPolicy.resolve(
        isIsolated: true,
        env: ["ORBE_GEAR_DWELL_SECONDS": raw, "ORBE_GEAR_GIMMICK": "unknown"])
      XCTAssertEqual(invalid.dwellSeconds, GearGimmickPolicy.defaultDwellSeconds)
      XCTAssertNil(invalid.forcedKind)
    }
  }

  // MARK: - 軌道不変条件

  /// TopBar 下辺転がり・ウィンドウ外周転がりとも始端/終端と範囲外時刻でホーム姿勢へ一致し、左端外へ出て右端外から復帰する間、
  /// 不可視状態のまま画面外で折り返して画面内を横断しない。
  func testTracksClampEndpointsAndNeverCrossScreenVisiblyDuringReturn() {
    let geo = sampleGeometry
    let radius = GearGimmickTrack.rollRadius
    let leftOffscreenLimit = -radius
    let rightOffscreenLimit = geo.windowSize.width + radius

    for kind in [GearGimmickKind.topBarRoll, .windowPerimeter] {
      let duration = kind.duration
      for t in [-1.0, 0.0, duration, duration + 2.0] {
        let pose = GearGimmickTrack.pose(kind: kind, elapsed: t, geometry: geo)
        XCTAssertEqual(pose.center.x, geo.home.x, accuracy: 0.01, "\(kind) t=\(t) x")
        XCTAssertEqual(pose.center.y, geo.home.y, accuracy: 0.01, "\(kind) t=\(t) y")
        XCTAssertEqual(pose.angle, 90, accuracy: 0.01, "\(kind) t=\(t) angle")
        XCTAssertEqual(pose.opacity, 1, accuracy: 0.01, "\(kind) t=\(t) opacity")
      }

      let samples = (0...240).map { step in
        GearGimmickTrack.pose(
          kind: kind, elapsed: duration * Double(step) / 240.0, geometry: geo)
      }
      var exitedLeft = false
      var enteredFromRight = false
      var sawInvisibleWarp = false

      for i in samples.indices {
        let pose = samples[i]
        XCTAssertTrue(pose.center.x.isFinite && pose.center.y.isFinite, "\(kind) 座標は有限")
        XCTAssertTrue(pose.angle.isFinite && pose.opacity.isFinite, "\(kind) 角度・不透明度は有限")
        XCTAssertTrue((0.0...1.0).contains(pose.opacity), "\(kind) 不透明度は 0...1")

        if pose.center.x <= leftOffscreenLimit { exitedLeft = true }
        if exitedLeft && pose.center.x >= rightOffscreenLimit { enteredFromRight = true }
        if pose.opacity == 0 {
          XCTAssertTrue(
            pose.center.x <= leftOffscreenLimit || pose.center.x >= rightOffscreenLimit,
            "\(kind) 不可視区間で画面内に位置しない（x=\(pose.center.x)）")
        }
        if i > 0 {
          let prev = samples[i - 1]
          let jumpRight = pose.center.x - prev.center.x > geo.windowSize.width * 0.25
          if jumpRight {
            sawInvisibleWarp = true
            XCTAssertEqual(prev.opacity, 0, accuracy: 1e-6, "\(kind) 折り返し直前は不可視")
            XCTAssertEqual(pose.opacity, 0, accuracy: 1e-6, "\(kind) 折り返し直後も不可視")
            XCTAssertLessThanOrEqual(prev.center.x, leftOffscreenLimit)
            XCTAssertGreaterThanOrEqual(pose.center.x, rightOffscreenLimit)
          } else if exitedLeft && !enteredFromRight && pose.opacity > 0 {
            XCTAssertLessThanOrEqual(
              pose.center.x, leftOffscreenLimit,
              "\(kind) 左外へ出た後、右外復帰前に可視のまま画面内へ戻らない（x=\(pose.center.x)）")
          }
        }
      }

      XCTAssertTrue(exitedLeft, "\(kind) 左画面外まで転がり出る")
      XCTAssertTrue(enteredFromRight, "\(kind) 右画面外から復帰する")
      XCTAssertTrue(sawInvisibleWarp, "\(kind) 不可視のまま左外から右外へ折り返す")
    }
  }

  // MARK: - 実ウィンドウ境界（透過・中止・ホバー消費）

  /// 発動中のオーバーレイは下層コンテンツへのクリックを阻害せず、設定ボタンのクリックで
  /// ギミックを即中止しつつ設定起動アクションを届ける。
  func testActiveOverlayPassesClicksThroughAndButtonTapCancelsGimmick() throws {
    try XCTSkipIf(
      NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      "Reduce Motion 有効環境では隠しギミックが発動しない")
    enableSwiftUIAccessibility()
    let harness = makeHarness(placeWindowOffscreen: true)
    harness.controller.trigger(
      policy: GearGimmickPolicy(
        dwellSeconds: GearGimmickPolicy.defaultDwellSeconds, forcedKind: .topBarRoll))
    flush(harness.window)
    XCTAssertTrue(harness.controller.isActive, "前提: オーバーレイが走行中")

    deliverClick(at: NSPoint(x: 180, y: 120), in: harness.window)
    flush(harness.window)
    XCTAssertEqual(harness.backgroundTaps, 1, "発動中オーバーレイの下層コンテンツへクリックが透過する")
    XCTAssertTrue(harness.controller.isActive, "下層クリックだけではギミックは止まらない")

    let buttonPoint = try settingsButtonWindowPoint(in: harness)
    deliverClick(at: buttonPoint, in: harness.window)
    flush(harness.window)
    XCTAssertEqual(harness.settingsTaps, 1, "設定ボタン押下で onTap が届く")
    XCTAssertFalse(harness.controller.isActive, "設定ボタン押下で走行中ギミックが即中止される")
  }

  /// 走行中にウィンドウ非アクティブ化・前面オーバーレイ表示・ウィンドウリサイズのいずれかが起きると、
  /// 即座に中止して定位置へ戻る。
  func testActiveGimmickCancelsOnWindowDeactivationOverlayAndResize() throws {
    try XCTSkipIf(
      NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      "Reduce Motion 有効環境では隠しギミックが発動しない")
    let harness = makeHarness(placeWindowOffscreen: false)
    let policy = GearGimmickPolicy(
      dwellSeconds: GearGimmickPolicy.defaultDwellSeconds, forcedKind: .windowPerimeter)

    harness.controller.trigger(policy: policy)
    flush(harness.window)
    XCTAssertTrue(harness.controller.isActive)
    harness.state.windowIsMain = false
    flush(harness.window)
    XCTAssertFalse(harness.controller.isActive, "非アクティブ化で即中止する")

    harness.state.windowIsMain = true
    flush(harness.window)
    harness.controller.trigger(policy: policy)
    flush(harness.window)
    XCTAssertTrue(harness.controller.isActive)
    harness.state.hasActiveOverlay = true
    flush(harness.window)
    XCTAssertFalse(harness.controller.isActive, "前面オーバーレイ表示で即中止する")

    harness.state.hasActiveOverlay = false
    flush(harness.window)
    harness.controller.trigger(policy: policy)
    flush(harness.window)
    XCTAssertTrue(harness.controller.isActive)
    harness.window.setContentSize(NSSize(width: 480, height: 300))
    flush(harness.window)
    XCTAssertFalse(harness.controller.isActive, "ウィンドウリサイズで即中止する")
  }

  /// ホバー待機で 1 回だけ発動し、ホバー継続中は完了後も再発動しない。
  /// クリックしたホバーも消費済みとなり、オーバーレイ閉鎖後にポインタが残っていても再点火しない。
  /// （SwiftUI `.task` 内の `Task.sleep` 完了は外部時計で進められないため、短い待機秒数に対して
  /// `holds(for:)` で再発動しないことを確認し、直後にホバー解除→再進入で再発動する対を置く）
  func testHoverDwellTriggersOncePerHoverAndClickConsumesHover() throws {
    try XCTSkipIf(
      NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      "Reduce Motion 有効環境では隠しギミックが発動しない")
    enableSwiftUIAccessibility()
    let dwell: TimeInterval = 0.06
    let previousDwell = ProcessInfo.processInfo.environment["ORBE_GEAR_DWELL_SECONDS"]
    setenv("ORBE_GEAR_DWELL_SECONDS", "\(dwell)", 1)
    defer {
      if let previousDwell {
        setenv("ORBE_GEAR_DWELL_SECONDS", previousDwell, 1)
      } else {
        unsetenv("ORBE_GEAR_DWELL_SECONDS")
      }
    }

    let harness = makeHarness(placeWindowOffscreen: true)
    let buttonPoint = try settingsButtonWindowPoint(in: harness)

    // 1. ホバー維持で発動し、完了後にホバーを維持したままでも再発動しない。
    hoverEnter(at: buttonPoint, in: harness.window)
    pumpMain(until: { harness.controller.isActive }, "待機秒数到達でギミックが発動する")
    let firstRun = try XCTUnwrap(harness.controller.activeRun)
    harness.controller.finish(id: firstRun.id)
    flush(harness.window)
    XCTAssertTrue(
      holds(for: dwell * 3) { !harness.controller.isActive },
      "1 回のホバーで完了後もホバー維持のまま連続再発動しない")

    // 2. ホバー解除→再進入で消費が解けて再発動する（対の肯定）。
    hoverExit(in: harness.window)
    flush(harness.window)
    hoverEnter(at: buttonPoint, in: harness.window)
    pumpMain(until: { harness.controller.isActive }, "ホバー解除後の再進入で再び発動する")
    harness.controller.cancel()
    hoverExit(in: harness.window)
    flush(harness.window)

    // 3. 待機中（未発動・未消費）にクリックするとホバーが消費され、オーバーレイ遮蔽中に hoverExit が挟まっても
    // 消費状態は維持され、パレット閉鎖後にポインタが残っても再点火しない。
    hoverEnter(at: buttonPoint, in: harness.window)
    XCTAssertFalse(harness.controller.isActive, "前提: 待機到達前のクリック")
    deliverClick(at: buttonPoint, in: harness.window)
    flush(harness.window)
    XCTAssertEqual(harness.settingsTaps, 1)
    harness.state.hasActiveOverlay = true
    flush(harness.window)
    hoverExit(in: harness.window)
    flush(harness.window)
    harness.state.hasActiveOverlay = false
    flush(harness.window)
    hoverEnter(at: buttonPoint, in: harness.window)
    flush(harness.window)
    XCTAssertTrue(
      holds(for: dwell * 3) { !harness.controller.isActive },
      "待機中にクリックしたホバーでは遮蔽中 hoverExit を挟んでもパレット閉鎖後に再点火しない")

    // 4. ホバー解除→再進入でクリック消費も解ける（対の肯定）。
    hoverExit(in: harness.window)
    flush(harness.window)
    hoverEnter(at: buttonPoint, in: harness.window)
    pumpMain(until: { harness.controller.isActive }, "クリック後もホバーし直せば再び発動する")
  }

  // MARK: - テスト足場

  private func makeHarness(placeWindowOffscreen: Bool) -> GearGimmickTestHarness {
    let state = GearGimmickStageState()
    let controller = GearGimmickController()
    let tooltip = L10n.string(.chromeSettingsTooltip, .ja)
    let size = NSSize(width: 400, height: 300)
    let window = NSWindow(
      contentRect: NSRect(origin: Self.offscreenOrigin, size: size),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let harness = GearGimmickTestHarness(
      state: state, controller: controller, window: window, tooltip: tooltip)
    let root = GearGimmickHarnessView(
      state: state, controller: controller, tooltip: tooltip,
      onSettingsTap: { harness.settingsTaps += 1 },
      onBackgroundTap: { harness.backgroundTaps += 1 })
    let host = NSHostingView(rootView: root)
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    holdUntilTestEnds(window)
    if placeWindowOffscreen {
      placeOffscreen(window)
    }
    flush(window)
    return harness
  }

  private func settingsButtonWindowPoint(in harness: GearGimmickTestHarness) throws -> NSPoint {
    let nodes = try accessibilityNodes(in: harness.window)
    let button = try XCTUnwrap(findButton(titled: harness.tooltip, in: nodes))
    let screenCenter = NSPoint(x: button.frame.midX, y: button.frame.midY)
    return harness.window.convertPoint(fromScreen: screenCenter)
  }

  private func hoverEnter(at windowPoint: NSPoint, in window: NSWindow) {
    guard let content = window.contentView,
      let target = content.hitTest(content.convert(windowPoint, from: nil))
    else {
      return XCTFail("ホバー座標 \(windowPoint) にビューが無い")
    }
    let event = NSEvent.mouseEvent(
      with: .mouseMoved, location: windowPoint, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
    target.mouseExited(with: event)
    target.mouseEntered(with: event)
    target.mouseMoved(with: event)
  }

  private func hoverExit(in window: NSWindow) {
    guard let content = window.contentView else { return }
    let event = NSEvent.mouseEvent(
      with: .mouseMoved, location: NSPoint(x: -10, y: -10), modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
    content.mouseExited(with: event)
  }
}

@Observable
private final class GearGimmickStageState {
  var windowIsMain = true
  var hasActiveOverlay = false
}

private final class GearGimmickTestHarness {
  let state: GearGimmickStageState
  let controller: GearGimmickController
  let window: NSWindow
  let tooltip: String
  var settingsTaps = 0
  var backgroundTaps = 0

  init(
    state: GearGimmickStageState, controller: GearGimmickController, window: NSWindow,
    tooltip: String
  ) {
    self.state = state
    self.controller = controller
    self.window = window
    self.tooltip = tooltip
  }
}

private struct GearGimmickHarnessView: View {
  let state: GearGimmickStageState
  let controller: GearGimmickController
  let tooltip: String
  let onSettingsTap: () -> Void
  let onBackgroundTap: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Spacer()
        TopBarSettingsButton(
          tooltip: tooltip,
          windowIsMain: state.windowIsMain,
          onTap: onSettingsTap)
      }
      .padding(.trailing, Chrome.headerTrailingPad)
      .frame(height: Chrome.headerHeight)

      Color.clear
        .contentShape(Rectangle())
        .onTapGesture(perform: onBackgroundTap)
    }
    .overlayPreferenceValue(TopBarSettingsAnchor.self) { anchor in
      GearGimmickOverlay(controller: controller, anchor: anchor)
    }
    .environment(\.gearGimmick, controller)
    .environment(\.windowIsMain, state.windowIsMain)
    .environment(\.hasActiveOverlay, state.hasActiveOverlay)
  }
}
