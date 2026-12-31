import Darwin
import Foundation

extension OrbePaths {
  public struct FileID: Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t

    public init?(socketAt path: String) { self.init(at: path, kind: S_IFSOCK) }
    public init?(directoryAt path: String) { self.init(at: path, kind: S_IFDIR) }

    private init?(at path: String, kind: mode_t) {
      var info = stat()
      guard !path.utf8.contains(0), lstat(path, &info) == 0, info.st_mode & S_IFMT == kind
      else { return nil }
      device = info.st_dev
      inode = info.st_ino
    }
  }

  public enum SocketOwner: Equatable, Sendable {
    case process(pid_t)
    case unrecorded
    case unreadable

    private static let attribute = "dev.orbe.control.pid"

    fileprivate init(ofSocketAt physicalPath: String) {
      var pid: pid_t = 0
      let size = MemoryLayout<pid_t>.size
      let count = getxattr(physicalPath, Self.attribute, &pid, size, 0, XATTR_NOFOLLOW)
      if count < 0 {
        self = errno == ENOATTR ? .unrecorded : .unreadable
      } else {
        self = count == size && pid > 0 ? .process(pid) : .unreadable
      }
    }

    fileprivate static func recordCurrentProcess(at physicalPath: String) -> Int32 {
      var pid = getpid()
      let result = setxattr(
        physicalPath, attribute, &pid, MemoryLayout<pid_t>.size, 0,
        XATTR_NOFOLLOW | XATTR_CREATE)
      return result == 0 ? 0 : errno
    }
  }

  public struct SocketIdentity: Equatable, Sendable {
    public let fileID: FileID
    public let owner: SocketOwner

    public init?(at physicalPath: String) {
      guard let fileID = FileID(socketAt: physicalPath) else { return nil }
      let owner = SocketOwner(ofSocketAt: physicalPath)
      guard FileID(socketAt: physicalPath) == fileID else { return nil }
      self.fileID = fileID
      self.owner = owner
    }
  }

  public static func claimSocket(at physicalPath: String) -> SocketIdentity? {
    guard let created = FileID(socketAt: physicalPath),
      SocketOwner.recordCurrentProcess(at: physicalPath) != EEXIST,
      let identity = SocketIdentity(at: physicalPath), identity.fileID == created
    else { return nil }
    return identity
  }

  public struct SocketObservation: Equatable, Sendable {
    public let stateDirectory: FileID?
    public let identity: SocketIdentity?
  }

  public struct ControlSocket: Equatable, Sendable {
    public static let lineLimit = 8 << 20

    public let path: String
    public let physicalPath: String
    public let isEnclosingInstance: Bool

    init(path: String, physicalPath: String, isEnclosingInstance: Bool) {
      self.path = path
      self.physicalPath = physicalPath
      self.isEnclosingInstance = isEnclosingInstance
    }

    public var directory: String { OrbePaths.parent(of: physicalPath) }

    public func observe() -> SocketObservation? {
      guard OrbePaths.canonicalPath(path) == physicalPath else { return nil }
      return SocketObservation(
        stateDirectory: FileID(directoryAt: directory),
        identity: SocketIdentity(at: physicalPath))
    }

    public func canVerify(_ owner: SocketOwner) -> Bool {
      switch owner {
      case .process: true
      case .unrecorded: path == physicalPath
      case .unreadable: false
      }
    }

    public func sharesDirectory(withSocketAt other: String) -> Bool {
      OrbePaths.canonicalPath(OrbePaths.parent(of: other)) == directory
    }

    public func sibling(named name: String) -> (path: String, physicalPath: String) {
      (
        OrbePaths.join(OrbePaths.parent(of: path), [name]),
        OrbePaths.join(directory, [name])
      )
    }
  }
}
