import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class HarnessAdaptersPaletteCardKeyTests: PaletteCardWindowTestCase {
  private let kReturn: UInt16 = 36
  private let kTab: UInt16 = 48
  private let kBackspace: UInt16 = 51
  private let kEsc: UInt16 = 53
  private let kLeft: UInt16 = 123
  private let kRight: UInt16 = 124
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
      repositoryTarget: nil,
      adapterResolver: resolver, adapterCoordinator: coord)
    let settings = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja), harnessContext: ctx)
    let window = mount(settings.render)
    return CardFixture(
      store: store, resolver: resolver, coordinator: coord, settings: settings, window: window)
  }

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

    send(kTab, "\t", to: window)
    XCTAssertEqual(ctrl.page, .detail(.codex))
    send(kBackspace, "\u{7F}", to: window)
    nextTurn()
    XCTAssertFalse(coord.isOperationActive(for: .codex), "詳細面の無修飾 ⌫ で削除を発火しない")
    XCTAssertNil(coord.noticeByKind[.codex])
    XCTAssertNotEqual(
      fx.resolver.inspect(
        for: .codex, settings: EffectiveSettings(.init()), installingKinds: []
      ).managedState,
      .notInstalled, "詳細面の無修飾 ⌫ で管理導入バイナリが消えない")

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

    settings.render.selected = try XCTUnwrap(ctrl.detailRows.firstIndex(of: .uninstall))
    send(kReturn, "\r", to: window)
    pumpMain(
      until: {
        !coord.isOperationActive(for: .codex)
          && coord.noticeByKind[.codex] == .uninstalled(autoRetried: false)
      },
      "削除行 Enter で管理導入が削除される")
    XCTAssertEqual(
      fx.resolver.inspect(
        for: .codex, settings: EffectiveSettings(.init()), installingKinds: []
      ).managedState,
      .notInstalled)

    send(kLeft, "\u{F702}", to: window)
    XCTAssertEqual(ctrl.page, .list)
  }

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
    XCTAssertFalse(settings.render.isCustomBodyOnly)
    XCTAssertFalse(settings.render.customBodyFocusesCard, "併存面は手動 customBodyFocusesCard 不要")
    XCTAssertGreaterThan(last, first, "前提: 複数有効行がある")
    XCTAssertEqual(settings.render.selected, first)
    XCTAssertEqual(settings.render.scrollEdgeRequest?.edge, .top, "詳細遷移直後は上端復帰要求")

    let initialTopToken = settings.render.scrollEdgeRequest?.token
    send(kUp, "\u{F700}", to: window)
    XCTAssertEqual(settings.render.selected, first)
    XCTAssertEqual(settings.render.scrollEdgeRequest?.edge, .top)
    XCTAssertNotEqual(settings.render.scrollEdgeRequest?.token, initialTopToken)

    settings.render.selected = last
    flush(window)
    XCTAssertNil(settings.render.scrollEdgeRequest)
    send(kDown, "\u{F701}", to: window)
    XCTAssertEqual(settings.render.selected, last)
    XCTAssertEqual(settings.render.scrollEdgeRequest?.edge, .customBodyTop)

    send(kDown, "\u{F701}", to: window)
    XCTAssertEqual(settings.render.selected, last)
    XCTAssertEqual(settings.render.scrollEdgeRequest?.edge, .bottom)
    let firstBottomToken = settings.render.scrollEdgeRequest?.token

    send(kDown, "\u{F701}", to: window)
    XCTAssertEqual(settings.render.scrollEdgeRequest?.edge, .bottom)
    XCTAssertNotEqual(settings.render.scrollEdgeRequest?.token, firstBottomToken)

    send(kUp, "\u{F700}", to: window)
    XCTAssertEqual(settings.render.selected, last)
    XCTAssertEqual(settings.render.scrollEdgeRequest?.edge, .customBodyTop)

    send(kUp, "\u{F700}", to: window)
    XCTAssertEqual(settings.render.selected, last)
    XCTAssertNil(settings.render.scrollEdgeRequest)

    send(kDown, "\u{F701}", [.command], to: window)
    XCTAssertEqual(settings.render.selected, last)
    XCTAssertEqual(settings.render.scrollEdgeRequest?.edge, .bottom)

    send(kUp, "\u{F700}", [.command], to: window)
    XCTAssertEqual(settings.render.selected, first)
    XCTAssertEqual(settings.render.scrollEdgeRequest?.edge, .top)
  }

  func testCombinedCardWithoutManualFocusFlagRoutesKeysAndAllDisabledScroll() throws {
    let model = PaletteModel()
    model.fieldVisible = false
    model.breadcrumb = "‹ テスト併存面"
    model.rows = [
      .init(label: "row-1", enabled: true),
      .init(label: "row-2", enabled: true),
    ]
    model.customBody = AnyView(Color.clear.frame(height: 240))
    model.place(0)
    var events: [String] = []
    model.onUp = { model.move(-1) }
    model.onDown = { model.move(1) }
    model.onJumpTop = { model.jump(-1) }
    model.onJumpBottom = { model.jump(1) }
    model.onActivate = { events.append("activate") }
    model.onLeft = { events.append("left") }
    model.onRight = {
      events.append("right")
      return true
    }

    let window = mount(model)
    model.focus()
    flush(window)

    XCTAssertFalse(model.isCustomBodyOnly)
    XCTAssertFalse(model.customBodyFocusesCard)

    send(kRight, "\u{F703}", to: window)
    send(kReturn, "\r", to: window)
    send(kLeft, "\u{F702}", to: window)
    XCTAssertEqual(events, ["right", "activate", "left"], "手動 customBodyFocusesCard なしでキー捕捉する")

    send(kDown, "\u{F701}", to: window)
    XCTAssertEqual(model.selected, 1)
    send(kUp, "\u{F700}", to: window)
    XCTAssertEqual(model.selected, 0)

    model.rows = [
      .init(label: "err-banner", enabled: false, failure: true),
      .init(label: "info-only", enabled: false),
    ]
    model.clearScrollEdgeRequest()
    flush(window)

    send(kDown, "\u{F701}", to: window)
    XCTAssertEqual(model.scrollEdgeRequest?.edge, .customBodyTop)
    send(kDown, "\u{F701}", to: window)
    XCTAssertEqual(model.scrollEdgeRequest?.edge, .bottom)
    send(kUp, "\u{F700}", to: window)
    XCTAssertEqual(model.scrollEdgeRequest?.edge, .customBodyTop)
    send(kUp, "\u{F700}", to: window)
    XCTAssertEqual(model.scrollEdgeRequest?.edge, .top)
    send(kDown, "\u{F701}", [.command], to: window)
    XCTAssertEqual(model.scrollEdgeRequest?.edge, .bottom)
    send(kUp, "\u{F700}", [.command], to: window)
    XCTAssertEqual(model.scrollEdgeRequest?.edge, .top)
  }
}
