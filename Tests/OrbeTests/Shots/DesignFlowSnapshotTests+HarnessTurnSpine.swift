import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// 発言ジャンプバーの振る舞いスナップショット（最下端の現在位置 → ホバー 2 行プレビュー → クリックジャンプと着地ハイライト →
/// `⌥↓` 同期 → 長大会話のウィンドウ内クリックと上端インジケータによる遡り）。Dark / Light の対で撮る。
extension DesignFlowSnapshotTests {
  func testHarnessTurnSpineFlow() throws {
    let size = NSSize(width: 920, height: 680)
    let model = DesignSceneFixtures.harnessTurnSpineModel()
    let stage = try SpineFlowStage(model: model, size: size)
    defer { stage.tearDown() }
    try stage.capture(
      name: "harness_turn_spine_flow", firstIndex: 0, dir: previewDir("flows"),
      steps: [
        ("bottom_active", { stage.appendToBottom() }),
        ("hover_preview", { model.turnSpine.forcedPreviewTurnId = model.turnSpine.items[1].id }),
        (
          "click_jump_landing",
          {
            model.turnSpine.forcedPreviewTurnId = nil
            model.jumpToTurn(index: 1)
          }
        ),
        ("option_arrow_sync", { model.jumpTurn(.next) }),
      ])

    let longModel = DesignSceneFixtures.harnessTurnSpineLongModel()
    let longStage = try SpineFlowStage(model: longModel, size: size)
    defer { longStage.tearDown() }
    try longStage.capture(
      name: "harness_turn_spine_flow", firstIndex: 4, dir: previewDir("flows"),
      steps: [("long_bottom", { longStage.appendToBottom() })])
    let bottomWindow = try longStage.currentWindowStart(activeIndex: 59, previousWindowStart: nil)
    let inside = bottomWindow + 3
    try longStage.capture(
      name: "harness_turn_spine_flow", firstIndex: 5, dir: previewDir("flows"),
      steps: [
        ("long_window_inside", { longModel.jumpToTurn(index: inside) }),
        ("long_window_step_up", { longModel.jumpToTurn(index: bottomWindow - 1) }),
      ])
  }
}

/// 1 枚の host を保ったまま（スクロール位置とバーのウィンドウ状態を維持して）Dark / Light を撮り分ける撮影台。
@MainActor
private final class SpineFlowStage {
  let model: HarnessStreamModel
  let host: NSHostingView<AnyView>
  let window: NSWindow

  init(model: HarnessStreamModel, size: NSSize) throws {
    self.model = model
    host = NSHostingView(
      rootView: AnyView(
        HarnessTabScreenView(model: model)
          .environment(\.chromeTranslucency, ChromeTranslucency())
          .environment(\.localization, LocalizationStore(language: .ja))
          .environment(\.chromeFontResolver, ChromeFontResolver())
          .frame(width: size.width, height: size.height)))
    host.frame = NSRect(origin: .zero, size: size)
    window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    settle(0.3)
  }

  func tearDown() {
    window.contentView = nil
    model.cancelBackgroundWork()
  }

  /// 追記イベントで下端ピンの自動追従を起こす（本番の確定追記と同じ経路）。
  func appendToBottom() {
    model.handleBodyChange(.hubEvent(.entriesAppended(sessionId: "s1", entries: [])))
  }

  /// 描画中のストリーム高からバーのウィンドウ開始位置を求める（ビューと同じ純関数・同じ入力）。
  func currentWindowStart(activeIndex: Int, previousWindowStart: Int?) throws -> Int {
    let scrollViews = host.descendants(of: NSScrollView.self)
    let streamHeight = try XCTUnwrap(scrollViews.map(\.frame.height).max())
    let layout = HarnessTurnSpineLayout.compute(
      items: model.turnSpine.items, activeIndex: activeIndex,
      previousWindowStart: previousWindowStart, forcedPreviewIndex: nil,
      maxRailHeight: streamHeight - 2 * Theme.Layout.harnessTurnSpineVerticalMargin)
    return layout.windowStart
  }

  func capture(
    name: String, firstIndex: Int, dir: URL, steps: [(String, () -> Void)]
  ) throws {
    for (offset, (label, action)) in steps.enumerated() {
      action()
      settle(0.3)
      for dark in [true, false] {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.appearance = appearance
        host.appearance = appearance
        settle(0.05)
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let url = dir.appendingPathComponent(
          String(
            format: "%@_%02d_%@%@.png", name, firstIndex + offset, label, dark ? "" : "_light"))
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        print("[flow] wrote \(url.path)")
      }
    }
  }

  private func settle(_ seconds: TimeInterval) {
    host.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    host.layoutSubtreeIfNeeded()
  }
}

extension NSView {
  fileprivate func descendants<T: NSView>(of type: T.Type) -> [T] {
    subviews.flatMap { (($0 as? T).map { [$0] } ?? []) + $0.descendants(of: type) }
  }
}
