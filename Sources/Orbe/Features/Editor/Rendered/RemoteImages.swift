import OrbeEditorCore

/// 文書に書かれた外部の画像の行き先のうち、取得してよいもの。
///
/// 取得してよいのは、人が文書を選んだときの本文に書かれていた画像と、人が押した画像だけ。人が選ぶまでは、押した画像のほかは取得しない。
@MainActor
final class RemoteImages {
  /// 取得してよい行き先（`opened` に書かれているものは、面が読み取るまで入らない）。
  private(set) var allowed: Set<String> = []
  /// 人が文書を選んだときの本文（選ぶ前と、行き先を読み取った後は nil）。
  private(set) var opened: TextRope?
  private var isChosen = false

  /// 人が、本文が `text` の文書を選んだ。働くのは初めの 1 回だけで、そのときは true。
  func choose(_ text: TextRope) -> Bool {
    guard !isChosen else { return false }
    isChosen = true
    opened = text
    return true
  }

  /// `opened` に書かれている行き先 `destinations` を読み取った。
  func didReadOpened(_ destinations: [String]) {
    allow(destinations)
    opened = nil
  }

  /// 行き先 `destinations` の画像を取得してよい。
  func allow(_ destinations: [String]) {
    allowed.formUnion(destinations)
  }
}
