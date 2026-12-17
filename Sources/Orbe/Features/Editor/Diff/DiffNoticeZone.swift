import AppKit
import OrbeEditorCore

/// diff を表示できない理由の一文——面の並びが、そのファイルの区画の中身（見出しの下）に描く絵。デザインの見本の
/// `.prop-empty-stream`: 余白 上下 16・左右 18、字 12・editor.muted、並びの幅で折り返す。
@MainActor
final class DiffNoticeZone: SurfaceZone {
  let key: L10nKey
  private let language: Language

  init(_ key: L10nKey, language: Language) {
    self.key = key
    self.language = language
  }

  func picture(width: CGFloat) -> ZonePicture {
    let font = Theme.Typography.editorDiffNotice
    let lineHeight = font.pointSize * Theme.Typography.editorDiffNoticeLineHeight
    let padX = Theme.Layout.editorDiffNoticePadX
    let padY = Theme.Layout.editorDiffNoticePadY
    let lines = PrCommentStyle.wrapped(
      L10n.string(key, language), font, width: max(1, width - padX * 2))
    let elements: [ZoneElement] = lines.enumerated().map { row, string in
      .text(
        ZoneTextLine(
          origin: CGPoint(
            x: padX,
            y: PrCommentStyle.baseline(
              top: padY + CGFloat(row) * lineHeight, height: lineHeight, font: font)),
          runs: [ZoneTextRun(string, font: font, color: Theme.Color.editorMuted)]))
    }
    return ZonePicture(
      height: padY * 2 + CGFloat(lines.count) * lineHeight,
      layers: [(.zero, ZoneLayer(elements: elements))])
  }

  func zone(_ event: ZoneEvent) {}
}

extension EditorDiff.Unavailable {
  /// 種類 `kind` の diff を表示できない理由の一文。
  func notice(_ kind: EditorDiff.Kind) -> L10nKey {
    switch self {
    case .notText: .editorDiffNotText
    case .symlink: .editorDiffSymlink
    case .directory: .editorDiffDirectory
    case .unreadable: .editorDiffUnreadable
    case .conflicted: .editorDiffConflicted
    case .failed: .editorDiffFailed
    case .nowhere:
      switch kind {
      case .workingTree: .editorDiffNowhereInWorkingTree
      case .staged: .editorDiffNowhereStaged
      case .allChanges: .editorDiffNowhereAllChanges
      case .pullRequest: .editorDiffNowherePullRequest
      case .commit: .editorDiffNowhereCommit
      }
    case .pullRequestCommitsMissing: .editorDiffPullRequestCommitsMissing
    case .pullRequestUnrelated: .editorDiffPullRequestUnrelated
    }
  }
}
