import Darwin
import Foundation

/// `.zip` / `.tar.gz` アーカイブ展開の共通上限値。
struct HarnessArchiveLimits: Equatable, Sendable {
  let maxEntries: Int
  let maxEntryUncompressedBytes: UInt64
  let maxTotalUncompressedBytes: UInt64
  let maxPathBytes: Int
  let maxPathDepth: Int
  let maxSymlinkTargetBytes: Int
  let maxSymlinkHops: Int

  static let `default` = HarnessArchiveLimits()

  init(
    maxEntries: Int = 50_000,
    maxEntryUncompressedBytes: UInt64 = 1 << 30,
    maxTotalUncompressedBytes: UInt64 = 2 << 30,
    maxPathBytes: Int = HarnessAdapterPathValidator.defaultMaxPathBytes,
    maxPathDepth: Int = HarnessAdapterPathValidator.defaultMaxPathDepth,
    maxSymlinkTargetBytes: Int = HarnessAdapterPathValidator.defaultMaxSymlinkTargetBytes,
    maxSymlinkHops: Int = HarnessAdapterPathValidator.defaultMaxSymlinkHops
  ) {
    self.maxEntries = maxEntries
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

/// case-insensitive APFS の畳み込み重複と双方向祖先衝突（親先出し・子先出し双方）を O(depth) で検知する表。
struct HarnessArchivePathTable {
  private var seenKind: [String: HarnessArchiveEntryKind] = [:]
  private var ancestorDirKeys: Set<String> = []

  /// 重複ディレクトリとしてスキップすべき場合のみ `false` を返す。衝突時は `.invalidArchive` を投げる。
  mutating func register(
    components: [String],
    kind: HarnessArchiveEntryKind
  ) throws -> Bool {
    let foldedParts = components.map { $0.lowercased() }
    let folded = foldedParts.joined(separator: "/")
    let display = HarnessTextSanitizer.sanitizeTitle(components.joined(separator: "/"))

    if let existing = seenKind[folded] {
      if existing == .directory, kind == .directory { return false }
      throw HarnessAdapterError.invalidArchive("アーカイブ内に重複または種別衝突するパスがあります: \(display)")
    }
    if kind != .directory, ancestorDirKeys.contains(folded) {
      throw HarnessAdapterError.invalidArchive("暗黙の親ディレクトリと同名のエントリが衝突しています: \(display)")
    }

    if foldedParts.count > 1 {
      var prefix = ""
      for (index, part) in foldedParts.dropLast().enumerated() {
        prefix = index == 0 ? part : "\(prefix)/\(part)"
        if let existingParent = seenKind[prefix] {
          let safePrefix = HarnessTextSanitizer.sanitizeTitle(prefix)
          if existingParent == .symlink {
            throw HarnessAdapterError.invalidArchive(
              "シンボリックリンク配下へのエントリは禁止されています: \(safePrefix)")
          }
          if existingParent == .regularFile {
            throw HarnessAdapterError.invalidArchive(
              "ファイルと同名の親ディレクトリが衝突しています: \(safePrefix)")
          }
        }
        ancestorDirKeys.insert(prefix)
      }
    }

    seenKind[folded] = kind
    return true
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
    var currentFD = dup(rootFD)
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
      let nextFD = openat(currentFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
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
      let safeLeaf = HarnessTextSanitizer.sanitizeTitle(leaf)
      throw classifyArchiveFSError(errno, message: "シンボリックリンク \(safeLeaf) の作成に失敗しました")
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
