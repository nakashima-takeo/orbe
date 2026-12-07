import Darwin
import Foundation
import zlib

extension HarnessTarGzExtractor {
  private struct GzipInflateStep {
    let code: Int32
    let usedIn: Int
    let produced: Int
  }

  /// `zlib`（`16 + MAX_WBITS`）による連結メンバー・圧縮爆弾上限付き gzip ストリームリーダ。
  final class GzipReader {
    private static let chunkBytes = 64 * 1024
    private static let maxMembers = 1_024
    private static let maxTrailingZeroBytes: UInt64 = 1 * 1024 * 1024

    private let fd: Int32
    private let maxRawBytes: UInt64
    private var stream = z_stream()
    private var streamInitialized = false
    private var inBuf = [UInt8](repeating: 0, count: chunkBytes)
    private var inOffset = 0
    private var inCount = 0
    private var fileEOF = false
    private var outBuf = [UInt8](repeating: 0, count: chunkBytes)
    private var outOffset = 0
    private var outCount = 0
    private var streamFinished = false
    private var memberCount = 1
    private var rawBytesProduced: UInt64 = 0

    init(archiveURL: URL, maxRawBytes: UInt64) throws {
      let opened = Darwin.open(archiveURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
      guard opened >= 0 else {
        throw HarnessAdapterError.ioFailure(
          "アーカイブファイルを開けません（\(String(cString: strerror(errno)))）")
      }
      var st = stat()
      guard fstat(opened, &st) == 0 else {
        let code = errno
        Darwin.close(opened)
        throw HarnessAdapterError.ioFailure(
          "アーカイブの属性取得に失敗しました（\(String(cString: strerror(code)))）")
      }
      guard (st.st_mode & S_IFMT) == S_IFREG else {
        Darwin.close(opened)
        throw HarnessAdapterError.invalidArchive("アーカイブが通常ファイルではありません")
      }
      guard st.st_size > 0 else {
        Darwin.close(opened)
        throw HarnessAdapterError.invalidArchive("gzip アーカイブが空です")
      }
      self.fd = opened
      self.maxRawBytes = maxRawBytes

      let initRC = inflateInit2_(
        &stream, 16 + MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
      guard initRC == Z_OK else {
        Darwin.close(opened)
        throw HarnessAdapterError.invalidArchive("zlib gzip 初期化に失敗しました（\(initRC)）")
      }
      self.streamInitialized = true
    }

    deinit {
      if streamInitialized { inflateEnd(&stream) }
      Darwin.close(fd)
    }

    /// 512 バイトの tar ブロックを読み出す。クリーン EOF なら `nil`、端数終了なら拒否する。
    func readBlockOrEOF() throws -> [UInt8]? {
      var block = [UInt8](repeating: 0, count: 512)
      var filled = 0
      while filled < 512 {
        if outOffset == outCount, !(try fillOutput()) {
          if filled == 0 { return nil }
          throw HarnessAdapterError.invalidArchive("tar アーカイブが 512 バイト境界で終了していません")
        }
        let copyCount = min(512 - filled, outCount - outOffset)
        block.withUnsafeMutableBufferPointer { dst in
          outBuf.withUnsafeBufferPointer { src in
            guard let dstBase = dst.baseAddress, let srcBase = src.baseAddress else { return }
            dstBase.advanced(by: filled)
              .update(from: srcBase.advanced(by: outOffset), count: copyCount)
          }
        }
        outOffset += copyCount
        filled += copyCount
      }
      return block
    }

    func readExactBytes(_ count: Int) throws -> [UInt8] {
      guard count > 0 else { return [] }
      var result = [UInt8]()
      result.reserveCapacity(count)
      try streamExact(UInt64(count)) { chunk in
        result.append(contentsOf: chunk)
      }
      return result
    }

    func streamExact(
      _ byteCount: UInt64,
      consume: (UnsafeBufferPointer<UInt8>) throws -> Void
    ) throws {
      var remaining = byteCount
      while remaining > 0 {
        try Task.checkCancellation()
        if outOffset == outCount, !(try fillOutput()) {
          throw HarnessAdapterError.invalidArchive("tar エントリの途中でストリームが終了しました")
        }
        let take = Int(min(remaining, UInt64(outCount - outOffset)))
        let start = outOffset
        try outBuf.withUnsafeBufferPointer { full in
          guard let base = full.baseAddress else { return }
          try consume(UnsafeBufferPointer(start: base.advanced(by: start), count: take))
        }
        outOffset += take
        remaining -= UInt64(take)
      }
    }

    func skipExact(_ byteCount: UInt64) throws {
      try streamExact(byteCount) { _ in }
    }

    /// 2 連続ゼロブロック後の残余を `Z_STREAM_END` まで読み切り、全ゼロ・1 MiB 以下および CRC-32/ISIZE を検証する。
    func drainTrailingZerosToStreamEnd() throws {
      var trailingCount: UInt64 = 0
      while true {
        try Task.checkCancellation()
        if outOffset < outCount {
          let available = outCount - outOffset
          for idx in outOffset..<outCount where outBuf[idx] != 0 {
            throw HarnessAdapterError.invalidArchive("tar 終端ゼロブロックの後に非ゼロデータがあります")
          }
          trailingCount += UInt64(available)
          guard trailingCount <= Self.maxTrailingZeroBytes else {
            throw HarnessAdapterError.invalidArchive("tar 終端後のゼロパディングが上限を超えています")
          }
          outOffset = outCount
        }
        if !(try fillOutput()) { break }
      }
    }

    private func fillOutput() throws -> Bool {
      while !streamFinished {
        try Task.checkCancellation()
        if inOffset == inCount {
          try refillInput(minimumBytes: 1)
          if inCount == 0, fileEOF {
            throw HarnessAdapterError.invalidArchive("gzip ストリームが途中で終了しています")
          }
        }
        let step = runInflateStep()
        inOffset += step.usedIn
        if step.produced > 0 {
          try accountRawBytes(UInt64(step.produced))
          outOffset = 0
          outCount = step.produced
        }
        if step.code == Z_STREAM_END {
          try advanceAfterMemberEnd()
          if step.produced > 0 { return true }
          continue
        }
        if step.code != Z_OK, step.code != Z_BUF_ERROR {
          throw HarnessAdapterError.invalidArchive("gzip 展開に失敗しました（\(step.code)）")
        }
        if step.produced > 0 { return true }
        if step.usedIn == 0, inOffset == inCount, fileEOF {
          throw HarnessAdapterError.invalidArchive("gzip ストリームが途中で終了しています")
        }
      }
      return false
    }

    private func advanceAfterMemberEnd() throws {
      try refillInput(minimumBytes: 2)
      let available = inCount - inOffset
      if available == 0, fileEOF {
        streamFinished = true
        return
      }
      guard available >= 2 else {
        throw HarnessAdapterError.invalidArchive("gzip 末尾データが切り詰められています")
      }
      guard inBuf[inOffset] == 0x1F, inBuf[inOffset + 1] == 0x8B else {
        throw HarnessAdapterError.invalidArchive("gzip 終端の後に不正なデータがあります")
      }
      memberCount += 1
      guard memberCount <= Self.maxMembers else {
        throw HarnessAdapterError.invalidArchive(
          "連結 gzip メンバー数が上限（\(Self.maxMembers)）を超えています")
      }
      let rc = inflateReset(&stream)
      guard rc == Z_OK else {
        throw HarnessAdapterError.invalidArchive("zlib gzip リセットに失敗しました（\(rc)）")
      }
    }

    private func refillInput(minimumBytes: Int) throws {
      let unread = inCount - inOffset
      if unread >= minimumBytes || fileEOF { return }
      if unread > 0, inOffset > 0 {
        inBuf.withUnsafeMutableBufferPointer { buf in
          guard let base = buf.baseAddress else { return }
          base.update(from: base.advanced(by: inOffset), count: unread)
        }
      }
      inOffset = 0
      inCount = unread

      while inCount < minimumBytes, !fileEOF {
        let space = inBuf.count - inCount
        let n = inBuf.withUnsafeMutableBytes { raw -> Int in
          guard let base = raw.baseAddress else { return -1 }
          return Darwin.read(fd, base.advanced(by: inCount), space)
        }
        if n > 0 {
          inCount += n
          continue
        }
        if n == 0 {
          fileEOF = true
          return
        }
        if errno == EINTR { continue }
        throw HarnessAdapterError.ioFailure(
          "gzip アーカイブの読込に失敗しました（\(String(cString: strerror(errno)))）")
      }
    }

    private func runInflateStep() -> GzipInflateStep {
      let availIn = inCount - inOffset
      return inBuf.withUnsafeBytes { inRaw in
        outBuf.withUnsafeMutableBytes { outRaw in
          let inBase = inRaw.bindMemory(to: Bytef.self).baseAddress
          stream.next_in =
            availIn > 0 ? UnsafeMutablePointer(mutating: inBase?.advanced(by: inOffset)) : nil
          stream.avail_in = uInt(availIn)
          stream.next_out = outRaw.bindMemory(to: Bytef.self).baseAddress
          stream.avail_out = uInt(outRaw.count)
          let rc = inflate(&stream, Z_NO_FLUSH)
          return GzipInflateStep(
            code: rc,
            usedIn: availIn - Int(stream.avail_in),
            produced: outRaw.count - Int(stream.avail_out)
          )
        }
      }
    }

    private func accountRawBytes(_ delta: UInt64) throws {
      let (next, overflow) = rawBytesProduced.addingReportingOverflow(delta)
      guard !overflow, next <= maxRawBytes else {
        throw HarnessAdapterError.invalidArchive("tar ストリームの展開サイズが上限を超えています")
      }
      rawBytesProduced = next
    }
  }
}
