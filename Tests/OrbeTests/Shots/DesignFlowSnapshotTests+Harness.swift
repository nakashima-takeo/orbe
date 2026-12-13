import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス単一ストリーム UI の振る舞いスナップショット 3 本（ログ開閉・子セッション切替・ターンジャンプ）。
extension DesignFlowSnapshotTests {
  /// 個別クリックによる diff 展開 → `⌃O` 全展開 → `⌃O` 全折りたたみ。
  func testHarnessStreamLogs() throws {
    let model = DesignSceneFixtures.harnessRichStreamModel()
    let diffLogId = try XCTUnwrap(
      model.displayedCommittedItems.first { item in
        if case .log(let log) = item.kind { return log.diffStats != nil }
        return false
      }?.id)
    try flow(
      "harness_stream_logs", size: NSSize(width: 920, height: 680),
      render: { harnessFlowStage(model) },
      steps: [
        ("collapsed", {}),
        ("diff_open", { model.toggleLogExpanded(diffLogId) }),
        ("expand_all", { model.toggleExpandAllLogs() }),
        ("collapse_all", { model.toggleExpandAllLogs() }),
      ])
  }

  /// 親 `s1` → `開く ›` で子 `s2` → 孫 `s6`（3 段パンくず）→ `⌘⌥↓` 巡回 → パンくず `s1 親` 復帰。
  func testHarnessSessionNavigation() throws {
    let model = DesignSceneFixtures.harnessRichStreamModel()
    try flow(
      "harness_session_navigation", size: NSSize(width: 920, height: 680),
      render: { harnessFlowStage(model) },
      steps: [
        ("root_s1", {}),
        ("child_s2", { model.inspectSession("s2") }),
        ("grandchild_s6", { model.inspectSession("s6") }),
        ("cycle_next", { model.cycleSession(.next) }),
        ("return_root", { model.inspectSession(nil) }),
      ])
  }

  /// `⌥↑` / `⌥↓` によるターン単位の前後ジャンプと端到達クランプ（1 枚の host を再利用してスクロールを維持）。
  func testHarnessTurnJump() throws {
    let size = NSSize(width: 920, height: 520)
    let model = DesignSceneFixtures.harnessMultiTurnModel()
    let appearance = NSAppearance(named: .darkAqua)
    let host = NSHostingView(
      rootView: harnessFlowStage(model).frame(width: size.width, height: size.height))
    host.frame = NSRect(origin: .zero, size: size)
    host.appearance = appearance
    let window = NSWindow(
      contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = appearance
    window.contentView = host
    _ = holdUntilTestEnds(window)

    let dir = previewDir("flows")
    let steps: [(String, () -> Void)] = [
      ("initial", {}),
      ("jump_next_t2", { model.jumpTurn(.next) }),
      ("jump_next_t3", { model.jumpTurn(.next) }),
      ("jump_next_t4", { model.jumpTurn(.next) }),
      ("jump_next_clamp", { model.jumpTurn(.next) }),
      ("jump_prev_t3", { model.jumpTurn(.previous) }),
    ]
    for (idx, (label, action)) in steps.enumerated() {
      action()
      host.layoutSubtreeIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(0.3))
      let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: rep)
      let url = dir.appendingPathComponent(
        String(format: "harness_turn_jump_%02d_%@.png", idx, label))
      try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
      print("[flow] wrote \(url.path)")
    }
  }

  private func harnessFlowStage(_ model: HarnessStreamModel) -> some View {
    HarnessTabScreenView(model: model)
      .environment(\.chromeTranslucency, ChromeTranslucency())
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver())
  }
}
