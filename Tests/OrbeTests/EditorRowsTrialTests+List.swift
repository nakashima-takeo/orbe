import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 試しの場の一覧の型（→ `EditorRowsTrialTests`）。
extension EditorRowsTrialTests {
  /// 一覧の型（`ORBE_EDITOR_ROWS_MODE=list`）: diff の fixture（`EditorDiffFixtures`）のリポジトリの Changes の画面に、先頭に
  /// 試しの絵の区画を置いた一覧の差分の並びを pane ごと窓に出し、`ORBE_EDITOR_ROWS_SECONDS` 秒（既定 180）前面に置く。
  /// 見るのは、スクロールの手触り（速く・はじいて・端で弾ませる）・見出しの留まりと押し出し・見出しのトグル・区画をまたぐ
  /// 押下とキーの行き先と選択・作業ツリーの区画での編集と日本語入力と ⌘S の保存・窓の幅を変えたときのインラインと並列の
  /// 切り替えと境のドラッグ。
  func list() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try EditorDiffFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    let pane = scene.pane
    let window = OrbeWindow(
      contentRect: NSRect(x: 120, y: 120, width: 1200, height: 800),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "一覧の試しの場"
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = pane
    pane.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    defer { window.orderOut(nil) }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    pumpMain(until: { pane.tree.status != nil }, "git の状態が届く")
    let list = try scene.openList()
    pane.layoutSubtreeIfNeeded()
    window.makeFirstResponder(list.stack.responder)
    runShownWindow(for: Double(environment["ORBE_EDITOR_ROWS_SECONDS"] ?? "") ?? 180)
  }
}
