import Darwin
import Foundation

public struct ControlConnectionError: Error {
  public let message: String
}

public enum ControlClient {
  public static let sunPathCapacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)

  public static func connect(to path: String) -> Int32? {
    let pathBytes = path.utf8CString
    guard pathBytes.count <= sunPathCapacity else {
      errno = ENAMETOOLONG
      return nil
    }
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return nil }
    var noSigPipe: Int32 = 1
    _ = setsockopt(
      descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { destination in
      pathBytes.withUnsafeBytes { destination.copyMemory(from: $0) }
    }
    let length = socklen_t(MemoryLayout<sockaddr_un>.size)
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(descriptor, $0, length)
      }
    }
    guard connected == 0 else {
      let reason = errno
      close(descriptor)
      errno = reason
      return nil
    }
    return descriptor
  }

  public static func exchange(
    _ request: Data, withSocketAt path: String, verifyDestination: () -> Bool
  ) throws(ControlConnectionError) -> Data {
    guard let descriptor = connect(to: path) else {
      throw ControlConnectionError(message: "Orbe not running (cannot connect \(path))")
    }
    defer { close(descriptor) }
    guard verifyDestination() else {
      throw ControlConnectionError(message: "control socket destination changed during connection")
    }
    return try exchange(request, over: descriptor)
  }

  public static func exchange(
    _ request: Data, over descriptor: Int32
  ) throws(ControlConnectionError) -> Data {
    guard writeAll(descriptor, request + [0x0A]) else {
      throw ControlConnectionError(
        message: "connection closed while sending the request "
          + "(Orbe may have quit, or the request may be too large)")
    }
    guard let response = readLine(descriptor) else {
      throw ControlConnectionError(
        message: "connection closed before the response arrived "
          + "(Orbe may have quit, or the request or the response may be too large)")
    }
    return response
  }

  private static func writeAll(_ descriptor: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { bytes in
      var rest = bytes[...]
      while !rest.isEmpty {
        let count = write(
          descriptor, UnsafeRawBufferPointer(rebasing: rest).baseAddress, rest.count)
        guard count > 0 else { return false }
        rest = rest.dropFirst(count)
      }
      return true
    }
  }

  private static func readLine(_ descriptor: Int32) -> Data? {
    var line = Data()
    var chunk = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = read(descriptor, &chunk, chunk.count)
      guard count > 0 else { return nil }
      if let end = chunk[..<count].firstIndex(of: 0x0A) { return line + chunk[..<end] }
      line += chunk[..<count]
    }
  }
}
