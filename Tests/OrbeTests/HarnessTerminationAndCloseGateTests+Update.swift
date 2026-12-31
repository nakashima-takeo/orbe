import AppKit
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessTerminationAndCloseGateTests {
  func testTheUpdaterIsFoundInTheSparkleThatIsBuiltIn() {
    XCTAssertEqual(UpdateQuitEvent.updater, "org.sparkle-project.Sparkle.Updater")
  }

  func testQuittingForAnUpdateLeavesTheTerminalsWithoutConfirmation() throws {
    let terminals = TabTerminalsFake()
    terminals.needsConfirmQuit = true
    var ends: [String] = []
    terminals.stopping = { ends.append("stop") }
    terminals.leaving = { ends.append("leave") }
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      terminals: terminals)
    defer { wc.session.finalizeHarnessForTermination() }
    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    window.isScreenOpen = false
    let delegate = AppDelegate.failingOnConfirmation()
    delegate.windowController = wc
    delegate.terminateApp = { [unowned delegate] in
      _ = delegate.applicationShouldTerminate(NSApp)
    }
    var replies: [Bool] = []
    delegate.replyToShouldTerminate = { replies.append($0) }
    var decisions: [Bool] = []

    delegate.quitForUpdate { decisions.append($0) }

    pumpMain(until: { !replies.isEmpty }, "終了が確定する")
    XCTAssertEqual(ends, ["leave"])
    XCTAssertEqual(decisions, [true])
    XCTAssertFalse(window.isOpen, "確認が無いのに、閉じた画面を開いている")
  }

  func testABackgroundQuitSkipsEveryConfirmationAndEndsTheTerminalsAndHubs() throws {
    for (reason, expected) in [(QuitReason.quit, "stop"), (.update, "leave")] {
      let terminals = TabTerminalsFake()
      terminals.needsConfirmQuit = true
      var ends: [String] = []
      terminals.stopping = { ends.append("stop") }
      terminals.leaving = { ends.append("leave") }
      let wc = try restoreWorkspaces(
        [
          WorkspaceState(
            name: "main", rootPath: repo.root, activeTab: 0,
            tabs: [.harness(cwd: repo.root, conversationId: UUID())])
        ], terminals: terminals)
      defer {
        Support.shutdownAll(wc.harnessHubRegistry)
        wc.session.finalizeHarnessForTermination()
      }
      let tab = wc.current.tabs[0]
      edit(try wc.faces(of: tab.group).editor.open(repo.url("a.txt"), as: .pinned))
      _ = try attachBusyHub(to: tab, in: wc, workspace: wc.current)
      XCTAssertEqual(wc.unsavedDocuments().count, 1, "前提: 未保存の文書がある")
      XCTAssertEqual(wc.activeOrWaitingHarnessConversationCount(), 1, "前提: 会話が動いている")
      let delegate = AppDelegate.failingOnConfirmation(launchMode: .backgroundOnly)
      var replies: [Bool] = []
      delegate.replyToShouldTerminate = { replies.append($0) }

      XCTAssertEqual(
        delegate.handleShouldTerminate(for: reason, windowController: wc, jobRunner: nil),
        .terminateLater)

      pumpMain(until: { delegate.terminationState == .readyToTerminate }, "\(reason): 終了が確定する")
      XCTAssertEqual(replies, [true], "\(reason)")
      XCTAssertEqual(ends, [expected])
      XCTAssertFalse(wc.harnessHubRegistry.hasAnyLiveEntries, "\(reason): 会話のプロセスが残っている")
    }
  }

  func testAnOrdinaryQuitAfterACancelledUpdateAsksAndStopsTheTerminals() throws {
    let terminals = TabTerminalsFake()
    terminals.needsConfirmQuit = true
    var ends: [String] = []
    terminals.stopping = { ends.append("stop") }
    terminals.leaving = { ends.append("leave") }
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      terminals: terminals)
    defer { wc.session.finalizeHarnessForTermination() }
    let delegate = AppDelegate.failingOnConfirmation()
    delegate.windowController = wc
    delegate.terminateApp = {}
    var replies: [Bool] = []
    delegate.replyToShouldTerminate = { replies.append($0) }
    var decisions: [Bool] = []
    delegate.quitForUpdate { decisions.append($0) }
    pumpMain(until: { !decisions.isEmpty }, "終了が始まらなければ、断る")
    XCTAssertEqual(decisions, [false])
    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    window.isScreenOpen = false
    var asked: [[HarnessCloseGate.BusyKind]] = []
    delegate.confirmBusy = { kinds, _ in
      XCTAssertTrue(window.isOpen, "画面を閉じたまま確認を出している")
      asked.append(kinds)
      return true
    }

    XCTAssertEqual(delegate.applicationShouldTerminate(NSApp), .terminateLater)

    pumpMain(until: { !ends.isEmpty }, "端末を止め始める")
    nextTurn()
    XCTAssertEqual(
      replies, [true],
      "testQuitWaitsForTheTerminalsToStop の対の確認: 端末が止まると、同じ時点で終了が確定する。遅れるなら、そのテストの確認の時点も見直す")
    XCTAssertEqual(asked, [[.terminal]])
    XCTAssertEqual(ends, ["stop"], "更新のための終了と同じように、端末を残している")
    XCTAssertEqual(decisions, [false])
  }

  func testAQuitForAnUpdateIsRefusedWhileAnAppModalIsShown() {
    let delegate = AppDelegate.failingOnConfirmation()
    delegate.terminateApp = { XCTFail("閉じた後に、終了が始まる") }
    delegate.isShowingAppModal = { true }
    var decisions: [Bool] = []

    delegate.quitForUpdate { decisions.append($0) }

    pumpMain(until: { !decisions.isEmpty }, mode: .modalPanel, "アプリモーダルの表示中に答える")
    XCTAssertEqual(decisions, [false])
  }

  func testTheAnswerToAQuitForAnUpdateArrivesBeforeTheControlServerStops() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      terminals: TabTerminalsFake())
    defer { wc.session.finalizeHarnessForTermination() }
    let delegate = AppDelegate.failingOnConfirmation()
    delegate.windowController = wc
    delegate.terminateApp = { [unowned delegate] in
      _ = delegate.applicationShouldTerminate(NSApp)
    }
    delegate.replyToShouldTerminate = { _ in }
    let wire = ControlWire(target: FakeControlTarget())
    defer { wire.teardown() }
    ControlServer.shared.onQuitForUpdate = { delegate.quitForUpdate(onDecision: $0) }

    let response = wire.request(id: 1, method: "quit_for_update")

    XCTAssertEqual((response?["result"] as? [String: Any])?["accepted"] as? Bool, true)
    wire.waitForDisconnect()
    pumpMain(until: { delegate.terminationState == .readyToTerminate }, "終了が確定する")
  }

  func testWorkWaitingForTheTabsDoesNotBeginWhenTheyAreLeftForAnUpdate() throws {
    let host = try FakeTerminalHost()
    addTeardownBlock { host.stop() }
    host.answersList = false
    let link = MainActor.assumeIsolated {
      TerminalHostLink(host.paths) { _ throws(TerminalHostLink.ConnectFailure) in
        throw .notBundled
      }
    }
    let terminals = HostTerminals(host.paths, link: link)
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      terminals: terminals)
    defer { wc.session.finalizeHarnessForTermination() }
    var hasBegun = false
    wc.session.whenListed { hasBegun = true }
    terminals.start()
    pumpMain(until: { host.requests.contains(.listTerminals) }, "一覧を求める")
    let running = RunningTerminal(
      id: TerminalID(1), title: nil, workingDirectory: repo.root, kept: nil)
    host.peers.last?.send(.listedTerminal(running), .terminalListEnd)
    pumpMain(until: { host.terminals.count == 1 }, "つなぎ直しを頼む")
    XCTAssertFalse(hasBegun, "タブが追いつく前に始めている")
    let delegate = AppDelegate.failingOnConfirmation()
    delegate.replyToShouldTerminate = { _ in }

    XCTAssertEqual(
      delegate.handleShouldTerminate(for: .update, windowController: wc, jobRunner: nil),
      .terminateLater)
    pumpMain(until: { delegate.terminationState == .readyToTerminate }, "端末から離れ終わる")
    nextTurn()

    XCTAssertFalse(hasBegun)
  }

  func testOnlyOneQuitForAnUpdateIsAskedAtATimeAndItCanBeAskedAgain() throws {
    let terminals = TabTerminalsFake()
    terminals.needsConfirmQuit = true
    var ends: [String] = []
    terminals.stopping = { ends.append("stop") }
    terminals.leaving = { ends.append("leave") }
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0,
          tabs: [.harness(cwd: repo.root, conversationId: UUID())])
      ], terminals: terminals)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let tab = wc.current.tabs[0]
    edit(try wc.faces(of: tab.group).editor.open(repo.url("a.txt"), as: .pinned))
    _ = try attachBusyHub(to: tab, in: wc, workspace: wc.current)
    let delegate = AppDelegate.failingOnConfirmation()
    delegate.windowController = wc
    delegate.terminateApp = { [unowned delegate] in
      _ = delegate.applicationShouldTerminate(NSApp)
    }
    var decisions: [String] = []
    let request = { [unowned delegate] (name: String) in
      delegate.quitForUpdate { decisions.append("\(name): \($0)") }
    }
    var unsavedAnswers = [false, true]
    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    window.isScreenOpen = false
    var asked: [String] = []
    delegate.confirmUnsaved = { _, _ in
      XCTAssertTrue(window.isOpen, "画面を閉じたまま確認を出している")
      asked.append("unsaved")
      request("確認中")
      return unsavedAnswers.removeFirst()
    }
    delegate.confirmBusy = { kinds, _ in
      asked.append("\(kinds)")
      return false
    }

    request("1 つ目")
    request("2 つ目")
    XCTAssertEqual(decisions, ["2 つ目: false"], "先の要求を処理している間に来た要求は、すぐに拒否する")
    pumpMain(until: { decisions.count == 3 }, "1 つ目に答える")
    XCTAssertEqual(decisions.dropFirst(), ["確認中: false", "1 つ目: false"])
    XCTAssertEqual(asked, ["unsaved"])

    request("取り消した後")
    pumpMain(until: { decisions.count == 5 }, "取り消した後の要求に答える")
    XCTAssertEqual(decisions.dropFirst(3), ["確認中: false", "取り消した後: false"])
    XCTAssertEqual(
      asked, ["unsaved", "unsaved", "\([HarnessCloseGate.BusyKind.harness])"],
      "端末は残るので、確認に含めない")
    XCTAssertEqual(ends, [], "取り消したのに、端末を終えている")
  }
}
