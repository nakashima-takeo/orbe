import SwiftUI

struct StatusGlyph: View {
  enum Kind {
    case waiting, done, working, idle
  }

  let kind: Kind
  let size: CGFloat

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var scale: CGFloat { size / 10 }

  var body: some View {
    drawing
      .frame(width: size, height: size)
      .accessibilityElement()
      .accessibilityLabel(label)
  }

  @ViewBuilder private var drawing: some View {
    switch kind {
    case .waiting: scaled(Self.bubble).fill(Palette.waiting)
    case .done:
      ZStack {
        RoundedRectangle(cornerRadius: 1.5 * scale).fill(Palette.done).padding(scale)
        scaled(Self.check).stroke(Palette.doneCheck, style: line(1.3))
      }
    case .working:
      TimelineView(.animation(paused: reduceMotion)) { context in
        let turn = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate / 1.1
        scaled(Self.ring)
          .stroke(
            Palette.working,
            style: StrokeStyle(
              lineWidth: 1.4 * scale, lineCap: .round, dash: [6 * scale, 16 * scale])
          )
          .rotationEffect(.degrees(turn.truncatingRemainder(dividingBy: 1) * 360))
      }
    case .idle:
      ZStack {
        ForEach(Self.sleep.indices, id: \.self) { index in
          scaled(Self.sleep[index].path)
            .stroke(Palette.idle, style: line(Self.sleep[index].width))
        }
      }
    }
  }

  private var label: String {
    switch kind {
    case .waiting: "入力待ち"
    case .done: "完了"
    case .working: "実行中"
    case .idle: "アイドル"
    }
  }

  private func scaled(_ path: Path) -> Path {
    path.applying(CGAffineTransform(scaleX: scale, y: scale))
  }

  private func line(_ width: CGFloat) -> StrokeStyle {
    StrokeStyle(lineWidth: width * scale, lineCap: .round, lineJoin: .round)
  }
}

extension StatusGlyph {
  private static let ring = Path(ellipseIn: CGRect(x: 1.5, y: 1.5, width: 7, height: 7))

  private static let check = Path(lines: [[(2.8, 5.2), (4.4, 6.8), (7.4, 3.4)]])

  private static let bubble = Path { path in
    path.move(to: CGPoint(x: 1.4, y: 2))
    path.addArc(
      tangent1End: CGPoint(x: 9.6, y: 2), tangent2End: CGPoint(x: 9.6, y: 7), radius: 1)
    path.addArc(
      tangent1End: CGPoint(x: 9.6, y: 7), tangent2End: CGPoint(x: 0.4, y: 7), radius: 1)
    path.addLine(to: CGPoint(x: 4.6, y: 7))
    path.addLine(to: CGPoint(x: 3, y: 8.8))
    path.addLine(to: CGPoint(x: 3, y: 7))
    path.addArc(
      tangent1End: CGPoint(x: 0.4, y: 7), tangent2End: CGPoint(x: 0.4, y: 2), radius: 1)
    path.addArc(
      tangent1End: CGPoint(x: 0.4, y: 2), tangent2End: CGPoint(x: 9.6, y: 2), radius: 1)
    path.closeSubpath()
  }

  private static let sleep: [(path: Path, width: CGFloat)] = [
    (Path(lines: [[(0.8, 4.6), (4.2, 4.6), (0.8, 8.4), (4.2, 8.4)]]), 1.1),
    (Path(lines: [[(5, 2.4), (7.4, 2.4), (5, 5.2), (7.4, 5.2)]]), 0.9),
    (Path(lines: [[(7.9, 0.6), (9.6, 0.6), (7.9, 2.6), (9.6, 2.6)]]), 0.75),
  ]
}

extension Mac.AgentState {
  var glyph: StatusGlyph.Kind {
    switch self {
    case .waiting: .waiting
    case .done: .done
    case .working: .working
    case .idle: .idle
    }
  }
}

extension Path {
  init(lines: [[(CGFloat, CGFloat)]]) {
    self.init()
    for line in lines { addLines(line.map { CGPoint(x: $0.0, y: $0.1) }) }
  }

  init(polygon: [(CGFloat, CGFloat)]) {
    self.init(lines: [polygon])
    closeSubpath()
  }
}
