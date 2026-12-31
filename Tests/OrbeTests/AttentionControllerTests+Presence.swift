import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension AttentionControllerTests {
  @MainActor private func openWindowWithTwoTabs() -> WindowController {
    SessionController.saveWorkspaces(tabs: 2)
    UserPresence.makeOverride = { [user] in user.presence }
    let window = OrbeWindowFake()
    let wc = WindowController(window: window, terminals: TabTerminalsFake())
    wc.dismissPalette()
    window.isKey = true
    pumpMain(until: { wc.current.tabs.allSatisfy(\.activated) }, "前提: タブが起動している")
    return wc
  }

  @MainActor func testOpeningTheListReadsTheVisibleTabSoThatEnterReachesTheWaitingTab() throws {
    let wc = openWindowWithTwoTabs()
    let (shown, waiting) = (wc.current.tabs[0], wc.current.tabs[1])
    setReportedState(waiting, "waiting")
    user.pass(5)
    setReportedState(shown, "done")
    wc.session.attention.refresh()
    XCTAssertEqual(
      wc.attentionStore.rows.map(\.source), [.tab(shown.id), .tab(waiting.id)], "前提")

    user.reading.secondsSinceOperation = 0
    wc.showAttentionPalette()
    wc.model.attentionPalette?.activate()
    XCTAssertTrue(wc.activeTab === waiting, "いま見ているタブへ移ろうとした")
  }

  @MainActor func testACompletionStaysUnreadUntilTheUserOperatesAfterIt() throws {
    let session = startWithTwoTabs()
    let attention = session.attention
    let shown = session.current.tabs[0]
    let screen = ScreenVisibility(isKey: true)
    attention.screenDidChange(screen)

    user.pass(5)
    setReportedState(shown, "done")
    XCTAssertEqual(shown.agentState, "done", "操作の後に届いた完了を、読んだことにした")
    XCTAssertEqual(sound.played.count, 0, "見ているタブの完了で鳴らした")

    user.reading.secondsSinceInput = 0
    attention.screenDidChange(screen)
    XCTAssertEqual(shown.agentState, "done", "マウスを動かしただけで、読んだことにした")

    user.reading.secondsSinceOperation = 0
    user.reading.isLocked = true
    attention.screenDidChange(screen)
    XCTAssertEqual(shown.agentState, "done", "ロックしているのに、読んだことにした")

    user.reading.isLocked = false
    attention.screenDidChange(screen)
    XCTAssertEqual(shown.agentState, "idle")
  }

  @MainActor func testOperatingTheWindowReadsTheCompletionOfTheVisibleTab() throws {
    let wc = openWindowWithTwoTabs()
    let shown = wc.current.tabs[0]
    user.pass(5)
    setReportedState(shown, "done")
    wc.session.attention.refresh()

    NSApp.sendEvent(.key("a", []))
    XCTAssertEqual(shown.agentState, "done", "ウィンドウの外の操作で、読んだことにした")
    NSApp.sendEvent(.mouse(.otherMouseDown, at: .zero, in: wc.window))
    XCTAssertEqual(shown.agentState, "idle", "ウィンドウを操作しても、完了が残る")
  }

  @MainActor private func holdRequest(in tab: WorkspaceTab, of wc: WindowController) {
    wc.session.acceptsDeviceAnswers = { true }
    setReportedState(tab, "working")
    tab.terminalBody?.applyProgramStatus(ProgramStatus(state: .working, app: "claude-code"))
    tab.terminalBody?.raise(.raised(subject: "ls", subagentId: "a-1"))
    wc.session.attention.refresh()
    XCTAssertTrue(tab.hasHeldRequest, "前提: 見ている人がいない")
  }

  @MainActor func testARequestHeldWhileTheUserIsAwayAppearsWhenTheyOperateTheWindow() throws {
    let wc = openWindowWithTwoTabs()
    let shown = wc.current.tabs[0]
    user.pass(UserPresence.awayDelay)
    holdRequest(in: shown, of: wc)

    user.reading = UserPresence.Reading()
    NSApp.sendEvent(.mouse(.otherMouseDown, at: .zero, in: wc.window))
    pumpMain(until: { !shown.hasHeldRequest }, "確認が画面に出ない")
  }

  @MainActor func testARequestHeldWhileTheMacIsLockedAppearsWhenItIsUnlocked() throws {
    let wc = openWindowWithTwoTabs()
    let shown = wc.current.tabs[0]
    user.change { $0.isLocked = true }
    holdRequest(in: shown, of: wc)

    user.change { $0.isLocked = false }
    pumpMain(until: { !shown.hasHeldRequest }, "確認が画面に出ない")
  }

  @MainActor func testLeavingAVisibleTabReadsItOnlyWhenTheUserOperatedAfterTheCompletion() throws {
    let session = startWithTwoTabs()
    let (first, second) = (session.current.tabs[0], session.current.tabs[1])
    let back = try XCTUnwrap(session.workspaces.firstIndex { $0.name == "back" })
    let attention = session.attention
    let leaving: [(String, () -> Void)] = [
      ("別のタブを選ぶ", { session.select(.tab(second)) }),
      ("エディターを開く", { session.setShowsEditor(true) }),
      ("workspace を替える", { session.switchWorkspace(to: back) }),
      ("workspace を作る", { session.createWorkspace(name: "new", rootPath: "/tmp") }),
      ("ほかのアプリへ移る", { attention.screenDidChange(ScreenVisibility()) }),
    ]
    for (name, leave) in leaving {
      for (secondsSinceOperation, state) in [(5.0, "done"), (0, "idle")] {
        user.reading = UserPresence.Reading()
        attention.screenDidChange(ScreenVisibility(isKey: true))
        session.select(first)
        XCTAssertTrue(attention.visibleTab === first, "前提")
        setReportedState(first, "working")
        user.pass(5)
        setReportedState(first, "done")

        user.reading.secondsSinceOperation = secondsSinceOperation
        leave()
        XCTAssertFalse(attention.visibleTab === first, "前提: \(name)")
        XCTAssertEqual(first.agentState, state, "\(name)、\(secondsSinceOperation) 秒前の操作")
      }
    }
  }

  @MainActor func testAnUnattendedMacNotifiesEvenForTheTabOnTheScreen() throws {
    let session = startWithTwoTabs()
    let attention = session.attention
    let shown = session.current.tabs[0]
    attention.screenDidChange(ScreenVisibility(isKey: true))
    setReportedState(shown, "waiting")
    XCTAssertTrue(attention.watchedTab === shown)
    XCTAssertEqual(sound.played.count, 0)

    let unattended: [(String, (inout UserPresence.Reading) -> Void)] = [
      ("ロック", { $0.isLocked = true }),
      ("消灯", { $0.isDisplayAsleep = true }),
      ("別の利用者", { $0.isOnConsole = false }),
      ("離席", { $0.secondsSinceInput = UserPresence.awayDelay }),
    ]
    for (index, (name, leave)) in unattended.enumerated() {
      user.reading = UserPresence.Reading()
      setReportedState(shown, "working")
      leave(&user.reading)
      XCTAssertNil(attention.watchedTab, name)
      setReportedState(shown, "waiting")
      XCTAssertEqual(sound.played.count, index + 1, name)
    }
  }

  @MainActor func testLeavingTheMacIsNoticedWhileTheVisibleTabNeedsAttention() throws {
    let session = startWithTwoTabs()
    let attention = session.attention
    let shown = session.current.tabs[0]
    attention.screenDidChange(ScreenVisibility(isKey: true))
    nextTurn()
    XCTAssertEqual(user.clock.scheduled.count, 0, "知らせるものが無い間は、離席を待たない")

    setReportedState(shown, "waiting")
    pumpMain(until: { !self.user.clock.scheduled.isEmpty }, "離席を待たない")
    var watched: [Bool] = []
    let previous = attention.onUpdate
    attention.onUpdate = {
      previous?()
      watched.append(attention.watchedTab != nil)
    }

    user.pass(60)
    user.reading.secondsSinceInput = 0
    user.pass(60)
    pumpMain(until: { watched == [true] }, "入力が続いているのに、離席とみなした")
    user.pass(60)
    pumpMain(until: { watched == [true, false] }, "離席に気づかない")
    user.reading.secondsSinceInput = 0
    user.pass(UserPresence.awayDelay)
    pumpMain(until: { watched == [true, false, false] }, "戻った後、もう一度席を離れたことに気づかない")

    user.reading.secondsSinceInput = 0
    setReportedState(shown, "working")
    pumpMain(until: { watched.count == 4 }, "前提")
    XCTAssertEqual(user.clock.scheduled.count, 0, "知らせるものが無い間は、離席を待たない")
  }
}
