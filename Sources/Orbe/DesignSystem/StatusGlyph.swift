import SwiftUI

enum StatusGlyphShape {
  static func workingRing(size: CGFloat) -> Path {
    circle(cx: 5, cy: 5, r: 3.5, size: size)
  }

  private static func circle(cx: CGFloat, cy: CGFloat, r: CGFloat, size: CGFloat) -> Path {
    let k = size / 10
    let d = 2 * r * k
    return Path(ellipseIn: CGRect(x: (cx - r) * k, y: (cy - r) * k, width: d, height: d))
  }

  static func doneSquare(size: CGFloat) -> Path {
    let k = size / 10
    return Path(
      roundedRect: CGRect(x: 1 * k, y: 1 * k, width: 8 * k, height: 8 * k), cornerRadius: 1.5 * k)
  }

  static func doneCheck(size: CGFloat) -> Path {
    let k = size / 10
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(2.8, 5.2))
    path.addLine(to: p(4.4, 6.8))
    path.addLine(to: p(7.4, 3.4))
    return path
  }

  static func bubble(size: CGFloat) -> Path {
    let k = size / 10
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    let r = 1 * k
    var path = Path()
    path.move(to: p(1.4, 2))
    path.addArc(tangent1End: p(9.6, 2), tangent2End: p(9.6, 7), radius: r)
    path.addArc(tangent1End: p(9.6, 7), tangent2End: p(0.4, 7), radius: r)
    path.addLine(to: p(4.6, 7))
    path.addLine(to: p(3, 8.8))
    path.addLine(to: p(3, 7))
    path.addArc(tangent1End: p(0.4, 7), tangent2End: p(0.4, 2), radius: r)
    path.addArc(tangent1End: p(0.4, 2), tangent2End: p(9.6, 2), radius: r)
    path.closeSubpath()
    return path
  }

  static func zzz(size: CGFloat) -> [(path: Path, width: CGFloat)] {
    let k = size / 10
    func z(_ pts: [(CGFloat, CGFloat)]) -> Path {
      var path = Path()
      path.move(to: CGPoint(x: pts[0].0 * k, y: pts[0].1 * k))
      for pt in pts.dropFirst() { path.addLine(to: CGPoint(x: pt.0 * k, y: pt.1 * k)) }
      return path
    }
    return [
      (z([(0.8, 4.6), (4.2, 4.6), (0.8, 8.4), (4.2, 8.4)]), 1.1 * k),
      (z([(5, 2.4), (7.4, 2.4), (5, 5.2), (7.4, 5.2)]), 0.9 * k),
      (z([(7.9, 0.6), (9.6, 0.6), (7.9, 2.6), (9.6, 2.6)]), 0.75 * k),
    ]
  }
}

struct StatusGlyphView: View {
  let kind: AgentStateIcon.Kind
  var size: CGFloat = 12
  var workingStroke: CGFloat = 1.4
  var color: Color?
  var checkStroke: Color?
  var symbol: String?

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var k: CGFloat { size / 10 }

  var body: some View {
    glyph.frame(width: size, height: size)
  }

  @ViewBuilder private var glyph: some View {
    if let symbol {
      stateMotion {
        Image(systemName: symbol)
          .resizable()
          .scaledToFit()
          .frame(width: size, height: size)
          .foregroundStyle(resolvedColor)
      }
    } else {
      stateMotion { glassGlyph }
    }
  }

  @ViewBuilder private func stateMotion(@ViewBuilder _ content: () -> some View) -> some View {
    let inner = content()
    switch kind {
    case .working where !reduceMotion:
      TimelineView(.animation) { context in
        let t = context.date.timeIntervalSinceReferenceDate
        let angle = t.truncatingRemainder(dividingBy: Theme.Motion.spin) / Theme.Motion.spin * 360
        inner.rotationEffect(.degrees(angle))
      }
    case .waiting where !reduceMotion:
      TimelineView(.animation) { context in
        let t = context.date.timeIntervalSinceReferenceDate
        let cycle = t.truncatingRemainder(dividingBy: Theme.Motion.float) / Theme.Motion.float
        let phase = (1 - cos(cycle * 2 * .pi)) / 2
        inner.offset(y: Theme.Motion.floatOffset * CGFloat(phase))
      }
    default:
      inner
    }
  }

  @ViewBuilder private var glassGlyph: some View {
    switch kind {
    case .working:
      StatusGlyphShape.workingRing(size: size)
        .stroke(
          resolvedColor,
          style: StrokeStyle(lineWidth: workingStroke * k, lineCap: .round, dash: [6 * k, 12 * k]))
    case .waiting:
      StatusGlyphShape.bubble(size: size).fill(resolvedColor)
    case .done:
      ZStack {
        StatusGlyphShape.doneSquare(size: size).fill(resolvedColor)
        StatusGlyphShape.doneCheck(size: size)
          .stroke(
            checkStroke ?? Color.theme.checkStroke,
            style: StrokeStyle(lineWidth: 1.3 * k, lineCap: .round, lineJoin: .round)
          )
          .opacity(0.7)
      }
    case .idle, .dormant:
      ZStack {
        ForEach(Array(StatusGlyphShape.zzz(size: size).enumerated()), id: \.offset) { _, z in
          z.path.stroke(
            resolvedColor,
            style: StrokeStyle(lineWidth: z.width, lineCap: .round, lineJoin: .round))
        }
      }
    }
  }

  private var resolvedColor: Color { color ?? kind.stateColor }
}

extension AgentStateIcon.Kind {
  var stateColor: Color {
    switch self {
    case .working: return .theme.stateWorking
    case .waiting: return .theme.stateWaiting
    case .done: return .theme.stateDone
    case .idle: return .theme.stateIdle
    case .dormant: return .theme.stateDormant
    }
  }

  var inverseColor: Color {
    switch self {
    case .working: return .theme.stateWorkingInverse
    case .waiting: return .theme.stateWaitingInverse
    case .done: return .theme.stateDoneInverse
    case .idle, .dormant: return stateColor
    }
  }
}

struct StatusSegment: Identifiable {
  let state: String
  let kind: AgentStateIcon.Kind
  let count: Int
  var id: String { state }
}

func statusSegments(_ rollup: [(state: String, count: Int)]) -> [StatusSegment] {
  rollup.compactMap { item in
    guard item.count > 0, let kind = AgentStateIcon.kind(state: item.state) else { return nil }
    return StatusSegment(state: item.state, kind: kind, count: item.count)
  }
}

struct StatusRollupView: View {
  let rollup: [(state: String, count: Int)]
  var glyphSize: CGFloat = 13
  var receded: Bool = false
  @Environment(\.agentIconResolver) private var iconResolver

  var body: some View {
    HStack(spacing: 14) {
      ForEach(statusSegments(rollup)) { seg in
        HStack(spacing: 6) {
          StatusGlyphView(
            kind: seg.kind, size: glyphSize, symbol: iconResolver.symbol(for: seg.kind))
          Text("\(seg.count)")
            .font(.system(size: 11.5, weight: .regular, design: .monospaced))
            .foregroundStyle(receded ? Color.theme.textMuted : Color.theme.statusText)
        }
        .opacity(seg.kind == .idle ? 0.55 : 1)
      }
    }
    .tracking(Theme.Typography.trackingStatus)
  }
}

#if DEBUG
  #Preview("StatusGlyph — 4 states + motion") {
    VStack(alignment: .leading, spacing: Theme.Space.bar) {
      HStack(spacing: Theme.Space.span) {
        ForEach(
          [AgentStateIcon.Kind.working, .waiting, .done, .idle], id: \.self
        ) { kind in
          VStack(spacing: Theme.Space.note) {
            StatusGlyphView(kind: kind, size: 24)
            StatusGlyphView(kind: kind, size: 12)
          }
        }
      }
      StatusRollupView(rollup: [("working", 3), ("waiting", 1), ("done", 5), ("idle", 2)])
    }
    .padding(Theme.Space.phrase)
    .background(Color.theme.bgBase)
  }
#endif
