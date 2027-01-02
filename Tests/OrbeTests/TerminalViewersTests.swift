import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class TerminalViewersTests: OrbeTestCase {
  static let name = "別の画面"
  static let size = HostedShell.size
  static let otherSize = TerminalSize(columns: 100, rows: 30, cellWidth: 8, cellHeight: 16)
  static let readKey = "dd bs=1 count=1 2>/dev/null"

  override func setUpWithError() throws {
    try super.setUpWithError()
    _ = Ghostty.shared
  }

  func testTheNewKindsKeepTheirForm() {
    let screenSize = #"{"cellHeight":16,"cellWidth":8,"columns":80,"rows":24}"#
    for (message, frame) in [
      (.view(TerminalID(7), name: "名前"), frame(22, #"{"name":"名前","terminal":7}"#)),
      (.takeControl, frame(23, "")),
      (
        .view(TerminalID(7), name: "名前", owner: "印"),
        frame(22, #"{"name":"名前","owner":"印","terminal":7}"#)
      ),
      (.discardInput(owner: "印"), frame(24, #"{"owner":"印"}"#)),
      (.gridReceived, frame(25, "")),
      (
        .requestScreen(size: Self.size, encoding: .vt, historyRows: 5),
        frame(3, #"{"encoding":"vt","historyRows":5,"size":\#(screenSize)}"#)
      ),
    ] as [(ScreenMessage, Frame)] {
      XCTAssertEqual(message.frames, [frame])
      XCTAssertEqual(ScreenMessage(frame), message)
    }
    for (controller, payload) in [
      (nil, #"{"columns":80,"inControl":false,"rows":24}"#),
      ("名前", #"{"columns":80,"controller":"名前","inControl":false,"rows":24}"#),
    ] {
      let message = HostMessage.grid(
        TerminalGrid(columns: 80, rows: 24, isInControl: false, controller: controller))
      let frame = frame(148, payload)
      XCTAssertEqual(message.frames, [frame])
      XCTAssertEqual(HostMessage(frame), message)
    }
    let discarded = frame(149, #"{"owner":"印"}"#)
    XCTAssertEqual(HostMessage.inputDiscarded(owner: "印").frames, [discarded])
    XCTAssertEqual(HostMessage(discarded), .inputDiscarded(owner: "印"))
    let longest = String(repeating: "a", count: ScreenMessage.nameLimit)
    for (name, isReadable) in [(longest, true), (longest + "a", false)] {
      for message in [
        .view(TerminalID(7), name: name), .view(TerminalID(7), name: "名前", owner: name),
      ] as [ScreenMessage] {
        XCTAssertEqual(ScreenMessage(message.frames[0]) != nil, isReadable)
      }
    }
  }

  func testControlOfTheSizeMovesBetweenTheScreens() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let main = try shownMain(
      host, id, "stty -echo; echo ready; while read line; do echo \"$line $(stty size)\"; done")
    main.waitForText("ready")
    let viewer = try viewer(of: id, on: host)
    pumpMain(until: { viewer.messages.count == 4 }, "\(viewer.messages)")
    XCTAssertEqual(viewer.messages[1...2], [.attached, .grid(grid(Self.size))])

    viewer.send(.requestScreen(size: Self.otherSize, encoding: .vt))
    pumpMain(until: { viewer.grids == [grid(Self.size), grid(Self.size)] }, "\(viewer.grids)")
    try requestScreen(viewer, Self.size)
    viewer.type("ignored\n")
    viewer.send(.paste(Array("ignored\n".utf8)))
    viewer.send(.pasteEnd)
    main.type("first\n")
    viewer.waitForText("first 24 80")
    XCTAssertFalse(viewer.text.contains("ignored"), viewer.text)
    XCTAssertEqual(main.grids, [])

    viewer.send(.takeControl)
    viewer.send(.resize(Self.otherSize))
    viewer.send(.paste(Array("second".utf8)))
    viewer.send(.pasteEnd)
    viewer.type("\n")
    viewer.waitForText("second 30 100")
    XCTAssertEqual(viewer.grids.last, grid(Self.size, isInControl: true, Self.name))
    XCTAssertEqual(main.grids, [grid(Self.size, Self.name), grid(Self.otherSize, Self.name)])
    XCTAssertFalse(main.text.contains("second"), "大きさを合わせて求め直すまで、出力を送らない")
    try requestScreen(main, Self.otherSize)
    XCTAssertTrue(main.text.contains("second 30 100"), main.text)

    viewer.close()
    pumpMain(until: { main.grids.last == grid(Self.otherSize) }, "\(main.grids)")
    main.send(.resize(Self.size))
    main.type("third\n")
    main.waitForText("third 24 80")
    XCTAssertEqual(main.grids.last, grid(Self.size, isInControl: true))
  }

  func testAnArrowFromTheScreenNotInControlIsUsedOnlyWhileItIsAScroll() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let (arrow, click) = ("\u{1b}[A", "\u{1b}[<0;1;1M")
    let read = { (input: String) in
      "dd bs=1 count=\(input.utf8.count) 2>/dev/null | tr '\\033' '^'"
    }
    let main = try shownMain(
      host, id,
      """
      stty raw -echo; printf ready; \(Self.readKey); printf 'primary:'; \(read(click))
      printf '\\033[?1049halternate:'; \(read(arrow + click))
      printf '\\033[?1000hmouse:'; \(read(click))
      printf '\\033[?1000l\\033[?1007loff:'; \(read(click)); \(Self.readKey)
      """)
    main.waitForText("ready")
    let viewer = try viewer(of: id, on: host)
    try requestScreen(viewer, Self.size)
    main.type(">")

    for (state, expected) in [
      ("primary:", click), ("alternate:", arrow + click), ("mouse:", click), ("off:", click),
    ] {
      viewer.waitForText(state)
      viewer.type(arrow)
      viewer.type(click)
      viewer.waitForText(state + expected.replacingOccurrences(of: "\u{1b}", with: "^"))
    }
  }

  func testAClearByTheScreenNotInControlRepaintsThePromptAndTheOtherScreen() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let main = try shownMain(
      host, id,
      """
      stty raw -echo; printf 'above\\r\\n\\033]133;A\\007$ \\033]133;B\\007'
      \(Self.readKey) | od -An -tx1; \(Self.readKey)
      """)
    main.waitForText("$ ")
    let viewer = try viewer(of: id, on: host)
    try requestScreen(viewer, Self.size)
    XCTAssertTrue(viewer.text.contains("above"), viewer.text)

    viewer.send(.clear)

    main.waitForText("0c")
    XCTAssertEqual(main.screens.count, 2)
    XCTAssertFalse(try XCTUnwrap(main.screens.last).contains("above"))
    XCTAssertEqual(viewer.screens.count, 1, "頼んだ側")
  }

  func testAScreenSentDuringTheAlternateScreenIsSentAgainWhenThePrimaryOneReturns() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let main = try shownMain(
      host, id,
      """
      stty raw -echo; printf 'primary\\033[?1049halternate'
      \(Self.readKey); printf '\\033[?1049l'; \(Self.readKey)
      """)
    main.waitForText("alternate")
    let viewer = try viewer(of: id, on: host)
    try requestScreen(viewer, Self.size)
    XCTAssertFalse(viewer.text.contains("primary"), viewer.text)

    main.type(".")

    pumpMain(until: { viewer.screens.count == 2 }, "\(viewer.messages)")
    XCTAssertTrue(try XCTUnwrap(viewer.screens.last).contains("primary"))
    XCTAssertEqual(main.screens.count, 1)
  }

  func testTheContentDiscardedWithTheMainScreenIsAlsoRemovedFromTheOtherScreens() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let main = try shownMain(host, id, "echo unshown; read line")
    main.waitForText("unshown")
    let viewer = try viewer(of: id, on: host)
    try requestScreen(viewer, Self.size)
    XCTAssertTrue(viewer.text.contains("unshown"), viewer.text)

    main.close()

    pumpMain(until: { viewer.screens.count == 2 }, "\(viewer.messages)")
    XCTAssertFalse(try XCTUnwrap(viewer.screens.last).contains("unshown"))
  }

  func testTheLastScreenIsGivenToAScreenThatHasNotFittedYet() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let main = try shownMain(host, id, "stty -echo; read line; echo LAST; exit 7")
    let viewer = try viewer(of: id, on: host)
    try requestScreen(viewer, Self.size)

    main.send(.resize(Self.otherSize))
    pumpMain(until: { viewer.grids.last == grid(Self.otherSize) }, "\(viewer.grids)")
    main.type("\n")
    pumpMain(until: { !viewer.exits.isEmpty }, "シェルの終了が届く")
    viewer.send(.requestScreen(size: Self.otherSize, encoding: .vt))

    pumpMain(until: { viewer.isClosed }, "最後の画面を送った接続が閉じる")
    XCTAssertTrue(try XCTUnwrap(viewer.screens.last).contains("LAST"))
  }

  func testAnAdditionalScreenThatFallsBehindGetsTheLatestScreenWithoutHistory() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let written = TestScratch.caseDir.appendingPathComponent("written")
    let lines = 1_500_000
    let main = try shownMain(
      host, id,
      "stty -echo; echo ready; read line; seq -f %.0f \(lines); touch '\(written.path)'; read line")
    main.waitForText("ready")
    let viewer = try viewer(of: id, on: host)
    try requestScreen(viewer, Self.size)

    viewer.stopReading()
    main.type("\n")
    pumpMain(
      until: { FileManager.default.fileExists(atPath: written.path) }, timeout: 60, "書き終える")
    viewer.startReading()

    pumpMain(until: { viewer.screens.last?.contains("\(lines)") == true }, timeout: 60, "最新の画面")
    let latest = try XCTUnwrap(viewer.screens.last)
    XCTAssertFalse(latest.contains("\(lines - 100)"), "履歴の行")
    pumpMain(until: { main.text.contains("\(lines)") }, timeout: 60, "主の画面には、すべて届く")
    XCTAssertEqual(main.screens.count, 1)
  }

  private func frame(_ kind: UInt8, _ payload: String) -> Frame {
    Frame(kind: kind, payload: Array(payload.utf8))
  }

  func shownMain(
    _ host: TestTerminalHost, _ id: TerminalID, _ script: String
  ) throws -> HostPeer {
    let main = try host.peer()
    main.send(.launch(.sh(script), as: id))
    try requestScreen(main, Self.size)
    return main
  }

  func viewer(
    of id: TerminalID, on host: TestTerminalHost, owner: String? = nil
  ) throws -> HostPeer {
    let viewer = try host.peer()
    viewer.send(.view(id, name: Self.name, owner: owner))
    pumpMain(until: { viewer.isAttached }, "追加の画面が付く")
    return viewer
  }

  func requestScreen(_ peer: HostPeer, _ size: TerminalSize) throws {
    let count = peer.screens.count
    peer.send(.requestScreen(size: size, encoding: .vt))
    pumpMain(until: { peer.screens.count > count }, "画面が届く: \(peer.messages)")
  }

  func grid(
    _ size: TerminalSize, isInControl: Bool = false, _ controller: String? = nil
  ) -> TerminalGrid {
    TerminalGrid(
      columns: size.columns, rows: size.rows, isInControl: isInControl, controller: controller)
  }
}

extension HostPeer {
  var grids: [TerminalGrid] {
    messages.compactMap { message in
      if case .grid(let grid) = message { return grid }
      return nil
    }
  }

  var screens: [String] {
    let messages = messages
    return messages.indices.filter { messages[$0] == .screenEnd }.compactMap { end in
      let start = messages[..<end].lastIndex { if case .state = $0 { true } else { false } }
      return start.flatMap {
        String(bytes: Array(messages[$0..<end]).output, encoding: .utf8)
      }
    }
  }
}
