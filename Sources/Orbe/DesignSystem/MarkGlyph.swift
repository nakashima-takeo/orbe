import SwiftUI

enum MarkGlyphKind: Equatable {
  case success
  case failure
  case paused
  case openOut
  case arrowLeft
  case arrowRight
  case arrowUp
  case arrowDown
  case warning
  case errorCircle
  case info
  case plus
  case branch
  case terminal
  case list
  case remote
  case issue
  case pullRequest
  case trash
  case repository
  case folder
  case folderWithFlap
  case chevronLeft
  case chevronRight
  case chevronDown
  case gear
  case history
  case search
  case refresh
  case copy
  case stash
  case stashSave
  case home
  case job
  case jobHeld
  case pencil
  case bubble
  case returnKey
  case mac

  fileprivate var box: CGSize {
    switch self {
    case .success, .failure, .paused, .pencil: CGSize(width: 10, height: 10)
    case .openOut: CGSize(width: 9, height: 9)
    case .returnKey: CGSize(width: 12, height: 11)
    case .arrowLeft, .arrowRight: CGSize(width: 10, height: 8)
    case .arrowUp, .arrowDown: CGSize(width: 8, height: 10)
    case .warning, .errorCircle, .info, .plus, .chevronLeft, .chevronRight, .chevronDown,
      .search, .refresh, .home, .job, .jobHeld:
      CGSize(width: 12, height: 12)
    case .branch, .terminal, .list, .remote, .issue, .pullRequest, .trash, .repository, .folder,
      .gear, .history, .copy, .stash, .stashSave, .mac:
      CGSize(width: 16, height: 16)
    case .folderWithFlap: CGSize(width: 12, height: 10)
    case .bubble: CGSize(width: 11.5, height: 10)
    }
  }

  var lineWidth: CGFloat {
    switch self {
    case .success, .failure, .paused: 1.6
    case .search, .pencil, .returnKey: 1.3
    case .warning, .errorCircle, .info, .gear, .job, .jobHeld: 1.25
    case .stash: 1.35
    case .openOut, .arrowLeft, .arrowRight, .arrowUp, .arrowDown: 1.2
    case .refresh, .home: 1.1
    case .plus, .branch, .terminal, .issue: 1.5
    case .list, .remote, .pullRequest, .trash, .repository, .folder, .chevronLeft, .chevronRight,
      .chevronDown, .history, .copy, .stashSave, .mac:
      1.4
    case .folderWithFlap: 0.7
    case .bubble: 0.67
    }
  }

  fileprivate var strokes: [[CGPoint]] {
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
    switch self {
    case .success: return [[p(2, 5.2), p(4.2, 7.4), p(8, 2.8)]]
    case .failure: return [[p(2.6, 2.6), p(7.4, 7.4)], [p(7.4, 2.6), p(2.6, 7.4)]]
    case .paused: return [[p(3.5, 2.4), p(3.5, 7.6)], [p(6.5, 2.4), p(6.5, 7.6)]]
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
    case .home:
      return [
        [p(1, 6), p(6, 1.4), p(11, 6)],
        [p(2.4, 5), p(2.4, 10.6), p(9.6, 10.6), p(9.6, 5)],
        [p(4.9, 10.6), p(4.9, 7.4), p(7.1, 7.4), p(7.1, 10.6)],
      ]
    case .jobHeld: return [[p(4, 2.4), p(4, 9.6)], [p(8, 2.4), p(8, 9.6)]]
    case .pencil:
      return [
        [p(1.2, 8.8), p(1.8, 6.4), p(6.8, 1.4), p(8.6, 3.2), p(3.6, 8.2), p(1.2, 8.8)],
        [p(5.5, 2.7), p(7.3, 4.5)],
      ]
    case .warning, .errorCircle, .info, .branch, .issue, .pullRequest, .folder, .folderWithFlap,
      .gear, .history, .search, .refresh, .copy, .stash, .stashSave, .job, .bubble, .returnKey,
      .mac:
      return []
    }
  }

  fileprivate func stroke(scale k: CGFloat) -> (path: Path, style: StrokeStyle) {
    var path = Path()
    switch self {
    case .warning:
      Self.addWarning(to: &path, scale: k)
    case .errorCircle:
      Self.addErrorCircle(to: &path, scale: k)
    case .info:
      Self.addInfo(to: &path, scale: k)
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
      path.addEllipse(in: CGRect(x: 7.3 * k, y: 7.3 * k, width: 1.4 * k, height: 1.4 * k))
    case .pullRequest:
      Self.addPullRequest(to: &path, scale: k)
    case .folder:
      Self.addFolder(to: &path, scale: k)
    case .folderWithFlap:
      path = Self.folderWithFlapPath(scale: k)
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
    case .stash:
      path = Self.stashPath(scale: k)
    case .stashSave:
      path = Self.stashSavePath(scale: k)
    case .job:
      Self.addJob(to: &path, scale: k)
    case .bubble:
      path = Self.bubblePath(scale: k)
    case .returnKey:
      Self.addReturnKey(to: &path, scale: k)
    case .mac:
      Self.addMac(to: &path, scale: k)
    default:
      for line in strokes {
        guard let first = line.first else { continue }
        path.move(to: CGPoint(x: first.x * k, y: first.y * k))
        for point in line.dropFirst() { path.addLine(to: CGPoint(x: point.x * k, y: point.y * k)) }
      }
    }
    return (path, StrokeStyle(lineWidth: lineWidth * k, lineCap: .round, lineJoin: .round))
  }

  private static func addWarning(to path: inout Path, scale k: CGFloat) {
    path.move(to: CGPoint(x: 6 * k, y: 1.5 * k))
    path.addLine(to: CGPoint(x: 10.8 * k, y: 10.2 * k))
    path.addLine(to: CGPoint(x: 1.2 * k, y: 10.2 * k))
    path.closeSubpath()
    path.move(to: CGPoint(x: 6 * k, y: 4.7 * k))
    path.addLine(to: CGPoint(x: 6 * k, y: 7.1 * k))
    path.move(to: CGPoint(x: 6 * k, y: 8.7 * k))
    path.addLine(to: CGPoint(x: 6 * k, y: 8.75 * k))
  }

  private static func addErrorCircle(to path: inout Path, scale k: CGFloat) {
    path.addEllipse(in: CGRect(x: 1.2 * k, y: 1.2 * k, width: 9.6 * k, height: 9.6 * k))
    path.move(to: CGPoint(x: 4.1 * k, y: 4.1 * k))
    path.addLine(to: CGPoint(x: 7.9 * k, y: 7.9 * k))
    path.move(to: CGPoint(x: 7.9 * k, y: 4.1 * k))
    path.addLine(to: CGPoint(x: 4.1 * k, y: 7.9 * k))
  }

  private static func addInfo(to path: inout Path, scale k: CGFloat) {
    path.addEllipse(in: CGRect(x: 1.2 * k, y: 1.2 * k, width: 9.6 * k, height: 9.6 * k))
    path.move(to: CGPoint(x: 6 * k, y: 5.6 * k))
    path.addLine(to: CGPoint(x: 6 * k, y: 8.2 * k))
    path.move(to: CGPoint(x: 6 * k, y: 3.75 * k))
    path.addLine(to: CGPoint(x: 6 * k, y: 3.8 * k))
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

  private static func addJob(to path: inout Path, scale k: CGFloat) {
    path.addRoundedRect(
      in: CGRect(x: 1.2 * k, y: 1.2 * k, width: 9.6 * k, height: 9.6 * k),
      cornerSize: CGSize(width: 2.4 * k, height: 2.4 * k))
    path.move(to: CGPoint(x: 4.9 * k, y: 4 * k))
    path.addLine(to: CGPoint(x: 8.1 * k, y: 6 * k))
    path.addLine(to: CGPoint(x: 4.9 * k, y: 8 * k))
    path.closeSubpath()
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
}

extension MarkGlyphKind {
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

struct MarkGlyph: View {
  let kind: MarkGlyphKind
  var width: CGFloat?
  var lineWidth: CGFloat?
  let color: Color

  var body: some View {
    let box = kind.box
    let k = (width ?? box.width) / box.width
    switch kind {
    case .gear: GearGlyph(size: box.width * k, color: color)
    case .stash: StashGlyph(size: box.width * k, color: color)
    case .stashSave: StashSaveGlyph(size: box.width * k, color: color)
    default:
      Canvas { context, _ in
        var (path, style) = kind.stroke(scale: k)
        if let lineWidth { style.lineWidth = lineWidth * k }
        context.stroke(path, with: .color(color), style: style)
      }
      .frame(width: box.width * k, height: box.height * k)
      .accessibilityHidden(true)
    }
  }
}
