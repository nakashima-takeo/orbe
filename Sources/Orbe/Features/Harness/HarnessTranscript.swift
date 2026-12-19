import Foundation

/// 1 セッションの確定履歴・進行中表示・`toolEpoch`・遅延 `tool-content`・メタ補完を管理する。
@MainActor
final class HarnessTranscript {
  struct Effect: Equatable {
    var appended: [HarnessEntry] = []
    var pendingChanged = false
  }

  private enum SpeechKind {
    case message
    case thought
  }

  private struct ActiveSpeech {
    let kind: SpeechKind
    var text: String
    var epoch: Int
  }

  private(set) var committed: [HarnessEntry]
  var runningOrder: [String] = []
  var runningById: [String: HarnessToolEntry] = [:]
  var runningToolEpochs: [String: Int] = [:]
  private var activeSpeech: ActiveSpeech?
  var toolEpoch = 0
  var turnEpochBase = 0
  private var turnStart = 0
  private var committedSpeechEpochs: [Int: Int] = [:]
  var mergedCalls: [String: HarnessACPToolCallInfo] = [:]
  var harnessCallIds: Set<String> = []
  var harnessCallTitles: [String: String] = [:]
  var finishedToolTitles: [String: String] = [:]

  init(restored: [HarnessEntry] = []) {
    self.committed = restored
    for entry in restored {
      switch entry {
      case .tool(let tool):
        finishedToolTitles[tool.id] = tool.title
      case .parentHandoff:
        finishedToolTitles.removeAll()
      default:
        break
      }
    }
  }

  var pending: [HarnessPendingEntry] {
    var items: [HarnessPendingEntry] = runningOrder.compactMap { id in
      runningById[id].map(HarnessPendingEntry.tool)
    }
    if let speech = activeSpeech {
      switch speech.kind {
      case .message: items.append(.message(text: speech.text))
      case .thought: items.append(.thought(text: speech.text))
      }
    }
    return items
  }

  var activeWorkingPhase: HarnessLivePhase {
    if activeSpeech?.kind == .message { return .streaming }
    if !runningOrder.isEmpty { return .runningTool }
    if activeSpeech?.kind == .thought { return .thinking }
    return .waitingResponse
  }

  var activeToolDetail: HarnessLiveToolDetail? {
    guard let lastId = runningOrder.last, let tool = runningById[lastId] else { return nil }
    return tool.liveDetail
  }

  var activeThoughtExcerpt: String? {
    guard let speech = activeSpeech, speech.kind == .thought else { return nil }
    return Self.extractThoughtExcerpt(from: speech.text)
  }

  static func extractThoughtExcerpt(from text: String) -> String? {
    var start = text.startIndex
    let end = text.endIndex
    while start < end {
      let lineEnd = text[start..<end].firstIndex(where: \.isNewline) ?? end
      if start < lineEnd,
        let sanitized = HarnessTextSanitizer.sanitizeOptionalTitle(
          String(text[start..<lineEnd]), limit: 120)
      {
        return sanitized
      }
      start = lineEnd < end ? text.index(after: lineEnd) : end
    }
    return nil
  }

  @discardableResult
  func startTurn() -> Effect {
    var effect = Effect()
    flushSpeech(into: &effect)
    turnStart = committed.count
    committedSpeechEpochs.removeAll()
    toolEpoch += 1
    turnEpochBase = toolEpoch
    return effect
  }

  @discardableResult
  func add(_ entry: HarnessEntry) -> Effect {
    var effect = Effect()
    if case .toolContent = entry {
      appendEntry(entry, into: &effect)
      return effect
    }
    flushSpeech(into: &effect)
    appendEntry(entry, into: &effect)
    if entry.advancesToolEpoch {
      toolEpoch += 1
    }
    if case .tool(let tool) = entry {
      finishedToolTitles[tool.id] = tool.title
    }
    return effect
  }

  @discardableResult
  func apply(
    _ update: HarnessACPSessionUpdate,
    kind: HarnessAgentKind,
    excludedTools: Set<String>
  ) -> Effect {
    var effect = Effect()
    switch update {
    case .agentMessageChunk(let text):
      appendSpeech(kind: .message, text: text, into: &effect)
    case .agentThoughtChunk(let text):
      appendSpeech(kind: .thought, text: text, into: &effect)
    case .toolCall(let info), .toolCallUpdate(let info):
      handleToolEvent(info, kind: kind, excludedTools: excludedTools, into: &effect)
    case .configOptionUpdate, .usageUpdate:
      break
    }
    return effect
  }

  @discardableResult
  func endTurn(closeRunningTools: Bool) -> Effect {
    var effect = Effect()
    flushSpeech(into: &effect)
    if closeRunningTools {
      closeRunningToolsOnly(into: &effect)
    }
    return effect
  }

  @discardableResult
  func closeRunning() -> Effect {
    var effect = Effect()
    flushSpeech(into: &effect)
    closeRunningToolsOnly(into: &effect)
    return effect
  }

  func finalMessage() -> String {
    var chunks: [String] = []
    if turnStart < committed.count {
      for index in turnStart..<committed.count {
        if committedSpeechEpochs[index] == toolEpoch,
          case .message(let text) = committed[index]
        {
          chunks.append(text)
        }
      }
    }
    if let speech = activeSpeech, speech.kind == .message, speech.epoch == toolEpoch {
      chunks.append(speech.text)
    }
    return chunks.joined().trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// 進行中の応答本文の UTF-8 長（進行中の発話が応答本文でなければ 0）。
  var activeMessageUTF8Count: Int {
    guard let speech = activeSpeech, speech.kind == .message else { return 0 }
    return speech.text.utf8.count
  }

  /// 進行中の応答本文を指定の UTF-8 位置以降で切り落とす（`agy` の上限到達警告を履歴・表示へ残さない）。
  /// 全体を切り落としたときも進行中表示の変化を返す。
  func trimActiveSpeech(fromUTF8Offset offset: Int) -> Effect {
    guard var speech = activeSpeech, speech.kind == .message else { return Effect() }
    let utf8 = speech.text.utf8
    guard offset < utf8.count else { return Effect() }
    guard offset > 0,
      let cut = utf8.index(utf8.startIndex, offsetBy: offset, limitedBy: utf8.endIndex),
      let prefix = String(utf8[..<cut])
    else {
      activeSpeech = nil
      return Effect(pendingChanged: true)
    }
    speech.text = prefix
    activeSpeech = speech
    return Effect(pendingChanged: true)
  }

  /// 指定位置以降に、ツールの実行・ハーネスツールの受理・空白以外の応答のいずれかが確定しているか。
  func hasProgress(since start: Int) -> Bool {
    guard start < committed.count else { return false }
    return committed[start...].contains { entry in
      switch entry {
      case .tool, .skillAccepted, .agentStarted, .agentResumed, .askParentAccepted,
        .askUserAccepted, .toolRejected:
        true
      case .message(let text):
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      default:
        false
      }
    }
  }

  func mergedToolCall(for incoming: HarnessACPToolCallInfo) -> HarnessACPToolCallInfo {
    Self.mergeToolCall(existing: mergedCalls[incoming.toolCallId], incoming: incoming)
  }

  func isHarnessCall(_ id: String) -> Bool {
    harnessCallIds.contains(id)
  }

  func resetConnectionToolTracking() {
    harnessCallIds.removeAll()
    harnessCallTitles.removeAll()
    mergedCalls.removeAll()
    runningToolEpochs.removeAll()
  }

  /// 親ハンドオフ確定時に、新 CLI が再利用する `toolCallId` を旧世代の完了済みツールと照合しないよう追跡を空にする。
  func resetToolTrackingForHandoff() {
    resetConnectionToolTracking()
    finishedToolTitles.removeAll()
  }

  /// 未永続化の空会話で親を置き換えるとき、確定履歴・進行中表示・世代・ツール追跡を初期状態へ戻す。
  func resetForUnmaterializedHandoff() {
    committed.removeAll()
    runningOrder.removeAll()
    runningById.removeAll()
    activeSpeech = nil
    toolEpoch = 0
    turnEpochBase = 0
    turnStart = 0
    committedSpeechEpochs.removeAll()
    resetToolTrackingForHandoff()
  }

  func rewindToolEpoch(from startedEpoch: Int) {
    guard startedEpoch > turnEpochBase else { return }
    for (index, epoch) in committedSpeechEpochs where epoch >= startedEpoch {
      committedSpeechEpochs[index] = epoch - 1
    }
    if var speech = activeSpeech, speech.epoch >= startedEpoch {
      speech.epoch -= 1
      activeSpeech = speech
    }
    for (toolId, epoch) in runningToolEpochs where epoch >= startedEpoch {
      runningToolEpochs[toolId] = epoch - 1
    }
    toolEpoch -= 1
  }

  func lastBoundary() -> HarnessBoundary? {
    for entry in committed.reversed() {
      switch entry {
      case .outcome(let outcome): return .outcome(outcome)
      case .cancelled(let cause, let waits): return .cancelled(cause: cause, waits: waits)
      default: continue
      }
    }
    return nil
  }

  func endsInsideTurn() -> Bool {
    for entry in committed.reversed() {
      switch entry {
      case .delivered: return true
      case .outcome, .cancelled: return false
      default: continue
      }
    }
    return false
  }

  func hasUndeliveredAfterLastBoundary() -> Bool {
    for entry in committed.reversed() {
      switch entry {
      case .undelivered: return true
      case .outcome, .cancelled: return false
      default: continue
      }
    }
    return false
  }

  /// 直近ターン以降の最新 `.undelivered` を返す（再起動を繰り返しても重複投入しない）。
  func trailingUndelivered() -> [HarnessDelivery] {
    for entry in committed.reversed() {
      switch entry {
      case .undelivered(let items): return items
      case .delivered, .outcome: return []
      default: continue
      }
    }
    return []
  }

  func appendEntry(_ entry: HarnessEntry, into effect: inout Effect) {
    committed.append(entry)
    effect.appended.append(entry)
  }

  func flushSpeech(into effect: inout Effect) {
    guard let speech = activeSpeech else { return }
    activeSpeech = nil
    effect.pendingChanged = true
    let index = committed.count
    switch speech.kind {
    case .message:
      committedSpeechEpochs[index] = speech.epoch
      appendEntry(.message(text: speech.text), into: &effect)
    case .thought:
      appendEntry(.thought(text: speech.text), into: &effect)
    }
  }

  private func appendSpeech(kind: SpeechKind, text: String, into effect: inout Effect) {
    guard !text.isEmpty else { return }
    if var current = activeSpeech, current.kind == kind, current.epoch == toolEpoch {
      current.text.append(text)
      activeSpeech = current
    } else {
      flushSpeech(into: &effect)
      activeSpeech = ActiveSpeech(kind: kind, text: text, epoch: toolEpoch)
    }
    effect.pendingChanged = true
  }
}
