import Foundation
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

extension TerminalViewersTests {
  func testPastedLinesAreNotExecutedAfterTheyAreDiscarded() throws {
    XCTAssertLessThan(try executedLines { $0.send(.discardInput) }, 1_000, "すでにシェルに渡った行だけ")
  }

  func testPastedLinesAreExecutedWhenTheConnectionIsOnlyLost() throws {
    XCTAssertEqual(try executedLines { $0.close() }, 5_000)
  }

  // シェルが読まない間に 5,000 行を貼り付け、end の後に読ませて、実行した行を数える。
  private func executedLines(_ end: (HostPeer) -> Void) throws -> Int {
    let host = try startTerminalHost()
    let id = host.newID()
    let isReading = TestScratch.caseDir.appendingPathComponent("reading")
    let main = try shownMain(
      host, id,
      """
      stty -echo; echo ready; until [ -e '\(isReading.path)' ]; do sleep 0.02; done; count=0
      while read line; do
        case $line in run) count=$((count + 1));; end) break;; esac
      done
      echo "executed $count."; read line
      """)
    main.waitForText("ready")
    let viewer = try viewer(of: id, on: host)
    viewer.send(.takeControl)
    viewer.send(.paste(Array(String(repeating: "run\n", count: 5_000).utf8)))
    viewer.send(.pasteEnd)

    end(viewer)
    viewer.type("run\n")
    pumpMain(
      until: { viewer.messages.contains(.inputDiscarded) || main.grids.last == grid(Self.size) },
      "捨てた返事か、画面が離れた知らせ")
    XCTAssertTrue(FileManager.default.createFile(atPath: isReading.path, contents: nil))
    main.send(.takeControl)
    main.type("\nend\n")
    main.send(.discardInput)

    main.waitForText(".")
    XCTAssertEqual(main.unsupportedKinds, [24], "主の画面の入力は捨てない")
    let executed = try XCTUnwrap(main.text.firstMatch(of: #/executed (\d+)\./#))
    return try XCTUnwrap(Int(executed.1))
  }
}
