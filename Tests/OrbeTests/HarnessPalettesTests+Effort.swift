import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPalettesTests {
  func testModelPopoverChangesTheDefaultEffortOfTheSelectedModelFromTheKeyboard() throws {
    let env = try makeLivePaletteWindow("ws-effort")
    let (wc, window) = (env.wc, env.window)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let configStore = wc.harnessRuntime.configStore
    wc.harnessRuntime.effortCatalog.recordFetched(
      [
        "fake-large": HarnessEffortCandidates(
          options: HarnessEffortScene.claudeEfforts, recommended: "medium")
      ], for: .claude, startedAt: .now)
    wc.showHarnessModelPalette(for: env.tab)
    let palette = try XCTUnwrap(wc.model.harnessModelPalette)
    let search = try awaitSearchField(in: env)

    XCTAssertEqual(selectedLabel(palette), "fake-small")
    send(Key.right, "\u{F703}", to: window)
    XCTAssertNil(palette.effortEditor, "effort を変えられないモデルでは一覧を開かない")

    for character in "large" { send(0, String(character), to: window) }
    XCTAssertEqual(selectedLabel(palette), "fake-large")
    search.setSelectedRange(NSRange(location: 4, length: 0))
    send(Key.right, "\u{F703}", to: window)
    XCTAssertNil(palette.effortEditor)
    XCTAssertEqual(search.selectedRange().location, 5, "検索語の途中ではカーソルを動かす")

    send(Key.right, "\u{F703}", to: window)
    XCTAssertNotNil(palette.effortEditor)
    send(Key.down, "\u{F701}", to: window)
    send(Key.enter, "\r", to: window)
    XCTAssertEqual(configStore.defaultEffort(kind: .claude, model: "fake-large"), "low")
    XCTAssertNil(palette.effortEditor)
    XCTAssertEqual(palette.query, "large")
    XCTAssertEqual(selectedLabel(palette), "fake-large", "保存すると同じ行へ戻る")

    for (keyCode, characters) in [(Key.left, "\u{F702}"), (Key.escape, "\u{1B}")] {
      _ = try awaitSearchField(in: env)
      send(Key.right, "\u{F703}", to: window)
      XCTAssertNotNil(palette.effortEditor)
      send(Key.down, "\u{F701}", to: window)
      send(keyCode, characters, to: window)
      XCTAssertNil(palette.effortEditor)
      XCTAssertEqual(configStore.defaultEffort(kind: .claude, model: "fake-large"), "low")
    }

    _ = try awaitSearchField(in: env)
    send(Key.right, "\u{F703}", to: window)
    send(Key.up, "\u{F700}", to: window)
    send(Key.enter, "\r", to: window)
    XCTAssertNil(configStore.defaultEffort(kind: .claude, model: "fake-large"), "未設定へ戻せる")
    XCTAssertEqual(env.hub.sessionSnapshot(id: "s1")?.model, "fake-small", "会話のモデルは変えない")
  }

  func testConversationEffortPopoverStaysOpenOnlyWhenTheChangeIsRefused() throws {
    let scene = try HarnessEffortScene()
    var results: [HarnessSetEffortResult] = [.rejected("CLI\u{202E}が拒否"), .changed]
    var applied: [String] = []
    let palette = scene.makeConversationPalette(
      applyEffort: .sync {
        applied.append($0)
        return results.removeFirst()
      })
    var dismissed = 0
    palette.onDismiss = { dismissed += 1 }
    let row = try XCTUnwrap(palette.content.rows.first { $0.value == "low" })

    palette.tap(row.id)
    XCTAssertEqual(palette.statusBand, .failure("CLIが拒否"))
    XCTAssertEqual(dismissed, 0)
    palette.activate()
    XCTAssertEqual(applied, ["low", "low"], "拒否された行をそのまま選び直せる")
    XCTAssertEqual(dismissed, 1)

    let blocked = scene.makeConversationPalette(
      blocker: .modelSwitching,
      applyEffort: .sync {
        applied.append($0)
        return .changed
      })
    blocked.tap(row.id)
    XCTAssertEqual(blocked.isEnabled, false)
    XCTAssertEqual(applied.count, 2)
  }

  func testLiveConversationEffortIsChangedFromTheListAndRestoredFromTheModelList() throws {
    let env = try makeLivePaletteWindow(
      "ws-live-effort",
      launcher: Support.fakeLauncher(defaultArgs: [
        "--efforts-json", HarnessEffortTestCase.bothModels,
        "--cli-effort", HarnessEffortTestCase.cliSetting,
      ]))
    let (wc, stream, hub) = (env.wc, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    func openList() throws -> HarnessEffortPaletteModel {
      stream.openEffortPalette()
      return try XCTUnwrap(wc.model.harnessEffortPalette)
    }
    func awaitClosed(_ reason: String) {
      pumpMain(until: { wc.model.overlay == .none }, timeout: Support.timeout, reason)
    }
    func select(_ effort: String) throws {
      let palette = try openList()
      palette.tap(try XCTUnwrap(palette.content.rows.first { $0.value == effort }).id)
      awaitClosed("確定で閉じる")
    }

    try select("low")
    XCTAssertEqual(stream.displayedEffort, .value("low"))
    stream.openModelPalette()
    try XCTUnwrap(wc.model.harnessModelPalette).tap("claude/option/fake-small")
    awaitClosed("現在モデルの確定で閉じる")
    XCTAssertEqual(stream.displayedEffort, .value(HarnessEffortTestCase.cliSetting))

    hub.submitHuman("!hang")
    pumpMain(until: { hub.rootSession.turn != nil }, timeout: Support.timeout, "ターンの開始")
    try select("medium")
    XCTAssertEqual(stream.displayedEffort, .nextTurn("medium"))
    XCTAssertEqual(try openList().content.rows.first(where: \.isCurrent)?.value, "medium")

    _ = hub.interrupt()
    hub.submitHuman("!permission confirm")
    let confirmation = try Support.waitForPermission(in: hub, title: "confirm")
    awaitClosed("確認待ちになると閉じる")
    try hub.answer(inquiryId: confirmation.id, with: .permission(optionId: "allow"))
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout, "ターンの完了")

    _ = try openList()
    env.body.binding = .failed("exited")
    XCTAssertEqual(wc.model.overlay, .none, "接続が切れると閉じる")
  }

  func testConversationEffortListMarksTheDefaultAndTheRecommendedValue() throws {
    let scene = try HarnessEffortScene()
    let marked = L10n.string(.harnessEffortDefault, .ja)
    let recommended = L10n.string(.harnessEffortRecommended, .ja)
    func notes(_ palette: HarnessEffortPaletteModel) -> [String: String] {
      palette.content.rows.reduce(into: [:]) { $0[$1.label] = $1.note }
    }

    XCTAssertEqual(
      notes(scene.makeConversationPalette()), ["high": marked, "medium": recommended])

    try scene.configStore.setDefaultEffort("medium", kind: .claude, model: "opus")
    XCTAssertEqual(
      notes(scene.makeConversationPalette()), ["medium": marked], "既定と推奨の両方に当たる値は「既定」だけにする")

    try scene.configStore.setDefaultEffort(nil, kind: .claude, model: "opus")
    let unset = scene.makeConversationPalette()
    XCTAssertEqual(notes(unset), ["medium": recommended], "CLI の設定の値が届くまで「既定」を付けない")
    pumpMain(until: { notes(unset).count == 2 }, "CLI の設定の値の取得")
    XCTAssertEqual(notes(unset), ["xhigh": marked, "medium": recommended])
  }

  func testEffortRefusedByTheCLIStaysSelected() throws {
    let scene = try HarnessEffortScene()
    var blocker: HarnessEffortChangeBlocker?
    var applied: [String] = []
    weak var opened: HarnessEffortPaletteModel?
    let palette = scene.makeConversationPalette(
      blocker: blocker,
      applyEffort: .async {
        applied.append($0)
        blocker = .effortChanging
        opened?.sync()
        blocker = nil
        return .rejected("CLI が拒否")
      })
    opened = palette
    palette.tap(try XCTUnwrap(palette.content.rows.first { $0.value == "low" }).id)
    pumpMain(until: { palette.statusBand == .failure("CLI が拒否") }, "拒否の表示")

    palette.activate()
    pumpMain(until: { applied.count == 2 && !palette.isSubmitting }, "再送信")
    XCTAssertEqual(applied, ["low", "low"])
  }

  func testEffortListsFetchTheRecommendationOfAModelKnownOnlyFromTheConnection() throws {
    func makeScene() throws -> HarnessEffortScene {
      let scene = try HarnessEffortScene()
      let effort = HarnessReportedEffort([
        HarnessACPConfigOption(
          id: "effort", name: "effort", category: "thought_level", currentValue: "high",
          options: ["low", "medium", "high"].map { HarnessACPSelectOption(value: $0, name: $0) })
      ])
      scene.catalog.record(
        .reported(kind: .claude, model: "fable", effort: effort, connectedAt: .now))
      scene.report(model: "fable", effort: "high")
      let fetched = HarnessEffortCandidates(
        options: HarnessEffortScene.claudeEfforts, recommended: "medium")
      scene.provider.outcomes.set([
        .claude: .fetched(
          choice: HarnessModelChoice(configId: "model", currentValue: "opus", options: []),
          origin: .acp, efforts: ["fable": fetched])
      ])
      return scene
    }
    func verify(_ name: String, _ content: @escaping () -> HarnessEffortListContent?) {
      let recommended = {
        content()?.rows.first { $0.note == L10n.string(.harnessEffortRecommended, .ja) }?.value
      }
      XCTAssertEqual(content()?.rows.contains { $0.value == "low" }, true, "\(name): 取得を待たずに選べる")
      XCTAssertNil(recommended(), name)
      pumpMain(until: { recommended() == "medium" }, "\(name): 推奨値の取得")
    }

    let models = try makeScene().makePalette()
    try openEfforts(of: "fable", in: models)
    verify("既定の effort") { models.effortEditor?.content }
    let conversation = try makeScene().makeConversationPalette()
    verify("この会話の effort") { conversation.content }
  }

  func testEffortsOfAModelWithoutEffortCanBeFetchedAgainAfterTheAdapterIsReplaced() throws {
    let haiku = "claude-haiku-4-5-20251001"
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let scene = try HarnessEffortScene(conversationStore: store)
    let latest = HarnessEffortCandidates(
      options: HarnessEffortScene.claudeEfforts, recommended: nil)
    scene.provider.outcomes.set([
      .claude: .fetched(
        choice: HarnessModelChoice(configId: "model", currentValue: "opus", options: []),
        origin: .acp, efforts: [haiku: latest])
    ])

    scene.probeStore.invalidateAdapterConfiguration(for: .claude)

    let catalogs = [
      ("入れ替えの直後", scene.catalog), ("DB の読み直し後", HarnessEffortCatalog(store: store)),
    ]
    for (name, catalog) in catalogs {
      scene.probeStore.effortCatalog = catalog
      let palette = scene.makePalette()
      palette.tapEfforts(of: "claude/option/\(haiku)")
      XCTAssertNotNil(palette.effortEditor, name)
      pumpMain(
        until: { palette.effortEditor?.content.rows.contains { $0.value == "low" } == true },
        "\(name): 候補の取得")
    }
  }

  func testAutomaticSelectionPrefersRowsThatCanBeConfirmed() throws {
    let scene = try HarnessEffortScene()
    let haiku = "claude-haiku-4-5-20251001"
    scene.state = HarnessModelTargetState(
      currentKind: .claude, currentModel: haiku, modelSwitchBlocker: .turnActive,
      parentHandoffBlocker: .turnActive)
    let palette = scene.makePalette()
    XCTAssertNil(palette.selectedId, "今のモデルの effort を変えられなければ、切替不可の間は選択を置かない")

    scene.state = HarnessModelTargetState(
      currentKind: .claude, currentModel: haiku, modelSwitchBlocker: nil,
      parentHandoffBlocker: nil)
    palette.sync()
    XCTAssertEqual(palette.selectedId, "claude/option/\(haiku)", "解除で今のモデルへ戻る")

    scene.state = HarnessModelTargetState(
      currentKind: .codex, currentModel: "gpt-6.3-astra", modelSwitchBlocker: nil,
      parentHandoffBlocker: .activeChildrenOrWaits)
    palette.sync()
    palette.query = "u"
    XCTAssertEqual(
      palette.selectedId, "codex/option/gpt-5.6-luna", "effort だけ変えられる行より、切り替えられる行を先に選ぶ")
  }

  func testResultOfAnEarlierSwitchKeepsTheDefaultEffortListOpen() throws {
    let palette = try HarnessEffortScene().makePalette()
    var dismissed = 0
    palette.onDismiss = { dismissed += 1 }
    try openEfforts(of: "opus", in: palette)

    palette.applyExternalResult(.switched(kind: .codex, model: nil))
    XCTAssertEqual(dismissed, 0)
    XCTAssertNotNil(palette.effortEditor)

    palette.closeEfforts()
    palette.applyExternalResult(.switched(kind: .codex, model: nil))
    XCTAssertEqual(dismissed, 1)
  }

  func testRowUnderThePointerIsNotSelectedWhenTheEffortListCloses() throws {
    let palette = try HarnessEffortScene().makePalette()
    try openEfforts(of: "opus", in: palette)
    palette.modality = .pointer

    palette.closeEfforts()
    palette.hover("claude/option/sonnet")

    XCTAssertEqual(palette.selectedId, "claude/option/opus")
  }

  func testEffortOfAnotherRowDoesNotMoveTheSelectionWhileSwitching() throws {
    let palette = try HarnessEffortScene().makePalette()
    palette.tap("claude/option/sonnet")
    XCTAssertTrue(palette.isSubmitting)

    palette.tapEfforts(of: "claude/option/opus")

    XCTAssertEqual(palette.selectedId, "claude/option/sonnet")
    XCTAssertNil(palette.effortEditor)
  }

  func testDefaultEffortIsEditableForUnconnectedModelsAndWhileSwitchingIsBlocked() throws {
    let scene = try HarnessEffortScene()
    let known = HarnessModelChoice(
      configId: "model", currentValue: "opus",
      options: ["opus", "fable"].map { HarnessACPSelectOption(value: $0, name: $0) })
    scene.probeStore.liveModelChoice = { _ in known }
    scene.probeStore.cachedModelChoice = { _ in known }
    let fetched = HarnessEffortCandidates(
      options: HarnessEffortScene.claudeEfforts, recommended: nil)
    scene.provider.outcomes.set([
      .claude: .fetched(
        choice: HarnessModelChoice(configId: "model", currentValue: "opus", options: []),
        origin: .acp, efforts: ["fable": fetched])
    ])
    scene.state = HarnessModelTargetState(
      currentKind: .claude, currentModel: "opus", modelSwitchBlocker: .turnActive,
      parentHandoffBlocker: .turnActive)
    let palette = scene.makePalette()

    XCTAssertEqual(selectedLabel(palette), "opus", "切替不可の間も、effort を変えられる現在モデルを選ぶ")
    palette.move(1)
    XCTAssertEqual(selectedLabel(palette), "fable")
    palette.activate()
    XCTAssertFalse(palette.isSubmitting, "切替不可の間はモデルを切り替えない")
    palette.openEfforts()
    let findRow = { palette.effortEditor?.content.rows.first { $0.value == "max" } }
    pumpMain(until: { findRow() != nil }, "候補の取得")
    palette.tapEffort(try XCTUnwrap(findRow()).id)

    XCTAssertEqual(scene.configStore.defaultEffort(kind: .claude, model: "fable"), "max")
    XCTAssertNil(palette.effortEditor)
  }

  func testDefaultEffortListStaysOpenWithTheReasonWhenSavingFails() throws {
    let palette = try HarnessEffortScene(isConfigAvailable: false).makePalette()
    try openEfforts(of: "opus", in: palette)
    let row = try XCTUnwrap(palette.effortEditor?.content.rows.first { $0.value == "low" })

    palette.tapEffort(row.id)

    XCTAssertNotNil(palette.effortEditor?.saveError)
  }

  private func openEfforts(of model: String, in palette: HarnessModelPaletteModel) throws {
    let row = try XCTUnwrap(palette.content.rows.first { $0.label == model })
    palette.tapEfforts(of: row.id)
    XCTAssertNotNil(palette.effortEditor)
  }

  private enum Key {
    static let enter: UInt16 = 36
    static let escape: UInt16 = 53
    static let left: UInt16 = 123
    static let right: UInt16 = 124
    static let down: UInt16 = 125
    static let up: UInt16 = 126
  }

  private func selectedLabel(_ palette: HarnessModelPaletteModel) -> String? {
    palette.content.rows.first { $0.id == palette.selectedId }?.label
  }

  private func awaitSearchField(in env: LivePaletteWindow) throws -> NSTextView {
    let composer = env.stream.focusCoordinator.composerTextView
    pumpMain(
      until: {
        env.window.contentView?.layoutSubtreeIfNeeded()
        guard let field = env.window.firstResponder as? NSTextView else { return false }
        return field !== composer
      }, "検索欄へフォーカスが移る")
    return try XCTUnwrap(env.window.firstResponder as? NSTextView)
  }
}
