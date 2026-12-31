import Darwin
import Foundation
import OrbePaths
import OrbeTerminalWire

struct UnpublishedControlSocket {
  let descriptor: Int32
  let identity: OrbePaths.SocketIdentity
  private let path: String
  private let destination: String
  private let predecessor: OrbePaths.FileID?

  init?(replacing destination: OrbePaths.ControlSocket) {
    let predecessor = OrbePaths.FileID(socketAt: destination.physicalPath)
    let own = destination.sibling(named: ".\(UUID().uuidString.prefix(8))")
    guard let descriptor = try? UnixSocket.bind(at: own.path) else {
      unlink(own.path)
      return nil
    }
    guard let identity = OrbePaths.claimSocket(at: own.physicalPath),
      destination.canVerify(identity.owner)
    else {
      Darwin.close(descriptor)
      unlink(own.path)
      return nil
    }
    self.descriptor = descriptor
    self.identity = identity
    self.predecessor = predecessor
    path = own.physicalPath
    self.destination = destination.physicalPath
  }

  func publish() -> Bool {
    if let predecessor, OrbePaths.FileID(socketAt: destination) == predecessor {
      unlink(destination)
    }
    guard renamex_np(path, destination, UInt32(RENAME_EXCL)) == 0 else {
      Darwin.close(descriptor)
      unlink(path)
      return false
    }
    return true
  }
}
