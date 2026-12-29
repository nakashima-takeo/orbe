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

  public static func appSupportDir() -> URL? {
    guard
      let support = try? fileManager.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    else { return nil }
    let dir = support.appendingPathComponent(bundleId, isDirectory: true)
    try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  public static func isolatedStateDir(
    env: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL? {
    guard let dir = env[stateDirEnvVar], !dir.isEmpty else { return nil }
    return URL(fileURLWithPath: dir, isDirectory: true)
  }

  public static func stateDirBase(
    env: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL? {
    guard let dir = isolatedStateDir(env: env) else { return appSupportDir() }
    try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  public static func controlSocketPath(
    env: [String: String] = ProcessInfo.processInfo.environment
  ) -> String? {
    if isolatedStateDir(env: env) == nil, let sock = env[sockEnvVar], !sock.isEmpty { return sock }
    return stateDirBase(env: env)?
      .appendingPathComponent("control.sock", isDirectory: false).path
  }
}
