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
