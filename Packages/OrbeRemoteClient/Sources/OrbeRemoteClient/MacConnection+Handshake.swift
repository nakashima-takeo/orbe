import Foundation
import Network
import OrbeRemoteWire

extension MacConnection {
  func register(
    with info: RegistrationInfo, deviceName: String, key: DeviceKey
  ) async throws(CallFailure) {
    let request = RegistrationRequest(name: deviceName, deviceKey: key.publicKey, for: info)
    let _: Nothing = try await call(.register, request)
  }

  func signIn(
    to mac: RegisteredMac, key: DeviceKey
  ) async throws(UnreachableReason) -> AuthenticateReply {
    let hello = HelloRequest(deviceKey: key.publicKey, deviceNonce: .remoteNonce())
    let greeting: HelloReply = try await ask(.hello, hello)
    let challenge = SessionChallenge(
      macId: mac.id, macKey: mac.macKey, hostAddress: address.rawValue, deviceKey: key.publicKey,
      deviceNonce: hello.deviceNonce, macNonce: greeting.macNonce)
    guard challenge.isValid(greeting.signature, by: .mac),
      let signature = try? key.sign(challenge.message(signedBy: .device))
    else { throw .noResponse }
    return try await ask(.authenticate, AuthenticateRequest(signature: signature))
  }

  func watchState() async throws(UnreachableReason) -> RemoteState {
    try await ask(.watchState, Nothing())
  }

  private func ask<Reply: Decodable & Sendable>(
    _ verb: Verb, _ params: some Encodable & Sendable
  ) async throws(UnreachableReason) -> Reply {
    do throws(CallFailure) {
      return try await call(verb, params)
    } catch {
      switch error {
      case .refused(RemoteErrorCode.notRegistered.rawValue, _): throw .notRegistered
      case .refused, .unreadable, .lost: throw .noResponse
      }
    }
  }
}
