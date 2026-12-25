import Foundation
import OrbeEditorCore

enum DiffStageBucket: Int, Equatable, Hashable, Sendable {
  case staged = 0
  case unstaged = 1
}

enum DiffLineSide: Equatable, Hashable, Sendable {
  case old
  case new
}

struct DiffStageProgress: Equatable, Sendable {
  let staged: Int
  let total: Int
}

struct DiffStageAction: Equatable, Sendable {
  enum Operation: Equatable, Sendable {
    case stage
    case unstage
    case discard
  }

  enum Target: Equatable, Sendable {
    case hunk(old: Range<Int>, new: Range<Int>)
    case lines(LinePatch.Selection)
  }

  let bucket: DiffStageBucket
  let operation: Operation
  let target: Target
  let lineCount: Int

  init(bucket: DiffStageBucket, operation: Operation, target: Target, lineCount: Int) {
    self.bucket = bucket
    self.operation = operation
    self.target = target
    self.lineCount = lineCount
  }

  init(
    bucket: DiffStageBucket, operation: Operation, oldRange: Range<Int>, newRange: Range<Int>,
    lineCount: Int
  ) {
    self.bucket = bucket
    self.operation = operation
    self.target = .hunk(old: oldRange, new: newRange)
    self.lineCount = lineCount
  }

  init(bucket: DiffStageBucket, operation: Operation, selection: DiffLineSelection) {
    self.bucket = bucket
    self.operation = operation
    self.target = .lines(selection.patchSelection)
    self.lineCount = selection.count
  }

  var isSelectedLines: Bool {
    if case .lines = target { true } else { false }
  }

  var selection: LinePatch.Selection {
    switch target {
    case .hunk(let old, let new):
      LinePatch.Selection(oldLines: Set(old), newLines: Set(new))
    case .lines(let selection):
      selection
    }
  }
}

enum DiffStage {
  enum SideText: Equatable, Sendable {
    case absent
    case empty
    case nonEmpty(oneSidedLimit: Int)

    init(_ rope: TextRope?) {
      guard let rope else {
        self = .absent
        return
      }
      if rope.length == 0 {
        self = .empty
        return
      }
      let count = rope.lineCount
      self = .nonEmpty(oneSidedLimit: rope.lineStart(count - 1) == rope.length ? count - 1 : count)
    }

    init(_ text: String?) {
      guard let text else {
        self = .absent
        return
      }
      if text.isEmpty {
        self = .empty
        return
      }
      var count = 1
      for byte in text.utf8 where byte == 0x0A { count += 1 }
      self = .nonEmpty(oneSidedLimit: text.utf8.last == 0x0A ? count - 1 : count)
    }

    var oneSidedLimit: Int? {
      switch self {
      case .absent: nil
      case .empty: 1
      case .nonEmpty(let limit): limit
      }
    }
  }

  struct ValidLines: Equatable, Sendable {
    let oldLimit: Int?
    let newLimit: Int?

    static let unrestricted = ValidLines(oldLimit: nil, newLimit: nil)
    static let unavailable = ValidLines(oldLimit: 0, newLimit: 0)

    init(oldLimit: Int? = nil, newLimit: Int? = nil) {
      self.oldLimit = oldLimit
      self.newLimit = newLimit
    }

    init(old: SideText, new: SideText) {
      switch (old, new) {
      case (.absent, .absent):
        oldLimit = nil
        newLimit = nil
      case (.absent, .empty):
        oldLimit = nil
        newLimit = 1
      case (.absent, .nonEmpty(let limit)):
        oldLimit = nil
        newLimit = limit
      case (.empty, .absent):
        oldLimit = 1
        newLimit = nil
      case (.nonEmpty(let limit), .absent):
        oldLimit = limit
        newLimit = nil
      case (.empty, .empty):
        oldLimit = 0
        newLimit = 0
      case (.empty, .nonEmpty):
        oldLimit = 0
        newLimit = nil
      case (.nonEmpty, .empty):
        oldLimit = nil
        newLimit = 0
      case (.nonEmpty, .nonEmpty):
        oldLimit = nil
        newLimit = nil
      }
    }

    init(old: TextRope?, new: TextRope?) {
      self.init(old: SideText(old), new: SideText(new))
    }

    func validOld(_ range: Range<Int>) -> Range<Int> {
      guard let limit = oldLimit else { return range }
      return min(range.lowerBound, limit)..<min(range.upperBound, limit)
    }

    func validNew(_ range: Range<Int>) -> Range<Int> {
      guard let limit = newLimit else { return range }
      return min(range.lowerBound, limit)..<min(range.upperBound, limit)
    }

    func isValidOld(_ line: Int) -> Bool {
      oldLimit.map { line < $0 } ?? true
    }

    func isValidNew(_ line: Int) -> Bool {
      newLimit.map { line < $0 } ?? true
    }
  }

  enum Mode: Equatable {
    case twoWay(bucket: DiffStageBucket, valid: ValidLines)
    case layered(stagedValid: ValidLines, unstagedValid: ValidLines)
  }

  struct Context: Equatable {
    let mode: Mode
    let selection: DiffLineSelection?

    static let unavailable = Context(
      mode: .twoWay(bucket: .unstaged, valid: .unavailable), selection: nil)
  }

  struct Layout: Equatable {
    let plan: EditorDiff.RowPlan
    let mode: Mode
    let isSide: Bool
    let isLeft: Bool

    init(plan: EditorDiff.RowPlan, mode: Mode, isSide: Bool, isLeft: Bool = false) {
      self.plan = plan
      self.mode = mode
      self.isSide = isSide
      self.isLeft = isLeft
    }
  }

  static func hasValidLines(old: Range<Int>, new: Range<Int>, valid: ValidLines) -> Bool {
    !valid.validOld(old).isEmpty || !valid.validNew(new).isEmpty
  }

  static func stageProgress(
    segments: [DiffLayers.Segment], stagedValid: ValidLines, unstagedValid: ValidLines
  ) -> DiffStageProgress? {
    let staged = hunks(for: .staged, in: segments).count(where: {
      hasValidLines(old: $0.oldLines, new: $0.newLines, valid: stagedValid)
    })
    let unstaged = hunks(for: .unstaged, in: segments).count(where: {
      hasValidLines(old: $0.oldLines, new: $0.newLines, valid: unstagedValid)
    })
    guard staged > 0, unstaged > 0 else { return nil }
    return DiffStageProgress(staged: staged, total: staged + unstaged)
  }

  static func intersects(
    selection: DiffLineSelection?, bucket: DiffStageBucket, old: Range<Int>, new: Range<Int>,
    valid: ValidLines
  ) -> Bool {
    guard let selection, !selection.isEmpty, selection.bucket == bucket else { return false }
    return rangeIntersects(valid.validOld(old), selection.oldLines)
      || rangeIntersects(valid.validNew(new), selection.newLines)
  }

  private static func rangeIntersects(_ range: Range<Int>, _ lines: Set<Int>) -> Bool {
    guard !range.isEmpty, !lines.isEmpty else { return false }
    if lines.count <= range.count {
      return lines.contains(where: { range.contains($0) })
    }
    return range.contains(where: { lines.contains($0) })
  }
}
