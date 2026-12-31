import Darwin
import Foundation

extension HarnessAdapterPersistence {
  private static let rootLabel = "adapters ルート"

  static func mappingFailure<T>(_ body: () throws -> T) throws -> T {
    do {
      return try body()
    } catch let failure as HarnessManagedDirectory.Failure {
      throw switch failure {
      case .unsafePath(let detail): HarnessAdapterError.unsafeManagedPath(detail)
      case .io(let detail): HarnessAdapterError.ioFailure(detail)
      case .cancelled: HarnessAdapterError.cancelled
      }
    }
  }

  static func openAdaptersRoot(_ root: RootLocation, createIfMissing: Bool) throws -> Int32? {
    if root.checkParentHarnessDir {
      return try mappingFailure {
        try HarnessManagedDirectory.openRoot(
          root.url, label: rootLabel, createIfMissing: createIfMissing)
      }
    }
    if createIfMissing {
      do {
        try FileManager.default.createDirectory(
          at: root.url.deletingLastPathComponent(), withIntermediateDirectories: true)
      } catch {
        throw HarnessAdapterError.ioFailure(
          "親ディレクトリを作成できません（\(error.localizedDescription)）")
      }
      if mkdir(root.url.path, 0o700) != 0, errno != EEXIST {
        throw HarnessAdapterError.ioFailure(
          "\(rootLabel)を作成できません（\(String(cString: strerror(errno)))）")
      }
    }
    let fd = Darwin.open(root.url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    if fd < 0 {
      let code = errno
      return try mappingFailure {
        try HarnessManagedDirectory.handleRootOpenFailure(
          code, label: rootLabel, createIfMissing: createIfMissing)
      }
    }
    return fd
  }

  static func openOptionalKindDir(rootFD: Int32, kind: HarnessAgentKind) throws -> Int32? {
    try mappingFailure {
      try HarnessManagedDirectory.openOptionalExactSubdir(
        parentFD: rootFD, name: kind.rawValue, label: kind.rawValue, openErrorPrefix: kind.rawValue)
    }
  }

  static func openOptionalVersionsDir(kindFD: Int32, kind: HarnessAgentKind) throws -> Int32? {
    try mappingFailure {
      try HarnessManagedDirectory.openOptionalExactSubdir(
        parentFD: kindFD,
        name: versionsDirectoryName,
        label: "\(kind.rawValue)/\(versionsDirectoryName)",
        openErrorPrefix: "versions ディレクトリ"
      )
    }
  }

  static func openOrCreateSubdir(parentFD: Int32, name: String) throws -> Int32 {
    try mappingFailure {
      try HarnessManagedDirectory.openOrCreateSubdir(parentFD: parentFD, name: name)
    }
  }

  static func createExclusiveSubdir(parentFD: Int32, name: String) throws -> Int32 {
    try mappingFailure {
      try HarnessManagedDirectory.createExclusiveSubdir(parentFD: parentFD, name: name)
    }
  }

  static func openExistingSubdir(parentFD: Int32, name: String) throws -> Int32 {
    try mappingFailure {
      try HarnessManagedDirectory.openExistingSubdir(parentFD: parentFD, name: name)
    }
  }

  @discardableResult
  static func assertOptionalRealSubdir(
    parentFD: Int32,
    name: String,
    label: String? = nil
  ) throws -> HarnessPOSIXFileID? {
    try mappingFailure {
      try HarnessManagedDirectory.assertOptionalRealSubdir(
        parentFD: parentFD, name: name, label: label)
    }
  }
}
