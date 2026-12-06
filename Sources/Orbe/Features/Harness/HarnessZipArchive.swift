import Darwin
import Foundation

/// ZIP / ZIP64 の EOCD・Central Directory 解析と Pass 1 全件検証。
struct HarnessZipArchive: Sendable {
  struct Limits: Equatable, Sendable {
    let maxEntries: Int
    let maxEntryUncompressedBytes: UInt64
    let maxTotalUncompressedBytes: UInt64
    let maxPathBytes: Int
    let maxPathDepth: Int
    let maxSymlinkTargetBytes: Int
    let maxSymlinkHops: Int

    static let `default` = Limits()

    init(
      maxEntries: Int = 50_000,
      maxEntryUncompressedBytes: UInt64 = 1 << 30,
      maxTotalUncompressedBytes: UInt64 = 2 << 30,
      maxPathBytes: Int = 1_024,
      maxPathDepth: Int = 64,
      maxSymlinkTargetBytes: Int = 1_024,
      maxSymlinkHops: Int = 16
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

  enum EntryKind: Equatable, Sendable {
    case directory
    case regularFile
    case symlink
  }

  struct Entry: Equatable, Sendable {
    let rawNameBytes: Data
    let components: [String]
    let kind: EntryKind
    let compressionMethod: UInt16
    let generalPurposeFlags: UInt16
    let crc32: UInt32
    let compressedSize: UInt64
    let uncompressedSize: UInt64
    let localHeaderOffset: UInt64
    let posixPermissions: mode_t?
  }

  struct Zip64Sizes: Equatable, Sendable {
    let uncompressedSize: UInt64
    let compressedSize: UInt64
    let localHeaderOffset: UInt64
    let diskStart: UInt32
  }

  struct DirectoryLocation {
    let offset: UInt64
    let size: UInt64
    let totalEntries: UInt64
  }

  static let localFileHeaderSignature: UInt32 = 0x0403_4B50
  static let centralDirectorySignature: UInt32 = 0x0201_4B50
  static let eocdSignature: UInt32 = 0x0605_4B50
  static let zip64EOCDSignature: UInt32 = 0x0606_4B50
  static let zip64LocatorSignature: UInt32 = 0x0706_4B50
  static let sentinel32: UInt32 = 0xFFFF_FFFF
  static let sentinel16: UInt16 = 0xFFFF

  let fileSize: UInt64
  let centralDirectoryOffset: UInt64
  let centralDirectorySize: UInt64
  let entries: [Entry]

  static func parse(fd: Int32, limits: Limits = .default) throws -> HarnessZipArchive {
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size >= 0 else {
      throw HarnessAdapterError.invalidArchive("ZIP ファイルの属性が不正です")
    }
    let fileSize = UInt64(st.st_size)
    let directory = try locateCentralDirectory(fd: fd, fileSize: fileSize, limits: limits)
    let entries = try parseCentralDirectory(
      fd: fd, fileSize: fileSize, directory: directory, limits: limits)
    return HarnessZipArchive(
      fileSize: fileSize,
      centralDirectoryOffset: directory.offset,
      centralDirectorySize: directory.size,
      entries: entries
    )
  }

  static func preadExact(
    fd: Int32,
    offset: UInt64,
    count: Int,
    fileSize: UInt64
  ) throws -> Data {
    guard count >= 0, offset <= UInt64(Int64.max) else {
      throw HarnessAdapterError.invalidArchive("ZIP 読込オフセットが範囲外です")
    }
    let (end, overflow) = offset.addingReportingOverflow(UInt64(count))
    guard !overflow, end <= fileSize else {
      throw HarnessAdapterError.invalidArchive("ZIP が途中で終了しています")
    }
    if count == 0 { return Data() }

    var data = Data(count: count)
    try data.withUnsafeMutableBytes { raw in
      guard let base = raw.baseAddress else { return }
      var done = 0
      while done < count {
        let n = Darwin.pread(fd, base.advanced(by: done), count - done, off_t(offset) + off_t(done))
        if n > 0 {
          done += n
          continue
        }
        if n < 0, errno == EINTR { continue }
        throw HarnessAdapterError.invalidArchive("ZIP の読込に失敗しました")
      }
    }
    return data
  }

  static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
    UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
  }

  static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
    UInt32(data[offset])
      | (UInt32(data[offset + 1]) << 8)
      | (UInt32(data[offset + 2]) << 16)
      | (UInt32(data[offset + 3]) << 24)
  }

  static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
    let low = UInt64(readUInt32LE(data, at: offset))
    let high = UInt64(readUInt32LE(data, at: offset + 4))
    return low | (high << 32)
  }

  /// ZIP64 extra field (`0x0001`) からセンチネル項目のみを APPNOTE 順で読み出す。
  static func resolveZip64Extra(
    _ extra: Data,
    uncomp32: UInt32,
    comp32: UInt32,
    lhOffset32: UInt32?,
    diskStart16: UInt16?
  ) throws -> Zip64Sizes {
    let needUncomp = uncomp32 == sentinel32
    let needComp = comp32 == sentinel32
    let needLH = lhOffset32 == sentinel32
    let needDisk = diskStart16 == sentinel16
    guard needUncomp || needComp || needLH || needDisk else {
      return Zip64Sizes(
        uncompressedSize: UInt64(uncomp32),
        compressedSize: UInt64(comp32),
        localHeaderOffset: UInt64(lhOffset32 ?? 0),
        diskStart: UInt32(diskStart16 ?? 0)
      )
    }

    guard let payload = findExtraField(extra, headerID: 0x0001) else {
      throw HarnessAdapterError.invalidArchive("ZIP64 extra field（0x0001）が欠落しています")
    }
    var pos = 0
    let uncomp: UInt64 = needUncomp ? try takeUInt64(payload, pos: &pos) : UInt64(uncomp32)
    let comp: UInt64 = needComp ? try takeUInt64(payload, pos: &pos) : UInt64(comp32)
    let lhOffset: UInt64 =
      needLH ? try takeUInt64(payload, pos: &pos) : UInt64(lhOffset32 ?? 0)
    let diskStart: UInt32 =
      needDisk ? try takeUInt32(payload, pos: &pos) : UInt32(diskStart16 ?? 0)
    return Zip64Sizes(
      uncompressedSize: uncomp,
      compressedSize: comp,
      localHeaderOffset: lhOffset,
      diskStart: diskStart
    )
  }
}

private extension HarnessZipArchive {
  struct RawEOCD {
    let offset: UInt64
    let diskNum: UInt16
    let cdDisk: UInt16
    let diskEntries: UInt16
    let totalEntries: UInt16
    let cdSize: UInt32
    let cdOffset: UInt32

    var hasSentinel: Bool {
      diskNum == sentinel16 || cdDisk == sentinel16 || diskEntries == sentinel16
        || totalEntries == sentinel16 || cdSize == sentinel32 || cdOffset == sentinel32
    }
  }

  static func locateCentralDirectory(
    fd: Int32,
    fileSize: UInt64,
    limits: Limits
  ) throws -> DirectoryLocation {
    let eocd = try findEOCD(fd: fd, fileSize: fileSize)
    let resolved = try resolveEOCD(eocd, fd: fd, fileSize: fileSize)
    guard resolved.loc.totalEntries <= UInt64(limits.maxEntries) else {
      throw HarnessAdapterError.invalidArchive("エントリ数が上限（\(limits.maxEntries)）を超えています")
    }
    let (cdEnd, overflow) = resolved.loc.offset.addingReportingOverflow(resolved.loc.size)
    guard !overflow, cdEnd <= resolved.bound else {
      throw HarnessAdapterError.invalidArchive("Central Directory の範囲が不正です")
    }
    return resolved.loc
  }

  static func findEOCD(fd: Int32, fileSize: UInt64) throws -> RawEOCD {
    guard fileSize >= 22 else {
      throw HarnessAdapterError.invalidArchive("ZIP ファイルが最小長未満です")
    }
    let tailLen = Int(min(fileSize, UInt64(65_535 + 22)))
    let tailOffset = fileSize - UInt64(tailLen)
    let tail = try preadExact(fd: fd, offset: tailOffset, count: tailLen, fileSize: fileSize)

    for i in stride(from: tailLen - 22, through: 0, by: -1)
    where readUInt32LE(tail, at: i) == eocdSignature {
      let commentLen = Int(readUInt16LE(tail, at: i + 20))
      if i + 22 + commentLen == tailLen {
        return RawEOCD(
          offset: tailOffset + UInt64(i),
          diskNum: readUInt16LE(tail, at: i + 4),
          cdDisk: readUInt16LE(tail, at: i + 6),
          diskEntries: readUInt16LE(tail, at: i + 8),
          totalEntries: readUInt16LE(tail, at: i + 10),
          cdSize: readUInt32LE(tail, at: i + 12),
          cdOffset: readUInt32LE(tail, at: i + 16)
        )
      }
    }
    throw HarnessAdapterError.invalidArchive("EOCD レコードが見つかりません")
  }

  static func resolveEOCD(
    _ eocd: RawEOCD,
    fd: Int32,
    fileSize: UInt64
  ) throws -> (loc: DirectoryLocation, bound: UInt64) {
    if eocd.offset >= 20 {
      let locator = try preadExact(fd: fd, offset: eocd.offset - 20, count: 20, fileSize: fileSize)
      if readUInt32LE(locator, at: 0) == zip64LocatorSignature {
        let z64 = try parseZip64EOCD(
          fd: fd, fileSize: fileSize, locator: locator, locatorOffset: eocd.offset - 20)
        try assertEOCDMatchesZip64(eocd, z64.loc)
        return z64
      }
    }
    guard !eocd.hasSentinel else {
      throw HarnessAdapterError.invalidArchive("ZIP64 EOCD Locator が欠落しています")
    }
    guard eocd.diskNum == 0, eocd.cdDisk == 0, eocd.diskEntries == eocd.totalEntries else {
      throw HarnessAdapterError.invalidArchive("マルチディスク ZIP は非対応です")
    }
    let loc = DirectoryLocation(
      offset: UInt64(eocd.cdOffset),
      size: UInt64(eocd.cdSize),
      totalEntries: UInt64(eocd.totalEntries)
    )
    return (loc, eocd.offset)
  }

  static func assertEOCDMatchesZip64(_ eocd: RawEOCD, _ z64: DirectoryLocation) throws {
    let entriesOK = eocd.totalEntries == sentinel16 || UInt64(eocd.totalEntries) == z64.totalEntries
    let sizeOK = eocd.cdSize == sentinel32 || UInt64(eocd.cdSize) == z64.size
    let offsetOK = eocd.cdOffset == sentinel32 || UInt64(eocd.cdOffset) == z64.offset
    guard entriesOK, sizeOK, offsetOK else {
      throw HarnessAdapterError.invalidArchive("EOCD と ZIP64 EOCD の値が一致しません")
    }
  }

  static func parseZip64EOCD(
    fd: Int32,
    fileSize: UInt64,
    locator: Data,
    locatorOffset: UInt64
  ) throws -> (loc: DirectoryLocation, bound: UInt64) {
    let eocdDisk = readUInt32LE(locator, at: 4)
    let z64Offset = readUInt64LE(locator, at: 8)
    let totalDisks = readUInt32LE(locator, at: 16)
    guard eocdDisk == 0, totalDisks == 1 else {
      throw HarnessAdapterError.invalidArchive("マルチディスク ZIP64 は非対応です")
    }
    let (minEnd, minOverflow) = z64Offset.addingReportingOverflow(56)
    guard !minOverflow, minEnd <= locatorOffset else {
      throw HarnessAdapterError.invalidArchive("ZIP64 EOCD オフセットが不正です")
    }
    let rec = try preadExact(fd: fd, offset: z64Offset, count: 56, fileSize: fileSize)
    guard readUInt32LE(rec, at: 0) == zip64EOCDSignature else {
      throw HarnessAdapterError.invalidArchive("ZIP64 EOCD シグネチャが不正です")
    }
    let recordSize = readUInt64LE(rec, at: 4)
    let (recPayloadEnd, s1) = recordSize.addingReportingOverflow(12)
    let (recEnd, s2) = z64Offset.addingReportingOverflow(recPayloadEnd)
    guard recordSize >= 44, !s1, !s2, recEnd <= locatorOffset else {
      throw HarnessAdapterError.invalidArchive("ZIP64 EOCD サイズが不正です")
    }
    let diskNum = readUInt32LE(rec, at: 16)
    let cdDisk = readUInt32LE(rec, at: 20)
    let diskEntries = readUInt64LE(rec, at: 24)
    let totalEntries = readUInt64LE(rec, at: 32)
    guard diskNum == 0, cdDisk == 0, diskEntries == totalEntries else {
      throw HarnessAdapterError.invalidArchive("マルチディスク ZIP64 は非対応です")
    }
    let loc = DirectoryLocation(
      offset: readUInt64LE(rec, at: 48),
      size: readUInt64LE(rec, at: 40),
      totalEntries: totalEntries
    )
    return (loc, z64Offset)
  }

  static func findExtraField(_ extra: Data, headerID: UInt16) -> Data? {
    var pos = 0
    while pos + 4 <= extra.count {
      let id = readUInt16LE(extra, at: pos)
      let len = Int(readUInt16LE(extra, at: pos + 2))
      pos += 4
      guard pos + len <= extra.count else { return nil }
      if id == headerID { return Data(extra[pos..<(pos + len)]) }
      pos += len
    }
    return nil
  }

  static func takeUInt64(_ data: Data, pos: inout Int) throws -> UInt64 {
    guard pos + 8 <= data.count else {
      throw HarnessAdapterError.invalidArchive("ZIP64 extra field が不足しています")
    }
    let val = readUInt64LE(data, at: pos)
    pos += 8
    return val
  }

  static func takeUInt32(_ data: Data, pos: inout Int) throws -> UInt32 {
    guard pos + 4 <= data.count else {
      throw HarnessAdapterError.invalidArchive("ZIP64 extra field が不足しています")
    }
    let val = readUInt32LE(data, at: pos)
    pos += 4
    return val
  }
}
