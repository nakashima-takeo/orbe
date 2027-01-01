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

  func testATabFromAnOrbeThatDoesNotTellWhetherItAcceptsInstructionsIsRead() throws {
    let row = """
      {"tabId":1,"workspaceId":"\(macId)","order":0,"title":"main","kind":"terminal",\
      "dormant":false,"heldByJob":false}
      """
    let tab = try JSONDecoder().decode(RemoteState.Tab.self, from: Data(row.utf8))
    XCTAssertEqual(tab.title, "main")
    XCTAssertNil(tab.acceptsInstruction)
  }

  func testTheCompletionTimeIsOptionalInStartRepliesStartsAndPushDetails() throws {
    let reply = try JSONDecoder().decode(
      StartConversationReply.self, from: Data(#"{"outcome":"not_started","tabId":1}"#.utf8))
    XCTAssertEqual(reply, StartConversationReply(outcome: .notStarted, tabId: 1))
    let startRow = """
      {"startId":"\(macId)","workspaceId":"\(macId)","agent":"harness","state":"not_started",\
      "startedAt":"2026-12-31T05:12:30.123Z"}
      """
    let start = try JSONDecoder().decode(RemoteState.Start.self, from: Data(startRow.utf8))
    XCTAssertNil(start.stateChangedAt)
    let details = try JSONDecoder().decode(
      PushDetails.self, from: Data(#"{"macName":"Mac","workspace":"main"}"#.utf8))
    XCTAssertEqual(details, PushDetails(macName: "Mac", workspace: "main"))
  }

  func testAStateFromAnOrbeWithoutRequestsAndStartsIsRead() throws {
    let state = try JSONDecoder().decode(
      RemoteState.self, from: Data(#"{"workspaces":[],"tabs":[],"seq":1}"#.utf8))
    XCTAssertEqual(state, RemoteState(workspaces: [], tabs: [], requests: [], starts: []))
    let rows = #"{"changed":[],"removed":[]}"#
    let change = try JSONDecoder().decode(
      RemoteStateChange.self, from: Data(#"{"workspaces":\#(rows),"tabs":\#(rows)}"#.utf8))
    XCTAssertEqual(change.requests, .init(changed: [], removed: []))
    XCTAssertEqual(change.starts, .init(changed: [], removed: []))
  }

  func testARequestFromAnOrbeWithoutTheAddedPartsIsRead() throws {
    let row = try JSONDecoder().decode(
      RemoteRequest.self,
      from: Data(
        """
        {"requestId":"r-1","tabId":3,"agent":"claude","kind":"permission",\
        "raisedAt":"2026-12-31T05:12:30.123Z","answerable":true}
        """.utf8))
    XCTAssertNil(row.background)
    let choice = RemoteRequestContent.Choice(optionId: "a", label: "Allow", kind: "allow_once")
    XCTAssertEqual(
      try JSONDecoder().decode(
        RemoteRequestContent.Choice.self,
        from: Data(#"{"optionId":"a","label":"Allow","kind":"allow_once"}"#.utf8)), choice)
    let answer = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(RemoteRequestAnswer(requestId: "r-1", optionId: "a")))
    XCTAssertEqual(
      answer as? NSDictionary, ["requestId": "r-1", "optionId": "a"], "前の版の Orbe は、知らない引数を断る")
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

  func testTheRegistrationProofKeepsItsPublishedForm() {
    let request = RegistrationRequest(name: "書斎の iPhone", deviceKey: deviceKey, for: info())
    var proven = Data("orbe-remote-1 register\0".utf8)
    proven += withUnsafeBytes(of: macId.uuid) { Data($0) }
    proven += mac.publicKey.compressedRepresentation
    proven += deviceKey
    proven += Data("書斎の iPhone".utf8)
    XCTAssertTrue(
      HMAC<SHA256>.isValidAuthenticationCode(
        request.proof, authenticating: proven, using: SymmetricKey(data: secret)))
  }

  func testTheSignedBytesKeepTheirPublishedForm() throws {
    let lengths = [16, 33, 16, 33, 32, 32]
    let parts = lengths.enumerated().map {
      Data(repeating: UInt8($0.offset + 1), count: $0.element)
    }
    let challenge = SessionChallenge(
      macId: try XCTUnwrap(UUID(uuidString: "01010101-0101-0101-0101-010101010101")),
      macKey: parts[1], hostAddress: parts[2], deviceKey: parts[3], deviceNonce: parts[4],
      macNonce: parts[5])
    let values = parts.reduce(Data(), +)
    for (side, name) in [(SessionChallenge.Side.mac, "mac"), (.device, "device")] {
      XCTAssertEqual(
        challenge.message(signedBy: side), Data("orbe-remote-1 session \(name)\0".utf8) + values)
    }
  }

  func testASessionSignatureHoldsOnlyForItsSideKeysAndNonces() throws {
    let challenge = SessionChallenge(
      macId: macId, macKey: mac.publicKey.compressedRepresentation, hostAddress: Data(count: 16),
      deviceKey: deviceKey, deviceNonce: .remoteNonce(), macNonce: .remoteNonce())
    let macSignature = try mac.signature(for: challenge.message(signedBy: .mac)).rawRepresentation
    let deviceSignature =
      try device.signature(for: challenge.message(signedBy: .device)).rawRepresentation
    XCTAssertTrue(challenge.isValid(macSignature, by: .mac))
    XCTAssertTrue(challenge.isValid(deviceSignature, by: .device))
    XCTAssertFalse(challenge.isValid(deviceSignature, by: .mac), "違う鍵")

    var sameKey = challenge
    sameKey.deviceKey = challenge.macKey
    let signature = try mac.signature(for: sameKey.message(signedBy: .mac)).rawRepresentation
    XCTAssertTrue(sameKey.isValid(signature, by: .mac))
    XCTAssertFalse(sameKey.isValid(signature, by: .device), "署名の送り返し")

    var unreadable = challenge
    unreadable.deviceKey = Data(count: 33)
    XCTAssertFalse(unreadable.isValid(deviceSignature, by: .device), "読めない鍵")

    let stranger = P256.Signing.PrivateKey().publicKey.compressedRepresentation
    let changes: [(String, (inout SessionChallenge) -> Void)] = [
      ("Mac の ID", { $0.macId = UUID() }), ("Mac の公開鍵", { $0.macKey = stranger }),
      ("宛先", { $0.hostAddress[15] = 1 }), ("デバイスの公開鍵", { $0.deviceKey = stranger }),
      ("デバイスの乱数", { $0.deviceNonce = .remoteNonce() }),
      ("Mac の乱数", { $0.macNonce = .remoteNonce() }),
    ]
    for (label, change) in changes {
      var other = challenge
      change(&other)
      XCTAssertFalse(other.isValid(deviceSignature, by: .device), "違う\(label)")
      XCTAssertFalse(other.isValid(macSignature, by: .mac), "違う\(label)")
    }
  }
}
