import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 行の装備の flow（fixture は gallery と同じ `EditorCodeFixtures`）。印が git の状態と編集に追従する過程——
/// 開く（3 種の印）→ 行頭に 1 行挿す（追加の印が増える）→ `git add`（印が消える）→ 作業ツリーを書き戻す
/// （index との差が戻り、印が戻る）——と、タブで書かれた文書（タブの幅と、長い行の続きの段の字下げ）を撮る。印の flow の
/// 面の幅は、ミニマップ（印を載せる）が出る幅。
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
        // タブ 1 つ = 検出した単位（4 桁）。8 行目の長い行は折り返し、続きの段は行頭のタブの幅だけ字下げする（行番号は 1 段目だけ）
        ("tabs", {}),
        (
          "translucent",
          {  // 透過設定: 地は本体ごと 1 層の veil（行番号の列も同じ濃度）。本文は列の下をくぐらない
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
          {  // 先頭に 1 行挿す → 追加の印が 1 行目に増え、他の印は 1 行下へ
            document.surface.responder.perform(Selector(("insertText:")), with: "// 行の装備\n")
            XCTAssertTrue(document.waitUntilCaughtUp(), "印が編集に追従する")
          }
        ),
        (
          "staged",
          {  // 端末での git add に相当 → index が本文と同じになり印が消える
            try? document.save()
            git(["add", "LineIndex.swift"])
            pumpMain(until: { document.hunks.isEmpty }, "git add で印が消える")
            XCTAssertTrue(document.waitUntilCaughtUp())
          }
        ),
        (
          "reverted_in_index",
          {  // index を元のコミットへ戻す → 本文との差が戻り印が戻る
            git(["reset", "-q", "HEAD", "--", "LineIndex.swift"])
            pumpMain(until: { !document.hunks.isEmpty }, "index が変われば印が戻る")
            XCTAssertTrue(document.waitUntilCaughtUp())
          }
        ),
      ])
  }
}
