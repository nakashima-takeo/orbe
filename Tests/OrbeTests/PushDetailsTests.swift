import CryptoKit
import Foundation
import OrbeRemoteWire
import XCTest

final class PushDetailsTests: OrbeTestCase {
  private let device = P256.KeyAgreement.PrivateKey()
  private let macId = UUID()
  private let details = PushDetails(
    macName: "執筆用の Mac", workspace: "orbe", agent: "claude",
    job: PushDetails.Job(jobId: "deploy", name: "本番へ反映"), heading: "git push origin main",
    stateChangedAt: RemoteTimestamp(Date(timeIntervalSince1970: 1_798_693_950.123)))

  private func sealed() throws -> SealedPushDetails {
    try SealedPushDetails(
      details, from: macId, to: device.publicKey.compressedRepresentation)
  }

  func testOnlyTheDeviceItWasSealedForOpensTheDetailsOfThatMac() throws {
    let sealed = try sealed()
    XCTAssertEqual(try sealed.open(from: macId, with: device), details)
    XCTAssertThrowsError(try sealed.open(from: macId, with: P256.KeyAgreement.PrivateKey()), "別の鍵")
    XCTAssertThrowsError(try sealed.open(from: UUID(), with: device), "別の Mac")
  }

  func testTheSealedDetailsKeepTheirPublishedForm() throws {
    let sealed = try sealed()
    XCTAssertEqual(sealed.encapsulatedKey.count, 65)
    let info =
      Data("orbe-remote-1 push".utf8) + Data([0]) + withUnsafeBytes(of: macId.uuid) { Data($0) }
    var recipient = try HPKE.Recipient(
      privateKey: device, ciphersuite: .P256_SHA256_AES_GCM_256, info: info,
      encapsulatedKey: sealed.encapsulatedKey)
    let opened = try XCTUnwrap(
      JSONSerialization.jsonObject(with: recipient.open(sealed.ciphertext)) as? NSDictionary)
    XCTAssertEqual(
      opened,
      [
        "macName": "執筆用の Mac", "workspace": "orbe", "agent": "claude",
        "job": ["jobId": "deploy", "name": "本番へ反映"], "heading": "git push origin main",
        "stateChangedAt": "2026-12-31T05:12:30.123Z",
      ] as NSDictionary)
  }

  func testTheMessageKeepsItsPublishedForm() throws {
    let message = PushMessage(
      aps: .init(
        body: "エージェントが入力を待っています", sound: "default", interruptionLevel: .timeSensitive),
      orbe: .init(
        macId: macId, kind: .waiting, tabId: 12, requestId: "r-1", details: try sealed()))
    let encoded = try JSONEncoder().encode(message)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    XCTAssertEqual(
      object["aps"] as? NSDictionary,
      [
        "alert": ["body": "エージェントが入力を待っています"], "sound": "default",
        "interruption-level": "time-sensitive", "mutable-content": 1,
      ] as NSDictionary)
    var orbe = try XCTUnwrap(object["orbe"] as? [String: Any])
    XCTAssertEqual(
      (orbe.removeValue(forKey: "details") as? [String: Any]).map { Set($0.keys) },
      ["encapsulatedKey", "ciphertext"])
    XCTAssertEqual(
      orbe as NSDictionary,
      ["macId": macId.uuidString, "kind": "waiting", "tabId": 12, "requestId": "r-1"]
        as NSDictionary)
    XCTAssertEqual(try JSONDecoder().decode(PushMessage.self, from: encoded), message)
  }
}
