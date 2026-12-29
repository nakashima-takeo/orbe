import Foundation
import OrbePaths

enum StateDir {
  static func base() -> URL? { OrbePaths.stateDirBase() }

  static var isolatedBase: URL? { OrbePaths.isolatedStateDir() }

  static var isIsolated: Bool { isolatedBase != nil }

  static var channelBundleId: String { OrbePaths.channelBundleId }
}
