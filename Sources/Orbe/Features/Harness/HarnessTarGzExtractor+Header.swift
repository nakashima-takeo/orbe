import Darwin
import Foundation

extension HarnessTarGzExtractor {
  private static let maxSingleExtendedHeaderBytes: UInt64 = 64 * 1024
  private static let maxTotalExtendedHeaderBytes: UInt64 = 16 * 1024 * 1024
  private static let paxPathKey: [UInt8] = Array("path".utf8)
  private static let paxLinkpathKey: [UInt8] = Array("linkpath".utf8)
  private static let paxSizeKey: [UInt8] = Array("size".utf8)
  private static let paxGNUSparseKey: [UInt8] = Array("GNU.sparse".utf8)
  private static let paxGNUSparsePrefix: [UInt8] = Array("GNU.sparse.".utf8)
  private static let ustarMagic: [UInt8] = [0x75, 0x73, 0x74, 0x61, 0x72, 0x00]
  private static let ustarVersion: [UInt8] = [0x30, 0x30]
  private static let oldGnuMagic: [UInt8] = [0x75, 0x73, 0x74, 0x61, 0x72, 0x20]
  private static let oldGnuVersion: [UInt8] = [0x20, 0x00]

  static func parseHeader(_ block: [UInt8]) throws -> RawHeader {
    let expectedChecksum = try parseOctal(block[148..<156])
    var actualChecksum: UInt64 = 0
    for idx in 0..<512 {
      actualChecksum += UInt64((148..<156).contains(idx) ? 0x20 : block[idx])
    }
    guard actualChecksum == expectedChecksum else {
      throw HarnessAdapterError.invalidArchive("tar ヘッダのチェックサムが一致しません")
    }
    let magic = block[257..<263]
    let version = block[263..<265]
    let usesPrefix: Bool
    if magic.elementsEqual(ustarMagic), version.elementsEqual(ustarVersion) {
      usesPrefix = true
    } else if magic.elementsEqual(oldGnuMagic), version.elementsEqual(oldGnuVersion) {
      usesPrefix = false
    } else {
      throw HarnessAdapterError.invalidArchive("未対応の tar ヘッダ形式です")
    }
    let rawMode = try parseOctal(block[100..<108])
    let size = try parseHeaderSize(block[124..<136])
    return RawHeader(
      typeflag: block[156], mode: mode_t(rawMode & 0o777), size: size, usesPrefix: usesPrefix)
  }

  static func resolveEntryPath(
    block: [UInt8],
    header: RawHeader,
    ext: PendingExtended,
    global: PAXOverrides
  ) throws -> String {
    if let override = ext.pax?.path ?? ext.longName ?? global.path {
      return override
    }
    let name = try decodeUstarCString(block[0..<100])
    guard header.usesPrefix else { return name }
    let prefix = try decodeUstarCString(block[345..<500])
    return prefix.isEmpty ? name : "\(prefix)/\(name)"
  }

  struct LinkOverrides {
    let ext: PendingExtended
    let global: PAXOverrides
    let maxLinkBytes: Int
  }

  static func consumeExtendedHeaderIfApplicable(
    header: RawHeader,
    reader: GzipReader,
    limits: HarnessArchiveLimits,
    state: inout ExtractionState
  ) throws -> Bool {
    switch header.typeflag {
    case 0x78:  // PAX 'x'
      guard state.pending.pax == nil else {
        throw HarnessAdapterError.invalidArchive("PAX 拡張ヘッダが連続重複しています")
      }
      let payload = try readExtendedPayload(
        size: header.size, limit: maxSingleExtendedHeaderBytes, reader: reader, state: &state)
      var overrides = PAXOverrides()
      try parsePAXRecords(payload, isGlobal: false, into: &overrides, limits: limits)
      state.pending.pax = overrides
      return true
    case 0x67:  // PAX 'g'
      guard !state.pending.hasAny else {
        throw HarnessAdapterError.invalidArchive("未消費の拡張ヘッダの直後に PAX グローバルヘッダがあります")
      }
      let payload = try readExtendedPayload(
        size: header.size, limit: maxSingleExtendedHeaderBytes, reader: reader, state: &state)
      try parsePAXRecords(payload, isGlobal: true, into: &state.globalPAX, limits: limits)
      return true
    case 0x4C:  // GNU 'L' (LongName)
      guard state.pending.longName == nil else {
        throw HarnessAdapterError.invalidArchive("GNU LongName ヘッダが連続重複しています")
      }
      let limit = min(maxSingleExtendedHeaderBytes, UInt64(limits.maxPathBytes) + 1)
      let payload = try readExtendedPayload(
        size: header.size, limit: limit, reader: reader, state: &state)
      state.pending.longName = try decodeGNULongString(payload, maxBytes: limits.maxPathBytes)
      return true
    case 0x4B:  // GNU 'K' (LongLink)
      guard state.pending.longLink == nil else {
        throw HarnessAdapterError.invalidArchive("GNU LongLink ヘッダが連続重複しています")
      }
      let limit = min(maxSingleExtendedHeaderBytes, UInt64(limits.maxSymlinkTargetBytes) + 1)
      let payload = try readExtendedPayload(
        size: header.size, limit: limit, reader: reader, state: &state)
      state.pending.longLink = try decodeGNULongString(
        payload, maxBytes: limits.maxSymlinkTargetBytes)
      return true
    default:
      return false
    }
  }

  private static func readExtendedPayload(
    size: UInt64,
    limit: UInt64,
    reader: GzipReader,
    state: inout ExtractionState
  ) throws -> [UInt8] {
    guard size <= limit else {
      throw HarnessAdapterError.invalidArchive("tar 拡張ヘッダのサイズが上限を超えています")
    }
    let (nextTotal, overflow) = state.totalExtendedBytes.addingReportingOverflow(size)
    guard !overflow, nextTotal <= maxTotalExtendedHeaderBytes else {
      throw HarnessAdapterError.invalidArchive("tar 拡張ヘッダの累積サイズが上限を超えています")
    }
    state.totalExtendedBytes = nextTotal
    let data = try reader.readExactBytes(Int(size))
    try skipTarPadding(for: size, reader: reader)
    return data
  }

  private static func parsePAXRecords(
    _ data: [UInt8],
    isGlobal: Bool,
    into overrides: inout PAXOverrides,
    limits: HarnessArchiveLimits
  ) throws {
    var offset = 0
    while offset < data.count {
      guard let spaceIdx = data[offset...].firstIndex(of: 0x20) else {
        throw HarnessAdapterError.invalidArchive("PAX レコードの長さが不正です")
      }
      let recLen = try parseStrictPositiveDecimalInt(data[offset..<spaceIdx])
      let headerPrefix = (spaceIdx - offset) + 1
      let (recEnd, ov) = offset.addingReportingOverflow(recLen)
      guard recLen > headerPrefix + 1, !ov, recEnd <= data.count, data[recEnd - 1] == 0x0A else {
        throw HarnessAdapterError.invalidArchive("PAX レコードの境界または終端改行が不正です")
      }
      let body = data[(spaceIdx + 1)..<(recEnd - 1)]
      guard let eqIdx = body.firstIndex(of: 0x3D), eqIdx > body.startIndex else {
        throw HarnessAdapterError.invalidArchive("PAX レコードのキー形式が不正です")
      }
      try applyPAXRecord(
        key: body[..<eqIdx], value: body[(eqIdx + 1)...],
        isGlobal: isGlobal, into: &overrides, limits: limits)
      offset = recEnd
    }
  }

  private static func applyPAXRecord(
    key: ArraySlice<UInt8>,
    value: ArraySlice<UInt8>,
    isGlobal: Bool,
    into overrides: inout PAXOverrides,
    limits: HarnessArchiveLimits
  ) throws {
    if key.elementsEqual(paxGNUSparseKey) || key.starts(with: paxGNUSparsePrefix) {
      throw HarnessAdapterError.invalidArchive("PAX スパースファイルは非対応です")
    }
    if key.elementsEqual(paxPathKey) {
      overrides.path = try decodePAXString(
        value, maxBytes: limits.maxPathBytes, allowClear: isGlobal)
    } else if key.elementsEqual(paxLinkpathKey) {
      overrides.linkpath = try decodePAXString(
        value, maxBytes: limits.maxSymlinkTargetBytes, allowClear: isGlobal)
    } else if key.elementsEqual(paxSizeKey) {
      if value.isEmpty {
        guard isGlobal else {
          throw HarnessAdapterError.invalidArchive("PAX x ヘッダの size が空です")
        }
        overrides.size = nil
      } else {
        overrides.size = try parseStrictDecimalUInt64(value)
      }
    }
  }

  private static func decodePAXString(
    _ bytes: ArraySlice<UInt8>,
    maxBytes: Int,
    allowClear: Bool
  ) throws -> String? {
    if bytes.isEmpty {
      guard allowClear else {
        throw HarnessAdapterError.invalidArchive("PAX x ヘッダの値が空です")
      }
      return nil
    }
    guard bytes.count <= maxBytes, !bytes.contains(0x00),
      let text = String(validating: bytes, as: UTF8.self)
    else {
      throw HarnessAdapterError.invalidArchive("PAX ヘッダの文字列が不正です")
    }
    return text
  }

  private static func decodeGNULongString(_ bytes: [UInt8], maxBytes: Int) throws -> String {
    guard !bytes.isEmpty else {
      throw HarnessAdapterError.invalidArchive("GNU 拡張ヘッダが空です")
    }
    let trimmed = bytes.last == 0x00 ? bytes.dropLast() : bytes[...]
    guard !trimmed.isEmpty, trimmed.count <= maxBytes, !trimmed.contains(0x00),
      let text = String(validating: trimmed, as: UTF8.self)
    else {
      throw HarnessAdapterError.invalidArchive("GNU 拡張ヘッダの文字列が不正です")
    }
    return text
  }

  static func classifyEntry(
    block: [UInt8],
    header: RawHeader,
    rawPath: String,
    entrySize: UInt64,
    overrides: LinkOverrides
  ) throws -> (kind: HarnessArchiveEntryKind, linkTarget: String?) {
    let trailingSlash = HarnessAdapterPathValidator.hasTrailingSlash(rawPath)
    switch header.typeflag {
    case 0x30, 0x00:
      if trailingSlash {
        guard entrySize == 0 else {
          throw HarnessAdapterError.invalidArchive("末尾スラッシュ付き通常ファイルにデータがあります")
        }
        return (.directory, nil)
      }
      return (.regularFile, nil)
    case 0x35:
      guard entrySize == 0 else {
        throw HarnessAdapterError.invalidArchive("ディレクトリエントリのサイズが 0 ではありません")
      }
      return (.directory, nil)
    case 0x32:
      guard entrySize == 0, !trailingSlash else {
        throw HarnessAdapterError.invalidArchive("シンボリックリンクエントリが不正です")
      }
      let link =
        try overrides.ext.pax?.linkpath ?? overrides.ext.longLink ?? overrides.global.linkpath
        ?? decodeUstarCString(block[157..<257])
      guard !link.isEmpty, link.utf8.count <= overrides.maxLinkBytes else {
        throw HarnessAdapterError.invalidArchive("シンボリックリンク先のサイズが不正です")
      }
      return (.symlink, link)
    case 0x31:
      throw HarnessAdapterError.invalidArchive("ハードリンクエントリは許可されていません")
    default:
      throw HarnessAdapterError.invalidArchive("未対応の tar エントリ種別です（\(header.typeflag)）")
    }
  }

  private static func decodeUstarCString(_ slice: ArraySlice<UInt8>) throws -> String {
    let end = slice.firstIndex(of: 0x00) ?? slice.endIndex
    guard let text = String(validating: slice[slice.startIndex..<end], as: UTF8.self) else {
      throw HarnessAdapterError.invalidArchive("tar ヘッダに不正な UTF-8 文字列が含まれています")
    }
    return text
  }

  private static func parseHeaderSize(_ slice: ArraySlice<UInt8>) throws -> UInt64 {
    let first = slice[slice.startIndex]
    if first == 0x80 {
      let rest = slice.dropFirst()
      guard rest.prefix(3).allSatisfy({ $0 == 0 }) else {
        throw HarnessAdapterError.invalidArchive("tar base-256 サイズが範囲外です")
      }
      var value: UInt64 = 0
      for byte in rest.dropFirst(3) { value = (value << 8) | UInt64(byte) }
      return value
    }
    guard (first & 0x80) == 0 else {
      throw HarnessAdapterError.invalidArchive("負または不正な tar base-256 サイズです")
    }
    return try parseOctal(slice)
  }

  private static func parseOctal(_ slice: ArraySlice<UInt8>) throws -> UInt64 {
    var cursor = slice.startIndex
    while cursor < slice.endIndex, slice[cursor] == 0x20 { cursor += 1 }
    var value: UInt64 = 0
    var digits = 0
    while cursor < slice.endIndex, (0x30...0x37).contains(slice[cursor]) {
      let (shifted, mOv) = value.multipliedReportingOverflow(by: 8)
      let (next, aOv) = shifted.addingReportingOverflow(UInt64(slice[cursor] - 0x30))
      guard !mOv, !aOv else {
        throw HarnessAdapterError.invalidArchive("tar 8 進数フィールドがオーバーフローしました")
      }
      value = next
      digits += 1
      cursor += 1
    }
    guard digits > 0, slice[cursor..<slice.endIndex].allSatisfy({ $0 == 0x00 || $0 == 0x20 }) else {
      throw HarnessAdapterError.invalidArchive("tar 8 進数フィールドが不正です")
    }
    return value
  }

  private static func parseStrictPositiveDecimalInt(_ slice: ArraySlice<UInt8>) throws -> Int {
    guard let first = slice.first, first != 0x30 else {
      throw HarnessAdapterError.invalidArchive("PAX レコード長に先頭ゼロまたは空値は許可されていません")
    }
    let raw = try parseStrictDecimalUInt64(slice)
    guard let value = Int(exactly: raw) else {
      throw HarnessAdapterError.invalidArchive("PAX レコード長が範囲外です")
    }
    return value
  }

  private static func parseStrictDecimalUInt64(_ slice: ArraySlice<UInt8>) throws -> UInt64 {
    guard let first = slice.first else {
      throw HarnessAdapterError.invalidArchive("PAX 数値が空です")
    }
    if slice.count > 1, first == 0x30 {
      throw HarnessAdapterError.invalidArchive("PAX 数値に先頭ゼロは許可されていません")
    }
    var value: UInt64 = 0
    for byte in slice {
      guard (0x30...0x39).contains(byte) else {
        throw HarnessAdapterError.invalidArchive("PAX 数値に数字以外が含まれています")
      }
      let (mul, mOv) = value.multipliedReportingOverflow(by: 10)
      let (next, aOv) = mul.addingReportingOverflow(UInt64(byte - 0x30))
      guard !mOv, !aOv else {
        throw HarnessAdapterError.invalidArchive("PAX 数値がオーバーフローしました")
      }
      value = next
    }
    return value
  }

  static func skipTarPadding(for size: UInt64, reader: GzipReader) throws {
    let remainder = size % 512
    if remainder != 0 { try reader.skipExact(512 - remainder) }
  }

  static func maxRawTarBytes(for limits: HarnessArchiveLimits) -> UInt64 {
    let entries = UInt64(max(0, limits.maxEntries))
    let (hBytes, hOv) = entries.multipliedReportingOverflow(by: 4_096)
    let allowance = hOv ? UInt64.max : hBytes
    let (withBase, bOv) = allowance.addingReportingOverflow(4 * 1024 * 1024)
    let margin = bOv ? UInt64.max : withBase
    let (sum, sOv) = limits.maxTotalUncompressedBytes.addingReportingOverflow(margin)
    return sOv ? UInt64.max : sum
  }

  static func maxTotalHeaders(for limits: HarnessArchiveLimits) -> Int {
    let base = max(0, limits.maxEntries)
    let (mul, mOv) = base.multipliedReportingOverflow(by: 4)
    if mOv { return Int.max }
    let (sum, sOv) = mul.addingReportingOverflow(64)
    return sOv ? Int.max : sum
  }
}
