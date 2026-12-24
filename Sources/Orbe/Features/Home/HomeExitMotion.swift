import SwiftUI

/// Home から会話の画面へ移る動きの、ある時点の姿。配置は移った後のものを先に確定し、各部をここの割合だけ
/// Home での位置へ戻して描く。
struct HomeExitMotion: Equatable {
  /// 動き終えた姿。
  static let settled = HomeExitMotion(elapsed: Theme.Motion.homeExit)

  /// 送ってからの秒数。
  let elapsed: Double

  var cardRemaining: Double {
    1 - Self.curve.value(at: progress(over: Theme.Motion.homeCardSlide))
  }

  var textRemaining: Double {
    1
      - Self.curve.value(
        at: progress(after: Theme.Motion.homeTextRiseDelay, over: Theme.Motion.homeTextRise))
  }

  /// 発言カードの、文のほかの部分（地・枠・先頭の印）。
  var userTurnSurfaceOpacity: Double { 1 - textRemaining }

  var liveRowOpacity: Double {
    progress(after: Theme.Motion.homeLiveRowDelay, over: Theme.Motion.homeLiveRowFade)
  }

  /// 印・光・tips。
  var backdropOpacity: Double { 1 - progress(over: Theme.Motion.homeBackdropFade) }

  private static let curve = UnitCurve.bezier(
    startControlPoint: UnitPoint(x: Theme.Motion.easing.p1.x, y: Theme.Motion.easing.p1.y),
    endControlPoint: UnitPoint(x: Theme.Motion.easing.p2.x, y: Theme.Motion.easing.p2.y))

  private func progress(after delay: Double = 0, over duration: Double) -> Double {
    min(1, max(0, (elapsed - delay) / duration))
  }
}

extension EnvironmentValues {
  /// 会話の画面の部品が読む動きの姿。Home から移る間のほかは常に `.settled`。
  @Entry var homeExitMotion = HomeExitMotion.settled
}

extension View {
  /// Home から移る間だけ動かす。モディファイアは階層に残り続けるので、移り終えても適用先を作り直さない。
  func homeExitMotion(_ part: HomeExitPart, of home: HomeScreenModel?) -> some View {
    modifier(HomeExitEffect(home: home, part: part))
  }
}

enum HomeExitPart {
  /// 入力カード。
  case composer
  /// ストリームの領域。先頭の発言の文を、入力欄の文の位置から動かす。
  case stream

  /// 今の位置から Home での位置までのずれ。`card` は Home での入力カードの外枠、`place` は適用先の今の矩形、
  /// `textMetrics` は入力欄と発言の文字の倍率。
  fileprivate func distance(
    from card: CGRect, to place: CGRect, textMetrics: HarnessTextMetrics
  ) -> CGSize {
    typealias Layout = Theme.Layout
    switch self {
    case .composer:
      return CGSize(
        width: 0, height: card.minY - place.minY - Layout.harnessComposerOuterPadTop)
    case .stream:
      let border = Theme.Stroke.hairline
      let font = textMetrics.nsFont(Theme.Typography.harnessComposerInput)
      let lineHeight = textMetrics.rowHeight(Layout.harnessComposerInputLineHeight)
      // 入力欄の行は字より高く、字は行の中ほどに載る。発言の文は行の上端から始まる。
      let lead = (lineHeight - font.ascender + font.descender) / 2
      let input = CGPoint(
        x: card.minX + border + Layout.harnessComposerInputPadX,
        y: card.minY + border + Layout.harnessComposerInputPadTop + lead)
      let column = place.insetBy(
        dx: max(0, place.width - Layout.harnessStreamMaxWidth) / 2 + Layout.harnessStreamPadX, dy: 0
      )
      let turn = CGPoint(
        x: column.minX + HarnessUserTurnCardView.textInset(textMetrics),
        y: column.minY + Layout.harnessStreamPadTop + Layout.harnessUserCardPadY)
      return CGSize(width: input.x - turn.x, height: input.y - turn.y)
    }
  }
}

private struct HomeExitEffect: ViewModifier {
  let home: HomeScreenModel?
  let part: HomeExitPart

  @Environment(\.harnessTextZoom) private var textZoom
  /// ストリームの領域は送信で初めて現れ、動かす元の姿を持たない。1 度描くまでは起点に置く。
  @State private var hasAppeared = false

  func body(content: Content) -> some View {
    let held = home?.heldExitElapsed
    let origin = home?.exitOrigin
    let isMoving = origin != nil && held == nil
    let isAtStart = home?.isPresented == true || (isMoving && !hasAppeared)
    let elapsed = isAtStart ? 0 : held ?? Theme.Motion.homeExit
    content.animation(isMoving ? .linear(duration: Theme.Motion.homeExit) : nil) {
      $0.modifier(
        HomeExitFrame(
          elapsed: elapsed, origin: origin, part: part,
          textMetrics: textZoom?.metrics ?? .standard))
    }
    .onAppear { hasAppeared = true }
  }
}

private struct HomeExitFrame: ViewModifier, Animatable {
  var elapsed: Double
  /// 移る間だけある。打ち切った後も `elapsed` の補間は続くので、無ければ `elapsed` によらず動き終えた姿にする。
  let origin: CGRect?
  let part: HomeExitPart
  let textMetrics: HarnessTextMetrics

  nonisolated var animatableData: Double {
    get { elapsed }
    set { elapsed = newValue }
  }

  func body(content: Content) -> some View {
    let motion = origin == nil ? .settled : HomeExitMotion(elapsed: elapsed)
    let (origin, part, textMetrics) = (origin, part, textMetrics)
    let remaining = part == .composer ? motion.cardRemaining : motion.textRemaining
    content
      .environment(\.homeExitMotion, motion)
      .visualEffect { content, proxy in
        let distance = origin.map {
          part.distance(
            from: $0, to: proxy.frame(in: .harnessScreen), textMetrics: textMetrics)
        }
        return content.offset(
          x: (distance?.width ?? 0) * remaining, y: (distance?.height ?? 0) * remaining)
      }
      .transaction { $0.animation = nil }
  }
}
