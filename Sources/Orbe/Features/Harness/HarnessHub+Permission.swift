import Foundation

/// ACP の権限要求の裁定（自前ツール・承認ポリシーによる自動許可と、利用者への問い合わせ）。
extension HarnessHub {
  func handlePermission(
    _ request: HarnessACPPermissionRequest,
    for session: HarnessSession
  ) async -> HarnessACPPermissionOutcome {
    // 終端・中断後の `.autoApproved` 記録や `.selected` 返却を防ぐため自動許可より先に評価する。
    guard !closing, session.acceptsTools, !Task.isCancelled else { return .cancelled }
    let merged = session.transcript.mergedToolCall(for: request.toolCall)
    let fallbackTitle = session.transcript.harnessCallTitles[request.toolCall.toolCallId]
    let isExcludedSelfTool =
      session.transcript.isHarnessCall(request.toolCall.toolCallId)
      || session.kind.isPermissionOfServer(
        request,
        merged: merged,
        server: HarnessMCPServer.serverName,
        toolNames: session.currentTranscriptExcludedTools,
        allowUnspecifiedTool: false
      )
    let isAutoApproveSelfTool =
      isExcludedSelfTool
      || session.kind.isPermissionOfServer(
        request,
        merged: merged,
        server: HarnessMCPServer.serverName,
        toolNames: session.currentExposedTools,
        allowUnspecifiedTool: true
      )

    let historyTitle = HarnessTranscript.resolvedToolTitle(
      merged: merged, fallbackTitle: fallbackTitle)
    if isExcludedSelfTool {
      session.emitEffect(
        session.transcript.markHarnessCall(request.toolCall.toolCallId, merged: merged)
      )
    }
    if isAutoApproveSelfTool {
      if let autoOption = request.options.first(where: { $0.kind == .allowOnce }) {
        session.appendCommitted(.autoApproved(title: historyTitle))
        return .selected(optionId: autoOption.optionId)
      }
    }
    let isStricteningFromNever = approvalPolicySwitchTarget.map { $0 != .never } ?? false
    if approvalPolicy == .never, !isStricteningFromNever,
      let autoOption = Self.selectAutoApproveOption(from: request.options)
    {
      session.appendCommitted(.autoApproved(title: historyTitle))
      return .selected(optionId: autoOption.optionId)
    }

    let previewOptions = HarnessTextSanitizer.sanitizePermissionOptions(request.options)
    let previewContent = HarnessTextSanitizer.sanitizePermissionContent(merged.content)
    let previewInput = HarnessTextSanitizer.formatPermissionRawInput(merged.rawInput)
    let inquiry = HarnessPermissionInquiry(
      toolCallId: request.toolCall.toolCallId,
      title: HarnessTranscript.resolvedApprovalTitle(merged: merged, fallbackTitle: fallbackTitle),
      kind: merged.kind, options: previewOptions, content: previewContent.items,
      contentTruncated: previewContent.truncated, rawInput: previewInput.text,
      rawInputTruncated: previewInput.truncated
    )
    return await inquiryQueue.enqueuePermission(
      sessionId: session.id, inquiry: inquiry, historyTitle: historyTitle
    ) { [weak self] in
      guard let self, !self.closing else { return }
      self.notify(.inquiriesChanged)
      self.notify(.sessionsChanged)
    }
  }
}
