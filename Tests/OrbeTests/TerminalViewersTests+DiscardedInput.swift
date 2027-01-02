import Foundation
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import OrbeTerminalHost

extension TerminalViewersTests {
  private static let owner = "持ち主"
  private static let lines = 5_000

  private struct Connections {
    let host: TestTerminalHost
    let main: HostPeer
    let viewer: HostPeer
    let waitForRemaining: (Int) -> Void
  }

  func testPastedLinesAreNotExecutedAfterTheyAreDiscarded() throws {
    let host = try startTerminalHost()
    for (name, isViewerLeft, isMainLeft) in [
      ("画面が付いている間", false, false), ("画面が離れた後", true, false),
      ("すべての接続が切れた後", true, true),
    ] {
      let executed = try executedLines(on: host) { connections in
        if isViewerLeft { connections.viewer.close() }
        if isMainLeft { connections.main.close() }
        connections.waitForRemaining([isViewerLeft, isMainLeft].count { !$0 })

        let other = try connections.host.peer()
        other.send(.discardInput(owner: Self.owner))
        pumpMain(
          until: { other.messages.contains(.inputDiscarded(owner: Self.owner)) }, "\(name): 捨てた返事")

        guard !isViewerLeft else { return }
        connections.viewer.type("\nlate\n")
        connections.viewer.close()
        connections.waitForRemaining(1)
      }
      XCTAssertLessThan(executed.pasted, 1_000, "\(name): すでにシェルに渡った行だけ")
      XCTAssertEqual(executed.late, 0, "\(name): 捨てた後に読んだ入力")
    }
  }

  func testPastedLinesAreExecutedUnlessTheirOwnerIsDiscarded() throws {
    let executed = try executedLines(on: startTerminalHost()) { connections in
      let others = ["ほかの持ち主", "", Self.name]
      let other = try connections.host.peer()
      others.forEach { other.send(.discardInput(owner: $0)) }
      let replies = others.map(HostMessage.inputDiscarded)
      pumpMain(until: { replies.allSatisfy(other.messages.contains) }, "捨てるものが無くても返す")
      connections.viewer.close()
      connections.waitForRemaining(1)
    }
    XCTAssertEqual(executed.pasted, Self.lines)
  }

  // シェルが読まない間に貼り付け、end の後に読ませて、実行した行を数える。
  private func executedLines(
    on host: TestTerminalHost, _ end: (Connections) throws -> Void
  ) throws -> (pasted: Int, late: Int) {
    let id = host.newID()
    let isReading = TestScratch.caseDir.appendingPathComponent(UUID().uuidString)
    let first = try shownMain(
      host, id,
      """
      stty -echo; echo ready; until [ -e '\(isReading.path)' ]; do sleep 0.02; done
      count=0; late=0
      while read line; do
        case $line in
          run) count=$((count + 1));; late) late=$((late + 1));; end) break;;
        esac
      done
      echo "executed $count, $late."; read line
      """)
    first.waitForText("ready")
    let viewer = try viewer(of: id, on: host, owner: Self.owner)
    viewer.send(.takeControl)
    viewer.send(.paste(Array(String(repeating: "run\n", count: Self.lines).utf8)))
    viewer.send(.pasteEnd)
    let terminal = try host.server.terminal(id)
    pumpMain(until: { terminal.queue.sync { !terminal.process.unwrittenSources.isEmpty } }, "溜まる")

    try end(
      Connections(host: host, main: first, viewer: viewer) { count in
        pumpMain(until: { terminal.queue.sync { terminal.viewers.all.count == count } }, "画面が離れる")
      })
    XCTAssertTrue(FileManager.default.createFile(atPath: isReading.path, contents: nil))
    let main = try host.peer()
    main.send(.open(id))
    main.send(.takeControl)
    main.type("\nend\n")
    try requestScreen(main, Self.size)

    main.waitForText("executed")
    main.waitForText(".")
    let executed = try XCTUnwrap(main.text.firstMatch(of: #/executed (\d+), (\d+)\./#), main.text)
    return try (XCTUnwrap(Int(executed.1)), XCTUnwrap(Int(executed.2)))
  }
}
