import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension RemoteConnectionTests {
  func testADeviceRegistersWhereItsNotificationsGo() throws {
    let mac = makeMac()
    let device = try mac.register()
    let wire = try mac.signIn(device)
    XCTAssertNil(mac.access.devices.first?.push)

    let valid = device.pushDestination()
    let key = valid.encryptionKey.base64EncodedString()
    let refused: [(String, [String: String])] = [
      ("16 進でない", ["token": "xyz1", "environment": "development", "encryptionKey": key]),
      ("半端な長さ", ["token": "a1b", "environment": "development", "encryptionKey": key]),
      ("空", ["token": "", "environment": "development", "encryptionKey": key]),
      (
        "長すぎる",
        [
          "token": String(repeating: "a1", count: 257), "environment": "development",
          "encryptionKey": key,
        ]
      ),
      ("知らない環境", ["token": "a1", "environment": "test", "encryptionKey": key]),
      (
        "鍵でない",
        [
          "token": "a1", "environment": "production",
          "encryptionKey": Data(count: 33).base64EncodedString(),
        ]
      ),
      ("足りない", ["token": "a1", "environment": "production"]),
    ]
    for (label, params) in refused {
      try wire.refuses("register_push", params, with: -32602, label)
    }
    XCTAssertNil(mac.access.devices.first?.push)

    let path = TestScratch.caseDir.path
    XCTAssertEqual(chmod(path, 0o500), 0)
    try wire.refuses("register_push", valid, with: -32000)
    XCTAssertEqual(chmod(path, 0o700), 0)
    XCTAssertNil(mac.access.devices.first?.push, "保存できなかった宛先を使う")

    let response = try wire.call("register_push", valid)
    let result = try XCTUnwrap(response["result"] as? [String: Any], "\(response)")
    XCTAssertEqual(Set(result.keys).subtracting(["seq"]), [])
    let push = try XCTUnwrap(mac.access.devices.first?.push)
    XCTAssertEqual(push.destination, valid)
    XCTAssertEqual(push.receivedAt, RemoteTimestamp(RemoteMac.date))
  }

  func testRegisteringAnotherDestinationKeepsWhatWasSentAndForgetsTheFailure() throws {
    let mac = makeMac()
    let device = try mac.register()
    let wire = try mac.signIn(device)
    try wire.accepts("register_push", device.pushDestination())
    let sentAt = RemoteTimestamp(Date(timeIntervalSince1970: 1))
    mac.access.updatePush(of: device.publicKey) {
      $0.destination = nil
      $0.sent = ["tab-1-1"]
      $0.lastSentAt = sentAt
      $0.failure = .init(reason: "Unregistered", at: sentAt)
    }

    try wire.accepts("register_push", device.pushDestination("d4e5"))
    var push = try XCTUnwrap(mac.access.devices.first?.push)
    XCTAssertEqual(push.destination?.token, "d4e5")
    XCTAssertEqual(push.sent, ["tab-1-1"])
    XCTAssertEqual(push.lastSentAt, sentAt)
    XCTAssertNil(push.failure)

    var again = device
    again.info = try mac.offer()
    try mac.dial().accepts("register", again.registration())
    push = try XCTUnwrap(mac.access.devices.first?.push, "登録し直すと、宛先が消える")
    XCTAssertEqual(push.destination?.token, "d4e5")
    XCTAssertEqual(push.sent, ["tab-1-1"])
  }

  func testComingBackWithTheSameDestinationResumesSendingAndKeepsTheFailure() throws {
    let mac = makeMac()
    let device = try mac.register()
    try mac.signIn(device).accepts("register_push", device.pushDestination())
    mac.access.updatePush(of: device.publicKey) {
      $0.failure = .init(
        reason: "Forbidden", isKeyRejected: true, stopsSending: true,
        at: RemoteTimestamp(RemoteMac.date))
    }

    try mac.signIn(device).accepts("register_push", device.pushDestination())
    let failure = try XCTUnwrap(
      mac.access.devices.first?.push?.failure, "つなぎ直しただけで、送れなかったことが分からなくなった")
    XCTAssertEqual(failure.reason, "Forbidden")
    XCTAssertTrue(failure.isKeyRejected)
    XCTAssertFalse(failure.stopsSending)
  }

  func testADestinationMovesToTheRegistrationThatSentItLast() throws {
    let mac = makeMac()
    let (before, other, after) = (try mac.register(), try mac.register(), try mac.register())
    try mac.signIn(before).accepts("register_push", before.pushDestination("a1"))
    try mac.signIn(other).accepts("register_push", other.pushDestination("b2"))
    mac.access.updatePush(of: before.publicKey) { $0.sent = ["tab-1-1"] }

    try mac.signIn(after).accepts("register_push", after.pushDestination("a1"))
    XCTAssertEqual(
      mac.access.devices.map { $0.push?.destination?.token }, [nil, "b2", "a1"])
    XCTAssertEqual(mac.access.devices.last?.push?.sent, ["tab-1-1"], "同じ待ちが 2 度届く")
  }
}
