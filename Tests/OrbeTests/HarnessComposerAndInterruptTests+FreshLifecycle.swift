import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 初回接続からライブへの移行と、入力欄の補助判定の契約——`.live` 昇格から親の確定発話が届くまでの仮の発話カードの
/// 連続表示と消滅時の焦点退避、自動再接続で送り直す原文の条件、確認待ち中の停止ボタン、`/` 補完の配置と
/// 余白不足で描かない間のキー操作——を守る。
///
/// 壊れると何が起きるか。接続完了の瞬間に送った依頼のカードが一瞬消えてちらつく、または消えたカードに焦点が残る。
/// 変換中・空・`/model` の入力欄が自動再接続で勝手に送信される。確認待ちの間に停止ボタンが消える。
/// 背の低い窓で見えない `/` 補完が Enter・↑↓・Tab・Esc を奪い、送信できない。
extension HarnessComposerAndInterruptTests {
  /// 初回接続中 → `.live` 昇格（確定発話の到着前）→ 確定発話の到着の各段で、仮の発話カードを途切れず示し、
  /// 確定発話の到着で外す。外れるときは焦点退避の対象になる。
  func testInFlightFirstInputCardPersistsAcrossLivePromotionUntilCommittedTurn() throws {
    let presentation = DesignSceneFixtures.harnessDraftPresentation(
      kind: .claude, available: Set(HarnessAgentKind.allCases))
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      fresh: .init(presentation: presentation, isConnecting: true, pendingFirstInput: "最初の依頼"))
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
    XCTAssertTrue(
      HarnessStreamEntryMapper.needsStreamFocusEvacuation(
        previous: beforeCommit, next: model.displayedItems, isExpanded: { _ in false }),
      "カードが外れるときは焦点退避の対象になる")
  }

  /// 自動再接続で送り直すのは、初回失敗の入力欄が戻した原文のままで、変換中でも空でも `/model` でもないときだけ。
  func testAutoRetryFreshInputRejectsComposingEmptyAndModelCommand() {
    func failedStream(recovered raw: String) -> HarnessStreamModel {
      let stream = HarnessStreamModel.preview(
        screenMode: .stream(banner: nil),
        fresh: .init(
          presentation: DesignSceneFixtures.harnessDraftPresentation(
            kind: .claude, available: Set(HarnessAgentKind.allCases)),
          isFailure: true))
      stream.reloadAll(recoveredUnsentFirstInput: raw)
      return stream
    }

    XCTAssertEqual(failedStream(recovered: "原文の依頼").autoRetryFreshInput(), "原文の依頼")

    let composing = failedStream(recovered: "原文の依頼")
    composing.composer.setComposing(true)
    XCTAssertNil(composing.autoRetryFreshInput(), "変換中は送り直さない")

    XCTAssertNil(failedStream(recovered: "   ").autoRetryFreshInput(), "空白だけの入力は送り直さない")
    XCTAssertNil(failedStream(recovered: "/model").autoRetryFreshInput(), "`/model` はポップオーバー指示")
    XCTAssertNil(
      failedStream(recovered: "/model gpt-5.4").autoRetryFreshInput(), "`/model <id>` はモデル指定")
  }

  /// 確認待ちの間はキーボード中断を受けないが、停止ボタンは出し続ける。
  func testCanStopStaysDuringActiveInquiryWithoutKeyboardInterrupt() {
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      inquiries: [DesignSceneFixtures.harnessSamplePermissionInquiry()])
    var source = model.previewSource
    source?.isLiveOverride = true
    source?.hasRunningTurn = false
    model.previewSource = source
    model.reloadAll()
    XCTAssertTrue(model.hasActiveInquiry)
    XCTAssertFalse(model.canInterrupt)
    XCTAssertTrue(model.canStop, "確認待ちの間も停止ボタンを出す")
  }

  /// ドラフトはカード直下へ下向き、ストリームは入力欄の直上へ上向きに置き、残りの高さで縮める。
  /// 残りの高さが最小値に満たなければ配置しない。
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

  /// 余白不足で `/` 補完を描いていない間は、Enter・↑↓・Tab・Esc を補完へ渡さない。描ける高さへ戻れば再び受ける。
  func testSuppressedSlashPopupDoesNotStealComposerKeys() {
    var submitted: [String] = []
    var actions = HarnessStreamActions()
    actions.onSubmitFreshFirstInput = { raw in
      submitted.append(raw)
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
