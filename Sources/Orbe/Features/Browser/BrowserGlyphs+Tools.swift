import SwiftUI

/// ブラウザツール（Console・⋯メニュー・Find・ダウンロード・JS ダイアログ）向け手作りグリフ。
extension BrowserGlyphs {
  /// Console (`>_`) `M3 5l3 3-3 3 M8 11h5`。
  static let console = Glyph(viewBox: 16, stroke: 1.5) { k in
    var path = Path()
    path.move(to: CGPoint(x: 3 * k, y: 5 * k))
    path.addLine(to: CGPoint(x: 6 * k, y: 8 * k))
    path.addLine(to: CGPoint(x: 3 * k, y: 11 * k))
    path.move(to: CGPoint(x: 8 * k, y: 11 * k))
    path.addLine(to: CGPoint(x: 13 * k, y: 11 * k))
    return [Part(path: path, fills: false, opacity: 1)]
  }

  /// ⋯ メニュー（横並び 3 点）。
  static let more = Glyph(viewBox: 16, stroke: 1.5) { k in
    var path = Path()
    for cx in [4.0, 8.0, 12.0] {
      path.addEllipse(in: CGRect(x: (cx - 1.1) * k, y: 6.9 * k, width: 2.2 * k, height: 2.2 * k))
    }
    return [Part(path: path, fills: true, opacity: 1)]
  }

  /// マイナス `−`（ズーム縮小）。
  static let minus = Glyph(viewBox: 16, stroke: 1.6) { k in
    var path = Path()
    path.move(to: CGPoint(x: 4 * k, y: 8 * k))
    path.addLine(to: CGPoint(x: 12 * k, y: 8 * k))
    return [Part(path: path, fills: false, opacity: 1)]
  }

  /// コピー（重なる 2 枚の矩形）。
  static let copy = Glyph(viewBox: 16, stroke: 1.4) { k in
    var path = Path(
      roundedRect: CGRect(x: 5.5 * k, y: 5.5 * k, width: 7.5 * k, height: 7.5 * k),
      cornerRadius: 1.4 * k)
    path.move(to: CGPoint(x: 3 * k, y: 10.5 * k))
    path.addLine(to: CGPoint(x: 3 * k, y: 4 * k))
    path.addQuadCurve(
      to: CGPoint(x: 4 * k, y: 3 * k), control: CGPoint(x: 3 * k, y: 3 * k))
    path.addLine(to: CGPoint(x: 10.5 * k, y: 3 * k))
    return [Part(path: path, fills: false, opacity: 1)]
  }

  /// ページ内検索（虫眼鏡）。
  static let find = Glyph(viewBox: 16, stroke: 1.5) { k in
    var path = Path()
    path.addEllipse(in: CGRect(x: 3 * k, y: 3 * k, width: 8 * k, height: 8 * k))
    path.move(to: CGPoint(x: 10 * k, y: 10 * k))
    path.addLine(to: CGPoint(x: 13.5 * k, y: 13.5 * k))
    return [Part(path: path, fills: false, opacity: 1)]
  }

  /// ピン留め（画鋲）。
  static let pin = Glyph(viewBox: 16, stroke: 1.4) { k in
    var path = Path()
    path.move(to: CGPoint(x: 5.5 * k, y: 3 * k))
    path.addLine(to: CGPoint(x: 10.5 * k, y: 3 * k))
    path.move(to: CGPoint(x: 6.5 * k, y: 3 * k))
    path.addLine(to: CGPoint(x: 5.5 * k, y: 8 * k))
    path.addLine(to: CGPoint(x: 3.8 * k, y: 9.5 * k))
    path.addLine(to: CGPoint(x: 12.2 * k, y: 9.5 * k))
    path.addLine(to: CGPoint(x: 10.5 * k, y: 8 * k))
    path.addLine(to: CGPoint(x: 9.5 * k, y: 3 * k))
    path.move(to: CGPoint(x: 8 * k, y: 9.5 * k))
    path.addLine(to: CGPoint(x: 8 * k, y: 13.5 * k))
    return [Part(path: path, fills: false, opacity: 1)]
  }

  /// 印刷 / PDF 保存。
  static let print = Glyph(viewBox: 16, stroke: 1.4) { k in
    var path = Path()
    path.move(to: CGPoint(x: 4.5 * k, y: 6 * k))
    path.addLine(to: CGPoint(x: 4.5 * k, y: 2.5 * k))
    path.addLine(to: CGPoint(x: 11.5 * k, y: 2.5 * k))
    path.addLine(to: CGPoint(x: 11.5 * k, y: 6 * k))
    path.move(to: CGPoint(x: 4.5 * k, y: 11 * k))
    path.addLine(to: CGPoint(x: 3 * k, y: 11 * k))
    path.addQuadCurve(to: CGPoint(x: 2 * k, y: 10 * k), control: CGPoint(x: 2 * k, y: 11 * k))
    path.addLine(to: CGPoint(x: 2 * k, y: 7 * k))
    path.addQuadCurve(to: CGPoint(x: 3 * k, y: 6 * k), control: CGPoint(x: 2 * k, y: 6 * k))
    path.addLine(to: CGPoint(x: 13 * k, y: 6 * k))
    path.addQuadCurve(to: CGPoint(x: 14 * k, y: 7 * k), control: CGPoint(x: 14 * k, y: 6 * k))
    path.addLine(to: CGPoint(x: 14 * k, y: 10 * k))
    path.addQuadCurve(to: CGPoint(x: 13 * k, y: 11 * k), control: CGPoint(x: 14 * k, y: 11 * k))
    path.addLine(to: CGPoint(x: 11.5 * k, y: 11 * k))
    path.addRoundedRect(
      in: CGRect(x: 4.5 * k, y: 9 * k, width: 7 * k, height: 4.5 * k),
      cornerSize: CGSize(width: 0.8 * k, height: 0.8 * k))
    return [Part(path: path, fills: false, opacity: 1)]
  }

  /// 外部ブラウザで開く（円＋右上矢印）。
  static let external = Glyph(viewBox: 16, stroke: 1.4) { k in
    var path = Path()
    path.addEllipse(in: CGRect(x: 2.5 * k, y: 2.5 * k, width: 11 * k, height: 11 * k))
    path.move(to: CGPoint(x: 6 * k, y: 10 * k))
    path.addLine(to: CGPoint(x: 10 * k, y: 6 * k))
    path.move(to: CGPoint(x: 7.2 * k, y: 6 * k))
    path.addLine(to: CGPoint(x: 10 * k, y: 6 * k))
    path.addLine(to: CGPoint(x: 10 * k, y: 8.8 * k))
    return [Part(path: path, fills: false, opacity: 1)]
  }

  /// 外向き矢印（↗）。
  static let externalArrow = Glyph(viewBox: 16, stroke: 1.5) { k in
    var path = Path()
    path.move(to: CGPoint(x: 4.5 * k, y: 11.5 * k))
    path.addLine(to: CGPoint(x: 11.5 * k, y: 4.5 * k))
    path.move(to: CGPoint(x: 6.5 * k, y: 4.5 * k))
    path.addLine(to: CGPoint(x: 11.5 * k, y: 4.5 * k))
    path.addLine(to: CGPoint(x: 11.5 * k, y: 9.5 * k))
    return [Part(path: path, fills: false, opacity: 1)]
  }

  /// 外部ブラウザへ自動転送（枠＋右上矢印）。
  static let externalTransfer = Glyph(viewBox: 16, stroke: 1.45) { k in
    var path = Path()
    path.move(to: CGPoint(x: 6.5 * k, y: 3.5 * k))
    path.addLine(to: CGPoint(x: 12.5 * k, y: 3.5 * k))
    path.addLine(to: CGPoint(x: 12.5 * k, y: 9.5 * k))
    path.move(to: CGPoint(x: 12.5 * k, y: 3.5 * k))
    path.addLine(to: CGPoint(x: 6 * k, y: 10 * k))
    path.move(to: CGPoint(x: 10.5 * k, y: 9.5 * k))
    path.addLine(to: CGPoint(x: 10.5 * k, y: 12.5 * k))
    path.addLine(to: CGPoint(x: 3.5 * k, y: 12.5 * k))
    path.addLine(to: CGPoint(x: 3.5 * k, y: 5.5 * k))
    path.addLine(to: CGPoint(x: 6.5 * k, y: 5.5 * k))
    return [Part(path: path, fills: false, opacity: 1)]
  }

  /// ダウンロード（下矢印＋受け皿）。
  static let download = Glyph(viewBox: 16, stroke: 1.5) { k in
    var path = Path()
    path.move(to: CGPoint(x: 8 * k, y: 2.8 * k))
    path.addLine(to: CGPoint(x: 8 * k, y: 10 * k))
    path.move(to: CGPoint(x: 5 * k, y: 7.2 * k))
    path.addLine(to: CGPoint(x: 8 * k, y: 10.2 * k))
    path.addLine(to: CGPoint(x: 11 * k, y: 7.2 * k))
    path.move(to: CGPoint(x: 3 * k, y: 13 * k))
    path.addLine(to: CGPoint(x: 13 * k, y: 13 * k))
    return [Part(path: path, fills: false, opacity: 1)]
  }

  /// 設定（歯車）。
  static let settings = Glyph(viewBox: 16, stroke: 1.4) { k in
    var path = Path()
    path.addEllipse(in: CGRect(x: 5.8 * k, y: 5.8 * k, width: 4.4 * k, height: 4.4 * k))
    let spokes: [(CGPoint, CGPoint)] = [
      (CGPoint(x: 8, y: 2.2), CGPoint(x: 8, y: 3.8)),
      (CGPoint(x: 8, y: 12.2), CGPoint(x: 8, y: 13.8)),
      (CGPoint(x: 2.2, y: 8), CGPoint(x: 3.8, y: 8)),
      (CGPoint(x: 12.2, y: 8), CGPoint(x: 13.8, y: 8)),
      (CGPoint(x: 3.9, y: 3.9), CGPoint(x: 5.1, y: 5.1)),
      (CGPoint(x: 10.9, y: 10.9), CGPoint(x: 12.1, y: 12.1)),
      (CGPoint(x: 12.1, y: 3.9), CGPoint(x: 10.9, y: 5.1)),
      (CGPoint(x: 5.1, y: 10.9), CGPoint(x: 3.9, y: 12.1)),
    ]
    for (start, end) in spokes {
      path.move(to: CGPoint(x: start.x * k, y: start.y * k))
      path.addLine(to: CGPoint(x: end.x * k, y: end.y * k))
    }
    return [Part(path: path, fills: false, opacity: 1)]
  }

  /// フォルダ（Finder 表示・保存先を開く）。
  static let folder = Glyph(viewBox: 16, stroke: 1.4) { k in
    var path = Path()
    path.move(to: CGPoint(x: 2.5 * k, y: 4.2 * k))
    path.addLine(to: CGPoint(x: 6.2 * k, y: 4.2 * k))
    path.addLine(to: CGPoint(x: 7.6 * k, y: 5.8 * k))
    path.addLine(to: CGPoint(x: 13.5 * k, y: 5.8 * k))
    path.addLine(to: CGPoint(x: 13.5 * k, y: 12.2 * k))
    path.addLine(to: CGPoint(x: 2.5 * k, y: 12.2 * k))
    path.closeSubpath()
    return [Part(path: path, fills: false, opacity: 1)]
  }

  /// ログ消去（斜線付き円）。
  static let clearLogs = Glyph(viewBox: 16, stroke: 1.4) { k in
    var path = Path()
    path.addEllipse(in: CGRect(x: 3 * k, y: 3 * k, width: 10 * k, height: 10 * k))
    path.move(to: CGPoint(x: 4.6 * k, y: 4.6 * k))
    path.addLine(to: CGPoint(x: 11.4 * k, y: 11.4 * k))
    return [Part(path: path, fills: false, opacity: 1)]
  }

  /// 警告三角（Console warn）。
  static let warnTriangle = Glyph(viewBox: 16, stroke: 1.45) { k in
    var path = Path()
    path.move(to: CGPoint(x: 8 * k, y: 2.8 * k))
    path.addLine(to: CGPoint(x: 13.6 * k, y: 12.8 * k))
    path.addLine(to: CGPoint(x: 2.4 * k, y: 12.8 * k))
    path.closeSubpath()
    path.move(to: CGPoint(x: 8 * k, y: 6.4 * k))
    path.addLine(to: CGPoint(x: 8 * k, y: 9.5 * k))
    var dot = Path()
    dot.addEllipse(in: CGRect(x: 7.3 * k, y: 10.6 * k, width: 1.4 * k, height: 1.4 * k))
    return [
      Part(path: path, fills: false, opacity: 1),
      Part(path: dot, fills: true, opacity: 1),
    ]
  }

  /// エラーバツ（Console error）。
  static let errorCross = Glyph(viewBox: 16, stroke: 1.6) { k in
    var path = Path()
    path.move(to: CGPoint(x: 4.5 * k, y: 4.5 * k))
    path.addLine(to: CGPoint(x: 11.5 * k, y: 11.5 * k))
    path.move(to: CGPoint(x: 11.5 * k, y: 4.5 * k))
    path.addLine(to: CGPoint(x: 4.5 * k, y: 11.5 * k))
    return [Part(path: path, fills: false, opacity: 1)]
  }

  /// プロンプト矢印（Console JS 評価 `❯`）。
  static let evalPrompt = Glyph(viewBox: 16, stroke: 1.7) { k in
    var path = Path()
    path.move(to: CGPoint(x: 5.5 * k, y: 4 * k))
    path.addLine(to: CGPoint(x: 10.5 * k, y: 8 * k))
    path.addLine(to: CGPoint(x: 5.5 * k, y: 12 * k))
    return [Part(path: path, fills: false, opacity: 1)]
  }

  /// 左向き戻り矢印（Console JS 評価結果 `←`）。
  static let evalReturn = Glyph(viewBox: 16, stroke: 1.5) { k in
    var path = Path()
    path.move(to: CGPoint(x: 12 * k, y: 8 * k))
    path.addLine(to: CGPoint(x: 4.5 * k, y: 8 * k))
    path.move(to: CGPoint(x: 7.5 * k, y: 5 * k))
    path.addLine(to: CGPoint(x: 4.5 * k, y: 8 * k))
    path.addLine(to: CGPoint(x: 7.5 * k, y: 11 * k))
    return [Part(path: path, fills: false, opacity: 1)]
  }
}
