import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerTerminalReplacementTests {
  private func lose(_ terminals: [TabTerminalFake], showsNotice: Bool = false) {
    terminals.forEach { $0.status = .lost }
    tabTerminals.onLost?(showsNotice)
  }

  private func terminal(of tab: WorkspaceTab) -> TabTerminalFake? {
    tab.terminalBody?.terminal as? TabTerminalFake
  }

  func testLostTerminalsAreReopenedInTheSameTabs() throws {
    let wc = try restore(tabCounts: [1, 1], window: OrbeWindowFake())
    _ = try wc.controlConfigSet(
      key: "agent-command-claude", value: "custom-claude", scope: "global", workspaceId: nil
    ).get()
    for command in ["make watch", nil] {
      _ = try wc.controlSpawn(
        workspaceId: nil, cwd: nil, command: command, openedByJob: command != nil
      ).get()
    }
    let background = wc.workspaces[1].tabs[0]
    wc.mountTab(background, in: wc.workspaces[1])
    pumpMain(until: { terminals.allSatisfy { !$0.launches.isEmpty } }, "前提: どの端末も起動している")
    let job = try XCTUnwrap(wc.current.tabs.first(where: \.isJobTab))
    let agents = zip(wc.current.tabs.filter { !$0.isJobTab }, ["s-1", "s-2"])
    for (tab, sessionId) in agents { setReportedState(tab, "working", sessionId: sessionId) }
    terminal(of: job)?.onEvent?(.pwd("/private/tmp"))
    terminal(of: job)?.onEvent?(.title("make"))
    job.explicitTitle = "監視"
    let ids = wc.workspaces.map { $0.tabs.map(\.id) }
    let ended = terminals

    lose(ended)

    pumpMain(
      until: { wc.current.tabs.allSatisfy { terminal(of: $0)?.isInWindow == true } },
      "前面の workspace の端末が開き直らない")
    XCTAssertEqual(wc.workspaces.map { $0.tabs.map(\.id) }, ids)
    XCTAssertEqual(ended.map(\.ending), Array(repeating: .outOfWindow, count: 4))
    for (tab, sessionId) in agents {
      XCTAssertEqual(terminal(of: tab)?.launches.count, 1)
      XCTAssertTrue(
        try XCTUnwrap(terminal(of: tab)?.launches.first?.command).contains(sessionId), "会話を再開する")
      XCTAssertNil(
        wc.sessionLog.lastEvent(sessionId: sessionId)?.closeOrigin, "会話の終わりを記録している")
    }
    XCTAssertEqual(terminal(of: job)?.launches.map(\.command), [nil], "指定したコマンドは実行し直さない")
    XCTAssertEqual(terminal(of: job)?.launches.map(\.cwd), ["/private/tmp"])
    XCTAssertEqual(job.explicitTitle, "監視")
    XCTAssertEqual(job.terminalBody!.title, "")
    XCTAssertTrue(job.isJobTab)
    XCTAssertEqual(terminal(of: background)?.launches.count, 0, "背景の workspace は、選ぶまで起動しない")
  }

  func testLostTerminalsStartAgainOnlyAfterTheNextListArrives() throws {
    let wc = try restore(tabCounts: [2])
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: どのタブの画面もウィンドウに載っている")

    tabTerminals.isListing = true
    lose(terminals)

    pumpMain(
      until: { terminal(of: wc.current.tabs[0])?.isInWindow == true }, "選んでいるタブの画面が出ない")
    nextTurn()
    XCTAssertEqual(terminals[2...].map(\.launches.count), [0, 0])

    tabTerminals.finishListing()

    pumpMain(
      until: { terminals[2...].allSatisfy { $0.launches.count == 1 } }, "一覧の後に起動しない")
  }

  func testATerminalWaitingToStartIsLeftAsItIs() throws {
    let wc = try restore(tabCounts: [2])
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: どのタブの画面もウィンドウに載っている")
    let waiting = terminals[1]
    waiting.status = .preparing

    lose([terminals[0]])

    XCTAssertTrue(terminal(of: wc.current.tabs[1]) === waiting)
    XCTAssertNil(waiting.ending)
    XCTAssertTrue(waiting.isInWindow)
  }

  func testEveryReopenedTabReportsThatItsAgentStateIsGone() throws {
    let wc = try restore(tabCounts: [2])
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: どのタブの画面もウィンドウに載っている")
    setReportedState(wc.current.tabs[0], "working", sessionId: "s-1")
    let wire = connect(to: wc)
    defer { wire.teardown() }
    let listed = wire.request(id: 1, method: "list_workspaces")
    let before = (listed?["result"] as? [String: Any])?["seq"]

    lose(terminals)

    for (index, tab) in wc.current.tabs.enumerated() {
      let response = wire.request(
        id: 2 + index, method: "wait_for_event",
        params: ["tabId": tab.id, "after": try XCTUnwrap(before), "timeoutMs": 1000])
      let event = (response?["result"] as? [String: Any])?["event"] as? [String: Any]
      XCTAssertEqual(event?["kind"] as? String, "agent_state", "タブ \(index)")
      XCTAssertEqual(event?["value"] as? String, "clear", "タブ \(index)")
    }
  }

  func testAReopenedTabKeepsItsConversationNameAndLosesItsProgramsTitle() throws {
    let wc = try restore(tabCounts: [2])
    _ = try wc.controlConfigSet(
      key: "agent-command-claude", value: "custom-claude", scope: "global", workspaceId: nil
    ).get()
    wc.sessionTitleTracker?.stop()
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: どのタブの画面もウィンドウに載っている")
    let (agent, shell) = (wc.current.tabs[0], wc.current.tabs[1])
    setReportedState(agent, "working", sessionId: "s-1")
    agent.terminalBody!.applySessionTitle(
      .found("会話名"), for: try XCTUnwrap(agent.terminalBody?.agentSlot.identity))
    for tab in [agent, shell] { tab.report(.title("make")) }
    let wire = connect(to: wc)
    defer { wire.teardown() }
    let listed = wire.request(id: 1, method: "list_workspaces")
    let before = try XCTUnwrap((listed?["result"] as? [String: Any])?["seq"])

    lose(terminals)

    XCTAssertEqual([agent, shell].map { $0.displayTitle(workspaceRoot: "/tmp") }, ["会話名", "tmp"])
    let response = wire.request(
      id: 2, method: "wait_for_event",
      params: ["kinds": ["title"], "after": before, "timeoutMs": 1000])
    let event = (response?["result"] as? [String: Any])?["event"] as? [String: Any]
    XCTAssertEqual(event?["tabId"] as? Int, shell.id)
    XCTAssertEqual(event?["value"] as? String, "tmp")
  }

  func testATabThatStaysWithoutAShellEndsItsConversationOnce() throws {
    let endings: [(name: String, end: (TabTerminalFake) -> Void)] = [
      ("画面を残す終了", { $0.onEvent?(.exitedStayingOpen) }),
      ("起動の失敗", { $0.status = .launchFailed(.unreadableInput) }),
    ]
    let wc = try restore(tabCounts: [endings.count * 2])
    pumpMain(until: { terminals.allSatisfy { !$0.launches.isEmpty } }, "前提: 起動している")
    let wire = connect(to: wc)
    defer { wire.teardown() }

    for (index, tab) in wc.current.tabs.enumerated() {
      let (name, end) = endings[index / 2]
      let sessionId = index % 2 == 0 ? "s-\(index)" : nil
      if let sessionId { setReportedState(tab, "working", sessionId: sessionId) }
      let listed = wire.request(id: 1, method: "list_workspaces")
      let before = try XCTUnwrap((listed?["result"] as? [String: Any])?["seq"] as? Int)
      let terminal = try XCTUnwrap(terminal(of: tab))

      end(terminal)

      let first = agentStateEvent(of: tab, after: before, timeoutMs: 5000, on: wire)
      XCTAssertEqual(first?["value"] as? String, "clear", name)
      let seq = try XCTUnwrap(first?["seq"] as? Int)
      XCTAssertNil(agentStateEvent(of: tab, after: seq, timeoutMs: 50, on: wire), name)
      guard let sessionId else { continue }
      XCTAssertEqual(tab.terminalBody?.agentSlot, AgentSlot.none, name)
      XCTAssertNil(KeptTab(terminal.kept).agent, "開き直すと会話が戻る: \(name)")
      _ = try wc.controlCloseTab(tabId: tab.id).get()
      let ends = wc.sessionLog.events.filter { $0.sessionId == sessionId }.map(\.closeOrigin)
      XCTAssertEqual(ends, [nil, .process], name)
    }
  }

  private func agentStateEvent(
    of tab: WorkspaceTab, after seq: Int, timeoutMs: Int, on wire: ControlWire
  ) -> [String: Any]? {
    let response = wire.request(
      id: 2, method: "wait_for_event",
      params: ["tabId": tab.id, "kinds": ["agent_state"], "after": seq, "timeoutMs": timeoutMs])
    return (response?["result"] as? [String: Any])?["event"] as? [String: Any]
  }

  func testLaunchingAnAgentEndsAsSoonAsItsTerminalFailsToStart() throws {
    let wc = try restore(tabCounts: [1])
    _ = try wc.controlConfigSet(
      key: "agent-command-claude", value: "custom-claude", scope: "global", workspaceId: nil
    ).get()
    let wire = connect(to: wc)
    defer { wire.teardown() }
    let failure = TerminalStatus.launchFailed(.unreadableInput)
    for failsAtOnce in [true, false] {
      tabTerminals.statusOnStart = failsAtOnce ? failure : nil
      for method in ["spawn_agent", "resume_agent"] {
        let name = "\(method)、起動の呼び出しの中で失敗する: \(failsAtOnce)"
        let count = terminals.count
        var params = ["command": "claude"]
        if method == "resume_agent" { params["sessionId"] = "s-\(failsAtOnce)" }
        wire.send(["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        pumpMain(until: { terminals.dropFirst(count).last?.launches.count == 1 }, name)

        if !failsAtOnce { terminals.last?.status = failure }

        let error = wire.nextResponse()?["error"] as? [String: Any]
        XCTAssertEqual(error?["code"] as? Int, -32000, name)
        XCTAssertEqual(error?["message"] as? String, "agent exited", name)
      }
    }
  }

  func testNoTabIsOpenedWhileTerminalsCannotStart() throws {
    let wc = try restore(tabCounts: [1])
    _ = try wc.controlConfigSet(
      key: "agent-command-claude", value: "custom-claude", scope: "global", workspaceId: nil
    ).get()
    tabTerminals.isUnavailable = true

    let results = [
      "spawn": wc.controlSpawn(workspaceId: nil, cwd: nil, command: nil, openedByJob: false),
      "spawn_agent": wc.controlSpawnAgent(
        command: "claude", workspaceId: nil, cwd: nil, prompt: nil, openedByJob: false
      ).map(\.tabId),
      "resume_agent": wc.controlResumeAgent(
        command: "claude", sessionId: "s-1", workspaceId: nil, cwd: nil, openedByJob: false
      ).map(\.tabId),
    ]

    for (method, result) in results {
      guard case .failure(let refusal) = result else {
        XCTFail("\(method): \(result)")
        continue
      }
      XCTAssertEqual(refusal.code, -32000, method)
    }
    XCTAssertEqual(wc.current.tabs.count, 1)
  }

  func testTheNoticeAppearsOnlyWhenAShellWasLostAndAllowsQuitting() throws {
    let wc = try restore(tabCounts: [1], window: OrbeWindowFake())
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: タブの画面がウィンドウに載っている")

    lose([], showsNotice: true)
    XCTAssertNil(wc.window.attachedSheet, "失われたシェルが無いのに知らせている")
    lose(terminals, showsNotice: false)
    XCTAssertNil(wc.window.attachedSheet)
    lose([try XCTUnwrap(terminals.last)], showsNotice: true)

    let sheet = try XCTUnwrap(wc.window.attachedSheet)
    XCTAssertFalse(sheet.preventsApplicationTerminationWhenModal)

    lose([try XCTUnwrap(terminals.last)], showsNotice: true)
    wc.window.endSheet(sheet)
    XCTAssertNil(wc.window.attachedSheet, "同じ知らせが重なっている")
    lose([try XCTUnwrap(terminals.last)], showsNotice: true)
    XCTAssertNotNil(wc.window.attachedSheet)
  }

  func testWithoutUILostTerminalsAreReopenedWithoutTheNotice() throws {
    let wc = try restore(tabCounts: [1], window: OrbeWindowFake(), presentsUI: false)
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: タブの画面がウィンドウに載っている")

    lose(terminals, showsNotice: true)

    XCTAssertNil(wc.window.attachedSheet)
    pumpMain(
      until: { terminals.count == 2 && terminals[1].launches.count == 1 }, "失われた端末が開き直らない")
  }

  func testTheStatusShownInTheWindowIsRemovedAfterItsTabLeavesTheWindow() throws {
    let wc = try restore(tabCounts: [1, 1], window: OrbeWindowFake())
    pumpMain(until: { terminals[0].isInWindow }, "前提: タブの画面がウィンドウに載っている")
    terminals[0].status = .hostStopped
    let front = try XCTUnwrap(wc.window.firstResponder as? TerminalStatusFront)
    wc.switchWorkspace(to: 1)
    XCTAssertNil(front.window, "前提: 表示がウィンドウから外れている")

    terminals[0].status = .available

    XCTAssertNil(front.superview)
  }

  func testAWindowCommandWorksWhileTextInTheStatusIsSelected() throws {
    let wc = try restore(tabCounts: [2], window: OrbeWindowFake())
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: どのタブの画面もウィンドウに載っている")
    terminals[0].status = .hostStopped
    let front = try XCTUnwrap(wc.window.firstResponder as? TerminalStatusFront)
    let text = NSTextView()
    front.addSubview(text)
    XCTAssertTrue(wc.window.makeFirstResponder(text), "前提: 表示の中の文字がフォーカスを持つ")

    XCTAssertTrue(front.performKeyEquivalent(with: try key("w", .command)))

    pumpMain(until: { wc.current.tabs.count == 1 }, "⌘W でタブが閉じない")
  }

  func testFilesAreNotDroppedBehindTheStatus() throws {
    let wc = try restore(tabCounts: [1], window: OrbeWindowFake())
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: タブの画面がウィンドウに載っている")
    let surface = try XCTUnwrap(wc.current.tabs[0].terminalBody?.surfaceView)
    let pasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/a") as NSURL])
    MainActor.assumeIsolated {
      let drag = FakeDraggingInfo(at: .zero, pasteboard: pasteboard)
      XCTAssertEqual(surface.draggingEntered(drag), .copy, "前提: 端末がファイルを受ける")

      terminals[0].status = .preparing

      XCTAssertEqual(surface.draggingEntered(drag), [])
      XCTAssertFalse(surface.performDragOperation(drag))
    }
  }

  func testTheStatusReceivesKeysOnlyWhenTheTerminalCannotUseThem() throws {
    let wc = try restore(tabCounts: [2], window: OrbeWindowFake())
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: どのタブの画面もウィンドウに載っている")
    let terminal = terminals[0]
    let surface = try XCTUnwrap(wc.current.tabs[0].terminalBody?.surfaceView)
    XCTAssertTrue(wc.window.firstResponder === surface, "前提: 端末が入力を受けている")

    for status in [TerminalStatus.preparing, .notResponding(hasRunningShells: true), .disconnected]
    {
      terminal.status = status
      XCTAssertTrue(wc.window.firstResponder === surface, "\(status)")
      let front = try XCTUnwrap(
        wc.current.tabs[0].terminalBody?.face?.subviews.lazy.compactMap {
          $0 as? TerminalStatusFront
        }.first)
      front.keyDown(with: try key("\r"))
      XCTAssertEqual(terminal.recoveries, 0, "表示の中の文字を選んだ後の Enter で、操作が働く: \(status)")
    }

    terminal.status = .hostStopped
    let front = try XCTUnwrap(wc.window.firstResponder as? TerminalStatusFront)
    front.keyDown(with: try key("a"))
    front.keyDown(with: try key("\r", isARepeat: true))
    for modifier in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
      front.keyDown(with: try key("\r", modifier))
    }
    XCTAssertEqual(terminal.recoveries, 0)
    front.keyDown(with: try key("\r"))
    XCTAssertEqual(terminal.recoveries, 1)

    terminal.status = .launchFailed(.unreadableInput)
    front.keyDown(with: try key("\r"))
    XCTAssertEqual(terminal.recoveries, 1, "操作の無い状態で Enter が働いている")

    terminal.status = .hostLaunchFailed(.notBundled)
    terminal.statusAfterRecovery = .available
    front.keyDown(with: try key("\r"))
    XCTAssertEqual(terminal.recoveries, 2)
    XCTAssertTrue(wc.window.firstResponder === surface, "使えるようになっても、入力が端末へ戻らない")
    XCTAssertNil(front.superview)

    terminal.status = .hostStopped
    let status = try XCTUnwrap(wc.window.firstResponder as? TerminalStatusFront)
    XCTAssertTrue(status.performKeyEquivalent(with: try key("w", .command)))
    pumpMain(until: { wc.current.tabs.count == 1 }, "⌘W でタブが閉じない")
  }

  func testTheSearchFieldKeepsItsKeysUntilTheStatusTakesThem() throws {
    let wc = try restore(tabCounts: [1], window: OrbeWindowFake())
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: タブの画面がウィンドウに載っている")
    let surface = try XCTUnwrap(wc.current.tabs[0].terminalBody?.surfaceView)
    surface.perform(.find)
    let bar = try XCTUnwrap(surface.searchBar)
    pumpMain(until: { bar.fieldFocusRestorer() != nil }, "前提: 検索欄が入力を受けている")

    for status in [TerminalStatus.preparing, .notResponding(hasRunningShells: true), .disconnected]
    {
      terminals[0].status = status
      XCTAssertNotNil(bar.fieldFocusRestorer(), "検索のつもりの入力が、端末に届く: \(status)")
    }
    terminals[0].status = .hostStopped
    XCTAssertTrue(wc.window.firstResponder is TerminalStatusFront)
  }

  func testTheSearchFieldDoesNotOpenBehindTheStatus() throws {
    let wc = try restore(tabCounts: [1], window: OrbeWindowFake())
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: タブの画面がウィンドウに載っている")
    let surface = try XCTUnwrap(wc.current.tabs[0].terminalBody?.surfaceView)

    terminals[0].status = .preparing
    surface.perform(.find)
    XCTAssertNil(surface.searchBar)

    terminals[0].status = .available
    surface.perform(.find)
    XCTAssertNotNil(surface.searchBar)
  }

  func testATerminalFailingWhileEnteringTheWindowShowsItsStatusAndReceivesKeysThere() throws {
    tabTerminals.statusOnEnteringWindow = .launchFailed(.unreadableInput)
    let wc = try restore(tabCounts: [1], window: OrbeWindowFake())
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: タブの画面がウィンドウに載っている")

    XCTAssertTrue(wc.window.firstResponder is TerminalStatusFront)
  }

  private func key(
    _ characters: String, _ flags: NSEvent.ModifierFlags = [], isARepeat: Bool = false
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: isARepeat, keyCode: 0))
  }
}
