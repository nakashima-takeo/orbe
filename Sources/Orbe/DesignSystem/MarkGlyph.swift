import SwiftUI

// 成否・状態・操作の印（自作。形の正はこのファイルの座標で、SwiftUI `Path` を直接組む）。`StatusGlyph` と同じ流儀で、各印の viewBox
// の座標を描く大きさへ乗算して組み、線の太さも同じ比で掛ける（`scaleEffect` は線をぼかすため使わない）。色は呼び手が
// トークンで渡す。文字コードの記号・システムのアイコンは使わない——字形がフォントで変わり、無いことがあるため。
// 実行中の回る輪はエージェントの状態の印（`StatusGlyphView` の working）を使う。

/// 印の種類。
enum MarkGlyphKind: Equatable {
  /// 成功（チェック）。viewBox 10×10。
  case success
  /// 失敗（斜めの十字）。viewBox 10×10。
  case failure
  /// 停止中（縦の 2 本線）。viewBox 10×10。
  case paused
  /// 帯の失敗（細い斜めの十字）。viewBox 8×12。
  case bandFailure
  /// 提案の受け皿（下向きの矢印と受け皿）。viewBox 12×18。
  case tray
  /// 外へ開く（右上向きの矢印）。viewBox 9×9。
  case openOut
  /// 左向きの矢印。viewBox 10×8。
  case arrowLeft
  /// 右向きの矢印（親 CLI 切替の境界線）。viewBox 10×8。
  case arrowRight
  /// 上向きの矢印（スキル上書きインジケータ）。viewBox 8×10。
  case arrowUp
  /// 下向きの矢印（優先順の並べ替え）。viewBox 8×10。
  case arrowDown
  /// 警告（三角＋感嘆符）。viewBox 12×12。
  case warning
  /// エラー（円＋斜めの十字）。viewBox 12×12。
  case errorCircle
  /// 足す（十字）。viewBox 12×12。
  case plus
  /// ブランチ（3 つの輪と枝）。viewBox 16×16。
  case branch
  /// 端末（プロンプトとカーソル）。viewBox 16×16。
  case terminal
  /// 一覧（長さ違いの 3 本線）。viewBox 16×16。
  case list
  /// リモートのブランチ（上下逆向きの 2 本の矢印）。viewBox 16×16。
  case remote
  /// Issue（輪と中心の点）。viewBox 16×16。
  case issue
  /// プルリクエスト（3 つの輪と、戻る矢印の枝）。viewBox 16×16。
  case pullRequest
  /// 掃除（ごみ箱）。viewBox 16×16。
  case trash
  /// リポジトリ（綴じた本）。viewBox 16×16。
  case repository
  /// フォルダ（つまみ付きの角丸の箱）。viewBox 16×16。
  case folder
  /// 左向きのシェブロン（複数問い合わせの戻る操作）。viewBox 12×12。
  case chevronLeft
  /// 右向きのシェブロン（折りたたみ閉・パンくず区切り）。viewBox 12×12。
  case chevronRight
  /// 下向きのシェブロン（折りたたみ開）。viewBox 12×12。
  case chevronDown
  /// 設定（歯車）。viewBox 16×16。
  case gear
  /// 履歴（戻る矢印の円弧と時計の針）。viewBox 16×16。
  case history
  /// 検索（虫眼鏡）。viewBox 12×12。
  case search
  /// 更新（矢印付きの円弧）。viewBox 12×12。
  case refresh
  /// コピー（重なった 2 枚の紙）。viewBox 16×16。
  case copy

  fileprivate var box: CGSize {
    switch self {
    case .success, .failure, .paused: CGSize(width: 10, height: 10)
    case .bandFailure: CGSize(width: 8, height: 12)
    case .tray: CGSize(width: 12, height: 18)
    case .openOut: CGSize(width: 9, height: 9)
    case .arrowLeft, .arrowRight: CGSize(width: 10, height: 8)
    case .arrowUp, .arrowDown: CGSize(width: 8, height: 10)
    case .warning, .errorCircle, .plus, .chevronLeft, .chevronRight, .chevronDown, .search,
      .refresh:
      CGSize(width: 12, height: 12)
    case .branch, .terminal, .list, .remote, .issue, .pullRequest, .trash, .repository, .folder,
      .gear, .history, .copy:
      CGSize(width: 16, height: 16)
    }
  }

  fileprivate var lineWidth: CGFloat {
    switch self {
    case .success, .failure, .paused, .bandFailure: 1.6
    case .tray, .search: 1.3
    case .warning, .errorCircle: 1.25
    case .openOut, .arrowLeft, .arrowRight, .arrowUp, .arrowDown: 1.2
    case .refresh: 1.1
    case .plus, .branch, .terminal, .issue: 1.5
    case .list, .remote, .pullRequest, .trash, .repository, .folder, .chevronLeft, .chevronRight,
      .chevronDown, .gear, .history, .copy:
      1.4
    }
  }

  /// viewBox の座標の折れ線（どれも塗らない線）。
  fileprivate var strokes: [[CGPoint]] {
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    switch self {
    case .success: return [[p(2, 5.2), p(4.2, 7.4), p(8, 2.8)]]
    case .failure: return [[p(2.6, 2.6), p(7.4, 7.4)], [p(7.4, 2.6), p(2.6, 7.4)]]
    case .paused: return [[p(3.5, 2.4), p(3.5, 7.6)], [p(6.5, 2.4), p(6.5, 7.6)]]
    case .bandFailure: return [[p(1.6, 3.6), p(6.4, 8.4)], [p(6.4, 3.6), p(1.6, 8.4)]]
    case .tray:
      return [
        [p(6, 4), p(6, 9)], [p(3.5, 6.8), p(6, 9.3), p(8.5, 6.8)],
        [p(1.5, 10), p(1.5, 13.5), p(10.5, 13.5), p(10.5, 10)],
      ]
    case .openOut: return [[p(2.5, 6.5), p(6.5, 2.5)], [p(3.3, 2.5), p(6.5, 2.5), p(6.5, 5.7)]]
    case .arrowLeft: return [[p(9, 4), p(1, 4)], [p(4, 1), p(1, 4), p(4, 7)]]
    case .arrowRight: return [[p(1, 4), p(9, 4)], [p(6, 1), p(9, 4), p(6, 7)]]
    case .arrowUp: return [[p(4, 9), p(4, 1)], [p(1, 4), p(4, 1), p(7, 4)]]
    case .arrowDown: return [[p(4, 1), p(4, 9)], [p(1, 6), p(4, 9), p(7, 6)]]
    case .plus: return [[p(6, 2.2), p(6, 9.8)], [p(2.2, 6), p(9.8, 6)]]
    case .terminal:
      return [[p(3.5, 5.5), p(6.5, 8), p(3.5, 10.5)], [p(8.5, 10.5), p(12.5, 10.5)]]
    case .list:
      return [[p(2.5, 4), p(13.5, 4)], [p(2.5, 8), p(13.5, 8)], [p(2.5, 12), p(9.5, 12)]]
    case .remote:
      return [
        [p(5, 13), p(5, 3)], [p(2.8, 5.2), p(5, 3), p(7.2, 5.2)],
        [p(11, 3), p(11, 13)], [p(8.8, 10.8), p(11, 13), p(13.2, 10.8)],
      ]
    case .trash:
      return [
        [p(3, 4.5), p(13, 4.5)], [p(6, 4.5), p(6, 3), p(10, 3), p(10, 4.5)],
        [p(4.5, 4.5), p(5.2, 13), p(10.8, 13), p(11.5, 4.5)],
      ]
    case .repository:
      return [
        [p(3.5, 2.5), p(12.5, 2.5), p(12.5, 13.5), p(3.5, 13.5), p(3.5, 2.5)],
        [p(3.5, 10.5), p(12.5, 10.5)],
      ]
    case .chevronLeft:
      return [[p(7.5, 2.5), p(4, 6), p(7.5, 9.5)]]
    case .chevronRight:
      return [[p(4.5, 2.5), p(8, 6), p(4.5, 9.5)]]
    case .chevronDown:
      return [[p(2.5, 4.5), p(6, 8), p(9.5, 4.5)]]
    case .warning, .errorCircle, .branch, .issue, .pullRequest, .folder, .gear, .history, .search,
      .refresh, .copy:
      return []
    }
  }

  /// viewBox の座標を `k` 倍したパスと、その線の描き方。
  fileprivate func stroke(scale k: CGFloat) -> (path: Path, style: StrokeStyle) {
    var path = Path()
    switch self {
    case .warning:
      path.move(to: CGPoint(x: 6 * k, y: 1.5 * k))
      path.addLine(to: CGPoint(x: 10.8 * k, y: 10.2 * k))
      path.addLine(to: CGPoint(x: 1.2 * k, y: 10.2 * k))
      path.closeSubpath()
      path.move(to: CGPoint(x: 6 * k, y: 4.7 * k))
      path.addLine(to: CGPoint(x: 6 * k, y: 7.1 * k))
      path.move(to: CGPoint(x: 6 * k, y: 8.7 * k))
      path.addLine(to: CGPoint(x: 6 * k, y: 8.75 * k))
    case .errorCircle:
      path.addEllipse(in: CGRect(x: 1.2 * k, y: 1.2 * k, width: 9.6 * k, height: 9.6 * k))
      path.move(to: CGPoint(x: 4.1 * k, y: 4.1 * k))
      path.addLine(to: CGPoint(x: 7.9 * k, y: 7.9 * k))
      path.move(to: CGPoint(x: 7.9 * k, y: 4.1 * k))
      path.addLine(to: CGPoint(x: 4.1 * k, y: 7.9 * k))
    case .branch:
      for (x, y) in [(4.5, 3.5), (4.5, 12.5), (11.5, 5.5)] as [(CGFloat, CGFloat)] {
        path.addEllipse(
          in: CGRect(x: (x - 1.75) * k, y: (y - 1.75) * k, width: 3.5 * k, height: 3.5 * k))
      }
      path.move(to: CGPoint(x: 4.5 * k, y: 5.25 * k))
      path.addLine(to: CGPoint(x: 4.5 * k, y: 10.75 * k))
      path.move(to: CGPoint(x: 11.5 * k, y: 7.25 * k))
      path.addCurve(
        to: CGPoint(x: 4.5 * k, y: 10.5 * k), control1: CGPoint(x: 11.5 * k, y: 9.75 * k),
        control2: CGPoint(x: 9.5 * k, y: 10.5 * k))
    case .issue:
      path.addEllipse(in: CGRect(x: 2.5 * k, y: 2.5 * k, width: 11 * k, height: 11 * k))
      // 中心の点（半径 1.45 の塗り）は、半径 0.7 の輪を線幅 1.5 で描いて塗りにする。
      path.addEllipse(in: CGRect(x: 7.3 * k, y: 7.3 * k, width: 1.4 * k, height: 1.4 * k))
    case .pullRequest:
      Self.addPullRequest(to: &path, scale: k)
    case .folder:
      Self.addFolder(to: &path, scale: k)
    case .gear:
      path = Self.gearPath(scale: k)
    case .history:
      Self.addHistory(to: &path, scale: k)
    case .search:
      Self.addSearch(to: &path, scale: k)
    case .refresh:
      Self.addRefresh(to: &path, scale: k)
    case .copy:
      Self.addCopy(to: &path, scale: k)
    default:
      for line in strokes {
        guard let first = line.first else { continue }
        path.move(to: CGPoint(x: first.x * k, y: first.y * k))
        for point in line.dropFirst() { path.addLine(to: CGPoint(x: point.x * k, y: point.y * k)) }
      }
    }
    return (path, StrokeStyle(lineWidth: lineWidth * k, lineCap: .round, lineJoin: .round))
  }

  private static func addPullRequest(to path: inout Path, scale k: CGFloat) {
    for (x, y) in [(4.5, 3.5), (4.5, 12.5), (11.5, 12.5)] as [(CGFloat, CGFloat)] {
      path.addEllipse(
        in: CGRect(x: (x - 1.6) * k, y: (y - 1.6) * k, width: 3.2 * k, height: 3.2 * k))
    }
    path.move(to: CGPoint(x: 4.5 * k, y: 5.1 * k))
    path.addLine(to: CGPoint(x: 4.5 * k, y: 10.9 * k))
    path.move(to: CGPoint(x: 11.5 * k, y: 10.9 * k))
    path.addLine(to: CGPoint(x: 11.5 * k, y: 6.2 * k))
    path.addCurve(
      to: CGPoint(x: 9 * k, y: 3.8 * k), control1: CGPoint(x: 11.5 * k, y: 4.7 * k),
      control2: CGPoint(x: 10.6 * k, y: 3.8 * k))
    path.addLine(to: CGPoint(x: 8 * k, y: 3.8 * k))
    path.move(to: CGPoint(x: 9.4 * k, y: 2.3 * k))
    path.addLine(to: CGPoint(x: 7.8 * k, y: 3.8 * k))
    path.addLine(to: CGPoint(x: 9.4 * k, y: 5.3 * k))
  }

  /// 左上につまみを持つ角丸の箱（角は半径 1.3 相当の 2 次曲線）。
  private static func addFolder(to path: inout Path, scale k: CGFloat) {
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    path.move(to: p(2.2, 4.5))
    path.addQuadCurve(to: p(3.5, 3.2), control: p(2.2, 3.2))
    path.addLine(to: p(6.1, 3.2))
    path.addLine(to: p(7.4, 4.5))
    path.addLine(to: p(12.5, 4.5))
    path.addQuadCurve(to: p(13.8, 5.8), control: p(13.8, 4.5))
    path.addLine(to: p(13.8, 11.8))
    path.addQuadCurve(to: p(12.5, 13.1), control: p(13.8, 13.1))
    path.addLine(to: p(3.5, 13.1))
    path.addQuadCurve(to: p(2.2, 11.8), control: p(2.2, 13.1))
    path.closeSubpath()
  }

  private static func addSearch(to path: inout Path, scale k: CGFloat) {
    path.addEllipse(in: CGRect(x: 1.8 * k, y: 1.8 * k, width: 6.8 * k, height: 6.8 * k))
    path.move(to: CGPoint(x: 7.7 * k, y: 7.7 * k))
    path.addLine(to: CGPoint(x: 10.3 * k, y: 10.3 * k))
  }

  private static func addRefresh(to path: inout Path, scale k: CGFloat) {
    path.addArc(
      center: CGPoint(x: 6 * k, y: 6 * k), radius: 3.75 * k,
      startAngle: .degrees(0), endAngle: .degrees(317.4), clockwise: false)
    path.move(to: CGPoint(x: 9.75 * k, y: 2.4 * k))
    path.addLine(to: CGPoint(x: 9.75 * k, y: 4.2 * k))
    path.addLine(to: CGPoint(x: 7.95 * k, y: 4.2 * k))
  }

  private static func addCopy(to path: inout Path, scale k: CGFloat) {
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    path.addRoundedRect(
      in: CGRect(x: 5.5 * k, y: 5.5 * k, width: 8 * k, height: 8 * k),
      cornerSize: CGSize(width: 1.5 * k, height: 1.5 * k))
    path.move(to: p(10.5, 5.5))
    path.addLine(to: p(10.5, 3.5))
    path.addQuadCurve(to: p(9.5, 2.5), control: p(10.5, 2.5))
    path.addLine(to: p(3.5, 2.5))
    path.addQuadCurve(to: p(2.5, 3.5), control: p(2.5, 2.5))
    path.addLine(to: p(2.5, 9.5))
    path.addQuadCurve(to: p(3.5, 10.5), control: p(2.5, 10.5))
    path.addLine(to: p(5.5, 10.5))
  }

  private static func gearPath(scale k: CGFloat) -> Path {
    var path = Path()
    path.addEllipse(in: CGRect(x: 5.8 * k, y: 5.8 * k, width: 4.4 * k, height: 4.4 * k))
    path.addEllipse(in: CGRect(x: 3.3 * k, y: 3.3 * k, width: 9.4 * k, height: 9.4 * k))
    let spokes: [(CGPoint, CGPoint)] = [
      (CGPoint(x: 8, y: 3.3), CGPoint(x: 8, y: 1.3)),
      (CGPoint(x: 8, y: 12.7), CGPoint(x: 8, y: 14.7)),
      (CGPoint(x: 3.3, y: 8), CGPoint(x: 1.3, y: 8)),
      (CGPoint(x: 12.7, y: 8), CGPoint(x: 14.7, y: 8)),
      (CGPoint(x: 4.68, y: 4.68), CGPoint(x: 3.26, y: 3.26)),
      (CGPoint(x: 11.32, y: 4.68), CGPoint(x: 12.74, y: 3.26)),
      (CGPoint(x: 4.68, y: 11.32), CGPoint(x: 3.26, y: 12.74)),
      (CGPoint(x: 11.32, y: 11.32), CGPoint(x: 12.74, y: 12.74)),
    ]
    for (start, end) in spokes {
      path.move(to: CGPoint(x: start.x * k, y: start.y * k))
      path.addLine(to: CGPoint(x: end.x * k, y: end.y * k))
    }
    return path
  }

  private static func addHistory(to path: inout Path, scale k: CGFloat) {
    path.addArc(
      center: CGPoint(x: 8.068 * k, y: 7.737 * k), radius: 5.4 * k,
      startAngle: .degrees(-154.36), endAngle: .degrees(159.81), clockwise: false)
    path.move(to: CGPoint(x: 2.6 * k, y: 2.7 * k))
    path.addLine(to: CGPoint(x: 2.6 * k, y: 5.6 * k))
    path.addLine(to: CGPoint(x: 5.5 * k, y: 5.6 * k))
    path.move(to: CGPoint(x: 8.1 * k, y: 5.2 * k))
    path.addLine(to: CGPoint(x: 8.1 * k, y: 8.2 * k))
    path.addLine(to: CGPoint(x: 10.3 * k, y: 9.4 * k))
  }

  /// 文の中に置く印。文の 1 字として並ぶので、文の色に染まり、幅に収まらなければ文の末尾と一緒に省かれる。`font` の大文字の
  /// 高さの中ほどに揃える。
  func inline(_ font: NSFont) -> Text {
    let box = self.box
    let image = NSImage(size: box, flipped: true) { _ in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      let (path, style) = stroke(scale: 1)
      context.addPath(path.strokedPath(style).cgPath)
      context.setFillColor(NSColor.black.cgColor)
      context.fillPath()
      return true
    }
    image.isTemplate = true
    return Text(Image(nsImage: image).renderingMode(.template))
      .baselineOffset((font.capHeight - box.height) / 2)
  }
}

/// 印 1 つ。`width` は描く幅（高さは viewBox の比で決まる）。
struct MarkGlyph: View {
  let kind: MarkGlyphKind
  var width: CGFloat?
  let color: Color

  var body: some View {
    let box = kind.box
    let k = (width ?? box.width) / box.width
    Canvas { context, _ in
      let (path, style) = kind.stroke(scale: k)
      context.stroke(path, with: .color(color), style: style)
    }
    .frame(width: box.width * k, height: box.height * k)
    .accessibilityHidden(true)
  }
}

/// 地図のノードの点。普段は強調色の輪、最新の回が失敗なら赤の輪に斜めの十字、行き先は塗った点、走っている間は
/// 点の代わりに回る輪、ノード自身を止めていれば沈んだ色の輪に停止の 2 本線（一覧の行の停止と同じ色と印）。
struct MapNodeGlyph: View {
  enum Look: Equatable {
    case idle
    case failed
    case running
    case destination
    case paused
  }

  let look: Look

  var body: some View {
    switch look {
    case .idle:
      Circle().strokeBorder(Color.theme.accentPrimary, lineWidth: 1.5)
        .frame(width: 9, height: 9)
    case .destination:
      Circle().fill(Color.theme.accentPrimary).frame(width: 9, height: 9)
    case .failed:
      Canvas { context, _ in
        let ring = Path(ellipseIn: CGRect(x: 1, y: 1, width: 9, height: 9))
        context.stroke(ring, with: .color(Color.theme.danger), lineWidth: 1.5)
        var cross = Path()
        cross.move(to: CGPoint(x: 3.8, y: 3.8))
        cross.addLine(to: CGPoint(x: 7.2, y: 7.2))
        cross.move(to: CGPoint(x: 7.2, y: 3.8))
        cross.addLine(to: CGPoint(x: 3.8, y: 7.2))
        context.stroke(
          cross, with: .color(Color.theme.danger),
          style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
      }
      .frame(width: 11, height: 11)
    case .running:
      StatusGlyphView(kind: .working, size: 11)
    case .paused:
      Canvas { context, _ in
        let ring = Path(ellipseIn: CGRect(x: 1, y: 1, width: 9, height: 9))
        context.stroke(ring, with: .color(Color.theme.textMuted), lineWidth: 1.5)
        var bars = Path()
        for x in [4.4, 6.6] {
          bars.move(to: CGPoint(x: x, y: 3.9))
          bars.addLine(to: CGPoint(x: x, y: 7.1))
        }
        context.stroke(
          bars, with: .color(Color.theme.textMuted),
          style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
      }
      .frame(width: 11, height: 11)
    }
  }
}
