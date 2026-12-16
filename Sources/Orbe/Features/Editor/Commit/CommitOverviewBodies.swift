import AppKit
import OrbeEditorCore

/// コミット本文を指定幅で組んだ結果（裏スレッドで組版し main へ渡す）。
struct CommitOverviewBody: Sendable {
  let source: String
  let width: CGFloat
  let layer: ZoneLayer
  let height: CGFloat

  static func make(_ source: String, width: CGFloat) -> CommitOverviewBody {
    let normalized =
      source.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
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

/// コミット本文を幅ごとに裏スレッドで組版して直近 3 幅までキャッシュする。
/// 指定幅の組版が未完了の間は他幅で組んだ同一本文（仮層）を返し、完了後に `done` で再描画を通知する。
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

  /// 幅 `width` で `source` を組んだ結果を返す。未キャッシュなら裏で組版を始め、他幅で組んだ同一本文があれば仮で返す。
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

  /// 指定の `source` と `width` に対して最新キャッシュが揃っているか（組版中でなく、指定幅で一致）。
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
