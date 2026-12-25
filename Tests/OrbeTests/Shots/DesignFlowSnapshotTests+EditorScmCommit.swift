import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testEditorScmCommit() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try ScmFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp()
    let panel = scene.panel
    let control = panel.control
    let popup = scene.pane.commitPopup
    pumpMain(until: { scene.isReady && panel.stagedLines != nil }, "行とステージ済みの行数が揃う")
    try renderInPlace(
      scene.pane, name: "editor_scm_commit", dir: previewDir("flows"), appearances: [true, false],
      steps: [
        ("bar", {}),
        ("open", { popup.open() }),
        ("typed", { control.message = "feat(editor): 分割をやめ、⌘E のオーバーレイに変更" }),
        (
          "multiline",
          {
            control.message += "\n\n左の列の欄とボタンを外し、\n上のバーの右端から開くポップアップにまとめる。"
          }
        ),
        (
          "menu",
          {
            popup.toggleMenu()
            for _ in 0..<2 { popup.menu.list.list.keyDown(with: .key(Self.arrow(.downArrow), [])) }
          }
        ),
        ("menu_closed", { popup.menu.list.list.keyDown(with: .key("\u{1b}", [])) }),
        (
          "failure",
          {
            try? Self.failingHook(in: scene.directory)
            panel.commitFromMessage(andPush: false)
            pumpMain(until: { control.failure != nil }, "赤い行")
          }
        ),
        ("closed", { popup.close(.escape) }),
        ("reopened", { popup.open() }),
        (
          "narrow",
          {
            popup.close(.escape)
            control.clearFailure()
            scene.pane.window?.setContentSize(NSSize(width: 640, height: 640))
          }
        ),
        ("narrower", { scene.pane.window?.setContentSize(NSSize(width: 520, height: 640)) }),
      ])
  }

  private static func failingHook(in directory: URL) throws {
    let hook = directory.appendingPathComponent(".git/hooks/pre-commit")
    try Data("#!/bin/sh\necho 'pre-commit: lint に失敗しました' >&2\nexit 1\n".utf8).write(to: hook)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
  }
}
