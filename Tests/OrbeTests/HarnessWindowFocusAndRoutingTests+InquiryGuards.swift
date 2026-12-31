import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessWindowFocusAndRoutingTests {
  func testNonTextViewAccessibleSelectionBlocksArrivalAndCtrlCWhileEmptyResidualPasses() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: false)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    _ = try awaitMountedComposer(stream: stream, window: window)
    let axView = AccessibleSelectionViewFake(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
    env.host.addSubview(axView)
    defer { axView.removeFromSuperview() }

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

  func testDelayedAutoDockLandingSecondGuardAbortsOnSelectionOrResolution() throws {
    try verifyPendingDockMountSecondGuardAbortsOnSelection()
    try verifyOverlayPendingSecondGuardAbortsOnResolution()
  }

  func testCardButtonActionsCollapseEmptyMinimalComposerAndPreserveNonEmptyDraft() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: true)
    let (wc, _, _, _, stream, _) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    var clock: TimeInterval = 7_000
    stream.inquiryDock.confirmGuard.monotonicNow = { clock }

    try verifyCardButtonsCollapseEmptyComposerAndKeepDraft(
      env: env, advanceClock: { clock += $0 })
    try verifyElevateButtonCollapsesEmptyComposer(
      env: env, advanceClock: { clock += $0 })
  }

  func testDirectDockOtherFocusCollapsesEmptyMinimalComposerAndKeepsDraftOrComposition() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: false)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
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

    try expandMinimalComposer(text: "残す下書き", stream: stream, window: window)
    window.makeFirstResponder(dockOther)
    XCTAssertTrue(stream.showsComposerInput, "下書きありでは直接 .dockOther 遷移でも畳まない")
    XCTAssertEqual(stream.composer.draft, "残す下書き")

    try expandMinimalComposer(text: "", stream: stream, window: window)
    stream.composer.setComposing(true)
    window.makeFirstResponder(dockOther)
    XCTAssertTrue(stream.showsComposerInput, "IME 変換中は直接 .dockOther 遷移でも畳まない")
    stream.composer.setComposing(false)

    try expandMinimalComposer(text: "", stream: stream, window: window)
    window.makeFirstResponder(dockOther)
    XCTAssertFalse(stream.showsComposerInput, "展開済みその他欄への直接遷移で空の最小入力欄を畳む")
    flush(window)
    XCTAssertNil(stream.focusCoordinator.composerTextView, "折りたたみ後に最小入力欄がアンマウントされる")
    XCTAssertTrue(window.firstResponder === dockOther, "アンマウント後もその他欄の焦点を保つ")
    XCTAssertTrue(env.host.ownsKeyRouting)
  }

  private func verifyPendingDockMountSecondGuardAbortsOnSelection() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: false)
    let (wc, window, _, body, stream, _) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let composer = try awaitMountedComposer(stream: stream, window: window)
    let axView = AccessibleSelectionViewFake(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
    env.host.addSubview(axView)
    defer { axView.removeFromSuperview() }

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

  private func verifyOverlayPendingSecondGuardAbortsOnResolution() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: false)
    let (wc, window, _, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    _ = try awaitMountedComposer(stream: stream, window: window)

    wc.showSettingsPalette()
    XCTAssertEqual(wc.model.overlay, .settingsPalette)
    hub.submitHuman("!permission delayed-resolve-abort")
    let second = try Support.waitForPermission(
      in: hub, title: "delayed-resolve-abort", sessionId: "s1")
    pumpMain(until: { stream.inquiries.count == 1 }, timeout: Support.timeout)
    try hub.answer(inquiryId: second.id, with: .permission(optionId: "allow"))
    pumpMain(until: { stream.inquiries.isEmpty }, timeout: Support.timeout)
    wc.dismissPalette()
    let composer = try awaitComposerLanding(
      stream: stream, window: window,
      "オーバーレイ保留中に問い合わせが解消したら、第 2 ガードで自動着地を中止し入力欄へ着地する")
    XCTAssertTrue(stream.showsComposerInput)
    XCTAssertTrue(window.firstResponder === composer)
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
    XCTAssertFalse(
      stream.handleLocalKeyDown(NSEvent.key("c", .control)),
      "非 NSTextView の非空選択中 ⌃C は素通しし中断しない")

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
    let childPerm1 = try Support.toolLine("Agent", ["agent": "worker", "prompt": "!permission c1"])
    let childPerm2 = try Support.toolLine("Agent", ["agent": "worker", "prompt": "!permission c2"])
    hub.submitHuman("\(askLine)\n\(childPerm1)\n\(childPerm2)")
    let p1 = try Support.waitForPermission(in: hub, title: "c1")
    _ = try Support.waitForPermission(in: hub, title: "c2")
    pumpMain(
      until: { stream.inquiries.count == 3 && stream.sessions.contains { $0.id == p1.sessionId } },
      timeout: Support.timeout)

    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    stream.inquiryDock.selectInquiry(forSession: p1.sessionId)
    let p1Id = try XCTUnwrap(stream.inquiryDock.activeInquiryId)
    try expandMinimalComposer(text: "残す下書き", stream: stream, window: window)
    stream.inquiryDock.togglePermissionRawInput()
    stream.inquiryDock.openSourceSession(p1.sessionId)
    XCTAssertTrue(stream.showsComposerInput, "下書きがある間は確認カード操作で最小入力欄を畳まない")
    XCTAssertEqual(stream.composer.draft, "残す下書き")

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
    XCTAssertTrue(env.host.ownsKeyRouting, label)
    if verifyUnmount {
      flush(window)
      XCTAssertNil(stream.focusCoordinator.composerTextView, "\(label): flush 後に最小入力欄がアンマウントされる")
      XCTAssertTrue(window.firstResponder === dock, "\(label): アンマウント後も確認カード本体に焦点が残る")
      XCTAssertTrue(env.host.ownsKeyRouting, "\(label): アンマウント後も ownsKeyRouting を維持する")
    }
  }

  private func expandMinimalComposer(
    text: String,
    stream: HarnessStreamModel,
    window: OrbeWindowFake
  ) throws {
    expandMinimalComposerDuringInquiry("seed", stream: stream)
    let composer = try awaitComposerLanding(
      stream: stream, window: window, "検証用の最小入力欄を展開して着地する")
    stream.composer.updateDraftFromUser(text)
    composer.string = text
    window.makeFirstResponder(composer)
    XCTAssertTrue(stream.showsComposerInput)
  }
}

private final class AccessibleSelectionViewFake: NSView {
  var reportedRanges: [NSValue]? = []
  var reportedRange = NSRange(location: 0, length: 0)

  override var acceptsFirstResponder: Bool { true }

  override func accessibilitySelectedTextRanges() -> [NSValue]? { reportedRanges }

  override func accessibilitySelectedTextRange() -> NSRange { reportedRange }
}
