import SwiftUI

struct Icon: View {
  struct Drawing: Sendable {
    let box: CGFloat
    let lineWidth: CGFloat
    let path: Path
  }

  let drawing: Drawing
  let size: CGFloat
  let color: Color
  let label: String?

  init(_ drawing: Drawing, size: CGFloat, color: Color, label: String? = nil) {
    self.drawing = drawing
    self.size = size
    self.color = color
    self.label = label
  }

  var body: some View {
    let scale = size / drawing.box
    drawing.path
      .applying(CGAffineTransform(scaleX: scale, y: scale))
      .stroke(
        color,
        style: StrokeStyle(
          lineWidth: drawing.lineWidth * scale, lineCap: .round, lineJoin: .round)
      )
      .frame(width: size, height: size)
      .accessibilityElement()
      .accessibilityLabel(label ?? "")
      .accessibilityHidden(label == nil)
  }
}

struct OrbeMark: View {
  let size: CGFloat

  var body: some View {
    let scale = size / 32
    Self.path
      .applying(CGAffineTransform(scaleX: scale, y: scale))
      .fill(Palette.accent, style: FillStyle(eoFill: true))
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }

  private static let path = Path { path in
    path.addEllipse(in: CGRect(x: 1, y: 1, width: 30, height: 30))
    path.move(to: CGPoint(x: 16, y: 4.223))
    path.addArc(
      center: CGPoint(x: 16, y: 16), radius: 11.777, startAngle: .degrees(-90),
      endAngle: .degrees(90), clockwise: false)
    path.closeSubpath()
  }
}

extension Icon.Drawing {
  static let back = Self(
    box: 20, lineWidth: 1.8, path: Path(lines: [[(12.5, 4), (6.5, 10), (12.5, 16)]]))
  static let prompt = Self(
    box: 10, lineWidth: 1.7, path: Path(lines: [[(3, 1.5), (6.8, 5), (3, 8.5)]]))
  static let send = Self(
    box: 18, lineWidth: 2,
    path: Path(lines: [[(9, 14.5), (9, 4)], [(4.5, 8.2), (9, 3.7), (13.5, 8.2)]]))
  static let check = Self(
    box: 10, lineWidth: 1.4, path: Path(lines: [[(2, 5.2), (4.2, 7.4), (8.2, 2.9)]]))
  static let plus = Self(
    box: 20, lineWidth: 1.9,
    path: Path(lines: [[(10, 3.5), (10, 16.5)], [(3.5, 10), (16.5, 10)]]))
  static let expand = Self(
    box: 14, lineWidth: 1.6, path: Path(lines: [[(3, 5.2), (7, 9.2), (11, 5.2)]]))
  static let expandUp = Self(
    box: 14, lineWidth: 1.6, path: Path(lines: [[(3, 9), (7, 5), (11, 9)]]))
  static let warning = Self(
    box: 12, lineWidth: 1.25,
    path: Path { path in
      path.addPath(Path(polygon: [(6, 1.5), (10.8, 10.2), (1.2, 10.2)]))
      path.addPath(Path(lines: [[(6, 4.7), (6, 7.1)], [(6, 8.7), (6, 8.75)]]))
    })
  static let terminal = Self(
    box: 18, lineWidth: 1.45,
    path: Path { path in
      path.addRoundedRect(
        in: CGRect(x: 1.2, y: 2.4, width: 15.6, height: 13.2),
        cornerSize: CGSize(width: 2.6, height: 2.6), style: .circular)
      path.addPath(
        Path(lines: [[(4.7, 6.4), (7.3, 9), (4.7, 11.6)], [(9.3, 11.6), (12.9, 11.6)]]))
    })
  static let unreachable = Self(
    box: 16, lineWidth: 1.4,
    path: Path { path in
      path.addRoundedRect(
        in: CGRect(x: 1.7, y: 3, width: 12.6, height: 8.2),
        cornerSize: CGSize(width: 1.6, height: 1.6), style: .circular)
      path.addPath(Path(lines: [[(5.6, 13.6), (10.4, 13.6)], [(2, 1.4), (14, 14.8)]]))
    })
  static let job = Self(
    box: 12, lineWidth: 1.25,
    path: Path { path in
      path.addRoundedRect(
        in: CGRect(x: 1.2, y: 1.2, width: 9.6, height: 9.6),
        cornerSize: CGSize(width: 2.4, height: 2.4), style: .circular)
      path.addPath(Path(polygon: [(4.9, 4), (8.1, 6), (4.9, 8)]))
    })
  static let agents = Self(
    box: 24, lineWidth: 1.7,
    path: Path { path in
      path.move(to: CGPoint(x: 5, y: 5.5))
      path.addArc(
        tangent1End: CGPoint(x: 20.8, y: 5.5), tangent2End: CGPoint(x: 20.8, y: 16.5), radius: 1.8)
      path.addArc(
        tangent1End: CGPoint(x: 20.8, y: 16.5), tangent2End: CGPoint(x: 11.5, y: 16.5), radius: 1.8)
      path.addLine(to: CGPoint(x: 11.5, y: 16.5))
      path.addLine(to: CGPoint(x: 7.5, y: 20))
      path.addLine(to: CGPoint(x: 7.5, y: 16.5))
      path.addArc(
        tangent1End: CGPoint(x: 3.2, y: 16.5), tangent2End: CGPoint(x: 3.2, y: 5.5), radius: 1.8)
      path.addArc(
        tangent1End: CGPoint(x: 3.2, y: 5.5), tangent2End: CGPoint(x: 5, y: 5.5), radius: 1.8)
      path.closeSubpath()
    })
  static let workspaces = Self(
    box: 24, lineWidth: 1.7,
    path: Path { path in
      path.addRoundedRect(
        in: CGRect(x: 3.5, y: 8.5, width: 17, height: 11),
        cornerSize: CGSize(width: 2, height: 2), style: .circular)
      path.addPath(Path(lines: [[(6, 5.5), (18, 5.5)]]))
    })
}
