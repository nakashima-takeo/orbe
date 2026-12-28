import Darwin
import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class EndedTerminalTests: OrbeTestCase {
  func testReadingATerminalThatEndedWithoutAScreenIsAnsweredAfterItsConnectionIsLost() throws {
    try useUserConfig("wait-after-command = true")
    let paths = TerminalHostPaths(stateDirectory: TestScratch.caseDir)
    let listener = try UnixSocket.listen(at: paths.socket)
    defer { Darwin.close(listener) }
    let link = MainActor.assumeIsolated {
      TerminalHostLink(paths) { _ throws(TerminalHostLink.ConnectFailure) in throw .notBundled }
    }
    let terminals = HostTerminals(paths, link: link, hostState: .connected)
    let terminal = terminals.makeTerminal(for: 1)
    defer { terminal.close() }
    terminal.reconnect(
      to: RunningTerminal(id: TerminalID(1), title: nil, workingDirectory: "/tmp", kept: nil))
    nextTurn()
    let host = FramedConnection(
      descriptor: try UnixSocket.accept(from: listener), receiveQueue: .main, sendQueue: .main)
    host.begin(onFrame: { _ in }, onClose: {})
    let exit = ShellExit(status: .code(0), runtime: .seconds(1))
    host.send(HostMessage.attached.frames + HostMessage.exited(exit).frames)
    pumpMain(until: { !terminal.acceptsInput }, "前提: シェルの終了が届く")
    var answers: [String] = []
    terminal.readText(scrollback: true) { answers.append($0) }
    nextTurn()
    XCTAssertEqual(answers, [], "前提: 端末ホストの答えを待っている")

    host.close()

    pumpMain(until: { !answers.isEmpty }, "待っている読み取りに答える")
    terminal.readText(scrollback: true) { answers.append($0) }
    XCTAssertEqual(answers, ["", ""], "待っている読み取りにも、後から来た読み取りにも、空の文字列で答える")
  }
}
