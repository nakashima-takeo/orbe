import Darwin
import Foundation
import zlib

extension HarnessZipExtractor {
  private struct InflateStep {
    let code: Int32
    let usedIn: Int
    let produced: Int
  }

  /// Pass 2・Pass 3 共用の Local File Header 検証＋展開＋CRC-32＋合算サイズ上限検証ヘルパ。
  static func readValidatedPayload(
    entry: HarnessZipArchive.Entry,
    context: Context,
    totalDecompressed: inout UInt64,
    consume: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    let dataOffset = try validateLocalFileHeader(entry: entry, context: context)
    if entry.compressionMethod == 0 {
      try streamStored(
        entry: entry, dataOffset: dataOffset, context: context,
        totalDecompressed: &totalDecompressed, consume: consume)
    } else {
      try streamDeflated(
        entry: entry, dataOffset: dataOffset, context: context,
        totalDecompressed: &totalDecompressed, consume: consume)
    }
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
        "ZIP 展開中の書込に失敗しました（\(String(cString: strerror(errno)))）")
    }
  }

  private static func validateLocalFileHeader(
    entry: HarnessZipArchive.Entry,
    context: Context
  ) throws -> UInt64 {
    let (hdrEnd, hOverflow) = entry.localHeaderOffset.addingReportingOverflow(30)
    guard !hOverflow, hdrEnd <= context.cdOffset else {
      throw HarnessAdapterError.invalidArchive("Local File Header が Central Directory 境界外です")
    }
    let hdr = try HarnessZipArchive.preadExact(
      fd: context.archiveFD, offset: entry.localHeaderOffset, count: 30, fileSize: context.fileSize)
    guard HarnessZipArchive.readUInt32LE(hdr, at: 0) == HarnessZipArchive.localFileHeaderSignature
    else {
      throw HarnessAdapterError.invalidArchive("Local File Header シグネチャが不正です")
    }
    let lfhFlags = HarnessZipArchive.readUInt16LE(hdr, at: 6)
    let lfhMethod = HarnessZipArchive.readUInt16LE(hdr, at: 8)
    guard (lfhFlags & 0x0001) == 0, lfhMethod == entry.compressionMethod else {
      throw HarnessAdapterError.invalidArchive("Local File Header と Central Directory の方式が一致しません")
    }
    let nameLen = Int(HarnessZipArchive.readUInt16LE(hdr, at: 26))
    let extraLen = Int(HarnessZipArchive.readUInt16LE(hdr, at: 28))
    let (nameEnd, nOv) = hdrEnd.addingReportingOverflow(UInt64(nameLen))
    let (dataOffset, eOv) = nameEnd.addingReportingOverflow(UInt64(extraLen))
    let (dataEnd, dOv) = dataOffset.addingReportingOverflow(entry.compressedSize)
    guard !nOv, !eOv, !dOv, dataEnd <= context.cdOffset else {
      throw HarnessAdapterError.invalidArchive("エントリデータ範囲が Central Directory 境界を超えています")
    }

    let lfhName = try HarnessZipArchive.preadExact(
      fd: context.archiveFD, offset: hdrEnd, count: nameLen, fileSize: context.fileSize)
    guard lfhName == entry.rawNameBytes else {
      throw HarnessAdapterError.invalidArchive("Local File Header のファイル名が一致しません")
    }

    if (entry.generalPurposeFlags & 0x0008) == 0, (lfhFlags & 0x0008) == 0 {
      let lfhCRC = HarnessZipArchive.readUInt32LE(hdr, at: 14)
      let lfhComp = HarnessZipArchive.readUInt32LE(hdr, at: 18)
      let lfhUncomp = HarnessZipArchive.readUInt32LE(hdr, at: 22)
      let extra =
        (lfhComp == HarnessZipArchive.sentinel32 || lfhUncomp == HarnessZipArchive.sentinel32)
        ? try HarnessZipArchive.preadExact(
          fd: context.archiveFD, offset: nameEnd, count: extraLen, fileSize: context.fileSize)
        : Data()
      let resolved = try HarnessZipArchive.resolveZip64Extra(
        extra, uncomp32: lfhUncomp, comp32: lfhComp, lhOffset32: nil, diskStart16: nil)
      guard lfhCRC == entry.crc32,
        resolved.compressedSize == entry.compressedSize,
        resolved.uncompressedSize == entry.uncompressedSize
      else {
        throw HarnessAdapterError.invalidArchive("Local File Header の CRC またはサイズが一致しません")
      }
    }
    return dataOffset
  }

  private static func streamStored(
    entry: HarnessZipArchive.Entry,
    dataOffset: UInt64,
    context: Context,
    totalDecompressed: inout UInt64,
    consume: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    var remaining = entry.compressedSize
    var cursor = dataOffset
    var entryOut: UInt64 = 0
    var runningCRC = zlib.crc32(0, nil, 0)

    while remaining > 0 {
      try Task.checkCancellation()
      let count = Int(min(remaining, UInt64(chunkBytes)))
      let chunk = try HarnessZipArchive.preadExact(
        fd: context.archiveFD, offset: cursor, count: count, fileSize: context.fileSize)
      cursor += UInt64(count)
      remaining -= UInt64(count)
      try accountBytes(
        UInt64(count), entry: entry, limits: context.limits,
        entryOut: &entryOut, totalDecompressed: &totalDecompressed)
      try chunk.withUnsafeBytes { raw in
        let buf = raw.bindMemory(to: UInt8.self)
        runningCRC = zlib.crc32(runningCRC, buf.baseAddress, uInt(buf.count))
        try consume(buf)
      }
    }

    guard entryOut == entry.uncompressedSize, UInt32(runningCRC & 0xFFFF_FFFF) == entry.crc32 else {
      throw HarnessAdapterError.invalidArchive("STORE エントリのサイズまたは CRC-32 が一致しません")
    }
  }

  private static func streamDeflated(
    entry: HarnessZipArchive.Entry,
    dataOffset: UInt64,
    context: Context,
    totalDecompressed: inout UInt64,
    consume: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    var stream = z_stream()
    let initRC = inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    guard initRC == Z_OK else {
      throw HarnessAdapterError.invalidArchive("zlib 初期化に失敗しました（\(initRC)）")
    }
    defer { inflateEnd(&stream) }

    var remaining = entry.compressedSize
    var cursor = dataOffset
    var consumedIn: UInt64 = 0
    var entryOut: UInt64 = 0
    var runningCRC = zlib.crc32(0, nil, 0)
    var reachedEnd = false
    var inBuf = Data()
    var inOffset = 0
    var outBuf = [UInt8](repeating: 0, count: chunkBytes)

    while !reachedEnd {
      try Task.checkCancellation()
      if inOffset == inBuf.count, remaining > 0 {
        let count = Int(min(remaining, UInt64(chunkBytes)))
        inBuf = try HarnessZipArchive.preadExact(
          fd: context.archiveFD, offset: cursor, count: count, fileSize: context.fileSize)
        cursor += UInt64(count)
        remaining -= UInt64(count)
        inOffset = 0
      }

      let availIn = inBuf.count - inOffset
      let step = inflateStep(
        stream: &stream, inBuf: inBuf, inOffset: inOffset, availIn: availIn, outBuf: &outBuf)
      inOffset += step.usedIn
      consumedIn += UInt64(step.usedIn)

      if step.produced > 0 {
        try accountBytes(
          UInt64(step.produced), entry: entry, limits: context.limits,
          entryOut: &entryOut, totalDecompressed: &totalDecompressed)
        try outBuf.withUnsafeBufferPointer { full in
          let slice = UnsafeBufferPointer(start: full.baseAddress, count: step.produced)
          runningCRC = zlib.crc32(runningCRC, slice.baseAddress, uInt(step.produced))
          try consume(slice)
        }
      }

      if step.code == Z_STREAM_END {
        reachedEnd = true
      } else if step.code == Z_BUF_ERROR, availIn == 0, remaining == 0 {
        throw HarnessAdapterError.invalidArchive("DEFLATE ストリームが途中で終了しています")
      } else if step.code != Z_OK, step.code != Z_BUF_ERROR {
        throw HarnessAdapterError.invalidArchive("DEFLATE 展開に失敗しました（\(step.code)）")
      }
    }

    guard consumedIn == entry.compressedSize,
      entryOut == entry.uncompressedSize,
      UInt32(runningCRC & 0xFFFF_FFFF) == entry.crc32
    else {
      throw HarnessAdapterError.invalidArchive("DEFLATE エントリのサイズまたは CRC-32 が一致しません")
    }
  }

  private static func inflateStep(
    stream: inout z_stream,
    inBuf: Data,
    inOffset: Int,
    availIn: Int,
    outBuf: inout [UInt8]
  ) -> InflateStep {
    inBuf.withUnsafeBytes { inRaw in
      outBuf.withUnsafeMutableBytes { outRaw in
        let inBase = inRaw.bindMemory(to: Bytef.self).baseAddress
        stream.next_in =
          availIn > 0 ? UnsafeMutablePointer(mutating: inBase?.advanced(by: inOffset)) : nil
        stream.avail_in = uInt(availIn)
        stream.next_out = outRaw.bindMemory(to: Bytef.self).baseAddress
        stream.avail_out = uInt(outRaw.count)
        let rc = inflate(&stream, Z_NO_FLUSH)
        return InflateStep(
          code: rc,
          usedIn: availIn - Int(stream.avail_in),
          produced: outRaw.count - Int(stream.avail_out)
        )
      }
    }
  }

  private static func accountBytes(
    _ delta: UInt64,
    entry: HarnessZipArchive.Entry,
    limits: HarnessZipArchive.Limits,
    entryOut: inout UInt64,
    totalDecompressed: inout UInt64
  ) throws {
    let (nextEntry, eOv) = entryOut.addingReportingOverflow(delta)
    guard !eOv, nextEntry <= entry.uncompressedSize, nextEntry <= limits.maxEntryUncompressedBytes
    else {
      throw HarnessAdapterError.invalidArchive("単体エントリの展開サイズが宣言値または上限を超えています")
    }
    let (nextTotal, tOv) = totalDecompressed.addingReportingOverflow(delta)
    guard !tOv, nextTotal <= limits.maxTotalUncompressedBytes else {
      throw HarnessAdapterError.invalidArchive("累積展開サイズが上限を超えています")
    }
    entryOut = nextEntry
    totalDecompressed = nextTotal
  }
}
