import OrbeEditorCore

/// 文書に書かれた外部の画像の行き先のうち、取得してよいもの。
///
/// 取得してよいのは、文書を開いたときの本文に書かれていた画像と、人が押した画像だけ。開いたものとして数えるのは、人が開いたときと、
/// 再起動で復元したとき。
@MainActor
final class RemoteImages {
  /// 取得してよい行き先（`openedText` に書かれているものは、面が読み取るまで入らない）。
  private(set) var allowed: Set<String> = []
  /// 文書を開いたときの本文（開いたものとして数える前と、行き先を読み取った後は nil）。
  private(set) var openedText: TextRope?
  private var isOpened = false

  /// 本文 `text` で、文書を開いたものとして数える。働くのは初めの 1 回だけで、そのときは true。
  func countAsOpened(with text: TextRope) -> Bool {
    guard !isOpened else { return false }
    isOpened = true
    openedText = text
    return true
  }

  /// `openedText` に書かれている行き先 `destinations` を読み取った。
  func didReadOpenedText(_ destinations: [String]) {
    allow(destinations)
    openedText = nil
  }

  /// 行き先 `destinations` の画像を取得してよい。
  func allow(_ destinations: [String]) {
    allowed.formUnion(destinations)
  }
}
