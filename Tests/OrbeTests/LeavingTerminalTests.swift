import AppKit
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class LeavingTerminalTests: OrbeTestCase {
  func testReportsArrivingAsTheTerminalsAreLeftAreNeitherAppliedNorAnswered() throws {
    let host = try FakeTerminalHost()
    addTeardownBlock { host.stop() }
    let link = TerminalHostLink(host.paths) { _ throws(TerminalHostLink.ConnectFailure) in
      throw .notBundled
    }
    let terminals = HostTerminals(host.paths, link: link, hostState: .connected)
    var applied: [String] = []
    func terminal(_ id: Int, _ name: String) -> any TabTerminal {
      let terminal = terminals.makeTerminal(for: id)
      addTeardownBlock { terminal.close() }
      terminal.onEvent = { if case .agentReports = $0 { applied.append(name) } }
      terminal.reconnect(
        to: RunningTerminal(id: TerminalID(id), title: nil, workingDirectory: "/usr", kept: nil))
      return terminal
    }
    // 離れる処理は、画面があれば surface の入力を書き終えるのを待ってから、無ければすぐに、接続を閉じる。
    let names = ["画面の無い端末", "画面のある端末"]
    let made = names.enumerated().map { terminal($0.offset + 1, $0.element) }
    let view = SurfaceView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), terminal: made[1])
    XCTAssertNotNil(made[1].makeSurface(in: view))
    pumpMain(until: { host.terminals.count == 2 }, "前提: 2 つの端末を開く")
    host.terminals.forEach { $0.send(.attached, .state(.blank)) }
    pumpMain(
      until: { host.terminals.map(\.requests.count) == [3, 4] },
      "前提: どちらも結び付き、2 つ目だけが画面を求める: \(host.requests)")
    host.terminals.forEach { $0.send(.reports([Data("{}".utf8)]), .atPrompt(true)) }
    nextTurn()
    XCTAssertTrue(sleepUntil(10) { !terminals.needsConfirmQuit }, "前提: 報告が接続に届く")
    XCTAssertEqual(applied, [], "前提: main は報告をまだ受け取っていない")

    terminals.terminals.forEach { $0.leave {} }

    pumpMain(until: { host.peers.allSatisfy(\.isClosed) }, "接続を閉じる")
    XCTAssertEqual(applied, [])
    for (name, peer) in zip(names, host.terminals) {
      XCTAssertFalse(peer.requests.contains(.reportsApplied), name)
    }
  }
}
