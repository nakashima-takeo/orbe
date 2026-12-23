import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 未登録内部ビュー（`.other`）が `firstResponder` の状態から、非ライブ遷移・非ライブ中のセッション切替・
/// 状態パネル遷移で `hostView` へ同期退避され `ownsKeyRouting` が維持されることを守る。
extension HarnessWindowFocusAndRoutingTests {
  /// 非ライブ遷移・非ライブ中のセッション切替・状態パネル遷移における `.other` 焦点からの
  /// `hostView` 同期退避と `ownsKeyRouting` 維持を検証する。
  func testOtherFocusEvacuatesToHostOnNonLiveSessionSwitchAndStatePanel() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: true)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let otherView = makeUnregisteredOtherView(in: body.hostView)
    defer { otherView.removeFromSuperview() }

    let childLine = try Support.toolLine("Agent", ["role": "worker", "prompt": "!say ok"])
    hub.submitHuman(childLine)
    Support.waitForOutcomes(in: hub, atLeast: 2)
    pumpMain(
      until: { stream.sessions.contains { $0.id == "s2" } }, timeout: Support.timeout)

    // 1. ライブ中 .other 焦点から非ライブ（スナップショット付き .failed）へ遷移 → hostView へ同期退避。
    let snapshot = HarnessConversationSnapshot(
      cwd: hub.cwd,
      sessions: hub.sessions.map { session in
        HarnessFrozenSession(
          id: session.id, seq: session.seq, kind: session.kind, parentId: session.parentId,
          role: session.role, roleSource: session.roleSource, model: session.model,
          entries: hub.entries(forSession: session.id))
      })
    window.makeFirstResponder(otherView)
    body.binding = .failed("crashed-with-snap", snapshot: snapshot)
    XCTAssertFalse(stream.isLive)
    XCTAssertTrue(
      window.firstResponder === body.hostView,
      "非ライブ遷移で .other から hostView へ同期退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    // 2. 非ライブ（isLive == false）でのセッション切替でも .other → hostView へ同期退避。
    window.makeFirstResponder(otherView)
    stream.inspectSession("s2")
    XCTAssertTrue(
      window.firstResponder === body.hostView,
      "非ライブ中のセッション切替で .other から hostView へ同期退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    // 3. 状態パネル遷移（.unavailable）でも .other → hostView へ同期退避。
    window.makeFirstResponder(otherView)
    body.binding = .unavailable(.corruptConversation)
    XCTAssertTrue(
      window.firstResponder === body.hostView,
      "状態パネル遷移で .other から hostView へ同期退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
  }

  private func makeUnregisteredOtherView(
    in hostView: HarnessTabHostView
  ) -> NSTextView {
    let other = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
    hostView.addSubview(other)
    return other
  }

  func makeSingleChoiceAskLine(question: String = "選択") throws -> String {
    try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": question, "header": "確認",
            "options": [["label": "A", "description": "案A"]], "multiSelect": false,
          ]
        ]
      ])
  }

  func awaitMountedDockFocus(
    stream: HarnessStreamModel,
    window: OrbeWindowFake
  ) throws -> HarnessInquiryFocusView {
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.dockFocusView?.window != nil
      },
      timeout: Support.timeout, "dockFocusView マウント")
    return try XCTUnwrap(stream.focusCoordinator.dockFocusView)
  }

  func awaitMountedDockOther(
    stream: HarnessStreamModel,
    window: OrbeWindowFake
  ) throws -> MessageTextView {
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.dockOtherTextView?.window != nil
      },
      timeout: Support.timeout, "dockOtherTextView マウント")
    return try XCTUnwrap(stream.focusCoordinator.dockOtherTextView)
  }

  /// テスト補助: 確認待ち中に下書き入りの最小入力欄が展開された状態を作り、入力欄へ焦点を要求する。
  func expandMinimalComposerDuringInquiry(_ text: String, stream: HarnessStreamModel) {
    stream.updateComposerExpandedDuringInquiry(true)
    stream.composer.updateDraftFromUser(text)
    stream.focusCoordinator.requestComposerFocus(in: stream.boundBody?.hostView)
  }

  /// 最小入力欄を展開し、入力欄・確認カード・その他欄の実 NSView がそろってマウントされるのを待つ。
  func awaitFourRegionViews(
    stream: HarnessStreamModel, window: NSWindow
  ) throws -> FourRegionViews {
    expandMinimalComposerDuringInquiry("draft", stream: stream)
    stream.composer.updateDraftFromUser("")
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.composerTextView?.window != nil
          && stream.focusCoordinator.dockFocusView?.window != nil
          && stream.focusCoordinator.dockOtherTextView?.window != nil
      },
      timeout: Support.timeout, "4 域の実 NSView がウィンドウへマウントされる")
    return FourRegionViews(
      composer: try XCTUnwrap(stream.focusCoordinator.composerTextView),
      dock: try XCTUnwrap(stream.focusCoordinator.dockFocusView),
      dockOther: try XCTUnwrap(stream.focusCoordinator.dockOtherTextView))
  }

  func awaitRegionAnchor(
    _ region: HarnessFocusCoordinator.ContentRegion,
    stream: HarnessStreamModel,
    window: OrbeWindowFake
  ) throws -> NSView {
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        guard let anchor = stream.focusCoordinator.anchorView(for: region),
          anchor.window != nil, !anchor.isHiddenOrHasHiddenAncestor
        else { return false }
        return anchor.bounds.width > 0 && anchor.bounds.height > 0
      },
      timeout: Support.timeout, "領域アンカー \(region) の非空レイアウト完了")
    return try XCTUnwrap(stream.focusCoordinator.anchorView(for: region))
  }

  func makeRegionOtherView(
    matching anchor: NSView,
    in hostView: HarnessTabHostView,
    withSelection: Bool = false
  ) -> NSTextView {
    let rect = anchor.convert(anchor.bounds, to: hostView)
    let other = NSTextView(frame: rect)
    if withSelection {
      other.string = "selected region text"
      other.setSelectedRange(NSRange(location: 0, length: 8))
    }
    hostView.addSubview(other)
    return other
  }
}
