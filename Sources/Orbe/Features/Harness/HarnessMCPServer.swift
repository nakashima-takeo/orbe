import Darwin
import Foundation

enum HarnessMCPError: Error, LocalizedError, Equatable {
  case relayBinaryUnavailable
  case socketPathTooLong(String)
  case socketDirectoryFailed(base: String, errno: Int32)
  case socketBindFailed(path: String, errno: Int32)
  case socketListenFailed(path: String, errno: Int32)

  var errorDescription: String? {
    switch self {
    case .relayBinaryUnavailable:
      "中継用 orbe-mcp バイナリを解決できません。"
    case .socketPathTooLong(let path):
      "Unix ソケットパスが上限を超えています: \(path)"
    case .socketDirectoryFailed(let base, let code):
      "ソケット用ディレクトリを作成できません（\(base)）: \(String(cString: strerror(code)))"
    case .socketBindFailed(let path, let code):
      "Unix ソケットの bind に失敗しました（\(path)）: \(String(cString: strerror(code)))"
    case .socketListenFailed(let path, let code):
      "Unix ソケットの listen に失敗しました（\(path)）: \(String(cString: strerror(code)))"
    }
  }
}

/// 1 セッション接続につき 1 ソケットを待ち受けるハーネス専用 MCP サーバー。
final class HarnessMCPServer {
  static let serverName = "orbeharness"

  let mcpServerSpec: HarnessACPMCPServer
  /// 実在を確かめた `orbe-mcp` の絶対パス。
  let bridgeBinaryPath: String
  var socketPath: String { allocation.socketPath }
  var exposedToolNames: [String] { registry.toolNames }
  var exposedToolNameSet: Set<String> { registry.toolNameSet }
  var transcriptExcludedToolNameSet: Set<String> { registry.transcriptExcludedToolNameSet }

  private let allocation: HarnessSocketAllocation
  private let registry: HarnessMCPToolRegistry
  private let queue = DispatchQueue(label: "dev.orbe.harness.mcp")
  private var listenFD: Int32 = -1
  private var acceptSource: DispatchSourceRead?
  private var connections: Set<HarnessMCPConnection> = []
  private var closed = false

  init(exposure: HarnessToolExposure, relayBinaryPath: String? = nil) throws {
    let resolvedRelay = relayBinaryPath ?? OrbeRuntimeEnv.mcpBinaryPath
    guard let resolvedRelay, !resolvedRelay.isEmpty,
      FileManager.default.isExecutableFile(atPath: resolvedRelay)
    else {
      throw HarnessMCPError.relayBinaryUnavailable
    }

    let allocation = try HarnessSocketDirectory.allocate()
    let fd: Int32
    do {
      fd = try Self.openListeningSocket(at: allocation.socketPath)
    } catch {
      HarnessSocketDirectory.cleanup(allocation)
      throw error
    }

    self.allocation = allocation
    self.registry = HarnessMCPToolRegistry(exposure: exposure)
    self.listenFD = fd
    self.bridgeBinaryPath = resolvedRelay
    self.mcpServerSpec = HarnessACPMCPServer(
      name: Self.serverName,
      command: resolvedRelay,
      args: ["--relay", allocation.socketPath],
      env: []
    )

    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler { [weak self] in self?.acceptAvailable() }
    source.setCancelHandler { Darwin.close(fd) }
    acceptSource = source
    source.resume()
  }

  deinit {
    guard !closed else { return }
    let source = acceptSource
    let active = connections
    let alloc = allocation
    queue.async {
      source?.cancel()
      for conn in active { conn.close() }
      HarnessSocketDirectory.cleanup(alloc)
    }
  }

  func close() {
    queue.sync {
      guard !closed else { return }
      closed = true
      acceptSource?.cancel()
      acceptSource = nil
      listenFD = -1
      let active = connections
      connections.removeAll()
      for conn in active { conn.close() }
      HarnessSocketDirectory.cleanup(allocation)
    }
  }

  private func acceptAvailable() {
    guard !closed, listenFD >= 0 else { return }
    while true {
      let cfd = accept(listenFD, nil, nil)
      if cfd >= 0 {
        attach(fd: cfd)
        continue
      }
      if errno == EINTR { continue }
      return
    }
  }

  private func attach(fd: Int32) {
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
      Darwin.close(fd)
      return
    }
    var one: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    let conn = HarnessMCPConnection(fd: fd, registry: registry, queue: queue) { [weak self] item in
      self?.connections.remove(item)
    }
    connections.insert(conn)
    conn.resume()
  }

  private static func openListeningSocket(at path: String) throws -> Int32 {
    let pathBytes = path.utf8CString
    guard pathBytes.count <= HarnessSocketDirectory.sunPathCapacity else {
      throw HarnessMCPError.socketPathTooLong(path)
    }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
      throw HarnessMCPError.socketBindFailed(path: path, errno: errno)
    }
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    let flags = fcntl(fd, F_GETFL)
    if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutablePointer(to: &addr.sun_path) { raw in
      raw.withMemoryRebound(
        to: CChar.self,
        capacity: HarnessSocketDirectory.sunPathCapacity
      ) { dst in
        pathBytes.withUnsafeBufferPointer { src in
          guard let base = src.baseAddress else { return }
          dst.update(from: base, count: src.count)
        }
      }
    }
    let len = socklen_t(MemoryLayout<sockaddr_un>.size)
    let bound = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
    }
    guard bound == 0 else {
      let err = errno
      Darwin.close(fd)
      throw HarnessMCPError.socketBindFailed(path: path, errno: err)
    }
    _ = chmod(path, 0o600)
    guard listen(fd, 16) == 0 else {
      let err = errno
      Darwin.close(fd)
      throw HarnessMCPError.socketListenFailed(path: path, errno: err)
    }
    return fd
  }
}
