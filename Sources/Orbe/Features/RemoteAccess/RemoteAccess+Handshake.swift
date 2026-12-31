import CryptoKit
import Foundation
import OrbeRemoteWire

extension RemoteAccess {
  struct Greeting {
    let reply: HelloReply
    let challenge: SessionChallenge
  }

  private static let nameLengths = 1...64

  func register(_ request: RegistrationRequest) throws(ControlError) {
    let name = TextSanitizer.sanitizeTitle(request.name, limit: .max)
    guard Self.nameLengths.contains(name.count) else { throw Self.invalid("name") }
    guard (try? P256.Signing.PublicKey(compressedRepresentation: request.deviceKey)) != nil else {
      throw Self.invalid("deviceKey")
    }
    if let offer, let macId = contents?.macId,
      offer.accepts(request, macId: macId, at: clock.now())
    {
      let known = devices.first { $0.deviceKey == request.deviceKey }
      let device = RegisteredDevice(
        name: name, deviceKey: request.deviceKey, macKey: offer.macKey,
        registeredAt: known?.registeredAt ?? RemoteTimestamp(date()),
        lastConnectedAt: known?.lastConnectedAt)
      do { try add(device) } catch { throw Self.notSaved(error) }
      return
    }
    guard let device = devices.first(where: { $0.macKey.publicKey == request.macKey }) else {
      throw ControlError(.registrationExpired)
    }
    guard device.deviceKey == request.deviceKey else { throw ControlError(.registrationUsed) }
  }

  func greet(_ request: HelloRequest) throws(ControlError) -> Greeting {
    guard request.deviceNonce.count == Data.remoteNonceLength else {
      throw Self.invalid("deviceNonce")
    }
    guard let contents,
      let device = contents.devices.first(where: { $0.deviceKey == request.deviceKey })
    else { throw ControlError(.notRegistered) }
    guard let listener else { throw ControlError(code: -32000, message: "not listening") }
    let challenge = SessionChallenge(
      macId: contents.macId, macKey: device.macKey.publicKey, hostAddress: listener.address.data,
      deviceKey: device.deviceKey, deviceNonce: request.deviceNonce, macNonce: .remoteNonce())
    do {
      let signature = try device.macKey.privateKey.signature(
        for: challenge.message(signedBy: .mac))
      return Greeting(
        reply: HelloReply(
          macNonce: challenge.macNonce, signature: signature.rawRepresentation),
        challenge: challenge)
    } catch {
      throw ControlError(code: -32000, message: "cannot sign: \(error.localizedDescription)")
    }
  }

  func authenticate(
    _ request: AuthenticateRequest, answering challenge: SessionChallenge
  ) throws(ControlError) -> AuthenticateReply {
    guard devices.contains(where: { $0.deviceKey == challenge.deviceKey }),
      challenge.isValid(request.signature, by: .device)
    else { throw ControlError(.notRegistered) }
    recordConnection(of: challenge.deviceKey)
    return AuthenticateReply(
      macId: challenge.macId, macName: identity.name(),
      orbeVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
        as? String ?? "dev",
      verbs: ControlServer.deviceVerbNames, now: RemoteTimestamp(date()))
  }

  func unregister(_ deviceKey: Data, reply: () -> Void) throws(ControlError) {
    do { try remove(deviceKey, beforeDisconnecting: reply) } catch { throw Self.notSaved(error) }
  }

  private static func invalid(_ key: String) -> ControlError {
    ControlError(code: -32602, message: "invalid \(key)")
  }

  private static func notSaved(_ error: any Error) -> ControlError {
    ControlError(code: -32000, message: "cannot save: \(error.localizedDescription)")
  }
}
