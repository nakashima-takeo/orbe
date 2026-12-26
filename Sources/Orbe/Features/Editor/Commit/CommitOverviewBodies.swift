import AppKit
import OrbeEditorCore

struct CommitOverviewBody: Sendable {
  let source: String
  let width: CGFloat
  let layer: ZoneLayer
  let height: CGFloat

  static func make(_ source: String, width: CGFloat) -> CommitOverviewBody {
    let normalized =
      source.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
      .replacingOccurrences(of: "\r", with: "\n", options: .literal)
    let font = Theme.Typography.editorCommitOverviewBody
    let lineHeight = (font.pointSize * Theme.Typography.editorCommitOverviewBodyLineHeight)
      .rounded()
    let typeset = ZoneTextLayout.typeset(
      ZoneStyledText([(normalized, ZoneTextStyle(font: font, color: Theme.Color.textSecondary))]),
      width: width)
    var texts: [ZoneText] = []
    if !typeset.lines.isEmpty {
      texts.append(
        ZoneText(
          id: "body", typeset: typeset,
          origins: typeset.lines.indices.map {
            CGPoint(
              x: 0,
              y: PrCommentStyle.baseline(
                top: CGFloat($0) * lineHeight, height: lineHeight, font: font))
          }))
    }
    let height = CGFloat(max(1, typeset.lines.count)) * lineHeight
    return CommitOverviewBody(
      source: source, width: width, layer: ZoneLayer(elements: [], texts: texts), height: height)
  }
}

@MainActor
final class CommitOverviewBodies {
  private var byWidth: [CGFloat: CommitOverviewBody] = [:]
  private var widths: [CGFloat] = []
  private var typesetting: Request?
  private var wanted: Request?
  var done: () -> Void = {}

  private static let keptWidths = 3

  private struct Request: Equatable {
    let source: String
    let width: CGFloat
  }

  var isTypesetting: Bool { typesetting != nil }

  func body(_ source: String, width: CGFloat) -> CommitOverviewBody? {
    if widths.last != width, let used = widths.firstIndex(of: width) {
      widths.append(widths.remove(at: used))
    }
    if let known = byWidth[width], known.source == source {
      return known
    }
    request(Request(source: source, width: width))
    return widths.reversed().lazy.compactMap { [byWidth] in byWidth[$0] }.first {
      $0.source == source
    }
  }

  func isSettled(_ source: String, width: CGFloat) -> Bool {
    guard !isTypesetting, wanted == nil else { return false }
    return byWidth[width]?.source == source
  }

  private func request(_ req: Request) {
    if typesetting == req {
      wanted = nil
      return
    }
    guard typesetting == nil else {
      wanted = req
      return
    }
    typesetting = req
    Task.detached(priority: .userInitiated) { [weak self] in
      let built = CommitOverviewBody.make(req.source, width: req.width)
      await MainActor.run { [weak self] in self?.store(built, width: req.width) }
    }
  }

  private func store(_ built: CommitOverviewBody, width: CGFloat) {
    typesetting = nil
    if byWidth[width] == nil {
      widths.append(width)
      if widths.count > Self.keptWidths { byWidth[widths.removeFirst()] = nil }
    }
    byWidth[width] = built
    let next = wanted
    wanted = nil
    if let next, byWidth[next.width]?.source != next.source {
      request(next)
    }
    done()
  }
}
