import Darwin
import Foundation

/// 3 パス検証と `openat`/`mkdirat`/`symlinkat`（`O_NOFOLLOW | O_EXCL`）による FD 相対 ZIP 展開器。
/// Pass 2（通常ファイル）と Pass 3（symlink ターゲット）で単一のペイロード検証・展開ヘルパを共用する。
enum HarnessZipExtractor {
  static let chunkBytes = 64 * 1024
  private static let defaultFileMode: mode_t = 0o644

  struct Context {
    let archiveFD: Int32
    let fileSize: UInt64
    let cdOffset: UInt64
    let limits: HarnessArchiveLimits
  }

  @discardableResult
  static func extract(
    archiveURL: URL,
    to destinationDir: URL,
    limits: HarnessArchiveLimits = .default,
    onProgress: (@Sendable (_ processed: Int, _ total: Int?) -> Void)? = nil
  ) throws -> Int {
    let archiveFD = Darwin.open(archiveURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard archiveFD >= 0 else {
      throw HarnessAdapterError.ioFailure(
        "ZIP ファイルを開けません（\(String(cString: strerror(errno)))）")
    }
    defer { Darwin.close(archiveFD) }

    let archive = try HarnessZipArchive.parse(fd: archiveFD, limits: limits)
    let destFD = Darwin.open(destinationDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard destFD >= 0 else {
      throw HarnessAdapterError.ioFailure(
        "展開先ディレクトリを開けません（\(String(cString: strerror(errno)))）")
    }
    defer { Darwin.close(destFD) }

    let context = Context(
      archiveFD: archiveFD,
      fileSize: archive.fileSize,
      cdOffset: archive.centralDirectoryOffset,
      limits: limits
    )
    let total = archive.entries.count
    var processed = 0
    var totalDecompressed: UInt64 = 0
    onProgress?(0, total)

    for entry in archive.entries where entry.kind == .directory {
      try Task.checkCancellation()
      let fd = try HarnessArchiveExtractor.openOrCreateDirectoryChain(
        rootFD: destFD, components: entry.components[...])
      Darwin.close(fd)
      processed += 1
      onProgress?(processed, total)
    }

    for entry in archive.entries where entry.kind == .regularFile {
      try Task.checkCancellation()
      try extractRegularFile(
        entry, destFD: destFD, context: context, totalDecompressed: &totalDecompressed)
      processed += 1
      onProgress?(processed, total)
    }

    let symlinks = archive.entries.filter { $0.kind == .symlink }
    for entry in symlinks {
      try Task.checkCancellation()
      try extractSymlink(
        entry, destFD: destFD, context: context, totalDecompressed: &totalDecompressed)
      processed += 1
      onProgress?(processed, total)
    }

    if !symlinks.isEmpty {
      try HarnessArchiveExtractor.finalizeSymlinks(under: destinationDir, limits: limits)
    }
    onProgress?(total, total)
    return total
  }

  private static func extractRegularFile(
    _ entry: HarnessZipArchive.Entry,
    destFD: Int32,
    context: Context,
    totalDecompressed: inout UInt64
  ) throws {
    guard let leaf = entry.components.last else {
      throw HarnessAdapterError.invalidArchive("空のファイル名です")
    }
    let parentFD = try HarnessArchiveExtractor.openOrCreateDirectoryChain(
      rootFD: destFD, components: entry.components.dropLast())
    defer { Darwin.close(parentFD) }

    let safeLeaf = HarnessTextSanitizer.sanitizeTitle(leaf)
    let fileFD = openat(
      parentFD, leaf, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fileFD >= 0 else {
      throw HarnessArchiveExtractor.classifyArchiveFSError(
        errno, message: "ファイル \(safeLeaf) の排他作成に失敗しました")
    }
    defer { Darwin.close(fileFD) }

    try readValidatedPayload(
      entry: entry, context: context, totalDecompressed: &totalDecompressed
    ) { chunk in
      try HarnessArchiveExtractor.writeAll(chunk, to: fileFD)
    }

    let finalMode = (entry.posixPermissions ?? defaultFileMode) & 0o777
    guard fchmod(fileFD, finalMode) == 0 else {
      throw HarnessAdapterError.ioFailure(
        "ファイル \(safeLeaf) の権限設定に失敗しました（\(String(cString: strerror(errno)))）")
    }
  }

  private static func extractSymlink(
    _ entry: HarnessZipArchive.Entry,
    destFD: Int32,
    context: Context,
    totalDecompressed: inout UInt64
  ) throws {
    var targetBytes = Data()
    try readValidatedPayload(
      entry: entry, context: context, totalDecompressed: &totalDecompressed
    ) { chunk in
      guard targetBytes.count + chunk.count <= context.limits.maxSymlinkTargetBytes else {
        throw HarnessAdapterError.invalidArchive("シンボリックリンク先の長さが上限を超えています")
      }
      targetBytes.append(contentsOf: chunk)
    }

    guard !targetBytes.isEmpty, let target = String(validating: targetBytes, as: UTF8.self) else {
      throw HarnessAdapterError.invalidArchive("不正なシンボリックリンク先です")
    }
    try HarnessArchiveExtractor.createValidatedSymlink(
      destFD: destFD, components: entry.components, target: target)
  }
}
