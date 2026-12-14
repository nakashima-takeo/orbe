import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `OrbeWindow` + `PaletteCard` 上で、ACP アダプタ詳細面（`⇥`/`←`/無修飾 `⌫` 誤削除抑止・
/// 削除行 `↵` 実行・`↑`/`↓`/`⌘↑`/`⌘↓` 端到達スクロール要求）および 3 段目カスタムコマンド編集
/// （`CommandTextField` の `←`/`⌫`/`↵`/`⇥`/`Esc`）がカード器と衝突せず配送されることを守る。
///
/// 壊れると何が起きるか: 詳細面の無修飾 `⌫` で管理導入アダプタが誤削除される、
/// 詳細面で上下・`⌘↑`/`⌘↓` の端到達スクロールが動かない、カスタムコマンド編集欄で `←`/`⌫` が
/// カード器に奪われてキャレット移動・文字削除できない、`⇥` でスコープ切替が起きない、
/// または `Esc` が 1 段戻りではなくパレット全体を閉じてしまう。
@MainActor
final class HarnessAdaptersPaletteCardKeyTests: PaletteCardWindowTestCase {
  private let kReturn: UInt16 = 36
  private let kTab: UInt16 = 48
  private let kBackspace: UInt16 = 51
  private let kEsc: UInt16 = 53
  private let kLeft: UInt16 = 123
  private let kDown: UInt16 = 125
  private let kUp: UInt16 = 126

  private struct CardFixture {
    let store: HarnessConfigStore
    let resolver: HarnessAdapterResolver
    let coordinator: HarnessAdapterCoordinator
    let settings: SettingsPaletteModel
    let window: NSWindow
  }

  private func makeCardFixture(seedKind: HarnessAgentKind) throws -> CardFixture {
    let rootDir = TestScratch.caseDir.appendingPathComponent(
      "card-adp-\(UUID().uuidString)", isDirectory: true)
    let adaptersDir = rootDir.appendingPathComponent("adapters", isDirectory: true)
    let pathDir = rootDir.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: adaptersDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)
    _ = try HarnessAdapterTestSupport.seedManagedBinary(
      in: adaptersDir, seed: .init(kind: seedKind, version: "1.0.0"))

    let store = HarnessConfigStore.open()
    let manager = HarnessAdapterTestSupport.makeTestAdapterManager(
      adaptersFolder: { adaptersDir }, pathProvider: { pathDir.path })
    let coord = HarnessAdapterCoordinator(manager: manager)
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
    let window = mount(settings.render)
    return CardFixture(
      store: store, resolver: resolver, coordinator: coord, settings: settings, window: window)
  }

  /// 実 `NSEvent` で詳細面の `⇥`/`←`/無修飾 `⌫` 非破壊＋削除行 `↵`、および 3 段目
  /// `CommandTextField`（`MessageTextView`）での文字削除・キャレット移動・スコープ切替・
  /// 確定保存・`Esc` 1 段戻りがカード器と衝突しないことを検証する。
  func testDetailAndEditorKeyRoutingOnCard() throws {
    let fx = try makeCardFixture(seedKind: .codex)
    defer { fx.store.close() }
    let settings = fx.settings
    let window = fx.window
    let coord = fx.coordinator

    var dismissed = false
    settings.onDismiss = { dismissed = true }
    settings.openHarnessAdapters(focusing: .claude)
    flush(window)

    let ctrl = try XCTUnwrap(settings.activeSubpalette as? HarnessAdaptersSubpaletteController)

    // 1. 詳細面: 実 Tab で .codex へ切替し、無修飾 ⌫ で uninstall が誤発火しないことを検証。
    send(kTab, "\t", to: window)
    XCTAssertEqual(ctrl.page, .detail(.codex))
    send(kBackspace, "\u{7F}", to: window)
    nextTurn()
    XCTAssertFalse(coord.isOperationActive(for: .codex), "詳細面の無修飾 ⌫ で削除を発火しない")
    XCTAssertNil(coord.noticeByKind[.codex])
    XCTAssertNotEqual(
      fx.resolver.inspect(for: .codex, settings: EffectiveSettings(.init())).managedState,
      .notInstalled, "詳細面の無修飾 ⌫ で管理導入バイナリが消えない")

    // 2. 3 段目カスタムコマンド編集: MessageTextView で ⌫ 文字削除・← キャレット・Tab 切替・↵ 保存・Esc 1 段戻り。
    settings.render.selected = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .editCustomCommand))
    send(kReturn, "\r", to: window)
    flush(window)
    XCTAssertEqual(ctrl.page, .customCommand(.codex))
    pumpMain(until: { window.firstResponder is MessageTextView }, "CommandTextField が焦点を得る")
    let textView = try XCTUnwrap(window.firstResponder as? MessageTextView)

    send(0, "a", to: window)
    send(11, "b", to: window)
    send(kBackspace, "\u{7F}", to: window)
    XCTAssertEqual(textView.string, "a", "編集欄では ⌫ が文字削除として保護される")
    XCTAssertEqual(ctrl.page, .customCommand(.codex))
    send(11, "b", to: window)
    send(kLeft, "\u{F702}", to: window)
    XCTAssertEqual(textView.selectedRange().location, 1, "編集欄では ← がキャレット移動へ届く")
    XCTAssertEqual(ctrl.page, .customCommand(.codex), "← で詳細へ戻らない")

    send(kReturn, "\r", to: window)
    XCTAssertEqual(settings.values.global[SettingKeys.harnessAdapterCommand(for: .codex)], "ab")

    send(kTab, "\t", to: window)
    XCTAssertEqual(ctrl.commandEditor?.activeScope, .workspace, "Tab でスコープ切替")

    send(kEsc, "\u{1B}", to: window)
    XCTAssertEqual(ctrl.page, .detail(.codex), "Esc で詳細へ 1 段戻る")
    XCTAssertFalse(dismissed, "3 段目 Esc でパレット全体を閉じない")

    // 3. 対の検証: 詳細面の「管理導入を削除」行での実 Enter でのみ uninstall が実行され、← で一覧へ戻る。
    settings.render.selected = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .uninstall))
    send(kReturn, "\r", to: window)
    pumpMain(
      until: {
        !coord.isOperationActive(for: .codex) && coord.noticeByKind[.codex] == .uninstalled
      },
      "削除行 Enter で管理導入が削除される")
    XCTAssertEqual(
      fx.resolver.inspect(for: .codex, settings: EffectiveSettings(.init())).managedState,
      .notInstalled)

    send(kLeft, "\u{F702}", to: window)
    XCTAssertEqual(ctrl.page, .list)
  }

  /// CLI 詳細面（`rows`＋`customBody` 併存・`customBodyFocusesCard == true`）で、
  /// 実 `NSEvent` の `↑`/`↓` 端到達と `⌘↑`/`⌘↓` が `scrollEdgeRequest` を発火することを守る。
  func testDetailPageArrowsAndCommandArrowsFireScrollEdgeRequests() throws {
    let fx = try makeCardFixture(seedKind: .claude)
    defer { fx.store.close() }
    let settings = fx.settings
    let window = fx.window

    settings.openHarnessAdapters(focusing: .claude)
    flush(window)

    let first = try XCTUnwrap(settings.render.firstEnabledRowIndex)
    let last = try XCTUnwrap(settings.render.lastEnabledRowIndex)
    XCTAssertNotNil(settings.render.customBody)
    XCTAssertTrue(settings.render.customBodyFocusesCard)
    XCTAssertGreaterThan(last, first, "前提: 複数有効行がある")
    XCTAssertEqual(settings.render.selected, first)

    // 先頭有効行から実 ↑ でラップせず上端到達スクロール要求が発火。
    send(kUp, "\u{F700}", to: window)
    XCTAssertEqual(settings.render.selected, first)
    XCTAssertEqual(settings.render.scrollEdgeRequest?.edge, .top)

    // 実 ⌘↓ で末尾有効行へジャンプし下端到達スクロール要求が発火。
    send(kDown, "\u{F701}", [.command], to: window)
    XCTAssertEqual(settings.render.selected, last)
    XCTAssertEqual(settings.render.scrollEdgeRequest?.edge, .bottom)
    let cmdBottomToken = settings.render.scrollEdgeRequest?.token

    // 末尾有効行から実 ↓ でラップせず再度下端到達スクロール要求が更新される。
    send(kDown, "\u{F701}", to: window)
    XCTAssertEqual(settings.render.selected, last)
    XCTAssertEqual(settings.render.scrollEdgeRequest?.edge, .bottom)
    XCTAssertNotEqual(settings.render.scrollEdgeRequest?.token, cmdBottomToken)

    // 実 ⌘↑ で先頭有効行へジャンプし上端到達スクロール要求が発火。
    send(kUp, "\u{F700}", [.command], to: window)
    XCTAssertEqual(settings.render.selected, first)
    XCTAssertEqual(settings.render.scrollEdgeRequest?.edge, .top)
  }
}
