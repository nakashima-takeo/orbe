import Darwin
import Foundation

private let maxUnixSocketPathBytes = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
private let relayBufferBytes = 64 * 1024

func connectUnixSocket(path: String, noSigPipe: Bool = false) -> Int32? {
  let pathBytes = path.utf8CString
  guard pathBytes.count <= maxUnixSocketPathBytes else {
    errno = ENAMETOOLONG
    return nil
  }
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  guard fd >= 0 else { return nil }
  if noSigPipe {
    var one: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
  }
  var addr = sockaddr_un()
  addr.sun_family = sa_family_t(AF_UNIX)
  withUnsafeMutablePointer(to: &addr.sun_path) { raw in
    raw.withMemoryRebound(to: CChar.self, capacity: maxUnixSocketPathBytes) { dst in
      pathBytes.withUnsafeBufferPointer { src in
        guard let base = src.baseAddress else { return }
        dst.update(from: base, count: src.count)
      }
    }
  }
  let len = socklen_t(MemoryLayout<sockaddr_un>.size)
  let connected = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, len) }
  }
  guard connected == 0 else {
    let savedErrno = errno
    close(fd)
    errno = savedErrno
    return nil
  }
  return fd
}

private final class RelayErrorBox {
  private let lock = NSLock()
  private var stored: (op: String, code: Int32)?

  func record(op: String, code: Int32) {
    lock.lock()
    if stored == nil { stored = (op: op, code: code) }
    lock.unlock()
  }

  func current() -> (op: String, code: Int32)? {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}

private func writeStderr(_ message: String) {
  let bytes = Array(message.utf8)
  bytes.withUnsafeBufferPointer { buf in
    guard let base = buf.baseAddress else { return }
    var sent = 0
    while sent < buf.count {
      let n = Darwin.write(STDERR_FILENO, base + sent, buf.count - sent)
      if n > 0 {
        sent += n
      } else if n < 0, errno == EINTR {
        continue
      } else {
        break
      }
    }
  }
}

private func relayWriteAll(fd: Int32, buffer: [UInt8], count: Int) -> Int32? {
  buffer.withUnsafeBufferPointer { buf in
    guard let base = buf.baseAddress else { return nil }
    var sent = 0
    while sent < count {
      let n = Darwin.write(fd, base + sent, count - sent)
      if n > 0 {
        sent += n
      } else if n < 0, errno == EINTR {
        continue
      } else {
        return n == 0 ? EPIPE : errno
      }
    }
    return nil
  }
}

private func pumpStdinToSocket(sock: Int32, errorBox: RelayErrorBox) {
  var buffer = [UInt8](repeating: 0, count: relayBufferBytes)
  while true {
    let n = Darwin.read(STDIN_FILENO, &buffer, buffer.count)
    if n > 0 {
      if let err = relayWriteAll(fd: sock, buffer: buffer, count: n) {
        errorBox.record(op: "socket write", code: err)
        _ = shutdown(sock, SHUT_WR)
        return
      }
      continue
    }
    if n == 0 {
      _ = shutdown(sock, SHUT_WR)
      return
    }
    if errno == EINTR { continue }
    let err = errno
    errorBox.record(op: "stdin read", code: err)
    _ = shutdown(sock, SHUT_WR)
    return
  }
}

func runRelay(arguments: [String]) -> Never {
  guard arguments.count == 2, !arguments[1].isEmpty else {
    writeStderr("usage: orbe-mcp --relay <socketPath>\n")
    Darwin.exit(2)
  }
  let targetPath = arguments[1]
  signal(SIGPIPE, SIG_IGN)
  guard targetPath.utf8CString.count <= maxUnixSocketPathBytes else {
    writeStderr("orbe-mcp --relay: socket path too long: \(targetPath)\n")
    Darwin.exit(1)
  }
  guard let sock = connectUnixSocket(path: targetPath, noSigPipe: true) else {
    let err = String(cString: strerror(errno))
    writeStderr("orbe-mcp --relay: connect failed (\(targetPath)): \(err)\n")
    Darwin.exit(1)
  }

  let errorBox = RelayErrorBox()
  Thread.detachNewThread {
    pumpStdinToSocket(sock: sock, errorBox: errorBox)
  }

  // バックグラウンドスレッドが使用中の sock は close せず、Darwin.exit 時の fd 回収に委ねる。
  var buffer = [UInt8](repeating: 0, count: relayBufferBytes)
  while true {
    let n = Darwin.read(sock, &buffer, buffer.count)
    if n > 0 {
      if let err = relayWriteAll(fd: STDOUT_FILENO, buffer: buffer, count: n) {
        if err == EPIPE { Darwin.exit(0) }
        writeStderr(
          "orbe-mcp --relay: stdout write failed: \(String(cString: strerror(err)))\n")
        Darwin.exit(1)
      }
      continue
    }
    if n == 0 {
      if let err = errorBox.current() {
        writeStderr(
          "orbe-mcp --relay: \(err.op) failed: \(String(cString: strerror(err.code)))\n")
        Darwin.exit(1)
      }
      Darwin.exit(0)
    }
    if errno == EINTR { continue }
    writeStderr(
      "orbe-mcp --relay: socket read failed: \(String(cString: strerror(errno)))\n")
    Darwin.exit(1)
  }
}
