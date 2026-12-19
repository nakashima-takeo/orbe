import Foundation

/// 実体化済み会話のセッション内ハンドオフ（親 `s1`・子 `sN` の別 CLI への世代交代）で、新世代の初回 `session/new` の
/// システムプロンプトへ 1 回だけ追記する引き継ぎ文脈。LLM を呼ばず、対象セッションのサブツリーの正本履歴から
/// 変更ファイル・継続可能な直接子・直近ターンを決定論的に抽出する（親・兄弟の履歴は混ぜない）。
/// 出力はタグ外の信頼済みヘッダと、128-bit ノンス付き境界タグで囲んだ無害化データ本文からなり、全体で 24 KiB 以下に収まる。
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
    let target: HarnessSession
    /// `target` とその子孫（`target` を先頭に seq 昇順）。
    let subtreeSessions: [HarnessSession]
    let cwd: String
    let contextProvider: HarnessContextProvider
    let fromKind: HarnessAgentKind
    let fromModel: String?
    /// 対象の正本のうち文脈に使う先頭件数（冒頭で枠切れしたターンを再投入するとき、そのターンを除く）。
    var targetEntryLimit: Int?
    /// 末尾の未完ターンを途中から引き継ぐ（実行済みのステップを要約して添える）。
    var inProgressTurnHint = false
  }

  let promptBlock: String?
  let recentTurnCount: Int
  let changedFiles: [HarnessHandoffChangedFile]
  let totalChangedFileCount: Int
  let resumableChildren: [HarnessHandoffResumableChild]
  let totalResumableChildCount: Int

  /// 呼び出し元は `contextProvider.withConnectionContext` 内で呼ぶ（子の役割を現時点の定義で検証するため）。
  static func extract(
    _ source: Source,
    boundaryGenerator: () -> String = HarnessMessages.defaultBoundary
  ) -> HarnessHandoffContext {
    let target = source.target
    let committed = target.transcript.committed
    let limited = source.targetEntryLimit.map { Array(committed.prefix(max(0, $0))) } ?? committed
    let targetEntries = HarnessTranscript.applyToolContents(limited)
    let anchors = childAnchors(in: targetEntries)
    let files = collectChangedFiles(
      target: target, sessions: source.subtreeSessions, targetEntries: targetEntries,
      anchors: anchors, cwd: source.cwd)
    let children = collectResumableChildren(
      target: target, sessions: source.subtreeSessions, provider: source.contextProvider)
    let childBlocks = children.selected.map { child in
      ChildBlock(
        entry: child.entry,
        excerpt: latestReport(of: child.session, targetEntries: targetEntries))
    }
    var turns = Array(splitTurns(targetEntries).suffix(maxRecentTurns))
    if source.inProgressTurnHint, let last = turns.indices.last, turns[last].status == nil {
      turns[last].isInProgress = true
    }
    let rendered = render(
      HandoffParts(
        files: files.selected, totalFiles: files.total, children: childBlocks,
        totalChildren: children.total, turns: turns),
      header: HeaderFacts(
        targetId: target.isRoot ? nil : target.id, fromKind: source.fromKind,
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

  // MARK: - 変更ファイル

  private struct DiffRecord {
    /// 新しさの比較キー（親の正本上のアンカー・セッション seq・エントリ位置・内容位置）。
    let order: [Int]
    let path: String
    let oldText: String?
    let newText: String
  }

  /// 対象セッションの正本上で、直接子ごとに最後に活動した位置（起動・続行・報告・質問）。
  private static func childAnchors(in targetEntries: [HarnessEntry]) -> [String: Int] {
    var anchors: [String: Int] = [:]
    for (index, entry) in targetEntries.enumerated() {
      switch entry {
      case .agentStarted(let info):
        anchors[info.child] = index
      case .agentResumed(let child, _, _):
        anchors[child] = index
      case .delivered(let items):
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
    target: HarnessSession,
    sessions: [HarnessSession],
    targetEntries: [HarnessEntry],
    anchors: [String: Int],
    cwd: String
  ) -> (selected: [HarnessHandoffChangedFile], total: Int) {
    var records: [DiffRecord] = []
    for session in sessions {
      let isTarget = session === target
      let entries =
        isTarget
        ? targetEntries : HarnessTranscript.applyToolContents(session.transcript.committed)
      let anchor =
        isTarget ? nil : (anchors[directChildId(of: session, under: target)] ?? -1)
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

  /// 選抜したファイルの差分だけを新しい順に最大 64 ブロック集計する。集計しきれないファイルは行数不明とする。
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

  /// 対象セッション直下の祖先（自身が直接子ならその ID）。
  private static func directChildId(
    of session: HarnessSession, under target: HarnessSession
  ) -> String {
    var cursor = session
    while let parent = cursor.parent, parent !== target {
      cursor = parent
    }
    return cursor.id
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

  // MARK: - 継続可能な直接子

  private struct ResumableChild {
    let session: HarnessSession
    let entry: HarnessHandoffResumableChild
  }

  /// 対象へ届いた最新の完了・失敗報告。無ければ子の最終ターンの最終応答。
  private static func latestReport(
    of child: HarnessSession, targetEntries: [HarnessEntry]
  ) -> String {
    for entry in targetEntries.reversed() {
      guard case .delivered(let items) = entry else { continue }
      if let item = items.last(where: {
        isChildReport($0.kind)
          && HarnessMessages.extractLeadingSessionId(from: $0.summary) == child.id
      }) {
        return item.shown
      }
    }
    let committed = child.transcript.committed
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

  // MARK: - 直近ターン

  struct Turn {
    var items: [HarnessDeliveredItem]
    var body: [HarnessEntry] = []
    var status: String?
    /// 枠切れで途中から引き継ぐ未完ターン。
    var isInProgress = false
  }

  /// 対象の正本を `.delivered` 起点でターンに分ける（終端は `.outcome` / `.cancelled` または次の `.delivered`）。
  private static func splitTurns(_ targetEntries: [HarnessEntry]) -> [Turn] {
    var turns: [Turn] = []
    var current: Turn?
    func close(status: String?) {
      guard var turn = current else { return }
      turn.status = status
      turns.append(turn)
      current = nil
    }
    for entry in targetEntries {
      switch entry {
      case .delivered(let items):
        close(status: nil)
        current = Turn(items: items)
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
    close(status: nil)
    return turns
  }

  /// `.thought` を除き、最後のツール世代の `.message` を連結する（空ならターン内の全 `.message`）。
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

  static func inputText(_ items: [HarnessDeliveredItem]) -> String {
    let visible = items.count == 1 ? items : items.filter { $0.kind != .notice }
    return visible.compactMap { item in
      inputLabel(item.kind).map { "[\($0)] \(item.shown)" }
    }.joined(separator: "\n")
  }

  private static func inputLabel(_ kind: HarnessDeliveryKind) -> String? {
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
  /// 対象の直接子のうち続行できるもの。役割ありの子は対象の役割から見た現時点の定義で検証し、役割なしの子は
  /// 対象が役割なしのときだけ続行できるとみなす。深さの上限に達した対象は `Agent` を持たないため空。
  private static func collectResumableChildren(
    target: HarnessSession,
    sessions: [HarnessSession],
    provider: HarnessContextProvider
  ) -> (selected: [ResumableChild], total: Int) {
    guard target.canSpawnChildByDepth else { return ([], 0) }
    let resumable = sessions.compactMap { child -> ResumableChild? in
      guard child.parentId == target.id, !child.isInitialConnectFailure,
        child.agentSessionId?.isEmpty == false
      else { return nil }
      if child.roleIdentity == nil, target.roleIdentity != nil { return nil }
      var role: String?
      if let identity = child.roleIdentity {
        guard
          case .available(let definition) = provider.resolveRoleForResume(
            identity, callerRole: target.roleIdentity),
          definition.identity == identity
        else { return nil }
        let sanitized = HarnessTextSanitizer.sanitizeTitle(identity.name)
        guard !sanitized.isEmpty else { return nil }
        role = sanitized
      }
      return ResumableChild(
        session: child,
        entry: HarnessHandoffResumableChild(
          id: child.id, role: role, kind: child.kind, model: child.currentModel))
    }
    let selected = resumable.sorted { $0.session.seq > $1.session.seq }
      .prefix(maxResumableChildren)
      .sorted { $0.session.seq < $1.session.seq }
    return (selected, resumable.count)
  }
}
