import Foundation

public enum UnixSocket {
  private static let sendBufferSize: Int32 = 1024 * 1024

  public static func bind(at path: String) throws(POSIXError) -> Int32 {
    let descriptor = try open()
    do throws(POSIXError) {
      // 受け付けたソケットにも引き継がれる。
      try prepare(descriptor)
      try check(withAddress(of: path) { Darwin.bind(descriptor, $0, $1) })
      // listen の前は誰もつなげないので、権限を絞る前につながれることは無い。
      try check(chmod(path, 0o600))
    } catch {
      close(descriptor)
      throw error
    }
    return descriptor
  }

  public static func startListening(on descriptor: Int32) throws(POSIXError) {
    try check(Darwin.listen(descriptor, SOMAXCONN))
  }

  public static func listen(at path: String) throws(POSIXError) -> Int32 {
    let descriptor = try bind(at: path)
    do throws(POSIXError) {
      try startListening(on: descriptor)
    } catch {
      close(descriptor)
      throw error
    }
    return descriptor
  }

  public static func connect(to path: String) throws(POSIXError) -> Int32 {
    let descriptor = try open()
    do throws(POSIXError) {
      try prepare(descriptor)
      try check(withAddress(of: path) { Darwin.connect(descriptor, $0, $1) })
      guard peerUser(of: descriptor) == geteuid() else { throw POSIXError(.EPERM) }
    } catch {
      close(descriptor)
      throw error
    }
    return descriptor
  }

  public static func accept(from listener: Int32) throws(POSIXError) -> Int32 {
    let descriptor = Darwin.accept(listener, nil, nil)
    try check(descriptor)
    do throws(POSIXError) {
      try check(fcntl(descriptor, F_SETFD, FD_CLOEXEC))
    } catch {
      close(descriptor)
      throw error
    }
    return descriptor
  }

  public static func peerUser(of descriptor: Int32) -> uid_t? {
    var user: uid_t = 0
    var group: gid_t = 0
    return getpeereid(descriptor, &user, &group) == 0 ? user : nil
  }

  public static func peerProcess(of descriptor: Int32) -> pid_t? {
    var process: pid_t = 0
    var size = socklen_t(MemoryLayout<pid_t>.size)
    let result = getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &process, &size)
    return result == 0 && process > 0 ? process : nil
  }

  private static func open() throws(POSIXError) -> Int32 {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    try check(descriptor)
    _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
    return descriptor
  }

  // 相手が先に閉じると、つながった後には設定できない。
  private static func prepare(_ descriptor: Int32) throws(POSIXError) {
    try set(SO_NOSIGPIPE, to: 1, on: descriptor)
    try set(SO_SNDBUF, to: sendBufferSize, on: descriptor)
  }

  private static func set(
    _ option: Int32, to value: Int32, on descriptor: Int32
  ) throws(POSIXError) {
    var value = value
    try check(
      setsockopt(
        descriptor, SOL_SOCKET, option, &value, socklen_t(MemoryLayout<Int32>.size)))
  }

  private static func withAddress(
    of path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32
  ) throws(POSIXError) -> Int32 {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = path.utf8CString
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
      throw POSIXError(.ENAMETOOLONG)
    }
    withUnsafeMutableBytes(of: &address.sun_path) { destination in
      bytes.withUnsafeBytes { destination.copyMemory(from: $0) }
    }
    return withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
  }

  private static func check(_ result: Int32) throws(POSIXError) {
    guard result >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  }
}
