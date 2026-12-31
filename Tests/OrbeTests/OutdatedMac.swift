import Foundation
import OrbeRemoteClient
import OrbeRemoteWire

@testable import Orbe

@MainActor
final class OutdatedMac {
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
  private var challenge: SessionChallenge?
  private var connections: [FileHandle] = []

  init(standingInFor mac: RemoteMac) throws {
    self.mac = mac
    listener = try RemoteListener(
      address: RemoteMac.loopback, port: .random(in: 40_000...49_151), reusesAddress: false)
    listener.start(on: DispatchQueue(label: "outdated-mac")) { descriptor, _ in
      DispatchQueue.main.async {
        MainActor.assumeIsolated { self.accept(descriptor) }
      }
    }
  }

  func stop() {
    listener.stop()
    listener.waitUntilClosed()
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

  func address(of mac: RegisteredMac) -> RegisteredMac {
    RegisteredMac(
      id: mac.id, name: mac.name, host: mac.host, port: listener.port, macKey: mac.macKey)
  }

  private func read(_ line: Data, from file: FileHandle) {
    guard !line.isEmpty, let reply = try? reply(to: line) else {
      file.readabilityHandler = nil
      return
    }
    try? file.write(contentsOf: reply + [0x0A])
  }

  private func reply(to line: Data) throws -> Data {
    if let hello = try? JSONDecoder().decode(Request<HelloRequest>.self, from: line) {
      let greeting = try mac.access.greet(hello.params)
      challenge = greeting.challenge
      return try JSONEncoder().encode(Reply(id: hello.id, result: greeting.reply))
    }
    let request = try JSONDecoder().decode(Request<AuthenticateRequest>.self, from: line)
    guard let challenge else { throw CocoaError(.coderReadCorrupt) }
    var reply = try mac.access.authenticate(request.params, answering: challenge)
    reply.verbs.removeAll { $0 == "start_conversation" }
    return try JSONEncoder().encode(Reply(id: request.id, result: reply))
  }
}
