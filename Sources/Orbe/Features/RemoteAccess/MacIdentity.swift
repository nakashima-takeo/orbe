import CryptoKit
import Foundation
import OrbePaths
import SystemConfiguration

struct MacIdentity {
  let id: Result<UUID, POSIXError>
  let name: () -> String

  static func current(stateDir: URL) -> MacIdentity {
    MacIdentity(
      id: hardwareID().map { id(hardware: $0, stateDir: stateDir) },
      name: {
        let name = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
        switch OrbePaths.channel {
        case .release: return name
        case .dev: return name + " — Orbe Dev"
        }
      })
  }

  static func id(hardware: UUID, stateDir: URL) -> UUID {
    let path = realpath(stateDir.path, nil).map { resolved in
      defer { free(resolved) }
      return String(cString: resolved)
    }
    var hash = SHA256()
    withUnsafeBytes(of: hardware.uuid) { hash.update(bufferPointer: $0) }
    hash.update(data: Data((path ?? stateDir.path).utf8))
    return hash.finalize().withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
  }

  private static func hardwareID() -> Result<UUID, POSIXError> {
    var bytes = UUID().uuid
    var timeout = timespec(tv_sec: 1, tv_nsec: 0)
    let result = withUnsafeMutableBytes(of: &bytes) { buffer in
      gethostuuid(buffer.bindMemory(to: UInt8.self).baseAddress, &timeout)
    }
    guard result == 0 else { return .failure(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)) }
    return .success(UUID(uuid: bytes))
  }
}
