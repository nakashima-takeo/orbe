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

  func testTypedInputIsWrittenOnceInOrderWhenAnotherScreenTakesControlInBetween() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let main = try shownMain(host, id, "stty raw -echo; printf ready; cat")
    main.waitForText("ready")
    main.send(.gridReceived)
    let viewer = try viewer(of: id, on: host)
    let isInControl = { (peer: HostPeer) in peer.grids.last?.isInControl == true }
    let takeControl = { (peer: HostPeer, other: HostPeer) in
      peer.send(.takeControl)
      pumpMain(until: { isInControl(peer) && !isInControl(other) }, "操作を引き継ぐ")
    }
    let paste = { (text: String) in
      viewer.send(.paste(Array(text.utf8)))
      viewer.send(.pasteEnd)
    }
    var expected = "ready"
    for (first, second) in [
      (("a", viewer.type), ("1", main.type)), (("2", main.type), ("b", paste)),
      (("c", paste), ("3", main.type)), (("d", viewer.type), ("4", main.type)),
    ] as [((String, (String) -> Void), (String, (String) -> Void))] {
      let (one, other) = "1234".contains(first.0) ? (main, viewer) : (viewer, main)
      // すでに操作中の画面が引き継いでも知らせは届かず、次の引き継ぎとの前後が決まらない。
      if isInControl(one) { takeControl(other, one) }
      takeControl(one, other)
      takeControl(other, one)
      for (text, write) in [second, first] {
        write(text)
        expected += text
        main.waitForText(expected)
      }
      first.1("引き継ぎの無い入力")
    }
    takeControl(viewer, main)
    viewer.type(".")
    main.waitForText(expected + ".")
  }
}
