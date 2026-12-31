import CryptoKit
import Foundation
import OrbeRemoteWire
import XCTest

final class RemoteWireTests: OrbeTestCase {
  private let mac = P256.Signing.PrivateKey()
  private let device = P256.Signing.PrivateKey()
  private let macId = UUID()
  private let secret = Data.remoteNonce()

  private var deviceKey: Data { device.publicKey.compressedRepresentation }

  private func info(name: String = "執筆用の Mac — Orbe Dev") -> RegistrationInfo {
    RegistrationInfo(
      macId: macId, macName: name, host: "fd7a:115c:a1e0::1", port: 43121,
      macKey: mac.publicKey.compressedRepresentation, secret: secret,
      expiresAt: RemoteTimestamp(Date(timeIntervalSince1970: 1_798_693_950.123)))
  }

  func testTheTextOfTheRegistrationInfoIsReadBack() throws {
    let text = try info().text()
    XCTAssertTrue(text.hasPrefix("orbe-register:1:"))
    XCTAssertNil(text.rangeOfCharacter(from: .whitespacesAndNewlines))
    XCTAssertEqual(try RegistrationInfo(text: " \(text)\n"), info())
  }

  func testATextOfAnotherKindOrANewerFormatIsToldApart() throws {
    for text in ["", "https://example.com", "orbe-register:1:abc", "orbe-register:0:e30"] {
      XCTAssertThrowsError(try RegistrationInfo(text: text), text) {
        XCTAssertEqual($0 as? RegistrationInfo.Failure, .notRegistrationInfo, text)
      }
    }
    XCTAssertThrowsError(try RegistrationInfo(text: "orbe-register:2:abc")) {
      XCTAssertEqual($0 as? RegistrationInfo.Failure, .newerFormat(2))
    }
  }

  func testATimestampKeepsItsMillisecondsAsUTCText() throws {
    for milliseconds in 0..<1000 {
      let timestamp = RemoteTimestamp(
        Date(timeIntervalSince1970: 1_798_693_950 + Double(milliseconds) / 1000))
      let text = try JSONEncoder().encode(timestamp)
      XCTAssertEqual(
        String(bytes: text, encoding: .utf8),
        String(format: "\"2026-12-31T05:12:30.%03dZ\"", milliseconds))
      XCTAssertEqual(try JSONDecoder().decode(RemoteTimestamp.self, from: text), timestamp)
    }
  }

  func testTheRegistrationProofCoversEveryValueInIt() {
    let request = RegistrationRequest(name: "iPhone", deviceKey: deviceKey, for: info())
    XCTAssertTrue(request.isValid(macId: macId, secret: secret))
    XCTAssertFalse(request.isValid(macId: macId, secret: .remoteNonce()), "違う合言葉")
    XCTAssertFalse(request.isValid(macId: UUID(), secret: secret), "違う Mac")

    let stranger = P256.Signing.PrivateKey().publicKey.compressedRepresentation
    let changes: [(String, (inout RegistrationRequest) -> Void)] = [
      ("名前", { $0.name = "iPad" }), ("デバイスの公開鍵", { $0.deviceKey = stranger }),
      ("Mac の公開鍵", { $0.macKey = stranger }),
    ]
    for (label, change) in changes {
      var changed = request
      change(&changed)
      XCTAssertFalse(changed.isValid(macId: macId, secret: secret), "\(label)の書き換え")
    }
  }

  func testASessionSignatureHoldsOnlyForItsSideKeyAndNonces() throws {
    let challenge = SessionChallenge(
      macId: macId, deviceKey: deviceKey, deviceNonce: .remoteNonce(), macNonce: .remoteNonce())
    let macKey = mac.publicKey.compressedRepresentation
    let macSignature = try mac.signature(for: challenge.message(signedBy: .mac)).rawRepresentation
    let deviceSignature =
      try device.signature(for: challenge.message(signedBy: .device)).rawRepresentation
    XCTAssertTrue(challenge.isValid(macSignature, by: .mac, key: macKey))
    XCTAssertTrue(challenge.isValid(deviceSignature, by: .device, key: deviceKey))

    XCTAssertFalse(challenge.isValid(macSignature, by: .device, key: macKey), "署名の送り返し")
    XCTAssertFalse(challenge.isValid(deviceSignature, by: .device, key: macKey), "違う鍵")
    XCTAssertFalse(
      challenge.isValid(deviceSignature, by: .device, key: Data(count: 33)), "読めない鍵")

    let changes: [(String, (inout SessionChallenge) -> Void)] = [
      ("Mac の乱数", { $0.macNonce = .remoteNonce() }),
      ("デバイスの乱数", { $0.deviceNonce = .remoteNonce() }), ("Mac の ID", { $0.macId = UUID() }),
      (
        "デバイスの公開鍵",
        { $0.deviceKey = P256.Signing.PrivateKey().publicKey.compressedRepresentation }
      ),
    ]
    for (label, change) in changes {
      var other = challenge
      change(&other)
      XCTAssertFalse(other.isValid(deviceSignature, by: .device, key: deviceKey), "違う\(label)")
      XCTAssertFalse(other.isValid(macSignature, by: .mac, key: macKey), "違う\(label)")
    }
  }
}
