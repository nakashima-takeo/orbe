import CryptoKit
import Foundation
import XCTest

@testable import OrbeRemoteWire

final class RemoteWireTests: OrbeTestCase {
  private let macKey = PeerPublicKey(P256.KeyAgreement.PrivateKey().publicKey)
  private let macId = UUID()
  private let secret = RegistrationSecret()
  private let endpoint = RemoteEndpoint.tailscale(host: "fd7a:115c:a1e0::1", port: 43121)

  private func info(
    name: String = "執筆用の Mac — Orbe Dev", endpoint: RemoteEndpoint? = nil
  ) -> RegistrationInfo {
    RegistrationInfo(
      macId: macId, macName: name, endpoint: endpoint ?? self.endpoint,
      macKey: macKey, secret: secret,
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
    XCTAssertThrowsError(try RegistrationInfo(text: "orbe-register:3:abc")) {
      XCTAssertEqual($0 as? RegistrationInfo.Failure, .newerFormat(3))
    }
  }

  func testAnInfoHoldsOneEndpointAndItsFormatTellsWhich() throws {
    let relay = RemoteEndpoint.relay(try XCTUnwrap(URL(string: "https://relay.example.com")))
    let text = try info(endpoint: relay).text()
    XCTAssertTrue(text.hasPrefix("orbe-register:2:"), "中継を知らないアプリが、更新を案内できない")
    XCTAssertEqual(try RegistrationInfo(text: text).endpoint, relay)
    let json = try XCTUnwrap(Data(base64URL: String(text.split(separator: ":")[2])))
    var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
    XCTAssertEqual(fields["relay"] as? String, relay.text)
    XCTAssertNil(fields["host"])
    XCTAssertNil(fields["port"])

    let body = text.split(separator: ":")[2]
    XCTAssertThrowsError(try RegistrationInfo(text: "orbe-register:1:\(body)"))
    for address in [
      "http://relay.example.com", "wss://relay.example.com", "https://", "relay.example.com",
    ] {
      fields["relay"] = address
      let changed = try JSONSerialization.data(withJSONObject: fields).base64URL
      XCTAssertThrowsError(try RegistrationInfo(text: "orbe-register:2:\(changed)"), address) {
        XCTAssertEqual($0 as? RegistrationInfo.Failure, .notRegistrationInfo, address)
      }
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

  func testTheReasonForClosingIsReadEvenWhenANewerOrbeAddsOne() throws {
    for (name, reason) in [
      ("sleep", ConnectionClosing.Reason.sleep), ("quit", .quit), ("access_off", .accessOff),
      ("later", .unknown),
    ] {
      let params = Data(#"{"reason":"\#(name)","later":1}"#.utf8)
      XCTAssertEqual(
        try JSONDecoder().decode(ConnectionClosing.self, from: params),
        ConnectionClosing(reason: reason))
    }
    XCTAssertEqual(
      String(
        bytes: try JSONEncoder().encode(ConnectionClosing(reason: .accessOff)), encoding: .utf8),
      #"{"reason":"access_off"}"#)
  }

  func testTheRegistrationInfoKeepsItsPublishedForm() throws {
    let encoded = try XCTUnwrap(info().text().split(separator: ":").last)
    var fields = try XCTUnwrap(
      JSONSerialization.jsonObject(with: XCTUnwrap(Data(base64URL: String(encoded))))
        as? [String: Any])
    XCTAssertEqual(
      fields as NSDictionary,
      [
        "macId": macId.uuidString, "macName": "執筆用の Mac — Orbe Dev", "host": "fd7a:115c:a1e0::1",
        "port": 43121, "macKey": macKey.compressedRepresentation.base64EncodedString(),
        "secret": secret.bytes.base64EncodedString(), "expiresAt": "2026-12-31T05:12:30.123Z",
      ])
    fields["added"] = 1
    let extended = try JSONSerialization.data(withJSONObject: fields).base64URL
    XCTAssertEqual(try RegistrationInfo(text: "orbe-register:1:\(extended)"), info())
  }

  func testTheIdAndTheEndpointOfTheMacKeepTheirPublishedForm() throws {
    let endpoint = info().endpoint.text
    XCTAssertEqual(endpoint, "[fd7a:115c:a1e0::1]:43121")
    let nonce = Data([1, 2, 3])
    let registration = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(
        RegistrationReply(nonce: nonce, macId: macId, endpoint: endpoint)))
    XCTAssertEqual(
      registration as? NSDictionary,
      [
        "nonce": nonce.base64EncodedString(), "macId": macId.uuidString,
        "endpoint": "[fd7a:115c:a1e0::1]:43121",
      ])
    let hello = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(
        HelloReply(
          macId: macId, macName: "Mac", endpoint: endpoint, orbeVersion: "1.0", verbs: ["hello"],
          now: info().expiresAt)))
    XCTAssertEqual(
      hello as? NSDictionary,
      [
        "macId": macId.uuidString, "macName": "Mac", "endpoint": "[fd7a:115c:a1e0::1]:43121",
        "orbeVersion": "1.0", "verbs": ["hello"], "now": "2026-12-31T05:12:30.123Z",
      ])
  }

  func testTheRequestsOfARegistrationKeepTheirPublishedForm() throws {
    let bytes = Data([1, 2, 3])
    let register = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(RegistrationRequest(name: "iPhone", commit: bytes)))
    XCTAssertEqual(
      register as? NSDictionary, ["name": "iPhone", "commit": bytes.base64EncodedString()])
    let withTerminals = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(
        RegistrationRequest(name: "Mac", commit: bytes, usesTerminals: true)))
    XCTAssertEqual(
      withTerminals as? NSDictionary,
      ["name": "Mac", "commit": bytes.base64EncodedString(), "usesTerminals": true])
    let confirm = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(RegistrationNonce(nonce: bytes)))
    XCTAssertEqual(confirm as? NSDictionary, ["nonce": bytes.base64EncodedString()])
  }

  func testOnlyTheSecretOfALinkIsSaved() throws {
    XCTAssertThrowsError(try JSONEncoder().encode([secret]))
    let link = try XCTUnwrap(RegistrationSecret(secret.bytes, for: .link))
    let saved = try JSONEncoder().encode([link])
    XCTAssertEqual(try JSONDecoder().decode([RegistrationSecret].self, from: saved), [link])
  }
}
