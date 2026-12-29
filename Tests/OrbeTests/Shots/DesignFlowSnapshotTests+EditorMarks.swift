import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension DesignFlowSnapshotTests {
  func testEditorDecor() throws {
    let scene = try codeScene()
    defer { scene.cleanup() }
    let go = try scene.group.editor.open(
      scene.directory.appendingPathComponent("main.go"), as: .pinned)
    let pane = scene.pane
    pumpMain(
      until: { scene.isReady && go.baseline != nil && go.waitUntilCaughtUp(timeout: 0) },
      "index 版が届き、裏の仕事が追いつく")
    try hostedFlow(
      "editor_decor", scene.pane,
      steps: [
        ("tabs", {}),
        (
          "translucent",
          {
            pane.configure(
              translucency: ChromeTranslucency(
                effectiveOpacity: 0.6, translucent: true, blur: false),
              localization: LocalizationStore(language: .systemDefault),
              fontResolver: ChromeFontResolver(), sidebar: pane.sidebar)
          }
        ),
      ])
  }

  func testEditorMarks() throws {
    let scene = try codeScene()
    defer { scene.cleanup() }
    let document = scene.document
    pumpMain(until: { scene.isReady }, "index 版が届く")
    let opened = document.hunks
    XCTAssertFalse(opened.isEmpty, "fixture の編集が効いている")
    let git = { (args: [String]) in _ = GitRunner.shared.runSync(args, cwd: scene.directory.path) }
    try flow(
      "editor_marks", size: NSSize(width: 1200, height: 480), render: { scene.view },
      steps: [
        ("open", {}),
        (
          "line_inserted",
          {
            document.surface.placeView.perform(Selector(("insertText:")), with: "// 行の装備\n")
            XCTAssertTrue(document.waitUntilCaughtUp(), "印が編集に追従する")
          }
        ),
        (
          "staged",
          {
            try? document.save()
            git(["add", "LineIndex.swift"])
            pumpMain(until: { document.hunks.isEmpty }, "git add で印が消える")
            XCTAssertTrue(document.waitUntilCaughtUp())
          }
        ),
        (
          "reverted_in_index",
          {
            git(["reset", "-q", "HEAD", "--", "LineIndex.swift"])
            pumpMain(until: { !document.hunks.isEmpty }, "index が変われば印が戻る")
            XCTAssertTrue(document.waitUntilCaughtUp())
          }
        ),
      ])
  }
}
