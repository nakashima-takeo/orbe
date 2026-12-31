import CryptoKit
import Foundation
import OrbeRemoteWire

struct PushRegistration: Codable {
  struct Failure: Codable, Equatable {
    var reason: String
    var isKeyRejected = false
    var stopsSending = false
    var at: RemoteTimestamp
  }

  var destination: PushDestination?
  var receivedAt: RemoteTimestamp
  var sent: Set<String> = []
  var lastSentAt: RemoteTimestamp?
  var failure: Failure?
}

extension RemoteAccess {
  func registerPush(
    _ destination: PushDestination, of deviceKey: Data
  ) throws(ControlError) {
    guard Self.isToken(destination.token) else { throw Self.invalid("token") }
    let encryptionKey = destination.encryptionKey
    guard (try? P256.KeyAgreement.PublicKey(compressedRepresentation: encryptionKey)) != nil else {
      throw Self.invalid("encryptionKey")
    }
    guard let index = devices.firstIndex(where: { $0.deviceKey == deviceKey }) else {
      throw ControlError(.notRegistered)
    }
    let previous = devices[index].push
    var push = PushRegistration(
      destination: destination, receivedAt: RemoteTimestamp(date()), sent: previous?.sent ?? [],
      lastSentAt: previous?.lastSentAt,
      failure: previous?.destination == destination ? previous?.failure : nil)
    push.failure?.stopsSending = false
    do {
      try commit { contents in
        for other in contents.devices.indices where other != index {
          guard let moved = contents.devices[other].push,
            moved.destination?.token == destination.token
          else { continue }
          push.sent.formUnion(moved.sent)
          contents.devices[other].push = nil
        }
        contents.devices[index].push = push
      }
    } catch {
      throw Self.notSaved(error)
    }
    notify(.status)
  }

  func updatePush(of deviceKey: Data, _ change: (inout PushRegistration) -> Void) {
    update(deviceKey) { device in
      guard var push = device.push else { return }
      change(&push)
      device.push = push
    }
  }

  private static func isToken(_ text: String) -> Bool {
    (1...256).contains(text.utf8.count / 2) && text.utf8.count.isMultiple(of: 2)
      && text.allSatisfy { $0.isASCII && $0.isHexDigit }
  }
}
