import AppKit

extension MessageTextView {
  /// 寸法から決まる値。
  struct Typesetting {
    let metrics: Metrics
    /// 行の高さ。
    let textLineHeight: CGFloat
    /// 1 行のときに欄の高さが `metrics.height` になる上下の余白。
    let verticalInset: CGFloat
    /// 寸法で変わる文の属性（字体・段落）。
    let typeAttributes: [NSAttributedString.Key: Any]
    /// 行の高さを指定した欄で使う行の組み方（表示用と高さ計測用の 2 つのレイアウトに当てる。
    /// レイアウトはデリゲートを弱参照するので、ここで保持する）。
    let lineLayout: MessageLineLayout?

    var attributes: [NSAttributedString.Key: Any] {
      typeAttributes.merging([.foregroundColor: Theme.Color.textPrimary]) { type, _ in type }
    }

    init(metrics: Metrics) {
      self.metrics = metrics
      textLineHeight =
        metrics.lineHeight ?? NSLayoutManager().defaultLineHeight(for: metrics.font)
      verticalInset = (metrics.height - textLineHeight) / 2
      guard let lineHeight = metrics.lineHeight else {
        typeAttributes = [.font: metrics.font]
        lineLayout = nil
        return
      }
      // 字の無い行（空の欄・末尾の改行の後）の高さは段落の行の高さで決まる。字の在る行は組み方が決める。
      let paragraph = NSMutableParagraphStyle()
      paragraph.minimumLineHeight = lineHeight
      paragraph.maximumLineHeight = lineHeight
      typeAttributes = [.font: metrics.font, .paragraphStyle: paragraph]
      lineLayout = MessageLineLayout(lineHeight: lineHeight, font: metrics.font)
    }
  }
}
