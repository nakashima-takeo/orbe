import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ソース管理パネルの左の列の flow（fixture は `ScmFixtures`）: 変更の行を選ぶ → 別のファイルの行に乗る（ホバーの地と「破棄」）
/// → 区分の見出しを選ぶ → 見出しの一括操作に乗る → グラフのタブ → 変更のタブへ戻して左の列を幅 190 に狭める。左の列の見た目を
/// 確かめるので、各手順を dark と light（`_light`）の両方で撮る。
extension DesignFlowSnapshotTests {
  func testEditorScmLayers() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try ScmFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp()
    pumpMain(until: { scene.isReady }, "行・グラフ・HEAD の push 済みが揃う")
    let panel = scene.panel
    let pane = scene.pane
    let width = pane.sidebar.width
    defer { pane.sidebar.setWidth(width) }
    var hover: (id: ScmRowID, control: ScmControl?)?
    let steps: [(label: String, action: () -> Void)] = [
      ("open", { panel.click(.file(.changes, Self.opened)) }),
      ("file_hover", { hover = (.file(.changes, "README.md"), nil) }),
      (
        "header_selected",
        {
          hover = nil
          panel.select(.section(.changes))
        }
      ),
      ("bulk_hover", { hover = (.section(.staged), .unstageAll) }),
      (
        "graph",
        {
          hover = nil
          pane.selectScmTab(.graph)
        }
      ),
      (
        "narrow",
        {
          pane.selectScmTab(.changes)
          pane.sidebar.setWidth(190)
        }
      ),
    ]
    let size = NSSize(width: 1100, height: 640)
    for (index, step) in steps.enumerated() {
      step.action()
      for dark in [true, false] {
        let data = try XCTUnwrap(
          renderPNG(
            scene.view, size: size, dark: dark,
            until: {
              let ready =
                panel.tab == .graph
                ? pane.group?.editor.commitOid(in: .changesCommit) != nil
                : pane.showsDiff(of: Self.opened)
              guard panel.isHeadPushed != nil, ready else { return false }
              Self.clearHover(in: pane)
              guard let hover else { return true }
              return Self.hover(hover.id, hover.control, in: pane)
            }))
        let name = String(
          format: "editor_scm_layers_%02d_%@%@.png", index, step.label, dark ? "" : "_light")
        let url = previewDir("flows").appendingPathComponent(name)
        try data.write(to: url)
        print("[flow] wrote \(url.path)")
      }
    }
  }

  /// 最初の手順で押し、以降の手順でも本体に出ている diff のファイル。
  private static let opened = "src/agent/StateHooks.swift"

  /// 行 `id` を描いている行の view にポインタを乗せる（`control` があればそのボタンの上、無ければ行の中央）。行がまだ描かれて
  /// いなければ false。
  private static func hover(_ id: ScmRowID, _ control: ScmControl?, in pane: EditorPaneView)
    -> Bool
  {
    guard let row = pane.scm.layout.index[id],
      let view = rows(in: pane).first(where: { $0.row == row && !$0.isHidden })
    else { return false }
    let button = control.flatMap { control in view.buttonRects().first { $0.0.control == control } }
    view.pointer =
      button.map { NSPoint(x: $0.1.midX, y: $0.1.midY) }
      ?? NSPoint(x: view.bounds.midX, y: view.band.midY)
    return true
  }

  private static func clearHover(in pane: EditorPaneView) {
    for view in rows(in: pane) where view.pointer != nil { view.pointer = nil }
  }

  /// 変更の列に載っている行の view。
  private static func rows(in pane: EditorPaneView) -> [ScmRowView] {
    pane.scmList.list.subviews.compactMap { $0 as? ScmRowView }
  }
}
