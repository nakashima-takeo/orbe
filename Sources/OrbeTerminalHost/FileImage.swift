import Foundation
import OrbeHostPosix

struct FileImage {
  typealias Send = (UnsafeRawBufferPointer) -> Void

  private static let nextInstruction = Array("\u{1B}\\\u{1B}_G".utf8)
  private static let transmissions = Set("tTfq".unicodeScalars.map(\.value))
  private static let sharedMemory = Unicode.Scalar("s").value
  private static let media = Set("fts".unicodeScalars.map(\.value))
  private static let valueLengthLimit = 11
  // ghostty が受け付ける画像の上限と同じ。受け付けられた後で、ファイルが伸びることがある。
  private static let sizeLimit = 400 * 1024 * 1024
  // 途中の区切りの Base64 に詰め物（=）が入らないよう、3 の倍数にする。
  private static let chunkSize = 768 * 1024

  private let control: [ArraySlice<UInt8>]
  private let values: [Unicode.Scalar: UInt32]
  private let encodedPath: ArraySlice<UInt8>

  init?(sequence: [UInt8]) {
    // ghostty は、SOS（ESC X）と PM（ESC ^）の中身も画像の指示として実行し、0x80 以上のバイトを中身から除く。
    let content = sequence.dropFirst(2).filter { $0 < 0x80 }
    guard content.first == UInt8(ascii: "G") else { return nil }
    let parts = content.dropFirst().split(
      separator: UInt8(ascii: ";"), maxSplits: 1, omittingEmptySubsequences: false)
    encodedPath = parts.count > 1 ? parts[1] : []
    // ghostty は、2 文字以上の名前か長すぎる値に当たると、その後の指定をすべて無視する。
    control = parts[0].split(separator: UInt8(ascii: ","), omittingEmptySubsequences: false)
      .prefix { $0.dropFirst().first == UInt8(ascii: "=") && $0.count - 2 <= Self.valueLengthLimit }
    var values: [Unicode.Scalar: UInt32] = [:]
    for item in control {
      let key = Unicode.Scalar(item[item.startIndex])
      guard let value = Self.value(item.dropFirst(2), of: key) else { return nil }
      values[key] = value
    }
    self.values = values
    guard let medium = values["t"], Self.media.contains(medium),
      Self.transmissions.contains(values["a"] ?? Unicode.Scalar("t").value)
    else { return nil }
  }

  var id: UInt32 { values["i"] ?? 0 }

  func open() -> FileHandle? {
    let digits = encodedPath.filter { $0 > UInt8(ascii: " ") && $0 != UInt8(ascii: "=") }
    let padding = repeatElement(UInt8(ascii: "="), count: (4 - digits.count % 4) % 4)
    guard let path = Data(base64Encoded: Data(digits + padding)) else { return nil }
    let name = path.map(CChar.init(bitPattern:)) + [0]
    let descriptor =
      isInSharedMemory
      ? orbe_shared_memory_open(name)
      : Darwin.open(name, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
    return descriptor < 0 ? nil : FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
  }

  func sendFailure(to send: Send) {
    instruction(adding: "t=f").withUnsafeBytes(send)
  }

  func sendContents(of file: FileHandle, to send: Send) {
    guard let range = contentRange(of: file) else { return }
    guard isInSharedMemory else {
      sendChunks(of: range, to: send) { Self.read(file, in: $0) }
      return
    }
    // 共有メモリは、read では読めない。
    guard
      let memory = mmap(nil, range.upperBound, PROT_READ, MAP_SHARED, file.fileDescriptor, 0),
      memory != MAP_FAILED
    else { return }
    defer { munmap(memory, range.upperBound) }
    sendChunks(of: range, to: send) { Data(bytes: memory + $0.lowerBound, count: $0.count) }
  }

  private func sendChunks(of range: Range<Int>, to send: Send, reading read: (Range<Int>) -> Data) {
    var start = range.lowerBound
    var isLast = range.isEmpty
    while !isLast {
      let wanted = start..<min(start + Self.chunkSize, range.upperBound)
      let chunk = read(wanted)
      // 読んでいる間にファイルが縮んでも、続きを待たせたまま終わらない。
      isLast = wanted.upperBound == range.upperBound || chunk.count < wanted.count
      let more = isLast ? "m=0" : "m=1"
      let head =
        start == range.lowerBound
        ? instruction(adding: "t=d,\(more)") : Self.nextInstruction + Array("\(more);".utf8)
      head.withUnsafeBytes(send)
      chunk.base64EncodedData().withUnsafeBytes(send)
      start = wanted.upperBound
    }
  }

  private var isInSharedMemory: Bool { values["t"] == Self.sharedMemory }

  private var pixelBytes: Int? {
    let format = values["f"] ?? 32
    guard format != 100, values["o"] == nil else { return nil }
    let (bytes, overflows) = (Int(values["s"] ?? 0) * (format == 24 ? 3 : 4))
      .multipliedReportingOverflow(by: Int(values["v"] ?? 0))
    return overflows ? .max : bytes
  }

  private func instruction(adding keys: String) -> [UInt8] {
    let items = control + [ArraySlice(keys.utf8)]
    return Self.nextInstruction + items.joined(separator: [UInt8(ascii: ",")]) + [
      UInt8(ascii: ";")
    ]
  }

  private func contentRange(of file: FileHandle) -> Range<Int>? {
    var status = stat()
    guard fstat(file.fileDescriptor, &status) == 0,
      // 先に開いた後でパスが差し替わると、ghostty が受け付けたものと違い、読み終わりの無い装置などのことがある。
      isInSharedMemory || status.st_mode & S_IFMT == S_IFREG
    else { return nil }
    let total = Int(status.st_size)
    let offset = Int(values["O"] ?? 0)
    let size = values["S"].flatMap { $0 > 0 ? Int($0) : nil }
    let count = size ?? (isInSharedMemory ? pixelBytes : nil) ?? total - offset
    guard (0...Self.sizeLimit).contains(count), offset + count <= total else { return nil }
    return offset..<offset + count
  }

  private static func read(_ file: FileHandle, in range: Range<Int>) -> Data {
    var chunk = Data(count: range.count)
    let count = chunk.withUnsafeMutableBytes {
      pread(file.fileDescriptor, $0.baseAddress, range.count, off_t(range.lowerBound))
    }
    return chunk.prefix(max(count, 0))
  }

  private static func value(_ text: ArraySlice<UInt8>, of key: Unicode.Scalar) -> UInt32? {
    if text.count == 1, let letter = text.first.map(Unicode.Scalar.init),
      !("0"..."9").contains(letter)
    {
      return letter.value
    }
    guard let text = String(bytes: text, encoding: .utf8) else { return nil }
    return "zHV".unicodeScalars.contains(key)
      ? Int32(text).map(UInt32.init(bitPattern:)) : UInt32(text)
  }
}
