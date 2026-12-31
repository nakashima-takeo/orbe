import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SessionControllerRequestTests {
  func testEveryRequestOfAConversationIsPushedWithItsOwnId() throws {
    let push = try PushFixture(session)
    addTeardownBlock { @MainActor in push.stop() }
    let device = try push.register()
    let (tab, hub) = try converse(Self.ask(), "!permission deploy", waitingFor: 2)
    let (question, permission) = (hub.inquiries[0].id, hub.inquiries[1].id)

    var sent = try XCTUnwrap(push.sent(1).last)
    var subject = try sent.message().orbe
    XCTAssertEqual(subject.requestId, question)
    XCTAssertEqual(subject.tabId, tab.id)
    XCTAssertEqual(
      try sent.details(for: device),
      PushDetails(
        macName: "書斎の Mac", workspace: "main", agent: "claude",
        heading: "どちらの案で進めますか 理由も教えてください"))

    try hub.answer(inquiryId: question, with: .question(answers: ["案 A"]))
    sent = try XCTUnwrap(push.sent(2).last, "次の許可を送らない")
    XCTAssertEqual(try sent.message().orbe.requestId, permission)
    XCTAssertEqual(try sent.details(for: device).heading, "deploy")

    try hub.answer(inquiryId: permission, with: .permission(optionId: "allow"))
    subject = try XCTUnwrap(push.sent(3).last).message().orbe
    XCTAssertEqual(subject.kind, "done")
    XCTAssertEqual(subject.tabId, tab.id)
  }
}
