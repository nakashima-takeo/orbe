import OrbeEditorCore

/// 文書に書かれた外部の画像のうち、取得してよいもの。
///
/// 取得してよいのは、文書を開いたときの本文に書かれていた画像と、人が押した画像だけ。開いたものとして数えるのは、人が開いたときと、
/// 再起動で復元したとき。
@MainActor
final class RemoteImages {
  /// 取得してよい画像——画像 1 枚の行き先の組（面が作る文字列。明暗で替わる画像は、外観ごとの行き先を並べる）と、その枚数。
  /// `openedText` に書かれているものは、面が読み取るまで入らない。
  private(set) var allowed: [String: Int] = [:]
  /// 文書を開いたときの本文（開いたものとして数える前と、画像を読み取った後は nil）。
  private(set) var openedText: TextRope?
  private var isOpened = false

  /// 本文 `text` で、文書を開いたものとして数える。働くのは初めの 1 回だけで、そのときは true。
  func countAsOpened(with text: TextRope) -> Bool {
    guard !isOpened else { return false }
    isOpened = true
    openedText = text
    return true
  }

  /// `openedText` に書かれている画像 `images` を読み取った。
  func didReadOpenedText(_ images: [String: Int]) {
    allow(images)
    openedText = nil
  }

  /// 画像 `images` を、組ごとにその枚数まで取得してよい。
  func allow(_ images: [String: Int]) {
    allowed.merge(images, uniquingKeysWith: max)
  }
}
