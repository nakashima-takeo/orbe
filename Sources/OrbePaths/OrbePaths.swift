import Darwin
import Foundation

public enum OrbePaths {
  public enum Channel: Sendable {
    case dev, release
  }

  public struct SocketFileID: Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t

    public init?(at path: String) {
      var info = stat()
      guard !path.utf8.contains(0), lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK
      else { return nil }
      device = info.st_dev
      inode = info.st_ino
    }
  }

  private static let socketOwnerAttribute = "dev.orbe.control.pid"

  public struct SocketIdentity: Equatable, Sendable {
    public let fileID: SocketFileID
    public let ownerPID: pid_t?

    fileprivate init(fileID: SocketFileID, ownerPID: pid_t?) {
      self.fileID = fileID
      self.ownerPID = ownerPID
    }

    public init?(at physicalPath: String) {
      guard let before = SocketFileID(at: physicalPath) else { return nil }
      var pid: pid_t = 0
      let size = MemoryLayout<pid_t>.size
      let count = getxattr(physicalPath, socketOwnerAttribute, &pid, size, 0, XATTR_NOFOLLOW)
      guard SocketFileID(at: physicalPath) == before else { return nil }
      self.init(fileID: before, ownerPID: count == size && pid > 0 ? pid : nil)
    }
  }

  public static func recordSocketOwner(
    at physicalPath: String, expected: SocketFileID
  ) -> SocketIdentity? {
    guard SocketFileID(at: physicalPath) == expected else { return nil }
    var pid = getpid()
    let recorded = setxattr(
      physicalPath, socketOwnerAttribute, &pid, MemoryLayout<pid_t>.size, 0, XATTR_NOFOLLOW)
    guard SocketFileID(at: physicalPath) == expected else { return nil }
    return SocketIdentity(fileID: expected, ownerPID: recorded == 0 ? pid : nil)
  }

  public struct ControlSocket: Equatable, Sendable {
    public let path: String
    public let physicalPath: String
    public let isEnclosingInstance: Bool
    public let identity: SocketIdentity?

    public var isCurrent: Bool { resolvedForRequest() != nil }

    fileprivate init(
      path: String, physicalPath: String, isEnclosingInstance: Bool, identity: SocketIdentity?
    ) {
      self.path = physicalPath.utf8.count < sunPathCapacity ? physicalPath : path
      self.physicalPath = physicalPath
      self.isEnclosingInstance = isEnclosingInstance
      self.identity = identity
    }

    public func owning(_ identity: SocketIdentity) -> Self {
      Self(
        path: path, physicalPath: physicalPath, isEnclosingInstance: isEnclosingInstance,
        identity: identity)
    }

    public func resolvedForRequest(matching expected: SocketIdentity? = nil) -> Self? {
      guard canonicalPath(path) == physicalPath else { return nil }
      let current = SocketIdentity(at: physicalPath)
      if let identity, current != identity { return nil }
      if let expected, current != expected { return nil }
      return current.map(owning) ?? self
    }
  }

  public static let channel: Channel = {
    #if ORBE_RELEASE
      return .release
    #else
      return .dev
    #endif
  }()

  public static var channelBundleId: String {
    switch channel {
    case .release: "dev.orbe.app"
    case .dev: "dev.orbe.app.dev"
    }
  }

  private static var bundleId: String { Bundle.main.bundleIdentifier ?? channelBundleId }

  public static let stateDirEnvVar = "ORBE_STATE_DIR"
  public static let sockEnvVar = "ORBE_SOCK"

  private static let fileManager = FileManager.default
  private static let sunPathCapacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)

  private static func defaultStateDir(create: Bool) -> URL? {
    guard
      let support = try? fileManager.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: create)
    else { return nil }
    let dir = support.appendingPathComponent(bundleId, isDirectory: true)
    if create { try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true) }
    return dir
  }

  public static func isolatedStateDir(
    env: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL? {
    guard let dir = env[stateDirEnvVar], !dir.isEmpty else { return nil }
    let path =
      dir.utf8.starts(with: "~/".utf8)
      // swiftlint:disable:next optional_data_string_conversion
      ? NSHomeDirectory() + String(decoding: dir.utf8.dropFirst(), as: UTF8.self)
      : absolutePath(dir)
    return URL(fileURLWithPath: path, isDirectory: true)
  }

  public static func stateDirBase(
    env: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL? {
    stateDirURL(env: env, create: true)
  }

  private static func stateDirURL(env: [String: String], create: Bool) -> URL? {
    guard let dir = isolatedStateDir(env: env) else { return defaultStateDir(create: create) }
    if create { try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true) }
    return dir
  }

  public static func controlSocket(
    env: [String: String] = ProcessInfo.processInfo.environment
  ) -> ControlSocket? {
    let sock = env[sockEnvVar, default: ""]
    let enclosingPath = sock.isEmpty ? nil : canonicalPath(sock)
    let path: String
    let resolved: String?
    if !sock.isEmpty, env[stateDirEnvVar, default: ""].isEmpty {
      path = sock
      resolved = enclosingPath
    } else {
      guard let dir = stateDirURL(env: env, create: false) else { return nil }
      path = socketPaths(in: dir)?.original ?? socketPath(dir.path)
      resolved = canonicalPath(path)
    }
    let physical = resolved ?? path
    return ControlSocket(
      path: path, physicalPath: physical,
      isEnclosingInstance: resolved != nil && resolved == enclosingPath,
      identity: SocketIdentity(at: physical))
  }

  public static func listeningSocket(in dir: URL) -> ControlSocket? {
    guard let paths = socketPaths(in: dir) else { return nil }
    let socket = ControlSocket(
      path: paths.original, physicalPath: paths.physical, isEnclosingInstance: false, identity: nil)
    return socket.path.utf8.count < sunPathCapacity ? socket : nil
  }

  private static func socketPath(_ parent: String) -> String {
    (parent == "/" ? "" : parent) + "/control.sock"
  }

  private static func socketPaths(in dir: URL) -> (original: String, physical: String)? {
    guard case .resolved(let directory) = verifiedRealpath(dir.path, directory: true) else {
      return nil
    }
    let original = socketPath(dir.path)
    let physical = socketPath(directory)
    guard physical.utf8.count >= sunPathCapacity,
      case .resolved(let parent) = verifiedRealpath(
        dir.deletingLastPathComponent().path, directory: true)
    else { return (original, physical) }
    let alias = (parent == "/" ? "" : parent) + "/" + dir.lastPathComponent
    let candidate = socketPath(alias)
    guard candidate.utf8.count < original.utf8.count,
      case .resolved(directory) = verifiedRealpath(alias, directory: true)
    else { return (original, physical) }
    return (candidate, physical)
  }

  private static func absolutePath(_ path: String) -> String {
    path.unicodeScalars.first == "/" ? path : fileManager.currentDirectoryPath + "/" + path
  }

  private enum Resolution {
    case resolved(String)
    case missing
    case invalid
  }

  private static func verifiedRealpath(_ candidate: String, directory: Bool = false) -> Resolution {
    var original = stat()
    guard !candidate.utf8.contains(0) else { return .invalid }
    guard stat(candidate, &original) == 0 else { return errno == ENOENT ? .missing : .invalid }
    guard !directory || original.st_mode & S_IFMT == S_IFDIR,
      let resolved = Darwin.realpath(candidate, nil)
    else { return .invalid }
    defer { free(resolved) }
    var physical = stat()
    guard stat(resolved, &physical) == 0, original.st_dev == physical.st_dev,
      original.st_ino == physical.st_ino
    else { return .invalid }
    return .resolved(String(cString: resolved))
  }

  public static func canonicalPath(_ path: String) -> String? {
    let components = absolutePath(path).unicodeScalars.split(separator: "/").map(String.init)
      .filter { $0 != "." }
    var ancestor = components[...]
    while true {
      let candidate = "/" + ancestor.joined(separator: "/")
      switch verifiedRealpath(candidate) {
      case .resolved(let base):
        let tail = components[ancestor.endIndex...]
        if tail.isEmpty { return base }
        return (base == "/" ? base : base + "/") + tail.joined(separator: "/")
      case .invalid:
        return nil
      case .missing:
        guard let last = ancestor.last, last != ".." else {
          return "/" + components.joined(separator: "/")
        }
        ancestor.removeLast()
      }
    }
  }
}
