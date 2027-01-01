import Foundation
import OrbeRemoteClient
import OrbeRemoteWire

@testable import Orbe

@MainActor
final class StandInMac {
  enum Difference {
    case verbs(([String]) -> [String])
    case signsWithAnotherKey
  }

  private struct Call: Decodable {
    let id: Int
    let method: String
  }

  private struct Request<Params: Decodable>: Decodable {
    let id: Int
    let params: Params
  }

  private struct Reply<Value: Encodable>: Encodable {
    let id: Int
    let result: Value
  }

  private let listener: RemoteListener
  private let mac: RemoteMac
  private let difference: Difference
  private var challenge: SessionChallenge?
  private var connections: [FileHandle] = []

  init(for mac: RemoteMac, _ difference: Difference) throws {
    self.mac = mac
    self.difference = difference
    listener = try RemoteListener(
      address: RemoteMac.loopback, port: .random(in: 40_000...49_151), reusesAddress: false)
    listener.start(on: DispatchQueue(label: "stand-in-mac")) { descriptor, _ in
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self.accept(descriptor) }
      }
    }
  }

  func stop() {
    listener.stop()
    listener.waitUntilClosed()
  }

  func offer() throws -> RegistrationInfo {
    var info = try mac.offer()
    info.port = listener.port
    return info
  }

  func address(of mac: RegisteredMac) -> RegisteredMac {
    RegisteredMac(
      id: mac.id, name: mac.name, host: mac.host, port: listener.port, macKey: mac.macKey)
  }

  private func accept(_ descriptor: Int32) {
    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    connections.append(file)
    file.readabilityHandler = { file in
      let line = file.availableData
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self.read(line, from: file) }
      }
    }
  }

  private func read(_ line: Data, from file: FileHandle) {
    guard !line.isEmpty, let reply = try? reply(to: line) else {
      file.readabilityHandler = nil
      return
    }
    try? file.write(contentsOf: reply + [0x0A])
  }

  private func reply(to line: Data) throws -> Data {
    let (decoder, encoder) = (JSONDecoder(), JSONEncoder())
    let call = try decoder.decode(Call.self, from: line)
    if call.method == "watch_state" {
      let state = RemoteState(workspaces: [], tabs: [], requests: [])
      return try encoder.encode(Reply(id: call.id, result: state))
    }
    if let register = try? decoder.decode(Request<RegistrationRequest>.self, from: line) {
      try mac.access.register(register.params)
      return try encoder.encode(Reply(id: register.id, result: [String: String]()))
    }
    if let hello = try? decoder.decode(Request<HelloRequest>.self, from: line) {
      let greeting = try mac.access.greet(hello.params)
      challenge = greeting.challenge
      var reply = greeting.reply
      if case .signsWithAnotherKey = difference {
        reply.signature = try RemoteDevice().sign(greeting.challenge, as: .mac)
      }
      return try encoder.encode(Reply(id: hello.id, result: reply))
    }
    let request = try decoder.decode(Request<AuthenticateRequest>.self, from: line)
    guard let challenge else { throw CocoaError(.coderReadCorrupt) }
    var reply = try mac.access.authenticate(request.params, answering: challenge)
    if case .verbs(let change) = difference { reply.verbs = change(reply.verbs) }
    return try encoder.encode(Reply(id: request.id, result: reply))
  }
}
