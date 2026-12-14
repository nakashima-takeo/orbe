import Darwin
import Foundation

/// POSIX ustar / PAX（`x`・`g`） / GNU（`L`・`K`）対応の 1 パス＋遅延 symlink `.tar.gz` 展開器。
/// ハードリンク（`'1'`）および特殊ファイルは拒否し、symlink は tar EOF と gzip 終端検証後にのみ作成する。
enum HarnessTarGzExtractor {
  struct PAXOverrides {
    var path: String?
    var linkpath: String?
    var size: UInt64?
  }

  struct PendingExtended {
    var pax: PAXOverrides?
    var longName: String?
    var longLink: String?

    var hasAny: Bool { pax != nil || longName != nil || longLink != nil }
  }

  struct PendingSymlink {
    let components: [String]
    let target: String
  }

  struct RawHeader {
    let typeflag: UInt8
    let mode: mode_t
    let size: UInt64
    let usesPrefix: Bool
  }

  struct ExtractionState {
    var pathTable: HarnessArchivePathTable
    var globalPAX = PAXOverrides()
    var pending = PendingExtended()
    var pendingSymlinks: [PendingSymlink] = []
    var headerCount = 0
    var entryCount = 0
    var processed = 0
    var totalDecompressed: UInt64 = 0
    var totalExtendedBytes: UInt64 = 0

    init(maxTotalNodes: Int) {
      self.pathTable = HarnessArchivePathTable(maxTotalNodes: maxTotalNodes)
    }
  }

  private struct ExtractContext {
    let reader: GzipReader
    let destFD: Int32
    let limits: HarnessArchiveLimits
    let onProgress: (@Sendable (_ processed: Int, _ total: Int?) -> Void)?
  }

  private struct MaterializedMeta {
    let kind: HarnessArchiveEntryKind
    let linkTarget: String?
    let mode: mode_t
    let size: UInt64
  }

  @discardableResult
  static func extract(
    archiveURL: URL,
    to destinationDir: URL,
    limits: HarnessArchiveLimits = .default,
    onProgress: (@Sendable (_ processed: Int, _ total: Int?) -> Void)? = nil
  ) throws -> Int {
    let reader = try GzipReader(archiveURL: archiveURL, maxRawBytes: maxRawTarBytes(for: limits))
    let destFD = Darwin.open(destinationDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard destFD >= 0 else {
      throw HarnessAdapterError.ioFailure(
        "展開先ディレクトリを開けません（\(String(cString: strerror(errno)))）")
    }
    defer { Darwin.close(destFD) }

    let context = ExtractContext(
      reader: reader, destFD: destFD, limits: limits, onProgress: onProgress)
    var state = ExtractionState(maxTotalNodes: limits.maxTotalNodes)
    onProgress?(0, nil)
    try readAllTarBlocks(context: context, state: &state)
    try createAndVerifyPendingSymlinks(
      destinationDir: destinationDir, context: context, state: &state)
    onProgress?(state.processed, state.processed)
    return state.processed
  }

  private static func readAllTarBlocks(
    context: ExtractContext,
    state: inout ExtractionState
  ) throws {
    let maxHeaders = maxTotalHeaders(for: context.limits)
    while let block = try context.reader.readBlockOrEOF() {
      try Task.checkCancellation()
      if block.allSatisfy({ $0 == 0 }) {
        try consumeTarEOF(reader: context.reader, pending: state.pending)
        return
      }
      state.headerCount += 1
      guard state.headerCount <= maxHeaders else {
        throw HarnessAdapterError.invalidArchive("tar ヘッダ数が上限を超えています")
      }
      let header = try parseHeader(block)
      if try consumeExtendedHeaderIfApplicable(
        header: header, reader: context.reader, limits: context.limits, state: &state)
      {
        continue
      }
      try processEntry(block: block, header: header, context: context, state: &state)
    }
    throw HarnessAdapterError.invalidArchive("tar の終端ゼロブロックが欠落しています")
  }

  private static func createAndVerifyPendingSymlinks(
    destinationDir: URL,
    context: ExtractContext,
    state: inout ExtractionState
  ) throws {
    for link in state.pendingSymlinks {
      try Task.checkCancellation()
      try HarnessArchiveExtractor.createValidatedSymlink(
        destFD: context.destFD, components: link.components, target: link.target)
      state.processed += 1
      context.onProgress?(state.processed, nil)
    }
    if !state.pendingSymlinks.isEmpty {
      try HarnessArchiveExtractor.finalizeSymlinks(
        under: destinationDir, limits: context.limits)
    }
  }

  private static func consumeTarEOF(reader: GzipReader, pending: PendingExtended) throws {
    guard !pending.hasAny else {
      throw HarnessAdapterError.invalidArchive("未消費の拡張ヘッダのまま tar が終了しました")
    }
    guard let second = try reader.readBlockOrEOF() else {
      throw HarnessAdapterError.invalidArchive("tar の終端ゼロブロックが不足しています")
    }
    guard second.allSatisfy({ $0 == 0 }) else {
      throw HarnessAdapterError.invalidArchive("tar の単一ゼロブロックの後に不正なヘッダがあります")
    }
    try reader.drainTrailingZerosToStreamEnd()
  }

  private static func processEntry(
    block: [UInt8],
    header: RawHeader,
    context: ExtractContext,
    state: inout ExtractionState
  ) throws {
    let ext = state.pending
    state.pending = PendingExtended()

    let rawPath = try resolveEntryPath(
      block: block, header: header, ext: ext, global: state.globalPAX)
    let entrySize = ext.pax?.size ?? state.globalPAX.size ?? header.size
    let overrides = LinkOverrides(
      ext: ext, global: state.globalPAX, maxLinkBytes: context.limits.maxSymlinkTargetBytes)
    let classified = try classifyEntry(
      block: block, header: header, rawPath: rawPath, entrySize: entrySize, overrides: overrides)

    guard !rawPath.isEmpty, rawPath.utf8.count <= context.limits.maxPathBytes else {
      throw HarnessAdapterError.invalidArchive("tar エントリ名が空または長すぎます")
    }
    let components = try HarnessAdapterPathValidator.normalizeRelativePath(
      rawPath,
      allowDirectoryMarker: classified.kind == .directory,
      maxBytes: context.limits.maxPathBytes,
      maxDepth: context.limits.maxPathDepth
    )
    if classified.kind == .directory, components.isEmpty { return }

    state.entryCount += 1
    guard state.entryCount <= context.limits.maxEntries else {
      throw HarnessAdapterError.invalidArchive(
        "エントリ数が上限（\(context.limits.maxEntries)）を超えています")
    }
    guard try state.pathTable.register(components: components, kind: classified.kind) else {
      return
    }
    let meta = MaterializedMeta(
      kind: classified.kind, linkTarget: classified.linkTarget,
      mode: header.mode, size: entrySize)
    try materializeEntry(components: components, meta: meta, context: context, state: &state)
  }

  private static func materializeEntry(
    components: [String],
    meta: MaterializedMeta,
    context: ExtractContext,
    state: inout ExtractionState
  ) throws {
    switch meta.kind {
    case .directory:
      let fd = try HarnessArchiveExtractor.openOrCreateDirectoryChain(
        rootFD: context.destFD, components: components[...])
      Darwin.close(fd)
      state.processed += 1
      context.onProgress?(state.processed, nil)
    case .regularFile:
      guard meta.size <= context.limits.maxEntryUncompressedBytes else {
        throw HarnessAdapterError.invalidArchive("単体エントリの展開サイズが上限を超えています")
      }
      try HarnessArchiveExtractor.accountTotalBytes(
        meta.size, maxTotal: context.limits.maxTotalUncompressedBytes,
        total: &state.totalDecompressed)
      try extractRegularFile(
        components: components, mode: meta.mode, size: meta.size, context: context)
      state.processed += 1
      context.onProgress?(state.processed, nil)
    case .symlink:
      let target = meta.linkTarget ?? ""
      try HarnessArchiveExtractor.accountTotalBytes(
        UInt64(target.utf8.count), maxTotal: context.limits.maxTotalUncompressedBytes,
        total: &state.totalDecompressed)
      state.pendingSymlinks.append(PendingSymlink(components: components, target: target))
    }
  }

  private static func extractRegularFile(
    components: [String],
    mode: mode_t,
    size: UInt64,
    context: ExtractContext
  ) throws {
    guard let leaf = components.last else {
      throw HarnessAdapterError.invalidArchive("空のファイル名です")
    }
    let parentFD = try HarnessArchiveExtractor.openOrCreateDirectoryChain(
      rootFD: context.destFD, components: components.dropLast())
    defer { Darwin.close(parentFD) }

    let safeLeaf = HarnessTextSanitizer.sanitizeTitle(leaf)
    let fileFD = openat(
      parentFD, leaf, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fileFD >= 0 else {
      throw HarnessArchiveExtractor.classifyArchiveFSError(
        errno, message: "ファイル \(safeLeaf) の排他作成に失敗しました")
    }
    defer { Darwin.close(fileFD) }

    try context.reader.streamExact(size) { chunk in
      try HarnessArchiveExtractor.writeAll(chunk, to: fileFD)
    }
    guard fchmod(fileFD, mode & 0o777) == 0 else {
      throw HarnessAdapterError.ioFailure(
        "ファイル \(safeLeaf) の権限設定に失敗しました（\(String(cString: strerror(errno)))）")
    }
    try skipTarPadding(for: size, reader: context.reader)
  }
}
