import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HostTerminalsCatchUpTests: OrbeTestCase {
  func testWorkBeginsOnceTheLastTerminalCatchesUpOrGoesAway() throws {
    let (host, terminals) = try connectedTerminals(responseLimit: .seconds(600))
    var steps: [String] = []
    terminals.whenCaughtUp { steps.append("begin") }
    XCTAssertEqual(steps, ["begin"], "つなぎ直す端末が無い")
    let exit = ShellExit(status: .code(0), runtime: .zero)
    let endings: [(name: String, end: (FakeHostPeer, any TabTerminal) -> Void)] = [
      ("追いつく", catchUp),
      ("断られる", { peer, _ in peer.send(.refused(.terminalNotFound)) }),
      ("シェルが終わる", { peer, _ in peer.send(.attached, .exited(exit)) }),
      ("タブを閉じる", { _, terminal in terminal.close() }),
      ("端末ホストが落ちる", { _, _ in host.crash() }),
    ]
    for (index, (name, end)) in endings.enumerated() {
      steps = []
      let made = [2 * index + 1, 2 * index + 2].map { reopen($0, in: terminals) }
      made[0].onEvent = { if case .agentReports = $0 { steps.append("report") } }
      terminals.whenCaughtUp { steps.append("begin") }
      pumpMain(until: { host.terminals.count == 2 * index + 2 }, "前提: 2 つの端末を開く")
      let peers = Array(host.terminals.suffix(2))

      peers[0].send(.attached, .reports([.hook(Data("{}".utf8))]))
      pumpMain(until: { !steps.isEmpty }, "\(name): 残っていた報告が届く")
      XCTAssertTrue(made[0].isCatchingUp, "\(name): 今の状態が届く前")
      peers[0].send(.state(.blank))
      pumpMain(until: { !made[0].isCatchingUp }, "\(name): 今の状態が届く")
      nextTurn()
      XCTAssertEqual(steps, ["report"], "\(name): 追いついていない端末が残っている")
      end(peers[1], made[1])

      pumpMain(until: { steps.count > 1 }, name)
      nextTurn()
      XCTAssertEqual(steps, ["report", "begin"], name)
    }
  }

  func testWorkBeginsOnceAtTheLimitWhileATerminalKeepsBeingCut() throws {
    let (host, terminals) = try connectedTerminals(responseLimit: .milliseconds(300))
    let terminal = reopen(1, in: terminals)
    var count = 0
    terminals.whenCaughtUp { count += 1 }

    pumpMain(
      until: {
        host.terminals.forEach { $0.close() }
        return count > 0
      }, "上限の時間で始める")
    XCTAssertTrue(terminal.isCatchingUp)
    let cut = host.terminals.count
    pumpMain(until: { host.terminals.count > cut }, "つなぎ直しを頼む")
    host.terminals[cut].send(.attached, .state(.blank))
    pumpMain(until: { !terminal.isCatchingUp }, "後から追いつく")
    nextTurn()

    XCTAssertEqual(count, 1)
  }

  func testInputPassesStraightThroughOnlyAfterTheScreenIsBack() throws {
    let (host, terminals) = try connectedTerminals(responseLimit: .seconds(600))
    let terminal = reopen(1, in: terminals)
    let ready = countInputReady(terminal)
    _ = try terminal.openScreen()
    pumpMain(until: { host.terminals.count == 1 }, "前提: 端末を開く")

    host.terminals[0].send(.attached, .state(.blank))
    pumpMain(until: { !terminal.isCatchingUp }, "今の状態が届く")
    XCTAssertTrue(terminal.hasRunningShell)
    XCTAssertFalse(terminal.passesInput, "画面を戻す途中")
    XCTAssertFalse(terminal.isAtPrompt)
    nextTurn()
    XCTAssertEqual(ready(), 0)

    host.terminals[0].send(.screenEnd, .atPrompt(true))
    pumpMain(until: { terminal.passesInput }, "画面が戻る")
    pumpMain(until: { terminal.isAtPrompt }, "プロンプトに戻る")
    nextTurn()
    XCTAssertEqual(ready(), 1)
  }

  func testATerminalWithoutAScreenIsReadyOnceItsStateIsKnown() throws {
    let (host, terminals) = try connectedTerminals(responseLimit: .seconds(600))
    let terminal = reopen(1, in: terminals)
    let ready = countInputReady(terminal)
    pumpMain(until: { host.terminals.count == 1 }, "前提: 端末を開く")

    host.terminals[0].send(.attached)
    pumpMain(until: { terminal.passesInput }, "結び付く")
    nextTurn()
    XCTAssertEqual(ready(), 0)
    host.terminals[0].send(.state(.blank))
    pumpMain(until: { ready() > 0 }, "今の状態が届く")
    nextTurn()
    XCTAssertEqual(ready(), 1)
  }

  private func countInputReady(_ terminal: any TabTerminal) -> () -> Int {
    var count = 0
    terminal.onEvent = { if case .inputReady = $0 { count += 1 } }
    return { count }
  }

  private func catchUp(_ peer: FakeHostPeer, _ terminal: any TabTerminal) {
    var isAttached = false
    terminal.onEvent = { _ in isAttached = true }
    peer.send(.attached, .title("title"))
    pumpMain(until: { isAttached }, "結び付く")
    nextTurn()
    peer.send(.state(.blank))
  }

  private func connectedTerminals(
    responseLimit: DispatchTimeInterval
  ) throws -> (host: FakeTerminalHost, terminals: HostTerminals) {
    let host = try FakeTerminalHost()
    addTeardownBlock { host.stop() }
    let link = TerminalHostLink(host.paths) { _ throws(TerminalHostLink.ConnectFailure) in
      throw .notBundled
    }
    let terminals = HostTerminals(host.paths, link: link, responseLimit: responseLimit)
    terminals.start()
    pumpMain(until: { terminals.hostState == .connected }, "\(terminals.hostState)")
    return (host, terminals)
  }

  private func reopen(_ id: Int, in terminals: HostTerminals) -> any TabTerminal {
    let terminal = terminals.makeTerminal(for: id)
    addTeardownBlock { terminal.close() }
    terminal.reconnect(
      to: RunningTerminal(id: TerminalID(id), title: nil, workingDirectory: "/usr", kept: nil))
    return terminal
  }
}
