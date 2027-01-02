// 追加の画面 1 つの入力を、シェルにどこまで書いたか。捨てるときや画面が離れたときに、キーや文字の途中で切らず、貼り付けを開いたまま残さない。
// 端末のキューの中だけで使う。
final class ViewerInput: @unchecked Sendable {
  private static let pasteEnd = Array("\u{1B}[201~".utf8)

  let owner: String?
  private(set) var isDiscarded = false
  private var written = WrittenKeys()

  init(owner: String?) { self.owner = owner }

  var isPasting: Bool { written.isPasting }

  func wrote(_ bytes: some Sequence<UInt8>, upToEnd isWhole: Bool) {
    written.append(bytes, upToEnd: isWhole)
  }

  // 捨てる代わりに、最後に書く列。
  func discard(_ unwritten: some Sequence<UInt8>) -> [UInt8] {
    isDiscarded = true
    let rest = written.finish(with: unwritten)
    defer { written = WrittenKeys() }
    return rest + (written.isPasting ? Self.pasteEnd : [])
  }

  // 続きが届かなくなったときに、残りの後に書く列。
  func ending(after unwritten: [ArraySlice<UInt8>]) -> [UInt8] {
    var written = written
    unwritten.forEach { written.append($0, upToEnd: true) }
    return written.isPasting ? Self.pasteEnd : []
  }
}

private struct WrittenKeys {
  private enum Unfinished {
    case nothing
    case character(remaining: Int)
    case escape
    case function
    case control(prefix: [UInt8])
    case mouse(remaining: Int)
    case string
  }

  private static let escape: UInt8 = 0x1B
  private static let pasteStart = Array("200".utf8)
  private static let pasteEnd = Array("201".utf8)
  private static let printable: ClosedRange<UInt8> = 0x20...0x7E

  private(set) var isPasting = false
  private var unfinished = Unfinished.nothing

  mutating func append(_ bytes: some Sequence<UInt8>, upToEnd isWhole: Bool) {
    for byte in bytes where !continues(with: byte) { begin(with: byte) }
    if isWhole { unfinished = .nothing }
  }

  // 書きかけのキーか文字の残り。
  mutating func finish(with unwritten: some Sequence<UInt8>) -> [UInt8] {
    var rest: [UInt8] = []
    for byte in unwritten {
      guard continues(with: byte) else { break }
      rest.append(byte)
    }
    return rest
  }

  private mutating func begin(with byte: UInt8) {
    unfinished =
      switch byte {
      case Self.escape: .escape
      case 0xC2...0xDF: .character(remaining: 1)
      case 0xE0...0xEF: .character(remaining: 2)
      case 0xF0...0xF4: .character(remaining: 3)
      default: .nothing
      }
  }

  private mutating func continues(with byte: UInt8) -> Bool {
    switch (unfinished, byte) {
    case (.character(let remaining), 0x80...0xBF):
      unfinished = remaining > 1 ? .character(remaining: remaining - 1) : .nothing
    case (.escape, UInt8(ascii: "[")): unfinished = .control(prefix: [])
    case (.escape, UInt8(ascii: "O")): unfinished = .function
    case (.escape, UInt8(ascii: "]")), (.escape, UInt8(ascii: "P")), (.escape, UInt8(ascii: "_")):
      unfinished = .string
    case (.escape, _): begin(with: byte)
    case (.function, Self.printable): unfinished = .nothing
    case (.control(let prefix), 0x20...0x3F):
      // 貼り付けの印を見分けるのに要る分だけを残す。
      if prefix.count <= Self.pasteStart.count { unfinished = .control(prefix: prefix + [byte]) }
    case (.control(let prefix), 0x40...0x7E): endControl(prefix, with: byte)
    case (.mouse(let remaining), 0x20...0xFF):
      unfinished = remaining > 1 ? .mouse(remaining: remaining - 1) : .nothing
    case (.string, 0x07): unfinished = .nothing
    case (.string, Self.escape): unfinished = .escape
    case (.string, 0x20...0xFF): break
    default: return false
    }
    return true
  }

  private mutating func endControl(_ prefix: [UInt8], with final: UInt8) {
    unfinished = .nothing
    switch (prefix, final) {
    case ([], UInt8(ascii: "M")): unfinished = .mouse(remaining: 3)
    case (Self.pasteStart, UInt8(ascii: "~")): isPasting = true
    case (Self.pasteEnd, UInt8(ascii: "~")): isPasting = false
    default: break
    }
  }
}
