import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import OrbeTerminalHost

extension TerminalViewersTests {
  func testTheMainScreenIsNotLimitedUntilItKnowsThatTheTerminalIsShared() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let main = try shownMain(host, id, "stty raw -echo; printf ready; cat")
    main.waitForText("ready")
    let viewer = try viewer(of: id, on: host)
    viewer.send(.takeControl)
    pumpMain(until: { main.grids.last?.isInControl == false }, "追加の画面が引き継ぐ")

    main.type("1")
    main.waitForText("ready1")
    main.send(.gridReceived)
    main.type("2")
    main.send(.takeControl)
    main.type("3")

    main.waitForText("ready13")
  }

  func testTheInputAfterTakingControlIsWrittenEvenWhenAnotherScreenTakesItFirst() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let main = try shownMain(host, id, "stty raw -echo; printf ready; cat")
    main.waitForText("ready")
    let viewer = try viewer(of: id, on: host)
    for (typed, write) in [
      ("1", { viewer.type("1") }),
      (
        "2",
        {
          viewer.send(.paste(Array("2".utf8)))
          viewer.send(.pasteEnd)
        }
      ),
    ] {
      viewer.send(.takeControl)
      pumpMain(until: { viewer.grids.last?.isInControl == true }, "追加の画面が引き継ぐ")
      main.send(.takeControl)
      pumpMain(until: { viewer.grids.last?.isInControl == false }, "主の画面が引き継ぐ")
      write()
      main.waitForText(typed)
      write()
    }
    viewer.send(.takeControl)
    viewer.type("3")

    main.waitForText("ready123")
  }
}
