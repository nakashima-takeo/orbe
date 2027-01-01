import Darwin
import Foundation

public final class StateDirLock: Sendable {
  public enum FileName: String, Sendable {
    case instance = "instance.lock"
    case terminalHost = "terminal-host.lock"
    case controlSocket = "control.lock"
  }

  public enum Acquisition: Sendable {
    case acquired(StateDirLock)
    case held(by: pid_t?)
    case unavailable(reason: Failure, path: String)
  }

  public enum Failure: Sendable, Equatable {
    case open(Int32)
    case flock(Int32)

    package var summary: String {
      switch self {
      case .open(let code): "open: \(OrbePaths.posixSummary(code))"
      case .flock(let code): "flock: \(OrbePaths.posixSummary(code))"
      }
    }
  }

  package let fd: Int32

  package init(fd: Int32) {
    self.fd = fd
  }

  deinit {
    close(fd)
  }

  public static func acquire(
    _ fileName: FileName, in directory: URL, waitsForHolder: Bool = false
  ) -> Acquisition {
    let path = directory.appendingPathComponent(fileName.rawValue).path
    let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else {
      let code = errno
      return .unavailable(reason: .open(code), path: path)
    }
    guard lock(fd, waitsForHolder ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 else {
      let error = errno
      defer { close(fd) }
      guard error == EWOULDBLOCK else {
        return .unavailable(reason: .flock(error), path: path)
      }
      return .held(by: readHolder(fd))
    }
    writeHolder(fd)
    return .acquired(StateDirLock(fd: fd))
  }

  private static func lock(_ fd: Int32, _ operation: Int32) -> Int32 {
    var result = flock(fd, operation)
    while result != 0, errno == EINTR { result = flock(fd, operation) }
    return result
  }

  private static func readHolder(_ fd: Int32) -> pid_t? {
    var buffer = [UInt8](repeating: 0, count: 32)
    let count = pread(fd, &buffer, buffer.count, 0)
    guard count > 0, let text = String(bytes: buffer.prefix(count), encoding: .utf8) else {
      return nil
    }
    return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  private static func writeHolder(_ fd: Int32) {
    ftruncate(fd, 0)
    let bytes = Array("\(getpid())\n".utf8)
    pwrite(fd, bytes, bytes.count, 0)
  }
}

extension OrbePaths {
  package static func posixSummary(_ code: Int32) -> String {
    let head = "\(NSPOSIXErrorDomain) \(code)"
    var buffer = [CChar](repeating: 0, count: 128)
    guard strerror_r(code, &buffer, buffer.count) == 0 else { return head }
    return "\(head) (\(String(cString: buffer)))"
  }
}
