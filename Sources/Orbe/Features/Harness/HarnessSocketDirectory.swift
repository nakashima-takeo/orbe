import Darwin
import Foundation

struct HarnessSocketAllocation: Equatable, Sendable {
  let socketPath: String
  let ownedDirectory: String?
}

/// `AF_UNIX` の `sun_path` 上限（104 バイト、NUL 終端除く 103 バイト）内に収まるソケット配置先を割り当てる。
enum HarnessSocketDirectory {
  static let sunPathCapacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
  static let maxSunPathBytes = sunPathCapacity - 1

  /// テスト専用 seam。`TestIsolation.beginCase()` が `TestScratch.root` へ無条件設定する。
  nonisolated(unsafe) static var baseOverride: URL?

  private static let lock = NSLock()
  private nonisolated(unsafe) static var sequence: UInt64 = 0

  static func allocate() throws -> HarnessSocketAllocation {
    if let override = baseOverride {
      let seq = nextSequence()
      let base = trimTrailingSlashes(override.path)
      let path = "\(base)/h\(seq).sock"
      guard path.utf8.count <= maxSunPathBytes else {
        throw HarnessMCPError.socketPathTooLong(path)
      }
      return HarnessSocketAllocation(socketPath: path, ownedDirectory: nil)
    }

    return try allocate(userTempDir: darwinUserTempDir(), fallbackDir: "/tmp")
  }

  static func allocate(
    userTempDir: String?,
    fallbackDir: String
  ) throws -> HarnessSocketAllocation {
    if let rawUserTemp = userTempDir {
      let userTemp = trimTrailingSlashes(rawUserTemp)
      if !userTemp.isEmpty {
        let sample = "\(userTemp)/oh-XXXXXX/s.sock"
        if sample.utf8.count <= maxSunPathBytes {
          let dir = try makeTempDirectory(in: userTemp)
          return HarnessSocketAllocation(socketPath: "\(dir)/s.sock", ownedDirectory: dir)
        }
      }
    }

    let fallback = trimTrailingSlashes(fallbackDir)
    let dir = try makeTempDirectory(in: fallback)
    let path = "\(dir)/s.sock"
    guard path.utf8.count <= maxSunPathBytes else {
      _ = rmdir(dir)
      throw HarnessMCPError.socketPathTooLong(path)
    }
    return HarnessSocketAllocation(socketPath: path, ownedDirectory: dir)
  }

  static func cleanup(_ allocation: HarnessSocketAllocation) {
    _ = unlink(allocation.socketPath)
    if let dir = allocation.ownedDirectory {
      _ = rmdir(dir)
    }
  }

  private static func nextSequence() -> UInt64 {
    lock.lock()
    defer { lock.unlock() }
    sequence &+= 1
    return sequence
  }

  private static func darwinUserTempDir() -> String? {
    let required = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
    guard required > 0 else { return nil }
    var buffer = [CChar](repeating: 0, count: required)
    let written = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, required)
    guard written > 0, written <= required else { return nil }
    let trimmed = trimTrailingSlashes(String(cString: buffer))
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func makeTempDirectory(in base: String) throws -> String {
    var template = Array("\(base)/oh-XXXXXX".utf8CString)
    guard mkdtemp(&template) != nil else {
      throw HarnessMCPError.socketDirectoryFailed(base: base, errno: errno)
    }
    return String(cString: template)
  }

  private static func trimTrailingSlashes(_ path: String) -> String {
    var result = path
    while result.count > 1, result.hasSuffix("/") {
      result.removeLast()
    }
    return result
  }
}
