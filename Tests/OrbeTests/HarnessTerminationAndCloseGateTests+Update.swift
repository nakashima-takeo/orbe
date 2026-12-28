import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessTerminationAndCloseGateTests {
  func testQuittingForAnUpdateLeavesTheTerminalsWithoutConfirmation() throws {
    let terminals = TabTerminalsFake()
    terminals.needsConfirmQuit = true
    var ends: [String] = []
    terminals.stopping = { ends.append("stop") }
    terminals.leaving = { ends.append("leave") }
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      terminals: terminals)
    defer { wc.finalizeHarnessForTermination() }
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
      wc.finalizeHarnessForTermination()
    }
    let tab = wc.current.tabs[0]
    edit(try tab.group.editor.open(repo.url("a.txt"), as: .pinned))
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
    var asked: [String] = []
    delegate.confirmUnsaved = { _, _ in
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
