import Darwin
import Foundation

/// `.zip` / `.tar.gz` アーカイブ展開の共通上限値。
struct HarnessArchiveLimits: Equatable, Sendable {
  let maxEntries: Int
  let maxTotalNodes: Int
  let maxEntryUncompressedBytes: UInt64
  let maxTotalUncompressedBytes: UInt64
  let maxPathBytes: Int
  let maxPathDepth: Int
  let maxSymlinkTargetBytes: Int
  let maxSymlinkHops: Int

  static let `default` = HarnessArchiveLimits()

  init(
    maxEntries: Int = 50_000,
    maxTotalNodes: Int? = nil,
    maxEntryUncompressedBytes: UInt64 = 1 << 30,
    maxTotalUncompressedBytes: UInt64 = 2 << 30,
    maxPathBytes: Int = HarnessAdapterPathValidator.defaultMaxPathBytes,
    maxPathDepth: Int = HarnessAdapterPathValidator.defaultMaxPathDepth,
    maxSymlinkTargetBytes: Int = HarnessAdapterPathValidator.defaultMaxSymlinkTargetBytes,
    maxSymlinkHops: Int = HarnessAdapterPathValidator.defaultMaxSymlinkHops
  ) {
    self.maxEntries = maxEntries
    if let maxTotalNodes {
      self.maxTotalNodes = max(0, maxTotalNodes)
    } else {
      let base = max(0, maxEntries)
      let (scaled, overflow) = base.multipliedReportingOverflow(by: 4)
      self.maxTotalNodes = overflow ? Int.max : scaled
    }
    self.maxEntryUncompressedBytes = maxEntryUncompressedBytes
    self.maxTotalUncompressedBytes = maxTotalUncompressedBytes
    self.maxPathBytes = maxPathBytes
    self.maxPathDepth = maxPathDepth
    self.maxSymlinkTargetBytes = maxSymlinkTargetBytes
    self.maxSymlinkHops = maxSymlinkHops
  }
}

/// アーカイブ内エントリの許可種別。
enum HarnessArchiveEntryKind: Equatable, Sendable {
  case directory
  case regularFile
  case symlink
}

/// case-insensitive APFS の畳み込み重複と双方向祖先衝突（親先出し・子先出し双方）を
/// 配列アリーナ型 Trie で検知する表（暗黙親ディレクトリを含む総ノード数上限を強制する）。
struct HarnessArchivePathTable {
  private struct Edge: Hashable {
    let parent: Int
    let name: String
  }

  private enum NodeKind {
    case implicitDirectory
    case directory
    case regularFile
    case symlink

    init(_ entryKind: HarnessArchiveEntryKind) {
      switch entryKind {
      case .directory: self = .directory
      case .regularFile: self = .regularFile
      case .symlink: self = .symlink
      }
    }
  }

  private let maxTotalNodes: Int
  private var edges: [Edge: Int] = [:]
  private var kinds: [NodeKind] = [.implicitDirectory]

  init(maxTotalNodes: Int = HarnessArchiveLimits.default.maxTotalNodes) {
    self.maxTotalNodes = max(0, maxTotalNodes)
  }

  /// ルートを除く登録済み総ノード数（暗黙親ディレクトリを含む）。
  var totalNodes: Int { kinds.count - 1 }

  /// 重複ディレクトリとしてスキップすべき場合のみ `false` を返す。衝突または上限超過時は `.invalidArchive` を投げる。
  mutating func register(
    components: [String],
    kind: HarnessArchiveEntryKind
  ) throws -> Bool {
    guard !components.isEmpty else { return false }
    let foldedParts = components.map { $0.lowercased() }
    let lastIndex = foldedParts.count - 1
    let (parentNode, nextIndex) = try walkExistingAncestors(foldedParts: foldedParts)

    if nextIndex == lastIndex,
      let existingLeaf = edges[Edge(parent: parentNode, name: foldedParts[lastIndex])]
    {
      return try resolveExistingLeaf(
        existingLeaf, kind: kind, components: components)
    }

    let needed = foldedParts.count - nextIndex
    guard needed <= maxTotalNodes - totalNodes else {
      throw HarnessAdapterError.invalidArchive(
        "アーカイブ内の総パスノード数が上限（\(maxTotalNodes)）を超えています")
    }

    var node = parentNode
    for index in nextIndex..<lastIndex {
      node = appendNode(parent: node, name: foldedParts[index], kind: .implicitDirectory)
    }
    _ = appendNode(parent: node, name: foldedParts[lastIndex], kind: NodeKind(kind))
    return true
  }

  private func walkExistingAncestors(foldedParts: [String]) throws -> (node: Int, index: Int) {
    let lastIndex = foldedParts.count - 1
    var node = 0
    var index = 0
    while index < lastIndex {
      guard let next = edges[Edge(parent: node, name: foldedParts[index])] else { break }
      switch kinds[next] {
      case .symlink:
        let safePrefix = HarnessTextSanitizer.sanitizeTitle(
          foldedParts[0...index].joined(separator: "/"))
        throw HarnessAdapterError.invalidArchive(
          "シンボリックリンク配下へのエントリは禁止されています: \(safePrefix)")
      case .regularFile:
        let safePrefix = HarnessTextSanitizer.sanitizeTitle(
          foldedParts[0...index].joined(separator: "/"))
        throw HarnessAdapterError.invalidArchive(
          "ファイルと同名の親ディレクトリが衝突しています: \(safePrefix)")
      case .implicitDirectory, .directory:
        node = next
        index += 1
      }
    }
    return (node, index)
  }

  private mutating func resolveExistingLeaf(
    _ leafID: Int,
    kind: HarnessArchiveEntryKind,
    components: [String]
  ) throws -> Bool {
    switch (kinds[leafID], kind) {
    case (.directory, .directory):
      return false
    case (.implicitDirectory, .directory):
      kinds[leafID] = .directory
      return true
    case (.implicitDirectory, _):
      let display = HarnessTextSanitizer.sanitizeTitle(components.joined(separator: "/"))
      throw HarnessAdapterError.invalidArchive("暗黙の親ディレクトリと同名のエントリが衝突しています: \(display)")
    default:
      let display = HarnessTextSanitizer.sanitizeTitle(components.joined(separator: "/"))
      throw HarnessAdapterError.invalidArchive("アーカイブ内に重複または種別衝突するパスがあります: \(display)")
    }
  }

  private mutating func appendNode(parent: Int, name: String, kind: NodeKind) -> Int {
    let id = kinds.count
    kinds.append(kind)
    edges[Edge(parent: parent, name: name)] = id
    return id
  }
}

/// `.zip` / `.tar.gz` の統一展開入口と FD 相対書込・symlink 検証の共通ヘルパ。
enum HarnessArchiveExtractor {
  @discardableResult
  static func extract(
    archiveURL: URL,
    format: HarnessArchiveFormat,
    to destinationDir: URL,
    limits: HarnessArchiveLimits = .default,
    onProgress: (@Sendable (_ processed: Int, _ total: Int?) -> Void)? = nil
  ) throws -> Int {
    switch format {
    case .zip:
      return try HarnessZipExtractor.extract(
        archiveURL: archiveURL,
        to: destinationDir,
        limits: limits,
        onProgress: onProgress
      )
    case .tarGz:
      return try HarnessTarGzExtractor.extract(
        archiveURL: archiveURL,
        to: destinationDir,
        limits: limits,
        onProgress: onProgress
      )
    }
  }

  static func openOrCreateDirectoryChain(
    rootFD: Int32,
    components: ArraySlice<String>
  ) throws -> Int32 {
    var currentFD = HarnessPOSIXConfinement.dupCloexec(rootFD)
    guard currentFD >= 0 else {
      throw HarnessAdapterError.ioFailure(
        "ディレクトリ記述子の複製に失敗しました（\(String(cString: strerror(errno)))）")
    }
    for comp in components {
      let safeComp = HarnessTextSanitizer.sanitizeTitle(comp)
      if mkdirat(currentFD, comp, 0o700) != 0, errno != EEXIST {
        let code = errno
        Darwin.close(currentFD)
        throw classifyArchiveFSError(code, message: "ディレクトリ \(safeComp) を作成できません")
      }
      let nextFD = openat(currentFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      let openErr = errno
      Darwin.close(currentFD)
      guard nextFD >= 0 else {
        throw classifyArchiveFSError(openErr, message: "ディレクトリ \(safeComp) を開けません")
      }
      currentFD = nextFD
    }
    return currentFD
  }

  static func writeAll(_ chunk: UnsafeBufferPointer<UInt8>, to fd: Int32) throws {
    guard let base = chunk.baseAddress else { return }
    var offset = 0
    while offset < chunk.count {
      let written = Darwin.write(fd, base.advanced(by: offset), chunk.count - offset)
      if written > 0 {
        offset += written
        continue
      }
      if written < 0, errno == EINTR { continue }
      throw HarnessAdapterError.ioFailure(
        "ファイル書込に失敗しました（\(String(cString: strerror(errno)))）")
    }
  }

  static func writeAll(_ data: Data, to fd: Int32) throws {
    try data.withUnsafeBytes { raw in
      let buf = raw.bindMemory(to: UInt8.self)
      try writeAll(buf, to: fd)
    }
  }

  static func createValidatedSymlink(
    destFD: Int32,
    components: [String],
    target: String
  ) throws {
    guard let leaf = components.last else {
      throw HarnessAdapterError.invalidArchive("空のシンボリックリンク名です")
    }
    let display = components.joined(separator: "/")
    do {
      try HarnessAdapterPathValidator.validateLexicalSymlinkContainment(
        target: target,
        parentComponents: components.dropLast(),
        contextPath: display
      )
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw error.mapToAdapterError(HarnessAdapterError.invalidArchive)
    }

    let parentFD = try openOrCreateDirectoryChain(
      rootFD: destFD, components: components.dropLast())
    defer { Darwin.close(parentFD) }

    guard symlinkat(target, parentFD, leaf) == 0 else {
      let code = errno
      let safeLeaf = HarnessTextSanitizer.sanitizeTitle(leaf)
      throw classifyArchiveFSError(code, message: "シンボリックリンク \(safeLeaf) の作成に失敗しました")
    }
  }

  static func finalizeSymlinks(
    under destinationDir: URL,
    limits: HarnessArchiveLimits
  ) throws {
    do {
      try HarnessAdapterPathValidator.validateSymlinks(
        under: destinationDir,
        maxHops: limits.maxSymlinkHops,
        maxTargetBytes: limits.maxSymlinkTargetBytes
      )
    } catch let error as HarnessAdapterPathValidator.PathResolutionError {
      throw error.mapToAdapterError(HarnessAdapterError.invalidArchive)
    }
  }

  static func accountTotalBytes(
    _ delta: UInt64,
    maxTotal: UInt64,
    total: inout UInt64
  ) throws {
    let (nextTotal, overflow) = total.addingReportingOverflow(delta)
    guard !overflow, nextTotal <= maxTotal else {
      throw HarnessAdapterError.invalidArchive("累積展開サイズが上限を超えています")
    }
    total = nextTotal
  }

  static func classifyArchiveFSError(_ code: Int32, message: String) -> HarnessAdapterError {
    let detail = "\(message)（\(String(cString: strerror(code)))）"
    if code == EEXIST || code == ELOOP || code == ENOTDIR || code == ENAMETOOLONG || code == EINVAL
    {
      return .invalidArchive(detail)
    }
    return .ioFailure(detail)
  }
}
