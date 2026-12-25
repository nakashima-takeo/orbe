import Darwin
import Foundation
import OrbeControlClient

private let relayBufferBytes = 64 * 1024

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
  _ = relayWriteAll(fd: STDERR_FILENO, buffer: bytes, count: bytes.count)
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
  guard targetPath.utf8CString.count <= ControlClient.longestSocketPath else {
    writeStderr("orbe-mcp --relay: socket path too long: \(targetPath)\n")
    Darwin.exit(1)
  }
  guard let sock = ControlClient.connect(to: targetPath) else {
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
