import Foundation
import OrbeRemoteWire
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension ClaudeRequestDeliveryTests {
  private func assertReleased(
    _ hook: WireClient, _ message: String = "", file: StaticString = #filePath, line: UInt = #line
  ) throws {
    XCTAssertNil(try decision(from: hook, file: file, line: line), message, file: file, line: line)
  }

  func testAnAnswerOnTheMacReleasesOnlyItsHook() throws {
    let first = try ask("ls")
    let second = UUID().uuidString
    try terminal().raise(.raised(second, subject: "pwd"))
    let (one, two) = (hold(first), hold(second))
    try receiver.assertFollows("Mac で 1 つ目に答える") {
      try notice(.blocked, "approve Bash: pwd")
    }
    XCTAssertEqual(receiver.requests.map(\.requestId), [second])
    try assertReleased(one)
    XCTAssertEqual(try choose("allow_once", for: first), .alreadyAnswered)

    XCTAssertEqual(try choose("reject", for: second), .accepted)
    XCTAssertEqual(try decision(from: two)?["behavior"] as? String, "deny")
  }

  func testARequestEndsWhenItsHookLeaves() throws {
    let id = try ask("ls")
    let hook = hold(id)
    try receiver.assertFollows("claude がフックを止める") {
      hook.teardown()
      pumpMain(until: { session.openRequests.isEmpty }, "待ちから外れない")
    }
    XCTAssertEqual(receiver.requests, [])
    XCTAssertEqual(try choose("allow_once", for: id), .notDelivered(.agentEnded))
  }

  func testClosingTheTabReleasesTheHook() throws {
    let id = try ask("ls")
    let hook = hold(id)
    session.closeTab(try XCTUnwrap(session.controlResolveTab(1)), origin: .gesture)
    try assertReleased(hook)
    XCTAssertEqual(try choose("allow_once", for: id), .notDelivered(.closed))
  }

  func testTheNewConnectionOfAHookReplacesTheOldOne() throws {
    let id = try ask("ls")
    let old = hold(id)
    let new = connect(id)
    try assertReleased(old)
    old.teardown()
    XCTAssertEqual(try choose("allow_once", for: id), .accepted, "入れ替えた接続が切れても、終わらない")
    XCTAssertEqual(try decision(from: new)?["behavior"] as? String, "allow")
  }

  func testAHookWaitsFiveSecondsForItsRequestToBeRaised() throws {
    let late = UUID().uuidString
    let hook = connect(late)
    XCTAssertNotNil(clock.awaitReservation(), "期限を予約しない")
    clock.advance(by: 4)
    try terminal().raise(.raised(late, subject: "ls"))
    waitUntilAnswerable(late)
    clock.advance(by: 60)
    XCTAssertEqual(try choose("allow_once", for: late), .accepted)
    XCTAssertNotNil(try decision(from: hook))

    let missing = connect(UUID().uuidString)
    XCTAssertNotNil(clock.awaitReservation(), "期限を予約しない")
    clock.advance(by: 5)
    try assertReleased(missing)
    XCTAssertEqual(try rows(), [])
  }

  func testAHookThatNoDeviceCanAnswerIsReleasedAtOnce() throws {
    let id = try ask("ls")
    try assertReleased(connect(id, "AskUserQuestion", [:]), "読めない中身")
    mac.access.setEnabled(false)
    try assertReleased(connect(id), "受け付けがオフ")
    mac.access.setEnabled(true)
    for device in mac.access.devices { try mac.access.remove(device.deviceKey) }
    try assertReleased(connect(id), "登録が無い")
    XCTAssertEqual(session.openRequests.map(\.id), [id], "確認は、Mac に出ている")
  }

  func testQuittingOrbeDoesNotEndTheRequest() throws {
    let id = try ask("ls")
    let hook = hold(id)
    ControlServer.shared.stop()
    ControlServer.shared.target = session
    hook.waitForDisconnect()
    pumpMain(until: { session.requestHooks.isEmpty }, "つながっているフックが残る")
    let again = hold(id)
    XCTAssertEqual(session.openRequests.map(\.id), [id])
    try notice(.working)
    try assertReleased(again)
  }
}
