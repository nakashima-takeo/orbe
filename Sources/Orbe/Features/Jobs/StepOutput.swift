import Foundation

/// 上限まで切り詰めた、ステップの出力。後続のステップへ渡す値と DB に書く値が違わないように、どちらにもこれを使う。
struct StepOutput: Equatable, Sendable {
  /// UTF-8 のバイト数。macOS で起動時に渡せる引数と環境変数は合わせて約 1 MB なので、後続の引数に渡しても起動できる大きさにする。
  static let limit = 262_144

  let text: String
  let isTruncated: Bool

  /// 上限を超えた分は、先頭から捨てる。`isTruncated` には、受け取る前に捨てた分があるかを渡す。
  init(_ text: String, isTruncated: Bool = false) {
    let excess = text.utf8.count - Self.limit
    guard excess > 0 else {
      self.text = text
      self.isTruncated = isTruncated
      return
    }
    let cut = text.utf8.index(text.startIndex, offsetBy: excess)
    let start = String.Index(cut, within: text) ?? text.index(after: cut)
    self.text = String(text[start...])
    self.isTruncated = true
  }
}

extension StepOutput {
  /// 末尾の改行は除く。後続の引数へそのまま渡せるように、シェルの `$(...)` と同じ形にする。
  /// `isRunning` には、コマンドがまだ動いているかを渡す。動いている間は、続きのバイトを待っている末尾の文字を含めない。
  init(_ captured: BackgroundProcess.Captured, isRunning: Bool = false) {
    // 切り詰めた位置が文字の途中なら、欠けた文字を捨てる。
    var bytes =
      captured.truncated ? captured.data.drop { $0 & 0xC0 == 0x80 } : captured.data[...]
    if isRunning { bytes.removeLast(Self.unfinishedBytes(of: bytes)) }
    // UTF-8 でないバイトがあっても、読める部分を残す。
    // swiftlint:disable:next optional_data_string_conversion
    var text = String(decoding: bytes, as: UTF8.self)
    while let last = text.last, ["\n", "\r\n"].contains(last) { text.removeLast() }
    self.init(text, isTruncated: captured.truncated)
  }

  /// 続きのバイトを待っている、末尾の文字のバイト数。何が続いても文字にならないバイトは、数えない。
  private static func unfinishedBytes(of bytes: Data) -> Int {
    guard let start = bytes.suffix(3).lastIndex(where: { $0 & 0xC0 != 0x80 }) else { return 0 }
    let head = bytes[start...]
    let length =
      switch bytes[start] {
      case 0xC2...0xDF: 2
      case 0xE0...0xEF: 3
      case 0xF0...0xF4: 4
      default: 1
      }
    guard head.count < length else { return 0 }
    // 2 バイト目に続けられる値の範囲は、先頭のバイトによって違うが、どの範囲も 0x80 か 0xBF を含む。
    let isUnfinished = [0x80, 0xBF].contains { (next: UInt8) in
      let filled = head + Data(repeating: next, count: length - head.count)
      return String(data: filled, encoding: .utf8) != nil
    }
    return isUnfinished ? head.count : 0
  }
}
