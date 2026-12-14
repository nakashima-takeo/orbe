import Foundation
import zlib

/// `git apply --cached -p1 --whitespace=nowarn` へ渡す `GIT binary patch`（順方向 `literal` 1 ブロック）の
/// 純粋エンコーダ。git の `index.lock` 下で現在 index の OID・存否を完全照合する原子的 CAS 更新に使う。
enum GitBinaryPatch {
  enum Operation {
    case create(mode: String, newOid: String, newRawBytes: Data)
    case modify(mode: String, oldOid: String, newOid: String, newRawBytes: Data)
    case delete(mode: String, oldOid: String)
  }

  /// git base85 アルファベット（85 文字）。
  private static let base85Alphabet = Array(
    "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz!#$%&()*+-;<=>?@^_`{|}~".utf8)

  private static let casMismatchMarkers = [
    "does not match the current contents",
    "already exists in index",
    "does not exist in index",
    ": wrong type",
  ]

  static func encode(path: String, operation: Operation) -> Data {
    let aPath = cQuote("a/" + path)
    let bPath = cQuote("b/" + path)
    var out = Data()
    out.append(contentsOf: "diff --git \(aPath) \(bPath)\n".utf8)
    switch operation {
    case .create(let mode, let newOid, let newRawBytes):
      let zeros = String(repeating: "0", count: newOid.count)
      out.append(contentsOf: "new file mode \(mode)\n".utf8)
      out.append(contentsOf: "index \(zeros)..\(newOid)\n".utf8)
      out.append(contentsOf: "GIT binary patch\n".utf8)
      appendLiteral(newRawBytes, to: &out)
    case .modify(let mode, let oldOid, let newOid, let newRawBytes):
      out.append(contentsOf: "index \(oldOid)..\(newOid) \(mode)\n".utf8)
      out.append(contentsOf: "GIT binary patch\n".utf8)
      appendLiteral(newRawBytes, to: &out)
    case .delete(let mode, let oldOid):
      let zeros = String(repeating: "0", count: oldOid.count)
      out.append(contentsOf: "deleted file mode \(mode)\n".utf8)
      out.append(contentsOf: "index \(oldOid)..\(zeros)\n".utf8)
      out.append(contentsOf: "GIT binary patch\n".utf8)
      appendLiteral(Data(), to: &out)
    }
    return out
  }

  /// `git apply --cached` の失敗出力を分類する。OID・存否の CAS 不一致は `.contentMismatch`。
  static func classifyApplyFailure(_ output: GitRunner.Output) -> GitWriteFailure? {
    let failure = GitWriteFailure.of(output)
    guard case .reason = failure else { return failure }
    let stderr = output.stderrText
    if casMismatchMarkers.contains(where: stderr.contains) {
      return .contentMismatch
    }
    return failure
  }

  /// git `quote_c_style` 形式で常に二重引用符付きにエスケープする。
  static func cQuote(_ text: String) -> String {
    var bytes: [UInt8] = [0x22]
    for byte in text.utf8 {
      switch byte {
      case 0x22: bytes.append(contentsOf: [0x5C, 0x22])
      case 0x5C: bytes.append(contentsOf: [0x5C, 0x5C])
      case 0x07: bytes.append(contentsOf: [0x5C, 0x61])
      case 0x08: bytes.append(contentsOf: [0x5C, 0x62])
      case 0x09: bytes.append(contentsOf: [0x5C, 0x74])
      case 0x0A: bytes.append(contentsOf: [0x5C, 0x6E])
      case 0x0B: bytes.append(contentsOf: [0x5C, 0x76])
      case 0x0C: bytes.append(contentsOf: [0x5C, 0x66])
      case 0x0D: bytes.append(contentsOf: [0x5C, 0x72])
      case 0x20..<0x7F: bytes.append(byte)
      default:
        let d0 = UInt8(ascii: "0") + ((byte >> 6) & 0x07)
        let d1 = UInt8(ascii: "0") + ((byte >> 3) & 0x07)
        let d2 = UInt8(ascii: "0") + (byte & 0x07)
        bytes.append(contentsOf: [0x5C, d0, d1, d2])
      }
    }
    bytes.append(0x22)
    return String(bytes: bytes, encoding: .utf8) ?? "\"\""
  }

  private static func appendLiteral(_ raw: Data, to out: inout Data) {
    let compressed = deflateZlib(raw)
    out.append(contentsOf: "literal \(raw.count)\n".utf8)
    compressed.withUnsafeBytes { buffer in
      guard let base = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
      var offset = 0
      while offset < compressed.count {
        let chunkLen = min(52, compressed.count - offset)
        let prefix: UInt8 =
          chunkLen <= 26
          ? UInt8(ascii: "A") + UInt8(chunkLen - 1)
          : UInt8(ascii: "a") + UInt8(chunkLen - 27)
        out.append(prefix)
        var i = 0
        while i < chunkLen {
          var acc: UInt32 = 0
          for k in 0..<4 {
            let byte: UInt32 = (i + k < chunkLen) ? UInt32(base[offset + i + k]) : 0
            acc = (acc << 8) | byte
          }
          var encoded: [UInt8] = [0, 0, 0, 0, 0]
          for k in stride(from: 4, through: 0, by: -1) {
            encoded[k] = base85Alphabet[Int(acc % 85)]
            acc /= 85
          }
          out.append(contentsOf: encoded)
          i += 4
        }
        out.append(0x0A)
        offset += chunkLen
      }
    }
    out.append(0x0A)
  }

  private static func deflateZlib(_ raw: Data) -> Data {
    let bound = compressBound(uLong(raw.count))
    var destLen = bound
    var dest = Data(count: Int(bound))
    let status: Int32 = dest.withUnsafeMutableBytes { destBuf in
      guard let destPtr = destBuf.baseAddress?.assumingMemoryBound(to: Bytef.self) else {
        return Z_MEM_ERROR
      }
      if raw.isEmpty {
        var dummy: Bytef = 0
        return compress2(destPtr, &destLen, &dummy, 0, Z_DEFAULT_COMPRESSION)
      }
      return raw.withUnsafeBytes { srcBuf in
        guard let srcPtr = srcBuf.baseAddress?.assumingMemoryBound(to: Bytef.self) else {
          return Z_DATA_ERROR
        }
        return compress2(destPtr, &destLen, srcPtr, uLong(raw.count), Z_DEFAULT_COMPRESSION)
      }
    }
    precondition(status == Z_OK, "zlib compress2 failed with status \(status)")
    dest.count = Int(destLen)
    return dest
  }
}
