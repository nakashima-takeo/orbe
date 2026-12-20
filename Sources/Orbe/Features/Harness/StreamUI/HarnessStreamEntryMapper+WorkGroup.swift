import Foundation

/// 作業ステップの写像・作業グループ化・確定投影と進行中回答の合成・ストリームのフォーカス退避判定。
extension HarnessStreamEntryMapper {
  /// 作業ステップの採番元（ツール ID・思考の出現順・確定エントリ位置・配信要素位置）。
  enum RawWorkStepKey: Equatable {
    case tool(String)
    case thought
    case entry(Int)
    case entrySub(Int, Int)
  }

  /// グループ化前の完了済み作業ステップ。ステップ ID はグループ確定時に `key` から決定論的に採番する。
  struct RawWorkStep: Equatable {
    let key: RawWorkStepKey
    let category: HarnessWorkStep.Category
    /// 写像済みのログ（ID は単体表示時の仮 ID）。
    let log: HarnessStreamLogItem
    let isAuxiliary: Bool
    let isFailed: Bool
    /// 作業サマリ見出しへ併記するロール／子名（委譲・子報告・子質問のみ）。
    var delegatedRole: String?

    var startSubIndex: Int? {
      if case .entrySub(_, let subIndex) = key { return subIndex }
      return nil
    }
  }

  /// 開いている作業区間。実作業が 1 件以上あれば作業グループ、付随記録だけなら単体ログ行として出す。
  struct OpenWorkRun: Equatable {
    let startEntryIndex: Int
    let startSubIndex: Int?
    private(set) var rawSteps: [RawWorkStep] = []
    private(set) var hasPrimaryStep = false

    init(startEntryIndex: Int, startSubIndex: Int? = nil) {
      self.startEntryIndex = startEntryIndex
      self.startSubIndex = startSubIndex
    }

    var groupId: String {
      if let startSubIndex { return "wg-\(startEntryIndex)-\(startSubIndex)" }
      return "wg-\(startEntryIndex)"
    }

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

  /// 進行中出力の 1 区画（進行中回答のみ。進行中ツール・思考はストリーム末尾の独立 1 行へ一本化する）。
  enum PendingSegment: Equatable {
    case message(ordinal: Int, blocks: [PrCommentBlock])
  }

  /// 進行中回答の投影（確定キャッシュは参照しない）。
  struct PendingProjection: Equatable {
    let segments: [PendingSegment]

    static let empty = PendingProjection(segments: [])
  }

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
      isAuxiliary: false, isFailed: false)
  }

  static func skillStep(skill: String, args: String?, at index: Int) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .skill,
      log: mapSkillAccepted(id: "c-\(index)", skill: skill, args: args),
      isAuxiliary: false, isFailed: false)
  }

  static func autoApprovedStep(title: String, at index: Int) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .autoApproved,
      log: mapAutoApproved(id: "c-\(index)", title: title),
      isAuxiliary: true, isFailed: false)
  }

  static func agentStartedStep(
    info: HarnessAgentStartedEntry,
    cursor: EntryCursor,
    context: Context
  ) -> RawWorkStep {
    let log = mapAgentStarted(info: info, cursor: cursor, context: context)
    let role = HarnessTextSanitizer.sanitizeOptionalTitle(info.role) ?? info.child
    return RawWorkStep(
      key: .entry(cursor.index), category: .delegate, log: log,
      isAuxiliary: false, isFailed: false, delegatedRole: role)
  }

  static func agentResumedStep(
    child: String,
    childKind: HarnessAgentKind,
    group: String?,
    cursor: EntryCursor,
    context: Context
  ) -> RawWorkStep {
    let log = mapAgentResumed(
      child: child, childKind: childKind, group: group, cursor: cursor, context: context)
    let role = context.sessionsById[child]?.role ?? child
    return RawWorkStep(
      key: .entry(cursor.index), category: .delegate, log: log,
      isAuxiliary: false, isFailed: false, delegatedRole: role)
  }

  static func askParentStep(question: String, at index: Int) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .question,
      log: mapAskParentAccepted(id: "c-\(index)", question: question),
      isAuxiliary: false, isFailed: false)
  }

  static func askUserStep(
    questionId: String,
    questions: [HarnessUserQuestion],
    at index: Int
  ) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .question,
      log: mapAskUserAccepted(id: "c-\(index)", questionId: questionId, questions: questions),
      isAuxiliary: false, isFailed: false)
  }

  static func userAnsweredStep(
    questionId: String,
    answers: [String],
    at index: Int
  ) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .answer,
      log: mapUserAnswered(id: "c-\(index)", questionId: questionId, answers: answers),
      isAuxiliary: false, isFailed: false)
  }

  static func groupHeldStep(
    group: String,
    waitingFor: HarnessGroupWaitingFor,
    at index: Int
  ) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .group,
      log: mapGroupHeld(id: "c-\(index)", group: group, waitingFor: waitingFor),
      isAuxiliary: false, isFailed: false)
  }

  static func groupDeliveredStep(
    group: String,
    children: [String],
    at index: Int,
    context: Context
  ) -> RawWorkStep {
    RawWorkStep(
      key: .entry(index), category: .group,
      log: mapGroupDelivered(id: "c-\(index)", group: group, children: children, context: context),
      isAuxiliary: false, isFailed: false)
  }

  @MainActor
  static func mapPending(
    _ pendingEntries: [HarnessPendingEntry],
    context: Context
  ) -> PendingProjection {
    var segments: [PendingSegment] = []
    var messageOrdinal = 0
    for entry in pendingEntries {
      guard case .message(let text) = entry else { continue }
      segments.append(.message(ordinal: messageOrdinal, blocks: context.markdownBlocks(text)))
      messageOrdinal += 1
    }
    return PendingProjection(segments: segments)
  }

  /// 確定投影と進行中回答を合成して単一の表示列を作る。確定側の写像結果は再計算しない。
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

  /// 作業グループの ID・ステップ ID・重複排除ロール一覧を決定論的に組み立てる。
  static func makeWorkGroup(id: String, rawSteps: [RawWorkStep]) -> HarnessWorkGroup {
    var toolOccurrences: [String: Int] = [:]
    var thoughtOrdinal = 0
    var seenRoles: Set<String> = []
    var delegatedRoles: [String] = []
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
      case .entrySub(let entryIndex, let subIndex):
        stepId = "\(id)-c-\(entryIndex)-\(subIndex)"
      }
      if let role = raw.delegatedRole, !role.isEmpty, seenRoles.insert(role).inserted {
        delegatedRoles.append(role)
      }
      return HarnessWorkStep(
        id: stepId, category: raw.category, log: raw.log.withId(stepId),
        isAuxiliary: raw.isAuxiliary, isFailed: raw.isFailed)
    }
    return HarnessWorkGroup(id: id, steps: steps, delegatedRoles: delegatedRoles)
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
    context: Context
  ) -> RawWorkStep {
    let log = mapToolLog(id: logId, tool: tool, context: context)
    return RawWorkStep(
      key: .tool(tool.id), category: toolCategory(of: log), log: log, isAuxiliary: false,
      isFailed: tool.status == .failed)
  }

  @MainActor
  static func thoughtStep(text: String, logId: String) -> RawWorkStep {
    var body = BodyBuilder()
    body.appendProse(text)
    let excerpt = HarnessTranscript.extractThoughtExcerpt(from: text) ?? ""
    let log = makeLog(
      id: logId, dot: .chevron, verb: HarnessWorkStep.Category.thought.label,
      main: .raw(excerpt), bodyBlocks: body.build())
    return RawWorkStep(
      key: .thought, category: .thought, log: log, isAuxiliary: false, isFailed: false)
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
