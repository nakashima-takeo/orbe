import Foundation

extension HarnessTranscript {
  static func applyToolContents(_ entries: [HarnessEntry]) -> [HarnessEntry] {
    var result: [HarnessEntry] = []
    result.reserveCapacity(entries.count)
    var toolIndexById: [String: Int] = [:]

    for entry in entries {
      switch entry {
      case .tool(let tool):
        toolIndexById[tool.id] = result.count
        result.append(entry)
      case .parentHandoff:
        toolIndexById.removeAll()
        result.append(entry)
      case .toolContent(let id, _, let content):
        if let index = toolIndexById[id], case .tool(var tool) = result[index] {
          tool.content = content
          result[index] = .tool(tool)
        } else {
          result.append(entry)
        }
      default:
        result.append(entry)
      }
    }
    return result
  }

  func handleToolEvent(
    _ info: HarnessACPToolCallInfo,
    kind: HarnessAgentKind,
    excludedTools: Set<String>,
    isStoppedByHandoff: Bool,
    into effect: inout Effect
  ) {
    let id = info.toolCallId
    if harnessCallIds.contains(id) {
      if let title = sanitizedToolTitle(info.title) ?? sanitizedToolTitle(info.name) {
        harnessCallTitles[id] = title
      }
      return
    }
    let merged = Self.mergeToolCall(existing: mergedCalls[id], incoming: info)
    if kind.isToolOfServer(merged, server: HarnessMCPServer.serverName, toolNames: excludedTools) {
      markHarnessCall(id, merged: merged, into: &effect)
      return
    }
    if let finishedTitle = finishedToolTitles[id] {
      recordDelayedToolContent(info, id: id, fallbackTitle: finishedTitle, into: &effect)
      return
    }
    mergedCalls[id] = merged

    let extra = kind.extraOutput(from: info).map(HarnessTextSanitizer.sanitizeOutput) ?? ""
    if var existing = runningById[id] {
      updateRunningTool(&existing, with: info, extraOutput: extra)
      runningById[id] = existing
      effect.pendingChanged = true
      if existing.status == .completed || existing.status == .failed {
        finishTool(id: id, isStoppedByHandoff: isStoppedByHandoff, into: &effect)
      }
    } else {
      startNewTool(id: id, merged: merged, extraOutput: extra, into: &effect)
    }
  }

  @discardableResult
  func preparePermission(
    forToolCallId id: String,
    merged: HarnessACPToolCallInfo,
    isExcludedSelfTool: Bool
  ) -> Effect {
    var effect = Effect()
    if isExcludedSelfTool {
      markHarnessCall(id, merged: merged, into: &effect)
    }
    if runningById[id] == nil && finishedToolTitles[id] == nil {
      flushSpeech(into: &effect)
    }
    return effect
  }

  private func markHarnessCall(
    _ id: String,
    merged: HarnessACPToolCallInfo,
    into effect: inout Effect
  ) {
    harnessCallIds.insert(id)
    if let title = sanitizedToolTitle(merged.title) ?? sanitizedToolTitle(merged.name) {
      harnessCallTitles[id] = title
    }
    mergedCalls.removeValue(forKey: id)
    if runningById.removeValue(forKey: id) != nil {
      runningOrder.removeAll { $0 == id }
      effect.pendingChanged = true
      if let startedEpoch = runningToolEpochs.removeValue(forKey: id) {
        rewindToolEpoch(from: startedEpoch)
      }
    }
  }

  func closeRunningToolsOnly(into effect: inout Effect) {
    guard !runningOrder.isEmpty else { return }
    let order = runningOrder
    let items = runningById
    runningOrder.removeAll()
    runningById.removeAll()
    for id in order {
      guard var entry = items[id] else { continue }
      entry.status = .unknown
      finishedToolTitles[id] = entry.title
      mergedCalls.removeValue(forKey: id)
      runningToolEpochs.removeValue(forKey: id)
      appendEntry(.tool(entry), into: &effect)
    }
    effect.pendingChanged = true
  }

  static func resolvedToolTitle(
    merged: HarnessACPToolCallInfo,
    fallbackTitle: String? = nil
  ) -> String {
    let limit = HarnessTextSanitizer.maxToolTitleLimit
    return HarnessTextSanitizer.sanitizeOptionalTitle(merged.title, limit: limit)
      ?? HarnessTextSanitizer.sanitizeOptionalTitle(merged.name, limit: limit)
      ?? HarnessTextSanitizer.sanitizeOptionalTitle(fallbackTitle, limit: limit)
      ?? HarnessTextSanitizer.sanitizeOptionalTitle(merged.toolCallId, limit: limit)
      ?? "tool"
  }

  static func resolvedApprovalTitle(
    merged: HarnessACPToolCallInfo,
    fallbackTitle: String? = nil
  ) -> String {
    let limit = HarnessTextSanitizer.maxToolTitleLimit
    return HarnessTextSanitizer.sanitizeOptionalApprovalSingleLine(merged.title, limit: limit)
      ?? HarnessTextSanitizer.sanitizeOptionalApprovalSingleLine(merged.name, limit: limit)
      ?? HarnessTextSanitizer.sanitizeOptionalApprovalSingleLine(fallbackTitle, limit: limit)
      ?? HarnessTextSanitizer.sanitizeOptionalApprovalSingleLine(merged.toolCallId, limit: limit)
      ?? "tool"
  }

  static func mergeToolCall(
    existing: HarnessACPToolCallInfo?,
    incoming: HarnessACPToolCallInfo
  ) -> HarnessACPToolCallInfo {
    HarnessACPToolCallInfo(
      toolCallId: incoming.toolCallId,
      title: nonEmpty(incoming.title) ?? nonEmpty(existing?.title),
      name: nonEmpty(incoming.name) ?? nonEmpty(existing?.name),
      kind: nonEmpty(incoming.kind) ?? nonEmpty(existing?.kind),
      status: incoming.status ?? existing?.status,
      content: existing == nil
        ? incoming.content
        : (incoming.content.flatMap { $0.isEmpty ? nil : $0 } ?? existing?.content),
      rawInput: incoming.rawInput ?? existing?.rawInput,
      rawOutput: incoming.rawOutput ?? existing?.rawOutput,
      meta: mergeDictionaries(existing?.meta, incoming.meta)
    )
  }

  private static func nonEmpty(_ value: String?) -> String? {
    guard let value, !value.isEmpty else { return nil }
    return value
  }

  private func recordDelayedToolContent(
    _ info: HarnessACPToolCallInfo,
    id: String,
    fallbackTitle: String,
    into effect: inout Effect
  ) {
    guard let content = info.content, !content.isEmpty else { return }
    let title = sanitizedToolTitle(info.title) ?? fallbackTitle
    finishedToolTitles[id] = title
    appendEntry(.toolContent(id: id, title: title, content: content), into: &effect)
  }

  private func updateRunningTool(
    _ entry: inout HarnessToolEntry,
    with info: HarnessACPToolCallInfo,
    extraOutput: String
  ) {
    if let title = sanitizedToolTitle(info.title) { entry.title = title }
    if let toolKind = Self.nonEmpty(info.kind) { entry.kind = toolKind }
    if let status = info.status { entry.status = HarnessToolEntryStatus(acpStatus: status) }
    if let content = info.content, !content.isEmpty { entry.content = content }
    if !extraOutput.isEmpty { entry.output.append(extraOutput) }
  }

  private func startNewTool(
    id: String,
    merged: HarnessACPToolCallInfo,
    extraOutput: String,
    into effect: inout Effect
  ) {
    flushSpeech(into: &effect)
    let title = Self.resolvedToolTitle(merged: merged)
    let status = merged.status.map(HarnessToolEntryStatus.init(acpStatus:)) ?? .pending
    let entry = HarnessToolEntry(
      id: id,
      title: title,
      kind: merged.kind,
      status: status,
      content: merged.content ?? [],
      output: extraOutput
    )
    toolEpoch += 1
    if status == .completed || status == .failed {
      finishedToolTitles[id] = title
      mergedCalls.removeValue(forKey: id)
      appendEntry(.tool(entry), into: &effect)
      effect.completedTools.append(CompletedTool(call: merged, entry: entry))
    } else {
      runningOrder.append(id)
      runningById[id] = entry
      runningToolEpochs[id] = toolEpoch
      effect.pendingChanged = true
    }
  }

  private func finishTool(id: String, isStoppedByHandoff: Bool, into effect: inout Effect) {
    guard var entry = runningById.removeValue(forKey: id) else { return }
    // ACP v1 のツールの状態には中断を表すものが無く、打ち切られたツールも failed で返ることがある。
    if isStoppedByHandoff, entry.status == .failed { entry.status = .unknown }
    runningOrder.removeAll { $0 == id }
    finishedToolTitles[id] = entry.title
    let merged = mergedCalls.removeValue(forKey: id)
    runningToolEpochs.removeValue(forKey: id)
    appendEntry(.tool(entry), into: &effect)
    if let merged { effect.completedTools.append(CompletedTool(call: merged, entry: entry)) }
    effect.pendingChanged = true
  }

  private func sanitizedToolTitle(_ raw: String?) -> String? {
    HarnessTextSanitizer.sanitizeOptionalTitle(raw, limit: HarnessTextSanitizer.maxToolTitleLimit)
  }

  private static func mergeDictionaries(
    _ base: [String: HarnessJSONValue]?,
    _ overlay: [String: HarnessJSONValue]?
  ) -> [String: HarnessJSONValue]? {
    guard let overlay else { return base }
    guard var merged = base else { return overlay }
    for (key, value) in overlay {
      if case .object(let lhs) = merged[key], case .object(let rhs) = value,
        let nested = mergeDictionaries(lhs, rhs)
      {
        merged[key] = .object(nested)
      } else {
        merged[key] = value
      }
    }
    return merged
  }
}
