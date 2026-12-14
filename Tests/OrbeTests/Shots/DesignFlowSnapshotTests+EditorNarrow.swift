import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 狭い面の flow: Changes（変更の行の diff を開いた姿）・PR（概要。見本と同じ状態とスレッドの数）・Files（文書を開いた姿）を、
/// 面の幅 800・640・520・360・240 で撮る。どの幅でも、左の列と本体の中身が重ならず、字が枠の外へはみ出さない。
extension DesignFlowSnapshotTests {
  func testEditorNarrow() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let changes = try ScmFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { changes.cleanup() }
    changes.warmUp()
    pumpMain(until: { changes.isReady }, "行・グラフ・HEAD の push 済みが揃う")
    changes.panel.click(.file(.changes, "src/agent/StateHooks.swift"))
    pumpMain(until: { changes.pane.showsDiff(of: "src/agent/StateHooks.swift") }, "変更の diff")
    let pullRequest = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { pullRequest.cleanup() }
    pullRequest.review.showOverviewThreads()
    pullRequest.warmUp()
    pumpMain(until: { pullRequest.isReady }, "PR の中身と結果が揃う")
    let files = try EditorShellFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { files.cleanup() }
    files.warmUp()
    pumpMain(until: { files.isReady }, "git バッジが揃う")
    // 窓は幅 800 のまま、面をその左に幅 `width` で置く（余りは地のまま）。
    var shown = AnyView(EmptyView())
    var width: CGFloat = 800
    let faces: [(name: String, view: AnyView)] = [
      ("changes", AnyView(changes.view)), ("pr", AnyView(pullRequest.view)),
      ("files", AnyView(files.view)),
    ]
    let steps = [800, 640, 520, 360, 240].flatMap { next in
      faces.map { face in
        (
          label: "\(face.name)_\(next)",
          action: {
            width = CGFloat(next)
            shown = face.view
          }
        )
      }
    }
    try flow(
      "editor_narrow", size: NSSize(width: 800, height: 560),
      render: {
        HStack(spacing: 0) {
          shown.frame(width: width)
          Spacer(minLength: 0)
        }
        .background(Color.theme.bgBase)
      },
      until: { pullRequest.isReady && pullRequest.isDiffReady }, appearances: [true, false],
      steps: steps)
  }
}
