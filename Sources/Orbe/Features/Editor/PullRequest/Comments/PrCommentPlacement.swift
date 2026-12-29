import Foundation
import OrbeEditorCore

@MainActor
final class PrCommentPlacement {
  let zone: PrCommentZone
  let origin: PullRequestState.CommentSpot
  private(set) var range: DiffLineRange
  private(set) var ends: PullRequestState.DiffEnds
  private var isInChange = false
  private var computing: PullRequestState.DiffEnds?
  private(set) var isGone = false
  private(set) var isMoving = true {
    didSet { zone.isLineMoving = isMoving }
  }

  init(zone: PrCommentZone, origin: PullRequestState.CommentSpot) {
    self.zone = zone
    self.origin = origin
    range = origin.range
    ends = origin.ends
    zone.isLineMoving = true
  }

  var version: DiffRows.Version { range.end.version }

  var isSettled: Bool { !isMoving }

  func follow(
    _ ends: PullRequestState.DiffEnds, shown: EditorDiff.SideTexts,
    commentable: DiffRows.CommentHunks?, done: @escaping () -> Void
  ) {
    if ends != self.ends {
      if computing == nil { derive(ends, shown: shown, done: done) }
    } else if let commentable {
      settle(commentable: commentable)
    }
  }

  private func derive(
    _ ends: PullRequestState.DiffEnds, shown: EditorDiff.SideTexts, done: @escaping () -> Void
  ) {
    computing = ends
    isMoving = true
    let origin = origin
    Task.detached(priority: .userInitiated) { [weak self] in
      let target = Self.target(of: origin.range, from: origin.basis, to: shown)
      await MainActor.run { [weak self] in
        guard let self else { return }
        computing = nil
        self.ends = ends
        range = target.range
        zone.lines = GitHubLineRange(target.range)
        isInChange = target.isGone
        if target.isGone {
          isGone = true
          isMoving = false
        }
        done()
      }
    }
  }

  private func settle(commentable: DiffRows.CommentHunks) {
    guard computing == nil else { return }
    isMoving = false
    isGone = isInChange || !commentable.holds(range)
  }

  nonisolated static func target(
    of range: DiffLineRange, from: EditorDiff.SideTexts, to: EditorDiff.SideTexts
  ) -> (range: DiffLineRange, isGone: Bool) {
    let end = range.end
    let one = { (line: Int) in
      DiffLineRange(start: nil, end: DiffLine(version: end.version, line: line))
    }
    let text = { (texts: EditorDiff.SideTexts, version: DiffRows.Version) in
      version == .old ? texts.old : texts.new
    }
    var covered = DiffRows.coveredLines(of: range, LineCorrespondence())
    if range.first.version != end.version {
      guard let old = from.old, let new = from.new else { return (one(0), true) }
      covered = DiffRows.coveredLines(
        of: range,
        LineCorrespondence(DiffRows.comparison(old: TextRope(old), new: TextRope(new))))
    }
    var shifts: [DiffRows.Version: Int] = [:]
    var endHunks: [LineHunk] = []
    var isGone = false
    for version in [DiffRows.Version.old, .new] {
      let lines = version == .old ? covered.old : covered.new
      guard !lines.isEmpty else { continue }
      guard let before = text(from, version), let after = text(to, version) else {
        return (one(0), true)
      }
      let hunks = DiffRows.hunks(old: TextRope(before), new: TextRope(after), limit: LineDiff.diff)
      if version == end.version { endHunks = hunks }
      if let shift = shift(of: lines, hunks) { shifts[version] = shift } else { isGone = true }
    }
    guard !isGone else { return (one(nearest(end.line, endHunks)), true) }
    let moved = { (line: DiffLine) in
      DiffLine(version: line.version, line: line.line + (shifts[line.version] ?? 0))
    }
    return (DiffLineRange(start: range.start.map(moved), end: moved(end)), false)
  }

  nonisolated private static func shift(of lines: Range<Int>, _ hunks: [LineHunk]) -> Int? {
    var shift = 0
    for hunk in hunks {
      let old = hunk.oldLines
      if old.isEmpty {
        if old.lowerBound <= lines.lowerBound {
          shift += hunk.newLines.count
          continue
        }
        if old.lowerBound < lines.upperBound { return nil }
        break
      }
      if old.upperBound <= lines.lowerBound {
        shift += hunk.newLines.count - old.count
        continue
      }
      if old.lowerBound < lines.upperBound { return nil }
      break
    }
    return shift
  }

  nonisolated private static func nearest(_ line: Int, _ hunks: [LineHunk]) -> Int {
    switch DiffRows.row(ofOld: line, hunks) {
    case .context(let moved): return moved
    case .changed(let hunk, _):
      let near = hunk.newLines.isEmpty ? hunk.newLines.lowerBound - 1 : hunk.newLines.upperBound - 1
      return max(0, near)
    }
  }
}
