import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeTerminalHost

final class ScreenHistoryRowsTests: OrbeTestCase {
  private static let size = HostedShell.size
  private static let writtenRows = 2_500
  private static let plain =
    "stty -echo; seq \(writtenRows); printf done; read line"
  private static let colored = """
    stty -echo; awk 'BEGIN { for (i = 0; i < \(writtenRows); i++) { \
    for (j = 0; j < 79; j++) printf "\\033[38;2;%d;%d;%dm%d", i % 256, j, (i + j) % 256, j % 10; \
    print "" } }'; printf '\\033[0mdone'; read line
    """

  override func setUpWithError() throws {
    try super.setUpWithError()
    _ = Ghostty.shared
  }

  func testAScreenTellsHowManyRowsOfHistoryItContains() throws {
    let all = Self.writtenRows + 1 - Int(Self.size.rows)
    let host = try startTerminalHost()
    let plain = try viewer(Self.plain, on: host)
    for (requested, expected) in [(50, 50), (0, 0), (all + 1_000, all)] {
      let screen = try screen(of: plain, historyRows: requested)
      XCTAssertEqual(screen.state.historyRows, expected, "求めた行数: \(requested)")
      XCTAssertEqual(try rows(in: screen.output), expected, "求めた行数: \(requested)")
    }

    let screen = try screen(of: try viewer(Self.colored, on: host), historyRows: 2_000)
    let halved = try XCTUnwrap(screen.state.historyRows)
    XCTAssertTrue([1_000, 500, 250].contains(halved), "\(halved)")
    XCTAssertEqual(try rows(in: screen.output), halved)
  }

  func testAStateWithoutAScreenHasNoRowCount() throws {
    let viewer = try viewer(Self.plain, on: try startTerminalHost())
    XCTAssertEqual(viewer.states.map(\.historyRows), [nil])
  }

  func testTheRowCountIsAnAddedFieldOfTheState() {
    let state = TerminalState(
      title: nil, workingDirectory: "/usr", isReadingPassword: false, isAtPrompt: false)
    var counted = state
    counted.historyRows = 5
    for (state, payload) in [
      (state, #"{"atPrompt":false,"passwordInput":false,"workingDirectory":"/usr"}"#),
      (
        counted,
        #"{"atPrompt":false,"historyRows":5,"passwordInput":false,"workingDirectory":"/usr"}"#
      ),
    ] {
      let frame = Frame(kind: 133, payload: Array(payload.utf8))
      XCTAssertEqual(HostMessage.state(state).frames, [frame])
      XCTAssertEqual(HostMessage(frame), .state(state))
    }
  }

  private struct Screen {
    let state: TerminalState
    let output: [UInt8]
  }

  private func viewer(_ script: String, on host: TestTerminalHost) throws -> HostPeer {
    let id = host.newID()
    let main = try host.peer()
    main.send(.launch(.sh(script), as: id))
    main.send(.requestScreen(size: Self.size, encoding: .vt))
    main.waitForText("done")
    main.send(.screenShown)
    let viewer = try host.peer()
    viewer.send(.view(id, name: "別の画面"))
    pumpMain(until: { viewer.states.count == 1 }, "追加の画面が付く")
    return viewer
  }

  private func screen(of viewer: HostPeer, historyRows: Int) throws -> Screen {
    let start = viewer.messages.count
    viewer.send(.requestScreen(size: Self.size, encoding: .vt, historyRows: historyRows))
    pumpMain(until: { viewer.messages[start...].contains(.screenEnd) }, "画面が届く")
    let answer = Array(viewer.messages[start...])
    return Screen(state: try XCTUnwrap(answer.states.first), output: answer.output)
  }

  private func rows(in output: [UInt8]) throws -> Int {
    let screen = try TerminalScreen(
      size: Self.size, launchSettings: TerminalLaunchSettings(Ghostty.shared.config),
      settings: HostedShell.settings(.dark), workingDirectory: nil)
    output.withUnsafeBytes(screen.process)
    return screen.historyRows
  }
}

extension HostPeer {
  fileprivate var states: [TerminalState] { messages.states }
}

extension [HostMessage] {
  fileprivate var states: [TerminalState] {
    compactMap { message in
      if case .state(let state) = message { return state }
      return nil
    }
  }
}
