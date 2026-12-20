import Foundation

/// 作業ステップの写像・作業グループ化・確定末尾と進行中先頭の合成・ストリームのフォーカス退避判定。
extension HarnessStreamEntryMapper {
  /// 作業ステップの採番元（ツール ID・思考の出現順・確定専用ステップの正規化確定インデックス）。
  enum RawWorkStepKey: Equatable {
    case tool(String)
    case thought
    case entry(Int)
  }

  /// グループ化前の作業ステップ。ステップ ID はグループ確定時に `key` から決定論的に採番する。
  struct RawWorkStep: Equatable {
    let key: RawWorkStepKey
    let category: HarnessWorkStep.Category
    /// 写像済みのログ（ID は単体表示時の仮 ID）。確定側のログと diff はグループ合成時もそのまま流用する。
    let log: HarnessStreamLogItem
    let isAuxiliary: Bool
    let isFailed: Bool
    let isRunning: Bool
  }

  /// 開いている作業区間。実作業が 1 件以上あれば作業グループ、付随記録だけなら単体ログ行として出す。
  struct OpenWorkRun: Equatable {
    let startEntryIndex: Int
    private(set) var rawSteps: [RawWorkStep] = []
    private(set) var hasPrimaryStep = false

    init(startEntryIndex: Int) {
      self.startEntryIndex = startEntryIndex
    }

    var groupId: String { "wg-\(startEntryIndex)" }

    /// 確定末尾へ置いた表示アイテムのうち、進行中作業ステップの合流時に差し替える件数。
    var trailingItemCountToReplace: Int { hasPrimaryStep ? 1 : rawSteps.count }

    mutating func append(_ step: RawWorkStep) {
      rawSteps.append(step)
      if !step.isAuxiliary { hasPrimaryStep = true }
    }

    func closedPieces() -> [MappedPiece] {
      guard hasPrimaryStep else { return rawSteps.map { .log($0.log) } }
      let group = makeWorkGroup(id: groupId, rawSteps: rawSteps)
      return [MappedPiece(id: group.id, isTurnAnchor: false, kind: .workGroup(group))]
    }
  }

  /// 進行中出力の 1 区画（連続する作業ステップ、または進行中回答）。
  enum PendingSegment: Equatable {
    case work(startPendingIndex: Int, steps: [RawWorkStep])
    case message(ordinal: Int, blocks: [HarnessMarkdownBlock])
  }

  /// 進行中出力の投影。先頭から作業区間と進行中回答を出現順に並べる（確定キャッシュは参照しない）。
  struct PendingProjection: Equatable {
    let segments: [PendingSegment]

    static let empty = PendingProjection(segments: [])
  }

  // 確定専用ステップ（孤立遅延差分・スキル受付・自動許可）は、単体表示時の ID を確定行と同じ `c-<index>` とする。

  static func orphanToolContentStep(
    toolId: String,
    title: String,
    content: [HarnessACPToolContent],
    at index: Int,
    context: Context
  ) -> RawWorkStep {
    let log = mapOrphanToolContent(
      logId: "c-\(index)", toolId: toolId, title: title, content: content, context: context)
    return RawWorkStep(
      key: .entry(index), category: toolCategory(of: log), log: log,
      isAuxiliary: false, isFailed: false, isRunning: false)
  }

  static func skillStep(skill: String, args: String?, at index: Int) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .skill,
      log: mapSkillAccepted(id: "c-\(index)", skill: skill, args: args),
      isAuxiliary: false, isFailed: false, isRunning: false)
  }

  static func autoApprovedStep(title: String, at index: Int) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .autoApproved,
      log: mapAutoApproved(id: "c-\(index)", title: title),
      isAuxiliary: true, isFailed: false, isRunning: false)
  }

  @MainActor
  static func mapPending(
    _ pendingEntries: [HarnessPendingEntry],
    context: Context
  ) -> PendingProjection {
    var segments: [PendingSegment] = []
    var workStart: Int?
    var workSteps: [RawWorkStep] = []
    var messageOrdinal = 0
    for (index, entry) in pendingEntries.enumerated() {
      switch entry {
      case .tool(let tool):
        if workStart == nil { workStart = index }
        workSteps.append(
          toolStep(tool, logId: "p-tool-\(tool.id)", isPending: true, context: context))
      case .thought(let text):
        if workStart == nil { workStart = index }
        workSteps.append(thoughtStep(text: text, logId: "p-thought-\(index)", isPending: true))
      case .message(let text):
        if let start = workStart {
          segments.append(.work(startPendingIndex: start, steps: workSteps))
          workStart = nil
          workSteps = []
        }
        segments.append(.message(ordinal: messageOrdinal, blocks: context.markdownBlocks(text)))
        messageOrdinal += 1
      }
    }
    if let start = workStart {
      segments.append(.work(startPendingIndex: start, steps: workSteps))
    }
    return PendingProjection(segments: segments)
  }

  /// 確定投影の末尾と進行中投影の先頭だけを継ぎ合わせ、単一の表示列を作る。確定側の写像結果は再計算しない。
  static func composeDisplayedItems(
    committed: CommittedProjection,
    pending: PendingProjection
  ) -> (items: [HarnessStreamItem], streamingMessageItemId: String?) {
    guard !pending.segments.isEmpty else { return (committed.items, nil) }
    var items = committed.items
    var streamingMessageItemId: String?
    let turnIndex = committed.lastTurnIndex
    for segment in pending.segments {
      switch segment {
      case .work(let start, let steps):
        let group: HarnessWorkGroup
        if start == 0, let run = committed.trailingOpenWorkRun {
          items.removeLast(run.trailingItemCountToReplace)
          group = makeWorkGroup(id: run.groupId, rawSteps: run.rawSteps + steps)
        } else if start == 0 {
          group = makeWorkGroup(id: "wg-\(committed.nextEntryIndex)", rawSteps: steps)
        } else {
          group = makeWorkGroup(id: "wg-p-\(start)", rawSteps: steps)
        }
        items.append(
          HarnessStreamItem(
            id: group.id, turnIndex: turnIndex, isTurnAnchor: false, kind: .workGroup(group)))
        streamingMessageItemId = nil
      case .message(let ordinal, let blocks):
        let id = "p-message-\(ordinal)"
        items.append(
          HarnessStreamItem(
            id: id, turnIndex: turnIndex, isTurnAnchor: false,
            kind: .assistantMessage(blocks: blocks)))
        streamingMessageItemId = id
      }
    }
    return (items, streamingMessageItemId)
  }

  /// 表示列の差し替えで、前回マウントされていた選択可能なサブツリーが除去・置換されるか。
  /// 真のとき、差し替え直前にストリーム内のテキスト選択焦点を退避させる。
  static func needsStreamFocusEvacuation(
    previous: [HarnessStreamItem],
    next: [HarnessStreamItem],
    isExpanded: (String) -> Bool
  ) -> Bool {
    guard !previous.isEmpty else { return false }
    var nextKinds: [String: HarnessStreamItem.Kind] = [:]
    nextKinds.reserveCapacity(next.count)
    for item in next { nextKinds[item.id] = item.kind }
    for item in previous {
      let nextKind = nextKinds[item.id]
      switch item.kind {
      case .workGroup(let group):
        if workGroupLosesExpandedSubtree(group, next: nextKind, isExpanded: isExpanded) {
          return true
        }
      case .log(let log):
        guard let nextKind else { return true }
        if isExpanded(log.id), log.isExpandable, case .log(let nextLog) = nextKind,
          !nextLog.isExpandable
        {
          return true
        }
      case .userTurn, .assistantMessage, .turnMeta, .parentHandoff:
        if nextKind == nil { return true }
      }
    }
    return false
  }

  /// 作業グループの ID・ステップ ID を決定論的に採番する。ツールは同一グループ内で重複した 2 件目以降だけ
  /// `#<出現番号>` を付け、思考はグループ内の出現順、確定専用ステップは正規化確定インデックスで採番する。
  static func makeWorkGroup(id: String, rawSteps: [RawWorkStep]) -> HarnessWorkGroup {
    var toolOccurrences: [String: Int] = [:]
    var thoughtOrdinal = 0
    let steps = rawSteps.map { raw in
      let stepId: String
      switch raw.key {
      case .tool(let toolId):
        let occurrence = toolOccurrences[toolId, default: 0] + 1
        toolOccurrences[toolId] = occurrence
        stepId = occurrence == 1 ? "\(id)-tool-\(toolId)" : "\(id)-tool-\(toolId)#\(occurrence)"
      case .thought:
        stepId = "\(id)-thought-\(thoughtOrdinal)"
        thoughtOrdinal += 1
      case .entry(let entryIndex):
        stepId = "\(id)-c-\(entryIndex)"
      }
      return HarnessWorkStep(
        id: stepId, category: raw.category, log: raw.log.withId(stepId),
        isAuxiliary: raw.isAuxiliary, isFailed: raw.isFailed, isRunning: raw.isRunning)
    }
    return HarnessWorkGroup(id: id, steps: steps)
  }

  private static func workGroupLosesExpandedSubtree(
    _ group: HarnessWorkGroup,
    next nextKind: HarnessStreamItem.Kind?,
    isExpanded: (String) -> Bool
  ) -> Bool {
    guard isExpanded(group.id), group.isExpandable else { return false }
    guard case .workGroup(let nextGroup)? = nextKind, nextGroup.isExpandable else { return true }
    if group.usesSingleStepDirectBody != nextGroup.usesSingleStepDirectBody { return true }
    if group.usesSingleStepDirectBody {
      return group.steps.first?.id != nextGroup.steps.first?.id
    }
    for step in group.steps where isExpanded(step.id) && step.log.isExpandable {
      guard let nextStep = nextGroup.steps.first(where: { $0.id == step.id }),
        nextStep.log.isExpandable
      else { return true }
    }
    return false
  }

  static func toolStep(
    _ tool: HarnessToolEntry,
    logId: String,
    isPending: Bool,
    context: Context
  ) -> RawWorkStep {
    let log = mapToolLog(id: logId, tool: tool, isPending: isPending, context: context)
    let isRunning = isPending || tool.status == .pending || tool.status == .inProgress
    return RawWorkStep(
      key: .tool(tool.id), category: toolCategory(of: log), log: log, isAuxiliary: false,
      isFailed: !isPending && tool.status == .failed, isRunning: isRunning)
  }

  @MainActor
  static func thoughtStep(text: String, logId: String, isPending: Bool) -> RawWorkStep {
    var body = BodyBuilder()
    body.appendProse(text)
    let excerpt = HarnessTranscript.extractThoughtExcerpt(from: text) ?? ""
    let log = makeLog(
      id: logId, dot: isPending ? .working : .chevron, verb: HarnessWorkStep.Category.thought.label,
      main: .raw(excerpt), bodyBlocks: body.build())
    return RawWorkStep(
      key: .thought, category: .thought, log: log, isAuxiliary: false, isFailed: false,
      isRunning: isPending)
  }

  /// ツールログの動詞（`HarnessToolEntry.displayVerb` の結果）からカテゴリを決める。
  private static func toolCategory(of log: HarnessStreamLogItem) -> HarnessWorkStep.Category {
    guard case .raw(let verb) = log.verb else { return .tool }
    switch verb {
    case "Read": return .read
    case "Edit": return .edit
    case "Bash": return .execute
    case "Search": return .search
    case "Fetch": return .fetch
    default: return .tool
    }
  }
}
