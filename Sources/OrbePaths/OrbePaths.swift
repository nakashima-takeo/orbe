import Darwin
import Foundation

public enum OrbePaths {
  public enum Channel: Sendable {
    case dev, release
  }

  public struct ControlSocket: Equatable, Sendable {
    public let path: String
    public let physicalPath: String
    private let enclosingPath: String?

    public var isEnclosingInstance: Bool { physicalPath == enclosingPath }
    public var isCurrent: Bool { path == physicalPath || canonicalPath(path) == physicalPath }

    fileprivate init(path: String, physicalPath: String, enclosingPath: String?) {
      self.path = physicalPath.utf8.count < sunPathCapacity ? physicalPath : path
      self.physicalPath = physicalPath
      self.enclosingPath = enclosingPath
    }

    public func resolvedForRequest() -> Self {
      guard path != physicalPath else { return self }
      return Self(path: path, physicalPath: canonicalPath(path), enclosingPath: enclosingPath)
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
    let path = dir.hasPrefix("~/") ? NSHomeDirectory() + dir.dropFirst() : absolutePath(dir)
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
    if let enclosingPath, env[stateDirEnvVar, default: ""].isEmpty {
      return ControlSocket(path: sock, physicalPath: enclosingPath, enclosingPath: enclosingPath)
    }
    guard let dir = stateDirURL(env: env, create: false) else { return nil }
    let paths = socketPaths(in: dir)
    return ControlSocket(
      path: paths.original, physicalPath: canonicalPath(paths.physical),
      enclosingPath: enclosingPath)
  }

  public static func listeningSocket(in dir: URL) -> ControlSocket? {
    let paths = socketPaths(in: dir)
    let socket = ControlSocket(
      path: paths.original, physicalPath: paths.physical, enclosingPath: nil)
    return socket.path.utf8.count < sunPathCapacity ? socket : nil
  }

  private static func socketPaths(in dir: URL) -> (original: String, physical: String) {
    func socketPath(_ parent: String) -> String {
      (parent == "/" ? "" : parent) + "/control.sock"
    }
    return (socketPath(dir.path), socketPath(canonicalPath(dir.path)))
  }

  private static func absolutePath(_ path: String) -> String {
    path.unicodeScalars.first == "/" ? path : fileManager.currentDirectoryPath + "/" + path
  }

  private static func canonicalPath(_ path: String) -> String {
    guard !path.utf8.contains(0) else { return path }
    let components = absolutePath(path).unicodeScalars.split(separator: "/").map(String.init)
      .filter { $0 != "." }
    var ancestor = components[...]
    while true {
      let candidate = "/" + ancestor.joined(separator: "/")
      if let resolved = Darwin.realpath(candidate, nil) {
        defer { free(resolved) }
        let base = String(cString: resolved)
        let tail = components[ancestor.endIndex...]
        if tail.isEmpty { return base }
        return (base == "/" ? base : base + "/") + tail.joined(separator: "/")
      }
      guard let last = ancestor.last, last != ".." else {
        return "/" + components.joined(separator: "/")
      }
      ancestor.removeLast()
    }
  }
}
