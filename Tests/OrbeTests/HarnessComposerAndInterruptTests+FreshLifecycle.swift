import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessComposerAndInterruptTests {
  func testInFlightFirstInputCardPersistsAcrossLivePromotionUntilCommittedTurn() throws {
    let presentation = DesignSceneFixtures.harnessDraftPresentation(
      kind: .claude, available: Set(HarnessAgentKind.allCases))
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      fresh: .init(
        presentation: presentation, isConnecting: true,
        pendingFirstInput: .composer("最初の依頼")))
    XCTAssertEqual(
      model.displayedItems.last?.id, HarnessStreamModel.freshPendingInputItemId, "接続中はカードを示す")

    var promoted = try XCTUnwrap(model.previewSource)
    promoted.isFreshConnecting = false
    promoted.pendingFirstInput = nil
    promoted.isLiveOverride = true
    promoted.hasRunningTurn = true
    model.previewSource = promoted
    model.reloadAll()
    XCTAssertTrue(model.isLive)
    XCTAssertEqual(
      model.displayedItems.last?.id, HarnessStreamModel.freshPendingInputItemId,
      "`.live` へ移っても確定発話が届くまではカードを保つ")
    let beforeCommit = model.displayedItems

    var committed = HarnessStreamModel.PreviewSource(
      screenMode: promoted.screenMode, cwd: promoted.cwd, sessions: promoted.sessions,
      entriesBySession: [
        "s1": [
          .delivered(items: [HarnessDeliveredItem(kind: .human, summary: "最初の依頼", shown: "最初の依頼")])
        ]
      ],
      pendingBySession: [:], activeGroupsByParent: [:], inquiries: [], waitsBySession: [:])
    committed.isLiveOverride = true
    committed.hasRunningTurn = true
    model.previewSource = committed
    model.reloadAll()
    XCTAssertFalse(
      model.displayedItems.contains { $0.id == HarnessStreamModel.freshPendingInputItemId },
      "確定発話が届いたらカードを外す")
    XCTAssertEqual(
      HarnessStreamEntryMapper.removedFocusTargets(
        previous: beforeCommit, next: model.displayedItems, isExpanded: { _ in false }),
      .targets(itemIds: [HarnessStreamModel.freshPendingInputItemId], expandedIds: []))
  }

  func testAutoRetryFreshInputRejectsComposingEmptyAndModelCommand() {
    func failed(recovered raw: String) -> (body: HarnessTabBody, stream: HarnessStreamModel) {
      let body = HarnessTabBody(conversationId: UUID(), cwd: "/", binding: .fresh())
      let stream = HarnessStreamModel(
        body: body, actions: .none, localization: LocalizationStore(language: .ja))
      body.onChange = { stream.handleBodyChange($0) }
      body.isBeingEdited = { stream.isEditing($0, editedStashSeq: nil) }
      body.acceptUnsentFirstInput = {
        stream.composer.forceRestoreUnsentFirstInput($0)
        return true
      }
      body.failFreshConnectImmediately(
        draft: .init(kind: .claude), environment: .empty, failure: .adapterNotInstalled(.claude),
        pendingFirstInput: .composer(raw))
      return (body, stream)
    }

    func resent(_ raw: String) -> HarnessHumanInput? {
      failed(recovered: raw).body.firstInputToResend
    }

    XCTAssertEqual(resent("原文の依頼"), .composer("原文の依頼"))

    let composing = failed(recovered: "原文の依頼")
    composing.stream.composer.setComposing(true)
    XCTAssertNil(composing.body.firstInputToResend, "変換中は送り直さない")

    XCTAssertNil(resent("   "), "空白だけの入力は送り直さない")
    XCTAssertNil(resent("/model"), "`/model` はポップオーバー指示")
    XCTAssertNil(resent("/model gpt-5.4"), "`/model <id>` はモデル指定")
  }

  func testSlashPopupPlacementClampsToRemainingHeightAndSkipsBelowMinimum() throws {
    let gap = Theme.Space.note
    let maxHeight = Theme.Layout.harnessSlashMaxHeight
    let minHeight = Theme.Layout.harnessSlashMinDisplayHeight
    let card = CGRect(x: 100, y: 200, width: 600, height: 120)

    let below = try XCTUnwrap(
      HarnessSlashPopupPlacement.make(input: card, screenHeight: 2000, opensBelow: true))
    XCTAssertEqual(below.alignment, .topLeading)
    XCTAssertEqual(below.maxHeight, maxHeight, "余白が十分なら上限の高さ")
    XCTAssertEqual(below.frame.minY, card.maxY + gap)
    XCTAssertEqual(below.frame.minX, card.minX + Theme.Stroke.hairline, "幅はカードの内壁に合わせる")
    XCTAssertEqual(below.frame.width, card.width - Theme.Stroke.hairline * 2)

    let belowRemaining: CGFloat = 80
    let tight = try XCTUnwrap(
      HarnessSlashPopupPlacement.make(
        input: card, screenHeight: card.maxY + gap + Theme.Space.beat + belowRemaining,
        opensBelow: true))
    XCTAssertEqual(tight.maxHeight, belowRemaining, "残りの高さへ縮める")
    XCTAssertNil(
      HarnessSlashPopupPlacement.make(
        input: card, screenHeight: card.maxY + gap + Theme.Space.beat + minHeight - 1,
        opensBelow: true),
      "最小高に満たなければ配置しない")

    let input = CGRect(x: 40, y: gap + Theme.Space.step + 60, width: 500, height: 30)
    let above = try XCTUnwrap(
      HarnessSlashPopupPlacement.make(input: input, screenHeight: 800, opensBelow: false))
    XCTAssertEqual(above.alignment, .bottom)
    XCTAssertEqual(above.maxHeight, 60, "入力欄の上の残りの高さへ縮める")
    XCTAssertEqual(above.frame.maxY, input.minY - gap, "入力欄の直上へ寄せる")
    XCTAssertEqual(above.frame.width, input.width)
    let lowInput = CGRect(
      x: 40, y: gap + Theme.Space.step + minHeight - 1, width: 500, height: 30)
    XCTAssertNil(
      HarnessSlashPopupPlacement.make(input: lowInput, screenHeight: 800, opensBelow: false))
  }

  func testSuppressedSlashPopupDoesNotStealComposerKeys() {
    var submitted: [String] = []
    var actions = HarnessStreamActions()
    actions.onSubmitFreshFirstInput = { input in
      submitted.append(input.text)
      return false
    }
    let stream = HarnessStreamModel.preview(
      screenMode: .draft(banner: nil),
      fresh: .init(
        presentation: DesignSceneFixtures.harnessDraftPresentation(
          kind: .claude, available: Set(HarnessAgentKind.allCases))),
      actions: actions)
    stream.focusCoordinator.setSimulatedFocus(.composer)
    let composer = stream.composer
    composer.updateDraftFromUser("/mode")
    XCTAssertTrue(composer.isSlashPopupOpen, "前提: 補完が開いている")
    let selected = composer.slashSelectedIndex

    composer.setSlashPopupDisplaySuppressed(true)
    XCTAssertTrue(composer.hasSlashCandidates, "候補は保ち、描ける高さへ戻れば再表示する")
    XCTAssertFalse(composer.isSlashPopupOpen)
    XCTAssertFalse(stream.handleComposerMoveCommand(.moveDown), "↓ を補完の選択移動に使わない")
    XCTAssertEqual(composer.slashSelectedIndex, selected)
    _ = stream.handleLocalKeyDown(NSEvent.key("\t", []))
    XCTAssertEqual(composer.draft, "/mode", "Tab で見えない候補を確定しない")
    _ = stream.handleLocalKeyDown(NSEvent.key("\u{1b}", []))
    XCTAssertTrue(composer.hasSlashCandidates, "Esc で見えない補完を閉じない")
    stream.handleComposerCommit()
    XCTAssertEqual(submitted, ["/mode"], "Enter は見えない候補の確定ではなく送信になる")

    composer.setSlashPopupDisplaySuppressed(false)
    XCTAssertTrue(composer.isSlashPopupOpen, "描ける高さへ戻れば補完がキー操作を受ける")
  }
}
