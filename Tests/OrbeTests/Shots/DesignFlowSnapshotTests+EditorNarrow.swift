import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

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
