import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testEditorScmActions() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try ScmFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp()
    pumpMain(until: { scene.isReady }, "行・グラフ・HEAD の push 済みが揃う")
    try renderInPlace(
      scene.pane, name: "editor_scm_actions", dir: previewDir("flows"), appearances: [true, false],
      steps: runningSteps(scene) + failureSteps(scene) + discardSteps(scene))
  }

  private func runningSteps(_ scene: ScmFixtures.Scene) -> [(label: String, action: () -> Void)] {
    let panel = scene.panel
    let control = panel.control
    let popup = scene.pane.commitPopup
    return [
      (
        "running",
        {
          try? Self.stallingHook(in: scene.directory)
          control.message = "wip"
          panel.commitSnapshot().commit()
          pumpMain(until: { control.cardOperation != nil }, "実行中の札が出る")
        }
      ),
      ("running_popup", { popup.open() }),
      (
        "stopped",
        {
          popup.close(.escape)
          control.cardOperation?.stop()
          pumpMain(until: { control.operations.isEmpty }, "止めた")
          try? FileManager.default.removeItem(
            at: scene.directory.appendingPathComponent(".git/hooks/pre-commit"))
        }
      ),
    ]
  }

  private func failureSteps(_ scene: ScmFixtures.Scene) -> [(label: String, action: () -> Void)] {
    let panel = scene.panel
    let control = panel.control
    let git = scene.git
    return [
      (
        "failure",
        {
          try? git(["branch", "--unset-upstream"])
          pumpMain(until: { panel.branch?.upstream == nil }, "upstream が外れる")
          control.pull()
          pumpMain(until: { control.failure != nil }, "失敗の札")
        }
      ),
      (
        "failure_dismissed",
        {
          control.clearFailure()
          try? git(["branch", "--set-upstream-to=origin/main"])
          pumpMain(until: { panel.branch?.upstream != nil }, "upstream が戻る")
        }
      ),
    ]
  }

  private func discardSteps(_ scene: ScmFixtures.Scene) -> [(label: String, action: () -> Void)] {
    let panel = scene.panel
    let pane = scene.pane
    let git = scene.git
    let press = { (path: String?, control: ScmControl) in
      let id: ScmRowID = path.map { .file(.changes, $0) } ?? .section(.changes)
      guard let row = panel.layout.index[id] else {
        return XCTFail("変更の行 \(path ?? "見出し") が無い")
      }
      panel.press(row, control, in: panel.layout)
    }
    return [
      ("discard", { press("README.md", .discard) }),
      ("discard_cancelled", { pane.window?.firstResponder?.keyDown(with: .key("\u{1b}", [])) }),
      (
        "discard_all",
        {
          try? Data("メモ\n".utf8).write(to: scene.directory.appendingPathComponent("notes.txt"))
          pumpMain(until: { panel.changes.changes.count == 4 }, "未追跡の行が加わる")
          press(nil, .discardAll)
        }
      ),
      (
        "empty",
        {
          pane.confirm.close(.owner)
          try? git(["add", "-A"])
          try? git(["commit", "-qm", "README: 畳んでから渡す"])
          pumpMain(
            until: { panel.count == 0 && panel.changes.count == 0 && pane.diffList == nil },
            "変更なし")
        }
      ),
    ]
  }

  private static func stallingHook(in directory: URL) throws {
    let hook = directory.appendingPathComponent(".git/hooks/pre-commit")
    try Data("#!/bin/sh\nsleep 60\n".utf8).write(to: hook)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
  }
}
