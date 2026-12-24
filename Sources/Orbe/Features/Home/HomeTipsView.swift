import SwiftUI

/// Home の下端の tips。見えていて手を止めている間だけ、一定の間隔で次の 1 本に替える。
struct HomeTipsView: View {
  let home: HomeScreenModel
  let composer: HarnessComposerModel

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovering = false

  private var advances: Bool {
    home.isShown && !hovering && !reduceMotion && composer.draft.isEmpty && !composer.isComposing
  }

  var body: some View {
    ZStack {
      HomeTipLine(tip: home.tip)
        .onHover { hovering = $0 }
        .id(home.tip)
        .transition(.asymmetric(insertion: .opacity, removal: .identity))
    }
    .homeTipsPlacement()
    .task(id: advances) {
      guard advances else { return }
      let (p1, p2) = Theme.Motion.easing
      while (try? await Task.sleep(for: .seconds(Theme.Motion.homeTipInterval))) != nil {
        withAnimation(
          .timingCurve(p1.x, p1.y, p2.x, p2.y, duration: Theme.Motion.homeTipFade)
        ) { home.showNextTip() }
      }
    }
  }
}

extension View {
  /// 画面の下端の中央に置くための余白。
  func homeTipsPlacement() -> some View {
    frame(maxWidth: Theme.Layout.homeTipsMaxWidth, minHeight: Theme.Layout.homeTipsMinHeight)
      .padding(.horizontal, Theme.Layout.homeTipsMarginX)
      .padding(.bottom, Theme.Layout.homeTipsBottomGap)
  }
}

/// tip 1 本（札と、キーを枠付きで挟んだ文）。1 行に収まらない幅では、キーの前後で折り返す。
struct HomeTipLine: View {
  let tip: HomeTip

  @Environment(\.localization) private var localization

  var body: some View {
    HStack(spacing: Theme.Layout.homeTipsGap) {
      label
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 0) { sentence }
        WrapLayout(spacing: 0, lineSpacing: Theme.Layout.homeTipsLineGap) { sentence }
      }
      .font(Font.theme.homeTip)
      .foregroundStyle(Color.theme.textSecondary)
    }
    .padding(.horizontal, Theme.Layout.homeTipsPadX)
    .padding(.vertical, Theme.Layout.homeTipsPadY)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  private var label: some View {
    HStack(spacing: Theme.Layout.homeTipStarGap) {
      if tip.isRare {
        RareTipStar()
          .frame(width: Theme.Layout.homeTipStar, height: Theme.Layout.homeTipStar)
          .accessibilityHidden(true)
      }
      Text(localization.string(tip.isRare ? .homeTipRareLabel : .homeTipLabel))
        .font(Font.theme.homeTipLabel)
        .fixedSize()
    }
    .foregroundStyle(tip.isRare ? Color.theme.accentBright : Color.theme.homeTipLabel)
  }

  @ViewBuilder private var sentence: some View {
    let parts = localization.string(tip.text).components(separatedBy: "%@")
    Text(verbatim: parts[0])
    if let key = tip.key, parts.count > 1 {
      // 単語の間の空白はキーに付け、折り返した行の頭に残さない。
      let rest = parts[1].drop(while: \.isWhitespace)
      HStack(spacing: 0) {
        keyCap(name(of: key))
        Text(verbatim: String(parts[1][..<rest.startIndex]))
      }
      Text(verbatim: String(rest))
    }
  }

  private func keyCap(_ name: String) -> some View {
    Text(verbatim: name)
      .font(Font.theme.homeTipKey)
      .foregroundStyle(Color.theme.textPrimary)
      .fixedSize()
      .padding(.horizontal, Theme.Layout.homeTipKeyPadX + Theme.Stroke.hairline)
      .padding(.vertical, Theme.Layout.homeTipKeyPadY + Theme.Stroke.hairline)
      .background {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.sm)
        shape.fill(Color.theme.homeTipKeyBg)
        shape.strokeBorder(Color.theme.tabDivider, lineWidth: Theme.Stroke.hairline)
      }
      .padding(.leading, Theme.Layout.homeTipKeyLeadGap)
      .padding(.trailing, Theme.Layout.homeTipKeyTrailGap)
  }

  private func name(of key: HomeTip.Key) -> String {
    switch key {
    case .action(let action): HelpCatalog.key(for: action)
    case .literal(let name): name
    case .localized(let name): localization.string(name)
    }
  }
}

/// レア tip の札の、四方に尖った星。
private struct RareTipStar: Shape {
  func path(in rect: CGRect) -> Path {
    let k = rect.width / 10
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
      CGPoint(x: rect.minX + x * k, y: rect.minY + y * k)
    }
    var path = Path()
    path.move(to: p(5, 0))
    path.addCurve(to: p(10, 5), control1: p(5.4, 3), control2: p(7, 4.6))
    path.addCurve(to: p(5, 10), control1: p(7, 5.4), control2: p(5.4, 7))
    path.addCurve(to: p(0, 5), control1: p(4.6, 7), control2: p(3, 5.4))
    path.addCurve(to: p(5, 0), control1: p(3, 4.6), control2: p(4.6, 3))
    path.closeSubpath()
    return path
  }
}
