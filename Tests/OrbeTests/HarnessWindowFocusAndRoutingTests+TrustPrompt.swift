import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessWindowFocusAndRoutingTests {
  func testTheTrustPromptTakesTheKeysAndReturnsThemToTheComposer() throws {
    let env = try makeTrustPromptWindow()
    let (window, stream) = (env.window, env.stream)
    let prompt = stream.trustPrompt
    window.makeFirstResponder(try awaitMountedComposer(stream: stream, window: window))
    env.ask()
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    pumpMain(until: { window.firstResponder === dock }, "確認カードへ焦点を移す")
    XCTAssertEqual(prompt.selectedChoice, .trust)

    deliverKeyDown(NSEvent.key("\r", []), to: window)
    XCTAssertTrue(stream.asksTrust, "出た直後の Enter は受け付けない")
    env.advance(0.4)
    deliverKeyDown(.specialKey(.rightArrow), to: window)
    XCTAssertEqual(prompt.selectedChoice, .decline)
    deliverKeyDown(.specialKey(.leftArrow), to: window)
    XCTAssertEqual(prompt.selectedChoice, .trust)
    prompt.handleKey(.confirm, isRepeat: true)
    XCTAssertTrue(stream.asksTrust, "押し続けた Enter は受け付けない")
    stream.openStashPopover()
    XCTAssertEqual(env.wc.model.overlay, .none, "確認中はポップオーバーを開かない")

    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertFalse(stream.asksTrust)
    pumpMain(
      until: { stream.focusCoordinator.activeFocus == .composer }, "入力欄へ焦点を戻す")
    XCTAssertEqual(stream.composer.draft, "!say x")
  }

  func testTheTrustPromptWaitsForAnOpenSearchBeforeTakingTheKeys() throws {
    let env = try makeTrustPromptWindow()
    let (window, stream) = (env.window, env.stream)
    env.showSaved(.other("x"))
    stream.presentSearch()
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.activeFocus == .search
      }, "前提: 検索欄に焦点がある")

    env.showSaved(.repositoryUntrusted(env.target))
    _ = try awaitMountedDockFocus(stream: stream, window: window)
    nextTurn()
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .search)
    XCTAssertTrue(stream.asksTrust)

    env.advance(1)
    stream.closeSearch()
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .dock, "検索を閉じたら確認カードへ移す")
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    XCTAssertTrue(stream.asksTrust, "焦点が移った直後の Enter は受け付けない")
    env.advance(0.4)
    deliverKeyDown(.specialKey(.rightArrow), to: window)
    deliverKeyDown(NSEvent.key("\r", []), to: window)
    XCTAssertFalse(stream.asksTrust, "Enter で選択中のボタンを実行する")
    XCTAssertEqual(env.wc.harnessConfigStore.trustedRepositories(), [])
  }

  func testTheTrustPromptClosesTheStashPopoverAndTakesTheKeys() throws {
    let env = try makeTrustPromptWindow()
    let (wc, window, stream) = (env.wc, env.window, env.stream)
    window.makeFirstResponder(try awaitMountedComposer(stream: stream, window: window))
    wc.showHarnessStashPopover(for: env.tab)
    XCTAssertEqual(wc.model.overlay, .harnessStashPopover, "前提: Stash を開いている")

    env.ask()
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    pumpMain(until: { window.firstResponder === dock }, "確認カードへ焦点を移す")
    XCTAssertEqual(wc.model.overlay, .none)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .dock)
  }

  private struct TrustPromptWindow {
    let wc: WindowController
    let tab: WorkspaceTab
    let window: OrbeWindowFake
    let stream: HarnessStreamModel
    let target: HarnessRepositoryTarget
    let ask: () -> Void
    let showSaved: (HarnessConnectFailure) -> Void
    let advance: (TimeInterval) -> Void
  }

  private func makeTrustPromptWindow() throws -> TrustPromptWindow {
    let dir = TestScratch.caseDir.path
    let (wc, window) = try makeWindowController(dir: dir)
    addTeardownBlock { @MainActor in
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let tab = try openUnconnectedHarnessTab(in: wc, dir: dir)
    let body = try XCTUnwrap(tab.harnessBody)
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    let draft = try XCTUnwrap(body.draftConfig)
    let environment = try XCTUnwrap(body.draftEnvironment)
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: dir))
    var clock: TimeInterval = 5_000
    stream.trustPrompt.confirmGuard.monotonicNow = { clock }
    let stamp = Date(timeIntervalSince1970: 1_000)
    let saved = HarnessSavedConversation(
      id: body.conversationId.uuidString, cwd: dir, workspaceId: wc.current.id,
      workspaceRootPath: dir, title: "x", createdAt: stamp, updatedAt: stamp, closure: nil,
      sessions: [
        HarnessSavedSession(
          id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
          model: nil, agentSessionId: "a1", entries: [.message(text: "過去")])
      ])
    return TrustPromptWindow(
      wc: wc, tab: tab, window: window, stream: stream, target: target,
      ask: {
        body.failFreshConnectImmediately(
          draft: draft, environment: environment, failure: .repositoryUntrusted(target),
          pendingFirstInput: .composer("!say x"))
      }, showSaved: { body.applySavedConversation(saved, failure: $0) },
      advance: { clock += $0 })
  }
}
