import Darwin
import Foundation
import OrbePaths
import os

public struct ControlConnectionError: Error {
  public let message: String
}

public final class ControlClient: Sendable {
  public static let sunPathCapacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)

  private struct Instance: Sendable {
    private var stateDirectory: OrbePaths.FileID?
    private var recordsOwner = false

    init(_ observed: OrbePaths.SocketObservation?) {
      if let observed { _ = confirm(observed) }
    }

    func matches(_ observed: OrbePaths.SocketObservation) -> Bool {
      guard stateDirectory == nil || stateDirectory == observed.stateDirectory else { return false }
      return !recordsOwner || observed.identity?.owner != .unrecorded
    }

    mutating func confirm(_ observed: OrbePaths.SocketObservation) -> Bool {
      guard matches(observed) else { return false }
      stateDirectory = observed.stateDirectory
      if case .process? = observed.identity?.owner { recordsOwner = true }
      return true
    }
  }

  private let destination: OrbePaths.ControlSocket?
  private let connect: @Sendable (String) -> Int32?
  private let instance: OSAllocatedUnfairLock<Instance>

  public init(
    socket: OrbePaths.ControlSocket?,
    connect: @escaping @Sendable (String) -> Int32? = ControlClient.connect(to:)
  ) {
    destination = socket
    self.connect = connect
    instance = OSAllocatedUnfairLock(initialState: Instance(socket?.observe()))
  }

  public var isEnclosingInstance: Bool { destination?.isEnclosingInstance == true }

  private var destinationChangedError: ControlConnectionError {
    ControlConnectionError(
      message: isEnclosingInstance
        ? "control socket no longer points to the calling Orbe instance"
        : "control socket destination changed")
  }

  private static let ownerUnverifiable = ControlConnectionError(
    message: "cannot verify which Orbe instance owns the control socket")

  private static let connectionClosed = ControlConnectionError(
    message: "connection closed while sending the request "
      + "(Orbe may have quit, or the request may be too large)")

  public func exchange(_ request: Data) throws(ControlConnectionError) -> Data {
    guard let destination else { throw destinationChangedError }
    let before = try observe(destination)
    guard let descriptor = connect(destination.path) else {
      throw ControlConnectionError(message: "Orbe not running (cannot connect \(destination.path))")
    }
    defer { close(descriptor) }
    let peer = try peerPID(of: descriptor)
    let listeningPath = try boundPeerPath(of: descriptor)
    if listeningPath.unicodeScalars.first == "/",
      !destination.sharesDirectory(withSocketAt: listeningPath)
    {
      throw destinationChangedError
    }
    let after = try observe(destination)
    guard let identity = after.identity, before.identity == nil || before.identity == identity
    else { throw destinationChangedError }
    if case .process(let owner) = identity.owner, owner != peer { throw destinationChangedError }
    guard instance.withLock({ $0.confirm(after) }) else { throw destinationChangedError }
    return try Self.exchange(request, over: descriptor)
  }

  private func observe(
    _ destination: OrbePaths.ControlSocket
  ) throws(ControlConnectionError) -> OrbePaths.SocketObservation {
    guard let observed = destination.observe(), instance.withLock({ $0.matches(observed) })
    else { throw destinationChangedError }
    if let owner = observed.identity?.owner, !destination.canVerify(owner) {
      throw Self.ownerUnverifiable
    }
    return observed
  }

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

  private func peerError(_ code: Int32) -> ControlConnectionError {
    switch code {
    case ENOTCONN, ECONNRESET, EPIPE: Self.connectionClosed
    default: destinationChangedError
    }
  }

  private func peerPID(of descriptor: Int32) throws(ControlConnectionError) -> pid_t {
    var pid: pid_t = 0
    var length = socklen_t(MemoryLayout<pid_t>.size)
    guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0 else {
      throw peerError(errno)
    }
    guard length == MemoryLayout<pid_t>.size, pid > 0 else { throw destinationChangedError }
    return pid
  }

  private func boundPeerPath(of descriptor: Int32) throws(ControlConnectionError) -> String {
    var address = sockaddr_un()
    var length = socklen_t(MemoryLayout<sockaddr_un>.size)
    let result = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getpeername(descriptor, $0, &length)
      }
    }
    guard result == 0 else {
      let code = errno
      throw code == EINVAL ? Self.connectionClosed : peerError(code)
    }
    let path = withUnsafeBytes(of: address.sun_path) {
      String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8)
    }
    guard address.sun_family == AF_UNIX, let path else { throw destinationChangedError }
    return path
  }

  private static func exchange(
    _ request: Data, over descriptor: Int32
  ) throws(ControlConnectionError) -> Data {
    guard writeAll(descriptor, request + [0x0A]) else { throw connectionClosed }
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
