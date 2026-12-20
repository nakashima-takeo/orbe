import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// SwiftUI `.textSelection(.enabled)`（`NSTextView` 非準拠の `NSView`）に相当する公開 `NSAccessibility`
/// 選択判定・0→1 遅延着地の第 2 ガード中止（待機中のテキスト選択開始・外部挿入）・および確認カード側
/// ボタン操作（許可クリック・質問主ボタン・`JSON` トグル・自動許可・発生元遷移）での空・非変換最小入力欄の
/// 同期退避折りたたみを守る。
extension HarnessWindowFocusAndRoutingTests {
  /// `NSTextView` 非準拠の `NSView` が `NSAccessibility` で非空選択を返すときは 0→1 自動フォーカスと
  /// `⌃C` 中断を抑止して選択を保護し、選択解除後の空選択残留時は自動フォーカスと `⌃C` 中断を阻害しない。
  func testNonTextViewAccessibleSelectionBlocksArrivalAndCtrlCWhileEmptyResidualPasses() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    _ = try awaitMountedComposer(stream: stream, window: window)
    let axView = AccessibleSelectionViewFake(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
    body.hostView.addSubview(axView)
    defer { axView.removeFromSuperview() }

    // 1. accessibilitySelectedTextRanges() が非空 → 0→1 自動フォーカスで選択を奪わない。
    axView.reportedRanges = [NSValue(range: NSRange(location: 2, length: 5))]
    window.makeFirstResponder(axView)
    hub.submitHuman("!permission ax-ranges")
    let first = try Support.waitForPermission(in: hub, title: "ax-ranges", sessionId: "s1")
    _ = try awaitMountedDockFocus(stream: stream, window: window)
    nextTurn()
    XCTAssertTrue(
      window.firstResponder === axView,
      "非 NSTextView の accessibilitySelectedTextRanges 非空選択中は自動フォーカスで奪わない")
    try hub.answer(inquiryId: first.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    pumpMain(until: { stream.inquiries.isEmpty && !hub.hasRunningTurn }, timeout: Support.timeout)
    _ = try awaitComposerLanding(stream: stream, window: window, "1 件目解消後に入力欄再マウントを完了")

    // 2. ranges == nil かつ accessibilitySelectedTextRange() 非空 → 選択保護。
    axView.reportedRanges = nil
    axView.reportedRange = NSRange(location: 0, length: 4)
    window.makeFirstResponder(axView)
    hub.submitHuman("!permission ax-single-range")
    let second = try Support.waitForPermission(in: hub, title: "ax-single-range", sessionId: "s1")
    _ = try awaitMountedDockFocus(stream: stream, window: window)
    nextTurn()
    XCTAssertTrue(
      window.firstResponder === axView,
      "accessibilitySelectedTextRange 非空選択中も自動フォーカスで奪わない")
    try hub.answer(inquiryId: second.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: 2)
    pumpMain(until: { stream.inquiries.isEmpty && !hub.hasRunningTurn }, timeout: Support.timeout)
    _ = try awaitComposerLanding(stream: stream, window: window, "2 件目解消後に入力欄再マウントを完了")

    // 3. 選択解除後の空選択残留 → 0→1 自動フォーカスが通り、通常稼働中の ⌃C も非選択なら中断する。
    axView.reportedRanges = []
    axView.reportedRange = NSRange(location: 0, length: 0)
    window.makeFirstResponder(axView)
    hub.submitHuman("!permission ax-cleared")
    let third = try Support.waitForPermission(in: hub, title: "ax-cleared", sessionId: "s1")
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    pumpMain(
      until: { window.firstResponder === dock },
      timeout: Support.timeout, "選択解除後の空選択 NSView 残留は自動フォーカスを阻害しない")
    try hub.answer(inquiryId: third.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)

    try verifyAccessibleSelectionCtrlC(env: env, axView: axView)
  }

  /// 0→1 到着時に自動着地が保留されたあと、マウント／オーバーレイ閉鎖までの間にテキスト選択が開始された場合、
  /// または外部挿入で最小入力欄が開いた場合は、着地直前の第 2 ガードで自動着地が中止される。
  func testDelayedAutoDockLandingSecondGuardAbortsOnSelectionOrExternalInsert() throws {
    try verifyPendingDockMountSecondGuardAbortsOnSelection()
    try verifyOverlayPendingSecondGuardAbortsOnExternalInsert()
  }

  /// 空かつ非変換の最小入力欄が開いている状態で確認カード側の各ボタン操作（`JSON` トグル・発生元遷移・
  /// 許可クリック・質問主ボタン最終送信・自動許可リンク）を行うと最小入力欄が同期退避して畳まれ、
  /// 下書きがある間は畳まれない。
  func testCardButtonActionsCollapseEmptyMinimalComposerAndPreserveNonEmptyDraft() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: true)
    let (wc, _, _, _, stream, _) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    var clock: TimeInterval = 7_000
    stream.inquiryDock.monotonicNow = { clock }

    try verifyCardButtonsCollapseEmptyComposerAndKeepDraft(
      env: env, advanceClock: { clock += $0 })
    try verifyElevateButtonCollapsesEmptyComposer(
      env: env, advanceClock: { clock += $0 })
  }

  /// 展開済みの「その他（自由入力）」欄へ直接フォーカスが移った場合（マウスクリック相当）も、
  /// 空かつ非変換の最小入力欄を自動で畳み、下書きあり・IME 変換中は畳まない。
  func testDirectDockOtherFocusCollapsesEmptyMinimalComposerAndKeepsDraftOrComposition() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let askLine = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "自由入力", "header": "問", "multiSelect": false,
            "options": [["label": "A", "description": ""]],
          ]
        ]
      ])
    hub.submitHuman(askLine)
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    stream.inquiryDock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.dockOtherTextView?.window != nil
      },
      timeout: Support.timeout)
    let dockOther = try XCTUnwrap(stream.focusCoordinator.dockOtherTextView)

    // 対照 1: 下書きあり最小入力欄から展開済みその他欄へ直接移っても畳まない。
    try expandMinimalComposer(text: "残す下書き", stream: stream, window: window)
    window.makeFirstResponder(dockOther)
    XCTAssertTrue(stream.showsComposerInput, "下書きありでは直接 .dockOther 遷移でも畳まない")
    XCTAssertEqual(stream.composer.draft, "残す下書き")

    // 対照 2: IME 変換中の空最小入力欄から直接移っても畳まない。
    try expandMinimalComposer(text: "", stream: stream, window: window)
    stream.composer.setComposing(true)
    window.makeFirstResponder(dockOther)
    XCTAssertTrue(stream.showsComposerInput, "IME 変換中は直接 .dockOther 遷移でも畳まない")
    stream.composer.setComposing(false)

    // 空かつ非変換の最小入力欄から展開済みその他欄へ直接移ると自動で畳まれ、焦点と ownsKeyRouting を保つ。
    try expandMinimalComposer(text: "", stream: stream, window: window)
    window.makeFirstResponder(dockOther)
    XCTAssertFalse(stream.showsComposerInput, "展開済みその他欄への直接遷移で空の最小入力欄を畳む")
    flush(window)
    XCTAssertNil(stream.focusCoordinator.composerTextView, "折りたたみ後に最小入力欄がアンマウントされる")
    XCTAssertTrue(window.firstResponder === dockOther, "アンマウント後もその他欄の焦点を保つ")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
  }

  // MARK: - Helpers

  private func verifyPendingDockMountSecondGuardAbortsOnSelection() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, _, body, stream, _) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let composer = try awaitMountedComposer(stream: stream, window: window)
    let axView = AccessibleSelectionViewFake(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
    body.hostView.addSubview(axView)
    defer { axView.removeFromSuperview() }

    // 確認ドック未マウントの同期ターンで 0→1 到着（保留）→ レイアウト前にテキスト選択開始 → マウント後第 2 ガードで中止。
    window.makeFirstResponder(composer)
    let perm = HarnessInquiry(
      id: "delayed-sel", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "tc-sel", title: "delayed-sel",
          options: [HarnessACPPermissionOption(optionId: "allow", name: "Allow", kind: .allowOnce)])
      ))
    stream.inquiries = [perm]
    stream.syncRuntimeSnapshot()
    XCTAssertNil(stream.focusCoordinator.dockFocusView, "前提: 同期到着直後は確認ドック未マウントで保留中")

    axView.reportedRanges = [NSValue(range: NSRange(location: 0, length: 6))]
    window.makeFirstResponder(axView)
    _ = try awaitMountedDockFocus(stream: stream, window: window)
    nextTurn()
    XCTAssertTrue(
      window.firstResponder === axView,
      "未マウント保留中にテキスト選択を開始したら、第 2 ガードで自動着地を中止し選択を保護する")
  }

  private func verifyOverlayPendingSecondGuardAbortsOnExternalInsert() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, _, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    _ = try awaitMountedComposer(stream: stream, window: window)

    // オーバーレイ開中に 0→1 到着（保留）→ 待機中に外部挿入で最小入力欄を展開 → 閉鎖時は最小入力欄へ着地。
    wc.showSettingsPalette()
    XCTAssertEqual(wc.model.overlay, .settingsPalette)
    hub.submitHuman("!permission delayed-insert-abort")
    let second = try Support.waitForPermission(
      in: hub, title: "delayed-insert-abort", sessionId: "s1")
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    XCTAssertTrue(wc.insertIntoActiveHarnessComposer("/plan "))
    wc.dismissPalette()
    let composer = try awaitComposerLanding(
      stream: stream, window: window,
      "オーバーレイ保留中に外部挿入で最小入力欄が開いたら、第 2 ガードで自動着地を中止し入力欄へ着地する")
    XCTAssertEqual(stream.composer.draft, "/plan ")
    XCTAssertTrue(stream.showsComposerInput)
    XCTAssertTrue(window.firstResponder === composer)
    try hub.answer(inquiryId: second.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)
  }

  private func verifyAccessibleSelectionCtrlC(
    env: LiveHarnessWindow,
    axView: AccessibleSelectionViewFake
  ) throws {
    let (window, stream, hub) = (env.window, env.stream, env.hub)
    hub.submitHuman("!hang")
    pumpMain(until: { hub.hasRunningTurn && stream.hasRunningTurn }, timeout: Support.timeout)

    axView.reportedRanges = [NSValue(range: NSRange(location: 0, length: 3))]
    window.makeFirstResponder(axView)
    deliverKeyDown(NSEvent.key("c", .control), to: window)
    XCTAssertTrue(hub.hasRunningTurn, "非 NSTextView の非空選択中 ⌃C は素通しし中断しない")

    axView.reportedRanges = []
    deliverKeyDown(NSEvent.key("c", .control), to: window)
    pumpMain(
      until: { !hub.hasRunningTurn },
      timeout: Support.timeout, "非 NSTextView の空選択残留中 ⌃C は通常稼働中でも中断する")
  }

  private func verifyCardButtonsCollapseEmptyComposerAndKeepDraft(
    env: LiveHarnessWindow,
    advanceClock: (TimeInterval) -> Void
  ) throws {
    let (window, stream, hub) = (env.window, env.stream, env.hub)
    let askLine = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "選択", "header": "問", "multiSelect": false,
            "options": [["label": "A", "description": ""]],
          ]
        ]
      ])
    let childPerm1 = try Support.toolLine("Agent", ["role": "worker", "prompt": "!permission c1"])
    let childPerm2 = try Support.toolLine("Agent", ["role": "worker", "prompt": "!permission c2"])
    hub.submitHuman("\(askLine)\n\(childPerm1)\n\(childPerm2)")
    let p1 = try Support.waitForPermission(in: hub, title: "c1")
    _ = try Support.waitForPermission(in: hub, title: "c2")
    pumpMain(
      until: { stream.inquiries.count == 3 && stream.sessions.contains { $0.id == p1.sessionId } },
      timeout: Support.timeout)

    // 1. 対照: 下書きあり最小入力欄では JSON トグル・発生元遷移しても畳まない。
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    stream.inquiryDock.selectInquiry(forSession: p1.sessionId)
    let p1Id = try XCTUnwrap(stream.inquiryDock.activeInquiryId)
    try expandMinimalComposer(text: "残す下書き", stream: stream, window: window)
    stream.inquiryDock.togglePermissionRawInput()
    stream.inquiryDock.openSourceSession(p1.sessionId)
    XCTAssertTrue(stream.showsComposerInput, "下書きがある間は確認カード操作で最小入力欄を畳まない")
    XCTAssertEqual(stream.composer.draft, "残す下書き")

    // 2. 空・非変換の最小入力欄: JSON トグル・発生元遷移・許可クリック・質問主ボタンで同期退避しつつ畳まれる。
    try expandMinimalComposer(text: "", stream: stream, window: window)
    stream.inquiryDock.togglePermissionRawInput()
    assertSynchronouslyEvacuatedToDock(
      env: env, dock: dock, verifyUnmount: true,
      "JSON トグルで空の最小入力欄を同期退避して畳む")

    stream.inspectSession(nil)
    try expandMinimalComposer(text: "", stream: stream, window: window)
    stream.inquiryDock.openSourceSession(p1.sessionId)
    XCTAssertEqual(stream.activeDisplayedSessionId, p1.sessionId)
    assertSynchronouslyEvacuatedToDock(
      env: env, dock: dock, verifyUnmount: true,
      "発生元遷移で空の最小入力欄を同期退避して畳む")

    advanceClock(0.50)
    try expandMinimalComposer(text: "", stream: stream, window: window)
    stream.inquiryDock.submitPermissionFromClick(inquiryId: p1Id, optionId: "allow")
    assertSynchronouslyEvacuatedToDock(
      env: env, dock: dock, verifyUnmount: false,
      "許可ボタンクリック送信で空の最小入力欄を同期退避して畳む")
    pumpMain(until: { stream.inquiries.count == 2 }, timeout: Support.timeout)

    // 質問主ボタンの最終送信でも空の最小入力欄を同期退避して畳み、残る 2 件目で確認カード単体を保つ。
    stream.inquiryDock.selectInquiry(forSession: "s1")
    let qId = try XCTUnwrap(stream.inquiryDock.activeInquiryId)
    XCTAssertTrue(stream.inquiryDock.activeInquiry?.isPermission == false)
    advanceClock(0.50)
    try expandMinimalComposer(text: "", stream: stream, window: window)
    stream.inquiryDock.triggerPrimaryQuestionButton(inquiryId: qId)
    assertSynchronouslyEvacuatedToDock(
      env: env, dock: dock, verifyUnmount: false,
      "質問主ボタンの最終送信で空の最小入力欄を同期退避して畳む")
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
  }

  private func verifyElevateButtonCollapsesEmptyComposer(
    env: LiveHarnessWindow,
    advanceClock: (TimeInterval) -> Void
  ) throws {
    let (window, stream, hub) = (env.window, env.stream, env.hub)
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    let remaining = try XCTUnwrap(stream.inquiryDock.activeInquiry)
    XCTAssertTrue(remaining.isPermission)
    advanceClock(0.50)
    try expandMinimalComposer(text: "", stream: stream, window: window)
    stream.inquiryDock.elevateToNoConfirmationFromClick(inquiryId: remaining.id)
    assertSynchronouslyEvacuatedToDock(
      env: env, dock: dock, verifyUnmount: false,
      "以降すべて自動許可リンクで空の最小入力欄を同期退避して畳む")
    pumpMain(until: { hub.inquiries.isEmpty }, timeout: Support.timeout)
  }

  private func assertSynchronouslyEvacuatedToDock(
    env: LiveHarnessWindow,
    dock: HarnessInquiryFocusView,
    verifyUnmount: Bool,
    _ label: String
  ) {
    let (window, body, stream) = (env.window, env.body, env.stream)
    XCTAssertFalse(stream.showsComposerInput, label)
    XCTAssertTrue(window.firstResponder === dock, "\(label): 直後に確認カード本体へ同期退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting, label)
    if verifyUnmount {
      flush(window)
      XCTAssertNil(stream.focusCoordinator.composerTextView, "\(label): flush 後に最小入力欄がアンマウントされる")
      XCTAssertTrue(window.firstResponder === dock, "\(label): アンマウント後も確認カード本体に焦点が残る")
      XCTAssertTrue(body.hostView.ownsKeyRouting, "\(label): アンマウント後も ownsKeyRouting を維持する")
    }
  }

  private func expandMinimalComposer(
    text: String,
    stream: HarnessStreamModel,
    window: OrbeWindowFake
  ) throws {
    stream.insertIntoComposer("seed")
    let composer = try awaitComposerLanding(
      stream: stream, window: window, "検証用の最小入力欄を展開して着地する")
    stream.composer.updateDraftFromUser(text)
    composer.string = text
    window.makeFirstResponder(composer)
    XCTAssertTrue(stream.showsComposerInput)
  }
}

/// SwiftUI `.textSelection(.enabled)`（`AppKitTextInteractionView`）と同様に `NSTextView` 非準拠で
/// 公開 `NSAccessibility` 選択範囲 API を実装するテスト用ビュー。
private final class AccessibleSelectionViewFake: NSView {
  var reportedRanges: [NSValue]? = []
  var reportedRange = NSRange(location: 0, length: 0)

  override var acceptsFirstResponder: Bool { true }

  override func accessibilitySelectedTextRanges() -> [NSValue]? { reportedRanges }

  override func accessibilitySelectedTextRange() -> NSRange { reportedRange }
}
