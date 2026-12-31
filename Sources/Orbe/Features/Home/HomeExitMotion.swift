import SwiftUI

struct HomeExitMotion: Equatable {
  static let settled = HomeExitMotion(elapsed: Theme.Motion.homeExit)

  let elapsed: Double
  var inputScroll: HomeInputScroll?

  var cardRemaining: Double {
    1 - Self.curve.value(at: progress(over: Theme.Motion.homeCardSlide))
  }

  var textRemaining: Double {
    1
      - Self.curve.value(
        at: progress(after: Theme.Motion.homeTextRiseDelay, over: Theme.Motion.homeTextRise))
  }

  var userTurnSurfaceOpacity: Double { 1 - textRemaining }

  var liveRowOpacity: Double {
    progress(after: Theme.Motion.homeLiveRowDelay, over: Theme.Motion.homeLiveRowFade)
  }

  var backdropOpacity: Double { 1 - progress(over: Theme.Motion.homeBackdropFade) }

  private static let curve = UnitCurve.bezier(
    startControlPoint: UnitPoint(x: Theme.Motion.easing.p1.x, y: Theme.Motion.easing.p1.y),
    endControlPoint: UnitPoint(x: Theme.Motion.easing.p2.x, y: Theme.Motion.easing.p2.y))

  private func progress(after delay: Double = 0, over duration: Double) -> Double {
    min(1, max(0, (elapsed - delay) / duration))
  }
}

extension EnvironmentValues {
  @Entry var homeExitMotion = HomeExitMotion.settled
}

extension View {
  func homeExitMotion(_ part: HomeExitPart, of home: HomeScreenModel?) -> some View {
    modifier(HomeExitEffect(home: home, part: part))
  }
}

enum HomeExitPart {
  case composer
  case stream

  static let userTextTop = Theme.Layout.harnessStreamPadTop + Theme.Layout.harnessUserCardPadY

  func distance(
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
      let lead = (lineHeight - font.ascender + font.descender) / 2
      let input = CGPoint(
        x: card.minX + border + Layout.harnessComposerInputPadX,
        y: card.minY + border + Layout.harnessComposerInputPadTop + lead)
      let column = place.insetBy(
        dx: max(0, place.width - Layout.harnessStreamMaxWidth) / 2 + Layout.harnessStreamPadX, dy: 0
      )
      let (turnFont, turnLineHeight) = textMetrics.userTurnTypography
      let turnLead = (turnLineHeight - turnFont.ascender + turnFont.descender) / 2
      let turn = CGPoint(
        x: column.minX + HarnessUserTurnCardView.textInset(textMetrics),
        y: column.minY + Self.userTextTop + turnLead)
      return CGSize(width: input.x - turn.x, height: input.y - turn.y)
    }
  }
}

private struct HomeExitEffect: ViewModifier {
  let home: HomeScreenModel?
  let part: HomeExitPart

  @Environment(\.harnessTextZoom) private var textZoom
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
  let origin: HomeExitOrigin?
  let part: HomeExitPart
  let textMetrics: HarnessTextMetrics

  nonisolated var animatableData: Double {
    get { elapsed }
    set { elapsed = newValue }
  }

  func body(content: Content) -> some View {
    let motion =
      origin.map { HomeExitMotion(elapsed: elapsed, inputScroll: $0.inputScroll) } ?? .settled
    let (card, part, textMetrics) = (origin?.card, part, textMetrics)
    let remaining = part == .composer ? motion.cardRemaining : motion.textRemaining
    content
      .environment(\.homeExitMotion, motion)
      .visualEffect { content, proxy in
        let distance = card.map {
          part.distance(
            from: $0, to: proxy.frame(in: .harnessScreen), textMetrics: textMetrics)
        }
        return content.offset(
          x: (distance?.width ?? 0) * remaining, y: (distance?.height ?? 0) * remaining)
      }
      .transaction { $0.animation = nil }
  }
}
