import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessComposerAndInterruptTests {
  func testParseModelCommandSplitsOpenPaletteAndSetModel() {
    typealias Parser = HarnessSlashCommandParser
    XCTAssertEqual(Parser.parseModelCommand("/model"), .openPalette)
    XCTAssertEqual(Parser.parseModelCommand("  /model \n"), .openPalette)
    XCTAssertEqual(Parser.parseModelCommand("/model gpt-5.4"), .setModel("gpt-5.4"))
    XCTAssertEqual(
      Parser.parseModelCommand("/model\t claude-sonnet-4-6  "), .setModel("claude-sonnet-4-6"))
    XCTAssertNil(Parser.parseModelCommand("/modelx"), "語の途中で切れる `/model` は指示ではない")
    XCTAssertNil(Parser.parseModelCommand("/review /model"))
    XCTAssertNil(Parser.parseModelCommand("model gpt-5.4"))
  }

  func testForceRestoreUnsentFirstInputKeepsSameTextAndSuppressesSlashPopup() {
    var actions = HarnessStreamActions()
    actions.loadInputHistory = { _ in ["履歴の入力"] }
    let stream = HarnessStreamModel.preview(
      screenMode: .draft(banner: nil),
      fresh: .init(
        presentation: DesignSceneFixtures.harnessDraftPresentation(
          kind: .claude, available: Set(HarnessAgentKind.allCases))),
      actions: actions)
    stream.focusCoordinator.setSimulatedFocus(.composer)
    let composer = stream.composer

    composer.replaceDraftProgrammatically("初回の依頼", discardUndo: true)
    let serial = composer.programmaticTextSerial
    composer.forceRestoreUnsentFirstInput("初回の依頼")
    XCTAssertEqual(composer.programmaticTextSerial, serial, "同じ文は入力欄へ再代入しない")
    XCTAssertEqual(composer.draft, "初回の依頼")

    composer.updateDraftFromUser("")
    XCTAssertTrue(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "履歴の入力", "前提: ↑ で履歴を呼び出している")
    composer.forceRestoreUnsentFirstInput("中断した依頼")
    XCTAssertEqual(composer.draft, "中断した依頼")
    XCTAssertGreaterThan(composer.programmaticTextSerial, serial)
    XCTAssertTrue(composer.programmaticDiscardUndo, "復元直後の取り消しで全文を消さない")
    XCTAssertNil(composer.historyIndex)
    XCTAssertFalse(
      composer.handleMoveCommand(.moveDown, hasSelection: false, isAtFirstVisualLine: true),
      "復元後の ↓ は履歴閲覧の続きとして扱わない")
    XCTAssertEqual(composer.draft, "中断した依頼")

    composer.forceRestoreUnsentFirstInput("/model")
    XCTAssertEqual(composer.draft, "/model")
    XCTAssertFalse(composer.isSlashPopupOpen, "`/` 1 語の復元では補完を開かず、再送信の Enter を奪わない")
    composer.updateDraftFromUser("/mode")
    XCTAssertTrue(composer.isSlashPopupOpen, "1 文字でも編集すれば補完が通常どおり開く")
  }

  func testDraftSubmitClearsComposerOnlyWhenConnectStarts() {
    var submitted: [String] = []
    var startsConnect = false
    var actions = HarnessStreamActions()
    actions.onSubmitFreshFirstInput = { input in
      submitted.append(input.text)
      return startsConnect
    }
    let stream = makeDraftStream(actions: actions)
    let composer = stream.composer
    composer.updateDraftFromUser("最初の依頼")
    let serial = composer.programmaticTextSerial

    stream.submitComposer()
    XCTAssertEqual(submitted, ["最初の依頼"])
    XCTAssertEqual(composer.draft, "最初の依頼", "接続を開始できなければ入力欄を消さない")
    XCTAssertEqual(composer.programmaticTextSerial, serial, "入力欄へ再代入せず取り消し履歴を保つ")

    startsConnect = true
    stream.submitComposer()
    XCTAssertEqual(submitted, ["最初の依頼", "最初の依頼"])
    XCTAssertEqual(composer.draft, "", "接続を開始できたときだけ入力欄を消す")

    composer.updateDraftFromUser("   ")
    stream.submitComposer()
    XCTAssertEqual(submitted.count, 2, "空白だけの入力は送らない")
  }

  func testDraftSlashModelAppliesModelWithoutConnecting() {
    var submitted: [String] = []
    var selectedModels: [String] = []
    var paletteOpened = 0
    var actions = HarnessStreamActions()
    actions.onSubmitFreshFirstInput = { input in
      submitted.append(input.text)
      return true
    }
    actions.onSetDraftModel = { model, kind in
      selectedModels.append("\(kind.rawValue):\(model ?? "")")
    }
    actions.onOpenModelPalette = { paletteOpened += 1 }
    let stream = makeDraftStream(actions: actions)
    let composer = stream.composer

    composer.updateDraftFromUser("/model claude-sonnet-4-6")
    stream.submitComposer()
    XCTAssertEqual(selectedModels, ["claude:claude-sonnet-4-6"])
    XCTAssertEqual(composer.draft, "")
    XCTAssertTrue(submitted.isEmpty, "`/model <id>` は初回入力として送らない")

    let spoofed = "/model claude-\u{202E}sonnet"
    composer.updateDraftFromUser(spoofed)
    stream.submitComposer()
    XCTAssertEqual(paletteOpened, 1, "Bidi 制御文字を含む ID はポップオーバーで選び直させる")
    XCTAssertEqual(composer.draft, spoofed, "形式不正では入力欄を保つ")

    composer.updateDraftFromUser("/model")
    stream.submitComposer()
    XCTAssertEqual(paletteOpened, 2)
    XCTAssertEqual(composer.draft, "")

    let unresolved = makeDraftStream(actions: actions, kind: nil)
    unresolved.composer.updateDraftFromUser("/model gpt-5.4")
    unresolved.submitComposer()
    XCTAssertEqual(paletteOpened, 3, "CLI が未解決ならモデル ID を当てる先が無いためポップオーバーを開く")
    XCTAssertEqual(unresolved.composer.draft, "/model gpt-5.4")
    XCTAssertEqual(selectedModels.count, 1)
    XCTAssertTrue(submitted.isEmpty)
  }

  func testFreshFailureDismissAndConnectingStopRouteToDraftActions() {
    var returned = 0
    var cancelled = 0
    var actions = HarnessStreamActions()
    actions.onClearConnectFailure = { returned += 1 }
    actions.onCancelFreshConnect = { cancelled += 1 }
    let presentation = DesignSceneFixtures.harnessDraftPresentation(
      kind: .claude, available: Set(HarnessAgentKind.allCases))

    let draft = makeDraftStream(actions: actions)
    draft.returnToDraft()
    XCTAssertEqual(returned, 0, "失敗していないドラフトでは閉じる操作が無い")
    XCTAssertTrue(draft.canCompose)
    XCTAssertFalse(draft.canStop)

    let failed = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      fresh: .init(presentation: presentation, isFailure: true, composerDraft: "失敗した依頼"),
      actions: actions)
    XCTAssertTrue(failed.canCompose, "初回失敗中は入力欄を編集・再送信できる")
    failed.returnToDraft()
    XCTAssertEqual(returned, 1)

    let connecting = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      fresh: .init(
        presentation: presentation, isConnecting: true,
        pendingFirstInput: .composer("接続中の依頼")),
      actions: actions)
    XCTAssertFalse(connecting.canCompose, "接続中は入力できない")
    XCTAssertTrue(connecting.canInterrupt)
    XCTAssertTrue(connecting.canStop, "接続中は停止ボタンを出す")
    XCTAssertEqual(
      connecting.displayedItems.last?.id, HarnessStreamModel.freshPendingInputItemId,
      "接続中は送った初回入力を仮の発話カードで示す")
    connecting.interruptConversation()
    XCTAssertEqual(cancelled, 1, "接続中の中断は初回接続の取り消しへ直結する")
  }

  private func makeDraftStream(
    actions: HarnessStreamActions,
    kind: HarnessAgentKind? = .claude
  ) -> HarnessStreamModel {
    HarnessStreamModel.preview(
      screenMode: .draft(banner: nil),
      fresh: .init(
        presentation: DesignSceneFixtures.harnessDraftPresentation(
          kind: kind, available: kind.map { [$0] } ?? [])),
      actions: actions)
  }
}
