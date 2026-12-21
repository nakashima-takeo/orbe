import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 実 AppKit `HarnessComposerCardView` / `HarnessComposerTextField` のマウント統合（履歴・補完確定・
/// `isSyncing` 再入抑止・`discardUndo` 別 `undo()`・IME 変換・6 行 `sizeThatFits` 上限）および
/// `/` 補完の非同期境界（`Esc` 後非復活・同一クエリ明示選択維持・履歴ブラウズ中抑止・フォーカス再読込）を守る。
extension HarnessComposerAndInterruptTests {
  /// 実 `HarnessComposerCardView` マウント経由で、履歴（`isSyncing` 再入抑止＋`discardUndo: true`）・
  /// `/` 補完確定（`onCommit`＋`discardUndo: false` `undo()`）・IME 変換・6 行 `sizeThatFits` 上限を検証する。
  func testComposerCardViewAppKitIntegrationHistoryCompletionUndoIMEAndSixLineCap() throws {
    let sharedSkill = HarnessExtensionRuntimeSkill(
      name: .init(plugin: nil, localName: "shared"), source: .user,
      directoryPath: "/s", description: "shared",
      body: "", overridesUser: false)
    let actions = HarnessStreamActions(
      loadInputHistory: { _ in ["hist-latest", "hist-older"] },
      loadTrustedSkills: { _ in [sharedSkill] }
    )
    let stream = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/repo", actions: actions)
    stream.configurePreviewInteraction(isLive: true)

    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessComposerCardView(
        composer: stream.composer, inquiryDock: stream.inquiryDock, stream: stream
      )
      .frame(width: 640)
      .environment(\.localization, LocalizationStore(language: .ja))
      .environment(\.chromeFontResolver, ChromeFontResolver())
    )
    window.contentView = hosting
    window.onFirstResponderChange = { [weak stream] responder in
      MainActor.assumeIsolated { stream?.syncFirstResponder(responder) }
    }
    defer {
      window.onFirstResponderChange = nil
      window.contentView = nil
    }

    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.composerTextView?.window != nil
      },
      timeout: Support.timeout, "実 HarnessComposerTextField がマウントされる")
    let textView = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    window.makeFirstResponder(textView)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)

    // 1. 履歴: moveUp で handleComposerMoveCommand 経由取得、isSyncing で historyIndex が壊れず Undo 破棄。
    textView.moveUp(nil)
    flush(window)
    XCTAssertEqual(stream.composer.draft, "hist-latest")
    XCTAssertEqual(textView.string, "hist-latest")
    XCTAssertEqual(stream.composer.historyIndex, 0, "isSyncing 再入抑止で履歴モードを維持する")
    XCTAssertFalse(textView.undoManager?.canUndo ?? true, "履歴復元は discardUndo: true")
    textView.moveDown(nil)
    flush(window)
    XCTAssertEqual(textView.string, "")

    // 2. 補完確定＋discardUndo: false の undo()、および IME 変換連携と 6 行上限。
    verifyMountedCompletionUndoIMEAndSixLineCap(
      stream: stream, textView: textView, hosting: hosting, window: window)
  }

  /// `Esc` 後の非同期スキル到着でポップアップが復活しないこと、同一クエリ非同期到着時の明示／未操作選択、
  /// 履歴ブラウズ中の `/` 補完抑止、およびフォーカス離脱→復帰での補完候補再読込を守る。
  func testSlashEscAsyncNoResurrectExplicitAnchorHistorySuppressionAndFocusReload() {
    verifyEscAsyncNoResurrect()
    verifySameQueryAsyncExplicitAndImplicitSelection()
    verifyHistorySlashSuppressionAndFocusBlurReload()
  }

  // MARK: - Helpers

  private func verifyMountedCompletionUndoIMEAndSixLineCap(
    stream: HarnessStreamModel,
    textView: MessageTextView,
    hosting: NSHostingView<some View>,
    window: OrbeWindowFake
  ) {
    // ユーザー入力 "/sh" → 非同期読込 → onCommit で補完展開（discardUndo: false）→ undo() で復元。
    textView.insertText("/sh", replacementRange: NSRange(location: 0, length: 0))
    pumpMain(
      until: { stream.composer.slashCandidates.first?.name == "shared" },
      timeout: Support.timeout)
    textView.onCommit?()
    flush(window)
    XCTAssertEqual(stream.composer.draft, "/shared ")
    XCTAssertEqual(textView.string, "/shared ")
    XCTAssertTrue(textView.undoManager?.canUndo == true, "補完確定は discardUndo: false で Undo 可能")
    textView.undoManager?.undo()
    flush(window)
    XCTAssertEqual(textView.string, "/sh", "undo() で補完確定前の入力へ戻せる")

    // IME 変換通知: setMarkedText で isComposing == true・ポップアップ閉鎖、unmarkText で復帰。
    textView.setMarkedText(
      "へんかん", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(stream.composer.isComposing)
    XCTAssertFalse(stream.composer.isSlashPopupOpen)
    textView.unmarkText()
    XCTAssertFalse(stream.composer.isComposing)

    // sizeThatFits の 6 行上限: 6 行で伸長し、10 行でも 6 行と同じ高さに頭打ちになる。
    stream.composer.replaceDraftProgrammatically("1", discardUndo: true)
    flush(window)
    let h1 = hosting.fittingSize.height
    stream.composer.replaceDraftProgrammatically(
      (1...6).map { "L\($0)" }.joined(separator: "\n"), discardUndo: true)
    flush(window)
    let h6 = hosting.fittingSize.height
    stream.composer.replaceDraftProgrammatically(
      (1...10).map { "L\($0)" }.joined(separator: "\n"), discardUndo: true)
    flush(window)
    let h10 = hosting.fittingSize.height
    XCTAssertGreaterThan(h6, h1, "複数行入力で入力欄が伸長する")
    XCTAssertEqual(h10, h6, accuracy: 0.5, "maxLines: 6 を超える行数では高さが頭打ちになる")
  }

  private func verifyEscAsyncNoResurrect() {
    let escGate = AsyncGate()
    defer { escGate.release() }
    var started = false
    var finished = false
    let deploy = HarnessExtensionRuntimeSkill(
      name: .init(plugin: nil, localName: "deploy"), source: .user,
      directoryPath: "/d", description: "deploy",
      body: "", overridesUser: false)

    let actions = HarnessStreamActions(loadTrustedSkills: { _ in
      started = true
      _ = await escGate.wait(resumeOnCancel: false)
      finished = true
      return [deploy]
    })
    let stream = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/repo", actions: actions)
    stream.configurePreviewInteraction(isLive: true)
    stream.focusCoordinator.setSimulatedFocus(.composer)
    let composer = stream.composer

    composer.updateDraftFromUser("/d")
    pumpMain(until: { started })
    composer.dismissSlashPopup()
    XCTAssertFalse(composer.isSlashPopupOpen)
    escGate.release()
    pumpMain(until: { finished })
    nextTurn()
    XCTAssertFalse(composer.isSlashPopupOpen, "Esc 後の非同期完了で同一トークンの補完を復活させない")
  }

  private func verifySameQueryAsyncExplicitAndImplicitSelection() {
    let explicitGate = AsyncGate()
    let implicitGate = AsyncGate()
    defer {
      explicitGate.release()
      implicitGate.release()
    }
    var callCount = 0
    let deploy = HarnessExtensionRuntimeSkill(
      name: .init(plugin: nil, localName: "deploy"), source: .user,
      directoryPath: "/d", description: "deploy",
      body: "", overridesUser: false)

    let actions = HarnessStreamActions(loadTrustedSkills: { _ in
      callCount += 1
      let gate = callCount == 1 ? explicitGate : implicitGate
      _ = await gate.wait(resumeOnCancel: false)
      return [deploy]
    })
    let stream = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/repo", actions: actions)
    stream.configurePreviewInteraction(isLive: true)
    stream.focusCoordinator.setSimulatedFocus(.composer)
    let composer = stream.composer

    // 1. 同一クエリ "/d" で明示選択済み（model）のまま非同期到着すると model の錨（index 1）を維持する。
    composer.updateDraftFromUser("/d")
    pumpMain(until: { callCount == 1 })
    XCTAssertEqual(composer.slashCandidates.map(\.name), ["model"])
    composer.moveSlashSelection(delta: 1)
    explicitGate.release()
    pumpMain(until: { composer.slashCandidates.count == 2 })
    XCTAssertEqual(composer.slashCandidates.map(\.name), ["deploy", "model"])
    XCTAssertEqual(
      composer.slashSelectedIndex, 1,
      "同一クエリの非同期到着時は明示選択済みの model 錨を維持する")

    // 2. 対照: "/d" 入力後に moveSlashSelection 未呼出（isSlashSelectionExplicit == false）で非同期到着すると
    // 先頭一致 deploy（index 0）を選ぶ。
    composer.updateDraftFromUser("plain")
    composer.updateDraftFromUser("/d")
    pumpMain(until: { callCount == 2 })
    XCTAssertEqual(composer.slashCandidates.map(\.name), ["model"])
    implicitGate.release()
    pumpMain(until: { composer.slashCandidates.count == 2 })
    XCTAssertEqual(composer.slashCandidates.map(\.name), ["deploy", "model"])
    XCTAssertEqual(
      composer.slashSelectedIndex, 0,
      "未操作のまま同一クエリへ非同期スキルが先頭到着したときは index 0（deploy）を選ぶ")

    // 3. クエリ変化（"/" で初期選択 model → "/d" 絞り込み）時は名前錨で model へ張り付かず deploy (0) を選ぶ。
    composer.updateDraftFromUser("/")
    XCTAssertEqual(composer.slashCandidates.map(\.name), ["model", "deploy"])
    XCTAssertEqual(composer.slashSelectedIndex, 0)
    composer.updateDraftFromUser("/d")
    XCTAssertEqual(composer.slashCandidates.map(\.name), ["deploy", "model"])
    XCTAssertEqual(composer.slashSelectedIndex, 0, "クエリ変化時は先頭一致 deploy へリセットする")
  }

  private func verifyHistorySlashSuppressionAndFocusBlurReload() {
    var availableSkills = [
      HarnessExtensionRuntimeSkill(
        name: .init(plugin: nil, localName: "alpha"), source: .user,
        directoryPath: "/a", description: "a",
        body: "", overridesUser: false)
    ]
    var loadCount = 0
    let actions = HarnessStreamActions(
      loadInputHistory: { _ in ["/model", "older-plain"] },
      loadTrustedSkills: { _ in
        loadCount += 1
        return availableSkills
      }
    )
    let stream = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/repo", actions: actions)
    stream.configurePreviewInteraction(isLive: true)
    stream.focusCoordinator.setSimulatedFocus(.composer)
    let composer = stream.composer

    // 1. 履歴ブラウズ中に候補一致する "/" 単独トークン（/model）へ到達しても "/" 補完を開かず ↑/↓ 履歴移動を続ける。
    XCTAssertTrue(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "/model")
    XCTAssertEqual(composer.historyIndex, 0)
    XCTAssertFalse(composer.isSlashPopupOpen, "履歴ブラウズ中は `/` 補完を抑止する")
    XCTAssertTrue(
      composer.handleMoveCommand(.moveUp, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "older-plain")
    XCTAssertTrue(
      composer.handleMoveCommand(.moveDown, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "/model")
    XCTAssertTrue(
      composer.handleMoveCommand(.moveDown, hasSelection: false, isAtFirstVisualLine: true))
    XCTAssertEqual(composer.draft, "")

    // 2. 入力欄フォーカス離脱で補完セッション終了、スキル追加後のフォーカス復帰で再読込される。
    composer.updateDraftFromUser("/")
    pumpMain(until: { composer.slashCandidates.contains { $0.name == "alpha" } })
    let loadsBeforeBlur = loadCount
    stream.focusCoordinator.setSimulatedFocus(.none)
    XCTAssertFalse(composer.isSlashPopupOpen, "フォーカス離脱で補完ポップアップを閉じる")
    availableSkills.append(
      HarnessExtensionRuntimeSkill(
        name: .init(plugin: nil, localName: "beta"), source: .user,
        directoryPath: "/b", description: "b",
        body: "", overridesUser: false))
    stream.focusCoordinator.setSimulatedFocus(.composer)
    pumpMain(until: {
      loadCount > loadsBeforeBlur && composer.slashCandidates.contains { $0.name == "beta" }
    })
    XCTAssertTrue(composer.slashCandidates.contains { $0.name == "beta" }, "フォーカス復帰で最新スキルを再読込")
  }
}
