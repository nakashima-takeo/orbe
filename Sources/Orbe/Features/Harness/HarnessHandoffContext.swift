import Foundation

@MainActor
struct HarnessHandoffContext {
  static let maxOutputBytes = 24_576
  static let maxChangedFiles = 32
  static let maxDiffComputations = 64
  static let maxResumableChildren = 16
  static let maxRecentTurns = 6
  static let maxSectionBytes = 4_096
  static let maxInProgressSteps = 6

  struct Source {
    let target: HarnessSessionHistory
    let subtreeSessions: [HarnessSessionHistory]
    let cwd: String
    let contextProvider: HarnessContextProvider
    let fromKind: HarnessAgentKind
    let fromModel: String?
    var targetEntryLimit: Int?
    var redeliveries: [HarnessDelivery] = []
  }

  let promptBlock: String?
  let recentTurnCount: Int
  let changedFiles: [HarnessHandoffChangedFile]
  let totalChangedFileCount: Int
  let resumableChildren: [HarnessHandoffChild]
  let totalResumableChildCount: Int

  static func extract(
    _ source: Source,
    boundaryGenerator: () -> String = HarnessMessages.defaultBoundary
  ) -> HarnessHandoffContext {
    let target = source.target
    let committed = target.entries
    let limited = source.targetEntryLimit.map { Array(committed.prefix(max(0, $0))) } ?? committed
    let targetEntries = HarnessTranscript.applyToolContents(limited)
    let anchors = childAnchors(in: targetEntries)
    let files = collectChangedFiles(
      target: target, sessions: source.subtreeSessions, targetEntries: targetEntries,
      anchors: anchors, cwd: source.cwd)
    let children = collectResumableChildren(
      target: target, sessions: source.subtreeSessions, provider: source.contextProvider)
    let runningChildren = source.subtreeSessions.filter {
      $0.parentId == target.id && $0.isReportAwaited
    }
    let childBlocks = children.selected.map { child in
      ChildBlock(
        entry: child.entry,
        excerpt: latestReport(of: child.session, targetEntries: targetEntries))
    }
    let turns = Array(splitTurns(targetEntries).suffix(maxRecentTurns))
    let rendered = render(
      HandoffParts(
        files: files.selected, totalFiles: files.total,
        runningChildren: runningChildren.map(childEntry), children: childBlocks,
        totalChildren: children.total, questions: collectOpenQuestions(source), turns: turns),
      header: HeaderFacts(
        targetId: target.parentId == nil ? nil : target.id, fromKind: source.fromKind,
        fromModel: source.fromModel),
      boundaryGenerator: boundaryGenerator
    )
    return HarnessHandoffContext(
      promptBlock: rendered.block,
      recentTurnCount: rendered.turnCount,
      changedFiles: files.selected,
      totalChangedFileCount: files.total,
      resumableChildren: children.selected.map(\.entry),
      totalResumableChildCount: children.total
    )
  }

  private struct DiffRecord {
    let order: [Int]
    let path: String
    let oldText: String?
    let newText: String
  }

  private static func childAnchors(in targetEntries: [HarnessEntry]) -> [String: Int] {
    var anchors: [String: Int] = [:]
    for (index, entry) in targetEntries.enumerated() {
      switch entry {
      case .agentStarted(let info):
        anchors[info.child] = index
      case .agentResumed(let child, _, _, _):
        anchors[child] = index
      case .delivered(let items, _):
        for item in items where isChildReport(item.kind) || item.kind == .childQuestion {
          if let id = HarnessMessages.extractLeadingSessionId(from: item.summary) {
            anchors[id] = index
          }
        }
      default:
        break
      }
    }
    return anchors
  }

  private static func collectChangedFiles(
    target: HarnessSessionHistory,
    sessions: [HarnessSessionHistory],
    targetEntries: [HarnessEntry],
    anchors: [String: Int],
    cwd: String
  ) -> (selected: [HarnessHandoffChangedFile], total: Int) {
    var records: [DiffRecord] = []
    let parentIds = sessions.reduce(into: [String: String]()) { $0[$1.id] = $1.parentId }
    for session in sessions {
      let isTarget = session.id == target.id
      let entries =
        isTarget ? targetEntries : HarnessTranscript.applyToolContents(session.entries)
      let anchor =
        isTarget
        ? nil : (anchors[directChildId(of: session.id, under: target.id, parentIds)] ?? -1)
      for (entryIndex, entry) in entries.enumerated() {
        guard case .tool(let tool) = entry, tool.status == .completed else { continue }
        for (contentIndex, content) in tool.content.enumerated() {
          guard case .diff(let rawPath, let oldText, let newText) = content,
            let path = normalizePath(rawPath, cwd: cwd)
          else { continue }
          records.append(
            DiffRecord(
              order: [anchor ?? entryIndex, session.seq, entryIndex, contentIndex],
              path: path, oldText: oldText, newText: newText))
        }
      }
    }
    records.sort { $1.order.lexicographicallyPrecedes($0.order) }
    var seen: Set<String> = []
    var selected: [String] = []
    for record in records where seen.insert(record.path).inserted {
      if selected.count < maxChangedFiles { selected.append(record.path) }
    }
    return (summarizeLineCounts(records, selected: selected), seen.count)
  }

  private static func summarizeLineCounts(
    _ records: [DiffRecord],
    selected: [String]
  ) -> [HarnessHandoffChangedFile] {
    let selectedSet = Set(selected)
    var added: [String: Int] = [:]
    var removed: [String: Int] = [:]
    var unknown: Set<String> = []
    var computations = 0
    for record in records
    where selectedSet.contains(record.path) && !unknown.contains(record.path) {
      guard computations < maxDiffComputations,
        let counts = HarnessDiffMetrics.lineCounts(
          oldText: record.oldText, newText: record.newText)
      else {
        unknown.insert(record.path)
        continue
      }
      computations += 1
      added[record.path, default: 0] += counts.added
      removed[record.path, default: 0] += counts.removed
    }
    return selected.map { path in
      unknown.contains(path)
        ? HarnessHandoffChangedFile(path: path, addedLines: nil, removedLines: nil)
        : HarnessHandoffChangedFile(
          path: path, addedLines: added[path] ?? 0, removedLines: removed[path] ?? 0)
    }
  }

  private static func directChildId(
    of sessionId: String, under targetId: String, _ parentIds: [String: String]
  ) -> String {
    var cursor = sessionId
    while let parentId = parentIds[cursor], parentId != targetId {
      cursor = parentId
    }
    return cursor
  }

  private static func normalizePath(_ path: String, cwd: String) -> String? {
    var relative = path
    if !cwd.isEmpty {
      let prefix = cwd.hasSuffix("/") ? cwd : cwd + "/"
      if path.utf8.count > prefix.utf8.count, path.utf8.starts(with: prefix.utf8) {
        let start = path.utf8.index(path.utf8.startIndex, offsetBy: prefix.utf8.count)
        relative = String(path[start...])
      }
    }
    return HarnessTextSanitizer.sanitizeOptionalTitle(
      relative, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }

  private struct ResumableChild {
    let session: HarnessSessionHistory
    let entry: HarnessHandoffChild
  }

  private static func latestReport(
    of child: HarnessSessionHistory, targetEntries: [HarnessEntry]
  ) -> String {
    for entry in targetEntries.reversed() {
      guard case .delivered(let items, _) = entry else { continue }
      if let item = items.last(where: {
        isChildReport($0.kind)
          && HarnessMessages.extractLeadingSessionId(from: $0.summary) == child.id
      }) {
        return item.shown
      }
    }
    let committed = child.entries
    guard let lastDelivered = committed.lastIndex(where: Self.isDelivered) else { return "" }
    return finalResponse(of: Array(committed[(lastDelivered + 1)...]))
  }

  private static func isChildReport(_ kind: HarnessDeliveryKind) -> Bool {
    kind == .childDone || kind == .childFailed
  }

  private static func isDelivered(_ entry: HarnessEntry) -> Bool {
    if case .delivered = entry { return true }
    return false
  }

  struct Turn {
    var items: [HarnessDeliveredItem]
    var body: [HarnessEntry] = []
    var status: String?
    var isInProgress = false
  }

  private static func splitTurns(_ targetEntries: [HarnessEntry]) -> [Turn] {
    var turns: [Turn] = []
    var current: Turn?
    func close(status: String?, isInProgress: Bool = false) {
      guard var turn = current else { return }
      turn.status = status
      turn.isInProgress = isInProgress
      turns.append(turn)
      current = nil
    }
    for (index, entry) in targetEntries.enumerated() {
      switch entry {
      case .delivered(let items, _):
        if current == nil {
          current = Turn(items: items)
        } else {
          current?.items += items
          current?.body.append(entry)
        }
      case .outcome where targetEntries.leavesRequestUnfinished(at: index):
        close(status: nil, isInProgress: true)
      case .cancelled, .outcome(.cancelled):
        close(status: "[中断]")
      case .outcome(.failed(let reason, _, _)):
        close(status: "[失敗: \(HarnessTextSanitizer.sanitizeTitle(reason))]")
      case .outcome:
        close(status: nil)
      default:
        current?.body.append(entry)
      }
    }
    close(status: nil, isInProgress: true)
    return turns
  }

  static func finalResponse(of body: [HarnessEntry]) -> String {
    var latest: [String] = []
    var all: [String] = []
    for entry in body {
      switch entry {
      case .message(let text):
        latest.append(text)
        all.append(text)
      case .tool:
        latest.removeAll()
      default:
        if entry.advancesToolEpoch { latest.removeAll() }
      }
    }
    return (latest.isEmpty ? all : latest).joined()
  }

  nonisolated static func inputText(_ items: [HarnessDeliveredItem]) -> String {
    let visible = items.count == 1 ? items : items.filter { $0.kind != .notice }
    return visible.compactMap { item in
      inputLabel(item.kind).map { "[\($0)] \(item.shown)" }
    }.joined(separator: "\n")
  }

  private nonisolated static func inputLabel(_ kind: HarnessDeliveryKind) -> String? {
    switch kind {
    case .human: "利用者"
    case .skill: "利用者（スキル）"
    case .userAnswer: "利用者回答"
    case .childDone: "子報告（完了）"
    case .childFailed: "子報告（失敗）"
    case .childQuestion: "子からの質問"
    case .notice: "通知"
    case .fromParent: "親セッションからの指示"
    }
  }
}

extension HarnessHandoffContext {
  private static func collectResumableChildren(
    target: HarnessSessionHistory,
    sessions: [HarnessSessionHistory],
    provider: HarnessContextProvider
  ) -> (selected: [ResumableChild], total: Int) {
    guard target.canSpawnChild else { return ([], 0) }
    let resumable = sessions.compactMap { child -> ResumableChild? in
      guard child.parentId == target.id, child.isResumable, !child.isReportAwaited else {
        return nil
      }
      let entry = childEntry(child)
      if let identity = child.agentIdentity {
        guard
          case .available(let definition) = provider.resolveAgentForResume(identity),
          definition.identity == identity, entry.agent != nil
        else { return nil }
      }
      return ResumableChild(session: child, entry: entry)
    }
    let selected = resumable.sorted { $0.session.seq > $1.session.seq }
      .prefix(maxResumableChildren)
      .sorted { $0.session.seq < $1.session.seq }
    return (selected, resumable.count)
  }

  private static func childEntry(_ child: HarnessSessionHistory) -> HarnessHandoffChild {
    HarnessHandoffChild(
      id: child.id,
      agent: HarnessTextSanitizer.sanitizeOptionalTitle(child.agentIdentity?.name),
      kind: child.kind, model: child.model)
  }
}
