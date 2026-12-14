import Foundation
import zlib

/// テスト用のローカル `.tar.gz` 合成ビルダー（ustar / oldgnu / PAX / GNU Long / 連結 gzip 検証用）。
enum HarnessAdapterTarGzBuilder {
  enum Format {
    case ustar
    case oldGnu
    case customMagic([UInt8], [UInt8])
  }

  struct HeaderSpec {
    var name: String = ""
    var mode: UInt16 = 0o644
    var typeflag: UInt8 = 0x30  // '0'
    var linkname: String = ""
    var prefix: String = ""
    var format: Format = .ustar
    var useBase256Size = false
    var sizeOverride: UInt64?
    var checksumOverride: UInt64?
    var payload = Data()
  }

  static func file(
    _ name: String,
    content: Data,
    mode: UInt16 = 0o644,
    prefix: String = "",
    format: Format = .ustar
  ) -> Data {
    entry(
      HeaderSpec(
        name: name, mode: mode, typeflag: 0x30, prefix: prefix, format: format, payload: content))
  }

  static func directory(_ name: String, mode: UInt16 = 0o755) -> Data {
    entry(HeaderSpec(name: name, mode: mode, typeflag: 0x35))
  }

  static func symlink(_ name: String, target: String) -> Data {
    entry(HeaderSpec(name: name, mode: 0o777, typeflag: 0x32, linkname: target))
  }

  static func hardlink(_ name: String, target: String) -> Data {
    entry(HeaderSpec(name: name, mode: 0o644, typeflag: 0x31, linkname: target))
  }

  static func paxRecord(key: String, value: String) -> Data {
    paxRawRecord(key: key, value: Data(value.utf8))
  }

  static func paxRawRecord(key: String, value: Data) -> Data {
    var body = Data(" \(key)=".utf8)
    body.append(value)
    body.append(0x0A)
    var len = body.count + 1
    while true {
      let digits = String(len).utf8.count
      if digits + body.count == len { break }
      len = digits + body.count
    }
    var out = Data(String(len).utf8)
    out.append(body)
    return out
  }

  static func paxHeader(isGlobal: Bool = false, records: [Data]) -> Data {
    var payload = Data()
    for rec in records { payload.append(rec) }
    return entry(
      HeaderSpec(
        name: "PaxHeader/item", mode: 0o644, typeflag: isGlobal ? 0x67 : 0x78, payload: payload))
  }

  static func gnuLongHeader(isLink: Bool = false, bytes: Data) -> Data {
    entry(
      HeaderSpec(
        name: "././@LongLink", mode: 0o000, typeflag: isLink ? 0x4B : 0x4C,
        format: .oldGnu, payload: bytes))
  }

  static func entry(_ spec: HeaderSpec) -> Data {
    var block = [UInt8](repeating: 0, count: 512)
    writeBytes(Array(spec.name.utf8), to: &block, offset: 0, maxLen: 100)
    writeOctal(UInt64(spec.mode), to: &block, offset: 100, length: 8)
    writeOctal(0, to: &block, offset: 108, length: 8)
    writeOctal(0, to: &block, offset: 116, length: 8)

    let declaredSize = spec.sizeOverride ?? UInt64(spec.payload.count)
    if spec.useBase256Size {
      block[124] = 0x80
      for i in 0..<8 {
        block[135 - i] = UInt8((declaredSize >> (i * 8)) & 0xFF)
      }
    } else {
      writeOctal(declaredSize, to: &block, offset: 124, length: 12)
    }
    writeOctal(0, to: &block, offset: 136, length: 12)
    for idx in 148..<156 { block[idx] = 0x20 }
    block[156] = spec.typeflag
    writeBytes(Array(spec.linkname.utf8), to: &block, offset: 157, maxLen: 100)

    let (magic, version): ([UInt8], [UInt8]) =
      switch spec.format {
      case .ustar: ([0x75, 0x73, 0x74, 0x61, 0x72, 0x00], [0x30, 0x30])
      case .oldGnu: ([0x75, 0x73, 0x74, 0x61, 0x72, 0x20], [0x20, 0x00])
      case .customMagic(let m, let v): (m, v)
      }
    writeBytes(magic, to: &block, offset: 257, maxLen: 6)
    writeBytes(version, to: &block, offset: 263, maxLen: 2)
    writeBytes(Array(spec.prefix.utf8), to: &block, offset: 345, maxLen: 155)

    let sum = spec.checksumOverride ?? block.reduce(UInt64(0)) { $0 + UInt64($1) }
    writeChecksum(sum, to: &block)

    var data = Data(block)
    data.append(spec.payload)
    let rem = spec.payload.count % 512
    if rem != 0 {
      data.append(Data(repeating: 0, count: 512 - rem))
    }
    return data
  }

  static func buildTar(
    _ entries: [Data],
    trailingZeroBlocks: Int = 2,
    extraTrailing: Data = Data()
  ) -> Data {
    var tar = Data()
    for part in entries { tar.append(part) }
    if trailingZeroBlocks > 0 {
      tar.append(Data(repeating: 0, count: trailingZeroBlocks * 512))
    }
    tar.append(extraTrailing)
    return tar
  }

  static func buildTarGz(
    _ entries: [Data],
    trailingZeroBlocks: Int = 2,
    extraTrailing: Data = Data()
  ) -> Data {
    gzip(buildTar(entries, trailingZeroBlocks: trailingZeroBlocks, extraTrailing: extraTrailing))
  }

  static func gzip(_ data: Data) -> Data {
    var stream = z_stream()
    let initRC = deflateInit2_(
      &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 16 + MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
      ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    precondition(initRC == Z_OK, "deflateInit2_ gzip failed: \(initRC)")
    defer { deflateEnd(&stream) }

    var output = Data()
    var chunk = [UInt8](repeating: 0, count: 16 * 1024)
    data.withUnsafeBytes { raw in
      stream.next_in = raw.bindMemory(to: Bytef.self).baseAddress.map {
        UnsafeMutablePointer(mutating: $0)
      }
      stream.avail_in = uInt(data.count)
      while true {
        let rc: Int32 = chunk.withUnsafeMutableBufferPointer { buf in
          stream.next_out = buf.baseAddress
          stream.avail_out = uInt(buf.count)
          let code = deflate(&stream, Z_FINISH)
          let produced = buf.count - Int(stream.avail_out)
          if produced > 0 { output.append(buf.baseAddress!, count: produced) }
          return code
        }
        if rc == Z_STREAM_END { break }
        precondition(rc == Z_OK, "gzip deflate failed: \(rc)")
      }
    }
    return output
  }

  private static func writeBytes(
    _ bytes: [UInt8], to block: inout [UInt8], offset: Int, maxLen: Int
  ) {
    let count = min(bytes.count, maxLen)
    for i in 0..<count { block[offset + i] = bytes[i] }
  }

  private static func writeOctal(_ value: UInt64, to block: inout [UInt8], offset: Int, length: Int)
  {
    let raw = String(value, radix: 8)
    let digits = length - 1
    let padded = String(repeating: "0", count: max(0, digits - raw.count)) + raw
    writeBytes(Array(padded.utf8.suffix(digits)), to: &block, offset: offset, maxLen: digits)
    block[offset + digits] = 0
  }

  private static func writeChecksum(_ sum: UInt64, to block: inout [UInt8]) {
    writeOctal(sum, to: &block, offset: 148, length: 7)
    block[155] = 0x20
  }
}
