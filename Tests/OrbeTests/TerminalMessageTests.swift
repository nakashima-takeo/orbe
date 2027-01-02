import XCTest

@testable import OrbeRemoteWire

final class TerminalMessageTests: OrbeTestCase {
  private func read<Message: TerminalMessage>(
    _ kind: UInt8, _ content: String
  ) throws -> Message? {
    try Message.decode(kind: kind, Data(content.utf8))
  }

  private func check<Message: TerminalMessage>(
    _ message: Message, is kind: UInt8, _ content: String, line: UInt = #line
  ) throws {
    XCTAssertEqual(try read(kind, content), message, "\(kind) \(content)", line: line)
    let encoded = message.encoded
    XCTAssertEqual(encoded.kind, kind, line: line)
    XCTAssertEqual(String(bytes: encoded.content, encoding: .utf8), content, line: line)
  }

  private func size(
    _ columns: Int = 80, _ rows: Int = 24, width: Int = 8, height: Int = 16
  ) -> TerminalRequest.Size? {
    TerminalRequest.Size(columns: columns, rows: rows, cellWidth: width, cellHeight: height)
  }

  func testTheRequestToOpenKeepsItsPublishedForm() throws {
    let request = OpenTerminalRequest(tabId: 5, stream: TerminalStreamID(rawValue: 1))
    let form = Data(#"{"stream":1,"tabId":5}"#.utf8)
    XCTAssertEqual(try JSONDecoder().decode(OpenTerminalRequest.self, from: form), request)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    XCTAssertEqual(try encoder.encode(request), form)
  }

  func testTheRequestsKeepTheirPublishedForm() throws {
    let size = try XCTUnwrap(size())
    let sizeText = #"{"cellHeight":16,"cellWidth":8,"columns":80,"rows":24}"#
    let screen = try XCTUnwrap(TerminalRequest.ScreenRequest(size: size, historyRows: 500))
    try check(TerminalRequest.input(Data("a".utf8)), is: 1, "a")
    try check(TerminalRequest.paste("あ"), is: 2, "あ")
    try check(TerminalRequest.pasteEnd, is: 3, "")
    try check(TerminalRequest.pasteCancel, is: 4, "")
    try check(TerminalRequest.takeControl, is: 5, "")
    try check(TerminalRequest.resize(size), is: 6, sizeText)
    try check(
      TerminalRequest.requestScreen(screen), is: 7, #"{"historyRows":500,"size":\#(sizeText)}"#)
    try check(
      TerminalRequest.display(.init(receivesOutput: true, isViewed: false)), is: 8,
      #"{"isViewed":false,"receivesOutput":true}"#)
    try check(TerminalRequest.clear, is: 9, "")
    try check(TerminalRequest.reset, is: 10, "")
    try check(TerminalRequest.close, is: 11, "")
  }

  func testTheUpdatesKeepTheirPublishedForm() throws {
    let black = TerminalUpdate.Color(red: 0, green: 0, blue: 0)
    let blue = TerminalUpdate.Color(red: 1, green: 2, blue: 255)
    let colors = try XCTUnwrap(
      TerminalUpdate.Colors(
        foreground: blue, background: black, cursor: blue,
        palette: Array(repeating: black, count: 256)))
    let palette = Array(repeating: "0", count: 256).joined(separator: ",")
    try check(
      TerminalUpdate.colors(colors), is: 129,
      #"{"background":0,"cursor":66303,"foreground":66303,"palette":[\#(palette)]}"#)
    let grid = try XCTUnwrap(
      TerminalUpdate.Grid(columns: 80, rows: 24, isInControl: false, controller: "登録の名前"))
    try check(
      TerminalUpdate.grid(grid), is: 130,
      #"{"columns":80,"controller":"登録の名前","isInControl":false,"rows":24}"#)
    let start = try XCTUnwrap(TerminalUpdate.ScreenStart(historyRows: 500))
    try check(TerminalUpdate.screenStart(start), is: 131, #"{"historyRows":500}"#)
    try check(TerminalUpdate.output(Data("a".utf8)), is: 132, "a")
    try check(TerminalUpdate.screenEnd, is: 133, "")
    try check(TerminalUpdate.passwordInput(true), is: 134, #"{"reading":true}"#)
    let exit = try XCTUnwrap(TerminalUpdate.Exit(.code(1), runtimeMilliseconds: 20))
    try check(TerminalUpdate.exited(exit), is: 135, #"{"code":1,"runtimeMilliseconds":20}"#)
    let killed = try XCTUnwrap(TerminalUpdate.Exit(.signal(9), runtimeMilliseconds: 20))
    try check(TerminalUpdate.exited(killed), is: 135, #"{"runtimeMilliseconds":20,"signal":9}"#)
    for (reason, name) in [
      (TerminalUpdate.ClosedReason.tabClosed, "tab_closed"), (.notAllowed, "not_allowed"),
      (.failed, "failed"),
    ] {
      try check(TerminalUpdate.closed(reason), is: 136, #"{"reason":"\#(name)"}"#)
    }
  }

  func testWhatANewerOrbeAddsDoesNotStopReading() throws {
    XCTAssertEqual(
      try read(8, #"{"receivesOutput":true,"isViewed":true,"later":[1]}"#),
      TerminalRequest.display(.init(receivesOutput: true, isViewed: true)))
    XCTAssertEqual(try read(136, #"{"reason":"later"}"#), TerminalUpdate.closed(.unknown))
    XCTAssertEqual(try read(5, #"{"later":1}"#), TerminalRequest.takeControl)
    XCTAssertNil(try read(12, "later") as TerminalRequest?)
    XCTAssertNil(try read(137, "later") as TerminalUpdate?)
    XCTAssertNil(try read(132, "other direction") as TerminalRequest?)
  }

  func testValuesOutsideTheLimitsAreNeitherReadNorMade() throws {
    for broken in [
      size(0), size(2049), size(80, 0), size(80, 1025), size(width: -1), size(width: 4097),
      size(height: -1), size(height: 4097),
    ] {
      XCTAssertNil(broken)
    }
    let size = try XCTUnwrap(size(2048, 1024, width: 0, height: 0))
    XCTAssertNil(TerminalRequest.ScreenRequest(size: size, historyRows: -1))
    XCTAssertNil(TerminalRequest.ScreenRequest(size: size, historyRows: 100_001))
    let name = String(repeating: "あ", count: 86)
    XCTAssertNil(
      TerminalUpdate.Grid(columns: 80, rows: 24, isInControl: true, controller: name))

    let requests: [(UInt8, String)] = [
      (6, ""), (6, "{}"), (6, "[]"), (6, #"{"columns":80,"rows":24,"cellWidth":8}"#),
      (6, #"{"columns":65536,"rows":24,"cellWidth":8,"cellHeight":16}"#),
      (6, #"{"columns":80,"rows":-1,"cellWidth":8,"cellHeight":16}"#),
      (6, #"{"columns":80.5,"rows":24,"cellWidth":8,"cellHeight":16}"#),
      (6, #"{"columns":80,"rows":24,"cellWidth":99999999999999999999,"cellHeight":16}"#),
      (7, #"{"size":{"columns":0,"rows":24,"cellWidth":8,"cellHeight":16},"historyRows":0}"#),
      (7, #"{"size":{"columns":80,"rows":24,"cellWidth":8,"cellHeight":16}}"#),
      (7, #"{"size":{"columns":80,"rows":24,"cellWidth":8,"cellHeight":16},"historyRows":-1}"#),
      (8, #"{"receivesOutput":true}"#), (8, #"{"receivesOutput":1,"isViewed":2}"#),
    ]
    for (kind, content) in requests {
      assertFails(.rejected, "\(kind) \(content)") {
        try self.read(kind, content) as TerminalRequest?
      }
    }
    let palette = { (count: Int, last: String) in
      (Array(repeating: "0", count: count - 1) + [last]).joined(separator: ",")
    }
    let updates: [(UInt8, String)] = [
      (129, #"{"foreground":0,"background":0,"palette":[\#(palette(255, "0"))]}"#),
      (129, #"{"foreground":0,"background":0,"palette":[\#(palette(257, "0"))]}"#),
      (129, #"{"foreground":0,"background":0,"palette":[\#(palette(256, "16777216"))]}"#),
      (129, #"{"foreground":-1,"background":0,"palette":[\#(palette(256, "0"))]}"#),
      (130, #"{"columns":80,"rows":0,"isInControl":true}"#),
      (130, #"{"columns":0,"rows":24,"isInControl":true}"#),
      (130, #"{"columns":80,"rows":24}"#),
      (130, #"{"columns":80,"rows":24,"isInControl":true,"controller":"\#(name)"}"#),
      (131, #"{"historyRows":-1}"#), (131, #"{"historyRows":100001}"#), (134, "true"),
      (135, #"{"runtimeMilliseconds":1}"#),
      (135, #"{"code":1,"signal":9,"runtimeMilliseconds":1}"#),
      (135, #"{"signal":0,"runtimeMilliseconds":1}"#),
      (135, #"{"code":1,"runtimeMilliseconds":-1}"#), (136, "{}"), (136, #"{"reason":1}"#),
    ]
    for (kind, content) in updates {
      assertFails(.rejected, "\(kind) \(content)") {
        try self.read(kind, content) as TerminalUpdate?
      }
    }
  }

  func testTheLongestValuesAreReadAndOneBeyondIsNot() throws {
    let size = { (columns: Int, rows: Int, width: Int, height: Int) in
      #"{"columns":\#(columns),"rows":\#(rows),"cellWidth":\#(width),"cellHeight":\#(height)}"#
    }
    let grid = { (columns: Int, rows: Int, name: Int) in
      let controller = String(repeating: "a", count: name)
      return
        #"{"columns":\#(columns),"rows":\#(rows),"isInControl":true,"controller":"\#(controller)"}"#
    }
    let white = Array(repeating: "16777215", count: 256).joined(separator: ",")
    XCTAssertNotNil(try read(6, size(2048, 1024, 4096, 4096)) as TerminalRequest?)
    XCTAssertNotNil(
      try read(7, #"{"size":\#(size(2048, 1024, 0, 0)),"historyRows":100000}"#)
        as TerminalRequest?)
    let largest =
      [
        (
          129,
          #"{"foreground":16777215,"background":16777215,"cursor":16777215,"palette":[\#(white)]}"#
        ),
        (130, grid(2048, 1024, 256)), (131, #"{"historyRows":100000}"#),
        (135, #"{"signal":127,"runtimeMilliseconds":0}"#),
      ] as [(UInt8, String)]
    for (kind, content) in largest {
      XCTAssertNotNil(try read(kind, content) as TerminalUpdate?, "\(kind)")
    }

    for content in [
      size(2049, 24, 8, 16), size(80, 1025, 8, 16), size(80, 24, 4097, 16), size(80, 24, 8, 4097),
    ] {
      assertFails(.rejected, content) { try self.read(6, content) as TerminalRequest? }
      assertFails(.rejected, content) {
        try self.read(7, #"{"size":\#(content),"historyRows":0}"#) as TerminalRequest?
      }
    }
    assertFails(.rejected) {
      try self.read(7, #"{"size":\#(size(80, 24, 8, 16)),"historyRows":100001}"#)
        as TerminalRequest?
    }
    let beyond =
      [
        (129, #"{"foreground":16777216,"background":0,"palette":[\#(white)]}"#),
        (129, #"{"foreground":0,"background":16777216,"palette":[\#(white)]}"#),
        (129, #"{"foreground":0,"background":0,"cursor":16777216,"palette":[\#(white)]}"#),
        (130, grid(2049, 24, 1)), (130, grid(80, 1025, 1)), (130, grid(80, 24, 257)),
        (135, #"{"signal":128,"runtimeMilliseconds":0}"#),
      ] as [(UInt8, String)]
    for (kind, content) in beyond {
      assertFails(.rejected, "\(kind)") { try self.read(kind, content) as TerminalUpdate? }
    }
    let black = TerminalUpdate.Color(red: 0, green: 0, blue: 0)
    for count in [255, 257] {
      XCTAssertNil(
        TerminalUpdate.Colors(
          foreground: black, background: black, cursor: nil,
          palette: Array(repeating: black, count: count)))
    }
    XCTAssertNil(TerminalUpdate.Grid(columns: 2049, rows: 24, isInControl: true, controller: nil))
    XCTAssertNil(TerminalUpdate.Grid(columns: 80, rows: 1025, isInControl: true, controller: nil))
    XCTAssertNil(TerminalUpdate.Exit(.signal(128), runtimeMilliseconds: 0))
  }
}
