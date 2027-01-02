import OrbeTerminalWire
import OrbeTestSupport
import XCTest

extension TerminalViewersTests {
  func testAHiddenAdditionalScreenGetsNoOutputUntilItRequestsAScreenAgain() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let main = try shownMain(
      host, id,
      """
      stty raw -echo; printf '\\033[?1049hready'; \(Self.readKey); printf '\\033[?1049lhidden'
      \(Self.readKey); printf shown; \(Self.readKey); printf after; \(Self.readKey)
      """)
    main.waitForText("ready")
    let viewer = try viewer(of: id, on: host)
    try requestScreen(viewer, Self.size)

    viewer.send(.setVisible(false))
    try requestScreen(viewer, Self.size)
    main.type(".")
    main.waitForText("hidden")
    viewer.send(.setVisible(true))
    viewer.send(.discardInput(owner: "目印"))
    pumpMain(until: { viewer.messages.contains(.inputDiscarded(owner: "目印")) }, "表示に戻した知らせの目印")
    main.type(".")
    main.waitForText("shown")
    try requestScreen(viewer, Self.size)

    let messages = viewer.messages
    let ends = messages.indices.filter { messages[$0] == .screenEnd }
    XCTAssertEqual(ends.count, 3, "隠れている間の要求にも答える")
    let start = try XCTUnwrap(
      messages.lastIndex { if case .state = $0 { true } else { false } })
    XCTAssertEqual(Array(messages[ends[1]..<start]).output, [], "求め直す前に送った出力")
    XCTAssertTrue(try XCTUnwrap(viewer.screens.last).contains("hidden.shown"))
    main.type(".")
    viewer.waitForText("after")
  }

  func testAHiddenAdditionalScreenThatHasNotFittedIsClosedWhenTheShellEnds() throws {
    let host = try startTerminalHost()
    for hidesFirst in [true, false] {
      let id = host.newID()
      let main = try shownMain(host, id, "read line")
      let viewer = try viewer(of: id, on: host)
      try requestScreen(viewer, Self.size)
      main.send(.resize(Self.otherSize))
      pumpMain(until: { viewer.grids.last == grid(Self.otherSize) }, "\(viewer.grids)")

      if hidesFirst { viewer.send(.setVisible(false)) }
      main.type("\n")
      pumpMain(until: { !viewer.exits.isEmpty }, "シェルの終了が届く")
      if !hidesFirst { viewer.send(.setVisible(false)) }

      pumpMain(until: { viewer.isClosed }, "接続が閉じる")
      XCTAssertEqual(viewer.screens.count, 1)
    }
  }

  func testTheLastScreenIsGivenToAnAdditionalScreenThatIsShownAgain() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let main = try shownMain(host, id, "stty -echo; read line; echo LAST")
    let viewer = try viewer(of: id, on: host)
    try requestScreen(viewer, Self.size)
    viewer.send(.setVisible(false))
    viewer.send(.setVisible(true))
    viewer.send(.discardInput(owner: "目印"))
    pumpMain(until: { viewer.messages.contains(.inputDiscarded(owner: "目印")) }, "表示に戻した知らせの目印")

    main.type("\n")
    pumpMain(until: { !viewer.exits.isEmpty }, "シェルの終了が届く")
    viewer.send(.requestScreen(size: Self.size, encoding: .vt))

    pumpMain(until: { viewer.isClosed }, "最後の画面を送った接続が閉じる")
    XCTAssertTrue(try XCTUnwrap(viewer.screens.last).contains("LAST"))
  }
}
