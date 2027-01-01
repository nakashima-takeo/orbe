import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension RemoteConnectionTests {
  private func failToStart(
    _ request: StartConversationRequest, on mac: RemoteMac, from wire: WireClient
  ) throws {
    mac.target.startOutcome = { StartConversationReply(outcome: .failed, message: "理由") }
    try wire.accepts("start_conversation", request)
  }

  func testTheStartsOfARemovedDeviceStayUntilTheLastDeviceIsRemoved() throws {
    let mac = makeMac()
    let phone = try mac.signIn(mac.register())
    let tablet = try mac.signIn(mac.register(RemoteDevice(name: "iPad")))
    let request = startRequest()
    try failToStart(request, on: mac, from: phone)
    try phone.accepts("unregister")
    try tablet.accepts("get_start", StartRequest(startId: request.requestId))
    let prompts = mac.file.directory.appendingPathComponent(RemoteStartPrompts.folderName)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: prompts.path),
      [request.requestId.uuidString])

    try tablet.accepts("unregister")
    pumpMain(until: { mac.access.requestLog.entries.isEmpty }, "記録が残る")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: prompts.path), [])
  }
}
