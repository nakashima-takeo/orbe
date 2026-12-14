import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `OrbeWindow` + `PaletteCard` 上で、ACP アダプタ詳細面（`⇥`/`←`/`⌫`）および 3 段目
/// カスタムコマンド編集（`CommandTextField` の `←`/`↵`/`⇥`/`Esc`）がカード器と衝突せず配送されることを守る。
///
/// 壊れると何が起きるか: カスタムコマンド編集欄で `←` がカード器に奪われてキャレット移動できない、
/// `⇥` でスコープ切替が起きない、または `Esc` が 1 段戻りではなくパレット全体を閉じてしまう。
@MainActor
final class HarnessAdaptersPaletteCardKeyTests: PaletteCardWindowTestCase {
  private let kReturn: UInt16 = 36
  private let kTab: UInt16 = 48
  private let kEsc: UInt16 = 53
  private let kLeft: UInt16 = 123

  /// 実 `NSEvent` で詳細面の `⇥`/`←` と、3 段目 `CommandTextField` でのキャレット移動・スコープ切替・
  /// 確定保存・`Esc` 1 段戻りがカード器と衝突しないことを検証する。
  func testDetailAndEditorKeyRoutingOnCard() throws {
    let rootDir = TestScratch.caseDir.appendingPathComponent(
      "card-adp-\(UUID().uuidString)", isDirectory: true)
    let adaptersDir = rootDir.appendingPathComponent("adapters", isDirectory: true)
    let pathDir = rootDir.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: adaptersDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)

    let store = HarnessConfigStore.open()
    defer { store.close() }
    let manager = HarnessAdapterTestSupport.makeTestAdapterManager(
      adaptersFolder: { adaptersDir }, pathProvider: { pathDir.path })
    let coord = HarnessAdapterCoordinator(manager: manager, isKindInUse: { _ in false })
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { adaptersDir }, pathProvider: { pathDir.path })
    let ctx = HarnessSettingsContext(
      configStore: store, workspaceId: UUID(), workspaceName: "main",
      workspaceRootPath: rootDir.path, tabCwd: rootDir.path, repositoryTarget: nil,
      adapterResolver: resolver, adapterCoordinator: coord)
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja), harnessContext: ctx)

    var dismissed = false
    settings.onDismiss = { dismissed = true }
    let window = mount(settings.render)
    settings.openHarnessAdapters(focusing: .claude)
    flush(window)

    let ctrl = try XCTUnwrap(settings.activeSubpalette as? HarnessAdaptersSubpaletteController)

    // 1. 詳細面: 実 Tab で .codex へ切替。
    send(kTab, "\t", to: window)
    XCTAssertEqual(ctrl.page, .detail(.codex))

    // 2. 3 段目カスタムコマンド編集: CommandTextField へ文字入力し、← はキャレット移動・Tab はスコープ切替・
    //    Enter は確定保存・Esc はパレット閉鎖せず詳細へ 1 段戻る。
    settings.render.selected = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .editCustomCommand))
    send(kReturn, "\r", to: window)
    flush(window)
    XCTAssertEqual(ctrl.page, .customCommand(.codex))
    pumpMain(until: { window.firstResponder is NSTextView }, "CommandTextField が焦点を得る")
    let textView = try XCTUnwrap(window.firstResponder as? NSTextView)

    send(0, "a", to: window)
    send(11, "b", to: window)
    send(kLeft, "\u{F702}", to: window)
    XCTAssertEqual(textView.selectedRange().location, 1, "編集欄では ← がキャレット移動へ届く")
    XCTAssertEqual(ctrl.page, .customCommand(.codex), "← で詳細へ戻らない")

    send(kReturn, "\r", to: window)
    XCTAssertEqual(settings.values.globalHarnessAdapterCommand(for: .codex), "ab")

    send(kTab, "\t", to: window)
    XCTAssertEqual(ctrl.commandEditor?.activeScope, .workspace, "Tab でスコープ切替")

    send(kEsc, "\u{1B}", to: window)
    XCTAssertEqual(ctrl.page, .detail(.codex), "Esc で詳細へ 1 段戻る")
    XCTAssertFalse(dismissed, "3 段目 Esc でパレット全体を閉じない")

    // 3. 詳細面から ← で一覧へ戻る。
    send(kLeft, "\u{F702}", to: window)
    XCTAssertEqual(ctrl.page, .list)
  }
}
