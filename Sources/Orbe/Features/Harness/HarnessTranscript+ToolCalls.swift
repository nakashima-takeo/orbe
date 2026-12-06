import Foundation

extension HarnessTranscript {
  func handleToolEvent(
    _ info: HarnessACPToolCallInfo,
    kind: HarnessAgentKind,
    exposedTools: Set<String>,
    into effect: inout Effect
  ) {
    let id = info.toolCallId
    guard !harnessCallIds.contains(id) else { return }
    let merged = Self.mergeToolCall(existing: mergedCalls[id], incoming: info)
    if kind.isToolOfServer(merged, server: HarnessMCPServer.serverName, exposedTools: exposedTools)
    {
      harnessCallIds.insert(id)
      mergedCalls.removeValue(forKey: id)
      if runningById.removeValue(forKey: id) != nil {
        runningOrder.removeAll { $0 == id }
        effect.pendingChanged = true
      }
      return
    }
    mergedCalls[id] = merged

    if let finishedTitle = finishedToolTitles[id] {
      recordDelayedToolContent(info, id: id, fallbackTitle: finishedTitle, into: &effect)
      return
    }

    let extra = kind.extraOutput(from: info).map(HarnessTextSanitizer.sanitizeOutput) ?? ""
    if var existing = runningById[id] {
      updateRunningTool(&existing, with: info, extraOutput: extra)
      runningById[id] = existing
      effect.pendingChanged = true
      if existing.status == .completed || existing.status == .failed {
        finishTool(id: id, into: &effect)
      }
    } else {
      startNewTool(id: id, merged: merged, extraOutput: extra, into: &effect)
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
      trimMergedPayload(id: id)
      appendEntry(.tool(entry), into: &effect)
    }
    effect.pendingChanged = true
  }

  static func mergeToolCall(
    existing: HarnessACPToolCallInfo?,
    incoming: HarnessACPToolCallInfo
  ) -> HarnessACPToolCallInfo {
    guard let existing else { return incoming }
    return HarnessACPToolCallInfo(
      toolCallId: incoming.toolCallId,
      title: incoming.title ?? existing.title,
      name: incoming.name ?? existing.name,
      kind: incoming.kind ?? existing.kind,
      status: incoming.status ?? existing.status,
      content: incoming.content ?? existing.content,
      rawInput: incoming.rawInput ?? existing.rawInput,
      rawOutput: incoming.rawOutput ?? existing.rawOutput,
      meta: mergeDictionaries(existing.meta, incoming.meta)
    )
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
    if let toolKind = info.kind { entry.kind = toolKind }
    if let status = info.status { entry.status = HarnessToolEntryStatus(acpStatus: status) }
    if let content = info.content { entry.content = content }
    if !extraOutput.isEmpty { entry.output.append(extraOutput) }
  }

  private func startNewTool(
    id: String,
    merged: HarnessACPToolCallInfo,
    extraOutput: String,
    into effect: inout Effect
  ) {
    flushSpeech(into: &effect)
    let title = sanitizedToolTitle(merged.title) ?? sanitizedToolTitle(merged.name) ?? id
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
      trimMergedPayload(id: id)
      appendEntry(.tool(entry), into: &effect)
    } else {
      runningOrder.append(id)
      runningById[id] = entry
      effect.pendingChanged = true
    }
  }

  private func finishTool(id: String, into effect: inout Effect) {
    flushSpeech(into: &effect)
    guard let entry = runningById.removeValue(forKey: id) else { return }
    runningOrder.removeAll { $0 == id }
    finishedToolTitles[id] = entry.title
    trimMergedPayload(id: id)
    appendEntry(.tool(entry), into: &effect)
    effect.pendingChanged = true
  }

  private func trimMergedPayload(id: String) {
    guard let current = mergedCalls[id] else { return }
    mergedCalls[id] = HarnessACPToolCallInfo(
      toolCallId: current.toolCallId,
      title: current.title,
      name: current.name,
      kind: current.kind,
      status: current.status,
      content: nil,
      rawInput: current.rawInput,
      rawOutput: nil,
      meta: current.meta
    )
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
