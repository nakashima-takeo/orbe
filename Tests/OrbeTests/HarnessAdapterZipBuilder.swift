import Darwin
import Foundation
import zlib

/// テスト用のローカル ZIP / ZIP64 合成ビルダー（正常系・ヘッダ改竄・zip-bomb・symlink 検証用）。
enum HarnessTestZipBuilder {
  struct Item {
    var nameBytes: Data
    var payload: Data
    var method: UInt16 = 0
    var flags: UInt16 = 0
    var hostOS: UInt8 = 3
    var posixMode: UInt16 = 0o100644
    var useZip64Extra = false
    var lfhNameOverride: Data?
    var lfhMethodOverride: UInt16?
    var crcOverride: UInt32?
    var declaredUncompressedOverride: UInt64?
    var localHeaderOffsetOverride: UInt64?
    var omitLocalRecord = false

    static func file(
      _ name: String,
      content: Data,
      mode: UInt16 = 0o644,
      deflate: Bool = false
    ) -> Item {
      Item(
        nameBytes: Data(name.utf8),
        payload: content,
        method: deflate ? 8 : 0,
        posixMode: UInt16(S_IFREG) | mode
      )
    }

    static func directory(_ name: String, mode: UInt16 = 0o755) -> Item {
      Item(
        nameBytes: Data(name.utf8),
        payload: Data(),
        posixMode: UInt16(S_IFDIR) | mode
      )
    }

    static func symlink(_ name: String, target: String, deflate: Bool = false) -> Item {
      Item(
        nameBytes: Data(name.utf8),
        payload: Data(target.utf8),
        method: deflate ? 8 : 0,
        posixMode: UInt16(S_IFLNK) | 0o777
      )
    }
  }

  struct Options {
    var useZip64EOCD = false
    var diskNumber: UInt16 = 0
    var comment = Data()
  }

  static func build(_ items: [Item], options: Options = Options()) -> Data {
    var archive = Data()
    var central = Data()

    for item in items {
      let lfhOffset = item.localHeaderOffsetOverride ?? UInt64(archive.count)
      let encoded = encodePayload(item)
      let crc = item.crcOverride ?? computeCRC32(item.payload)
      let uncompSize = item.declaredUncompressedOverride ?? UInt64(item.payload.count)
      let compSize = UInt64(encoded.count)

      if !item.omitLocalRecord {
        appendLocalHeader(
          to: &archive, item: item, crc: crc, compSize: compSize, uncompSize: uncompSize)
        archive.append(encoded)
        if (item.flags & 0x0008) != 0 {
          appendUInt32LE(&archive, 0x0807_4B50)
          appendUInt32LE(&archive, crc)
          appendUInt32LE(&archive, UInt32(truncatingIfNeeded: compSize))
          appendUInt32LE(&archive, UInt32(truncatingIfNeeded: uncompSize))
        }
      }

      appendCentralHeader(
        to: &central, item: item,
        meta: CentralMeta(crc: crc, comp: compSize, uncomp: uncompSize, offset: lfhOffset))
    }

    let cdOffset = UInt64(archive.count)
    let cdSize = UInt64(central.count)
    archive.append(central)

    if options.useZip64EOCD {
      appendZip64Tail(
        to: &archive, count: UInt64(items.count), cdSize: cdSize, cdOffset: cdOffset,
        comment: options.comment)
    } else {
      appendEOCD(
        to: &archive,
        fields: EOCDFields(
          disk: options.diskNumber, count: UInt16(items.count),
          cdSize: UInt32(cdSize), cdOffset: UInt32(cdOffset), comment: options.comment))
    }
    return archive
  }

  static func rawDeflate(_ data: Data) -> Data {
    var stream = z_stream()
    let initCode = deflateInit2_(
      &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY,
      ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    precondition(initCode == Z_OK, "deflateInit2_ failed: \(initCode)")
    defer { deflateEnd(&stream) }

    var output = Data()
    var chunk = [UInt8](repeating: 0, count: 16 * 1024)
    data.withUnsafeBytes { raw in
      stream.next_in = raw.bindMemory(to: Bytef.self).baseAddress.map {
        UnsafeMutablePointer(mutating: $0)
      }
      stream.avail_in = uInt(data.count)
      while true {
        let code: Int32 = chunk.withUnsafeMutableBufferPointer { buf in
          stream.next_out = buf.baseAddress
          stream.avail_out = uInt(buf.count)
          let rc = deflate(&stream, Z_FINISH)
          let produced = buf.count - Int(stream.avail_out)
          if produced > 0 { output.append(buf.baseAddress!, count: produced) }
          return rc
        }
        if code == Z_STREAM_END { break }
        precondition(code == Z_OK, "deflate failed: \(code)")
      }
    }
    return output
  }

  static func computeCRC32(_ data: Data) -> UInt32 {
    data.withUnsafeBytes { raw in
      guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
      return UInt32(zlib.crc32(0, base, uInt(data.count)))
    }
  }

  private struct CentralMeta {
    let crc: UInt32
    let comp: UInt64
    let uncomp: UInt64
    let offset: UInt64
  }

  private struct EOCDFields {
    let disk: UInt16
    let count: UInt16
    let cdSize: UInt32
    let cdOffset: UInt32
    let comment: Data
  }

  private static func encodePayload(_ item: Item) -> Data {
    item.method == 8 ? rawDeflate(item.payload) : item.payload
  }

  private static func appendLocalHeader(
    to data: inout Data,
    item: Item,
    crc: UInt32,
    compSize: UInt64,
    uncompSize: UInt64
  ) {
    let name = item.lfhNameOverride ?? item.nameBytes
    let hasDD = (item.flags & 0x0008) != 0
    var extra = Data()
    if item.useZip64Extra, !hasDD {
      appendUInt16LE(&extra, 0x0001)
      appendUInt16LE(&extra, 16)
      appendUInt64LE(&extra, uncompSize)
      appendUInt64LE(&extra, compSize)
    }
    appendUInt32LE(&data, 0x0403_4B50)
    appendUInt16LE(&data, item.useZip64Extra ? 45 : 20)
    appendUInt16LE(&data, item.flags)
    appendUInt16LE(&data, item.lfhMethodOverride ?? item.method)
    appendUInt16LE(&data, 0)
    appendUInt16LE(&data, 0)
    appendUInt32LE(&data, hasDD ? 0 : crc)
    appendUInt32LE(&data, hasDD ? 0 : (item.useZip64Extra ? 0xFFFF_FFFF : UInt32(compSize)))
    appendUInt32LE(&data, hasDD ? 0 : (item.useZip64Extra ? 0xFFFF_FFFF : UInt32(uncompSize)))
    appendUInt16LE(&data, UInt16(name.count))
    appendUInt16LE(&data, UInt16(extra.count))
    data.append(name)
    data.append(extra)
  }

  private static func appendCentralHeader(
    to data: inout Data,
    item: Item,
    meta: CentralMeta
  ) {
    var extra = Data()
    if item.useZip64Extra {
      appendUInt16LE(&extra, 0x0001)
      appendUInt16LE(&extra, 24)
      appendUInt64LE(&extra, meta.uncomp)
      appendUInt64LE(&extra, meta.comp)
      appendUInt64LE(&extra, meta.offset)
    }
    let extAttr = UInt32(item.posixMode) << 16
    appendUInt32LE(&data, 0x0201_4B50)
    appendUInt16LE(&data, (UInt16(item.hostOS) << 8) | (item.useZip64Extra ? 45 : 20))
    appendUInt16LE(&data, item.useZip64Extra ? 45 : 20)
    appendUInt16LE(&data, item.flags)
    appendUInt16LE(&data, item.method)
    appendUInt16LE(&data, 0)
    appendUInt16LE(&data, 0)
    appendUInt32LE(&data, meta.crc)
    appendUInt32LE(&data, item.useZip64Extra ? 0xFFFF_FFFF : UInt32(meta.comp))
    appendUInt32LE(&data, item.useZip64Extra ? 0xFFFF_FFFF : UInt32(meta.uncomp))
    appendUInt16LE(&data, UInt16(item.nameBytes.count))
    appendUInt16LE(&data, UInt16(extra.count))
    appendUInt16LE(&data, 0)
    appendUInt16LE(&data, 0)
    appendUInt16LE(&data, 0)
    appendUInt32LE(&data, extAttr)
    appendUInt32LE(&data, item.useZip64Extra ? 0xFFFF_FFFF : UInt32(meta.offset))
    data.append(item.nameBytes)
    data.append(extra)
  }

  private static func appendZip64Tail(
    to data: inout Data,
    count: UInt64,
    cdSize: UInt64,
    cdOffset: UInt64,
    comment: Data
  ) {
    let z64Offset = UInt64(data.count)
    appendUInt32LE(&data, 0x0606_4B50)
    appendUInt64LE(&data, 44)
    appendUInt16LE(&data, 45)
    appendUInt16LE(&data, 45)
    appendUInt32LE(&data, 0)
    appendUInt32LE(&data, 0)
    appendUInt64LE(&data, count)
    appendUInt64LE(&data, count)
    appendUInt64LE(&data, cdSize)
    appendUInt64LE(&data, cdOffset)

    appendUInt32LE(&data, 0x0706_4B50)
    appendUInt32LE(&data, 0)
    appendUInt64LE(&data, z64Offset)
    appendUInt32LE(&data, 1)

    appendEOCD(
      to: &data,
      fields: EOCDFields(
        disk: 0, count: 0xFFFF, cdSize: 0xFFFF_FFFF, cdOffset: 0xFFFF_FFFF, comment: comment))
  }

  private static func appendEOCD(to data: inout Data, fields: EOCDFields) {
    appendUInt32LE(&data, 0x0605_4B50)
    appendUInt16LE(&data, fields.disk)
    appendUInt16LE(&data, 0)
    appendUInt16LE(&data, fields.count)
    appendUInt16LE(&data, fields.count)
    appendUInt32LE(&data, fields.cdSize)
    appendUInt32LE(&data, fields.cdOffset)
    appendUInt16LE(&data, UInt16(fields.comment.count))
    data.append(fields.comment)
  }

  private static func appendUInt16LE(_ data: inout Data, _ v: UInt16) {
    var le = v.littleEndian
    withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
  }

  private static func appendUInt32LE(_ data: inout Data, _ v: UInt32) {
    var le = v.littleEndian
    withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
  }

  private static func appendUInt64LE(_ data: inout Data, _ v: UInt64) {
    var le = v.littleEndian
    withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
  }
}
