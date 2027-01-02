import CryptoKit
import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
extension RemoteRegistrationTests {
  func testArgumentsOfALaterVersionAreSkipped() throws {
    let mac = makeMac()
    let info = try mac.offer()
    var device = RemoteDevice()
    let wire = try mac.connect(device, by: info.secret, macKey: info.macKey)
    let session = try wire.secure()
    let confirmation = try XCTUnwrap(DeviceConfirmation(session))
    let request = RegistrationRequest(name: device.name, commit: confirmation.commit)
    try wire.send("register", WithLaterArgument(request))
    let linkSecret = try XCTUnwrap(session.linkSecret)
    (device.info, device.linkSecret) = (info, linkSecret)
    let (nonce, _) = try mac.reveal(
      .init(wire: wire, confirmation: confirmation, linkSecret: linkSecret))
    try wire.send("confirm", WithLaterArgument(RegistrationNonce(nonce: nonce)))
    pumpMain(until: { mac.pending?.candidate != nil }, "番号が出ない")
    try mac.approve()
    let _: HelloReply = try wire.nextReply()

    let again = try mac.dial(device)
    _ = try again.secure()
    try again.send("hello", WithLaterArgument([String: String]()))
    let _: HelloReply = try again.nextReply()
  }
}

private struct WithLaterArgument<Arguments: Encodable>: Encodable {
  private enum CodingKeys: CodingKey {
    case later
  }

  let arguments: Arguments

  init(_ arguments: Arguments) { self.arguments = arguments }

  func encode(to encoder: any Encoder) throws {
    try arguments.encode(to: encoder)
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(["nested": [1, 2]], forKey: .later)
  }
}
