import Darwin
import Foundation

public enum OrbePaths {
  public enum Channel: Sendable {
    case dev, release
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
  private static let maxSocketPathBytes = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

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
    let enclosing = sock.isEmpty ? nil : canonicalPath(sock)
    let explicit: String
    if !sock.isEmpty, env[stateDirEnvVar, default: ""].isEmpty {
      explicit = sock
    } else {
      guard let dir = stateDirURL(env: env, create: false) else { return nil }
      explicit = socketPath(in: dir.path)
    }
    guard let physical = canonicalPath(explicit) else {
      return ControlSocket(path: explicit, physicalPath: explicit, isEnclosingInstance: false)
    }
    let isEnclosingInstance = physical == enclosing
    let given = isEnclosingInstance ? [explicit, sock] : [explicit]
    return ControlSocket(
      path: connectablePath(to: physical, through: given, resolvedBy: canonicalPath) ?? explicit,
      physicalPath: physical, isEnclosingInstance: isEnclosingInstance)
  }

  public static func listeningSocket(in dir: URL) -> ControlSocket? {
    try? resolveListeningSocket(in: dir).get()
  }

  package enum ListeningSocketFailure: Error, Equatable {
    case unresolvedParent
    case pathTooLong(bytes: Int, limit: Int)

    package var summary: String {
      switch self {
      case .unresolvedParent: "cannot resolve socket directory"
      case .pathTooLong(let bytes, let limit):
        "socket path too long (\(bytes) bytes, limit \(limit))"
      }
    }
  }

  package static func resolveListeningSocket(
    in dir: URL
  ) -> Result<ControlSocket, ListeningSocketFailure> {
    let given = socketPath(in: dir.path)
    guard let physical = socketPathResolvingDirectory(of: given) else {
      return .failure(.unresolvedParent)
    }
    guard
      let path = connectablePath(
        to: physical, through: [given], resolvedBy: socketPathResolvingDirectory)
    else {
      return .failure(.pathTooLong(bytes: physical.utf8.count, limit: maxSocketPathBytes))
    }
    return .success(ControlSocket(path: path, physicalPath: physical, isEnclosingInstance: false))
  }

  private static func socketPath(in directory: String) -> String {
    join(directory, ["control.sock"])
  }

  private static func socketPathResolvingDirectory(of path: String) -> String? {
    guard case .resolved(let directory) = verifiedRealpath(parent(of: path), directory: true)
    else { return nil }
    return socketPath(in: directory)
  }

  private static func connectablePath(
    to physical: String, through given: [String], resolvedBy resolve: (String) -> String?
  ) -> String? {
    guard !fitsSocketAddress(physical) else { return physical }
    return given.flatMap(aliases).first { fitsSocketAddress($0) && resolve($0) == physical }
  }

  private static func fitsSocketAddress(_ path: String) -> Bool {
    path.utf8.count <= maxSocketPathBytes
  }

  private static func aliases(of path: String) -> [String] {
    let components = pathComponents(of: path)
    let firstRetained = (components.lastIndex(of: "..") ?? -1) + 1
    let resolvingAncestors = (firstRetained..<components.count).compactMap { end -> String? in
      guard case .resolved(let ancestor) = verifiedRealpath(join("/", components[..<end]))
      else { return nil }
      return join(ancestor, components[end...])
    }
    return [path] + resolvingAncestors
  }

  static func join(_ base: String, _ components: ArraySlice<String>) -> String {
    guard !components.isEmpty else { return base }
    return (base == "/" ? "" : base) + "/" + components.joined(separator: "/")
  }

  static func parent(of path: String) -> String {
    let scalars = path.unicodeScalars
    guard let end = scalars.lastIndex(of: "/"), end != scalars.startIndex else { return "/" }
    return String(scalars[..<end])
  }

  private static func pathComponents(of path: String) -> [String] {
    absolutePath(path).unicodeScalars.split(separator: "/").map(String.init).filter { $0 != "." }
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
    let components = pathComponents(of: path)
    var ancestor = components[...]
    while true {
      switch verifiedRealpath(join("/", ancestor)) {
      case .resolved(let base):
        return join(base, components[ancestor.endIndex...])
      case .invalid:
        return nil
      case .missing:
        guard let last = ancestor.last, last != ".." else {
          return join("/", components[...])
        }
        ancestor.removeLast()
      }
    }
  }
}
