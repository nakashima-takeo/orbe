import Foundation

/// ACP の許可要求の裁定（自前ツール・承認ポリシー・`PermissionRequest` フックによる自動裁定と、利用者への問い合わせ）。
extension HarnessHub {
  /// 要求を受けた時点のターンと接続（再評価のたびに、同じターン・接続のままかを確かめる）。
  private struct PermissionOrigin {
    let turn: HarnessTurnState?
    let connectionToken: UInt64
  }

  private struct PermissionSubject {
    let request: HarnessACPPermissionRequest
    let merged: HarnessACPToolCallInfo
    let fallbackTitle: String?
    let historyTitle: String
  }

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
    let isSelfTool =
      isExcludedSelfTool
      || session.kind.isPermissionOfServer(
        request,
        merged: merged,
        server: HarnessMCPServer.serverName,
        toolNames: session.currentExposedTools,
        allowUnspecifiedTool: true
      )
    let subject = PermissionSubject(
      request: request, merged: merged, fallbackTitle: fallbackTitle,
      historyTitle: HarnessTranscript.resolvedToolTitle(
        merged: merged, fallbackTitle: fallbackTitle))
    if isExcludedSelfTool {
      session.emitEffect(
        session.transcript.markHarnessCall(request.toolCall.toolCallId, merged: merged)
      )
    }
    if isSelfTool, let autoOption = request.options.first(where: { $0.kind == .allowOnce }) {
      session.appendCommitted(.autoApproved(title: subject.historyTitle))
      return .selected(optionId: autoOption.optionId)
    }
    let origin = PermissionOrigin(turn: session.turn, connectionToken: session.connectionToken)
    if let decided = await decideAutomatically(
      subject, for: session, origin: origin, evaluatesHooks: !isSelfTool)
    {
      return decided
    }
    return await enqueuePermissionInquiry(subject, for: session)
  }

  /// 承認ポリシーとフックで裁定する。`nil` は利用者への問い合わせ。フックの評価中に承認ポリシーが変わった・評価が
  /// 取り消されたときは、その結果を捨てて最新の状態で評価し直す。`evaluatesHooks` が偽ならフックを起動しない。
  private func decideAutomatically(
    _ subject: PermissionSubject, for session: HarnessSession, origin: PermissionOrigin,
    evaluatesHooks: Bool
  ) async -> HarnessACPPermissionOutcome? {
    let payload = HarnessHookPermissionPayload(
      tool: HarnessHookToolPayload(
        call: subject.merged, kind: session.kind, title: subject.historyTitle),
      options: subject.request.options)
    while true {
      guard isPermissionAlive(session, origin: origin) else { return .cancelled }
      if isStricteningFromNever {
        await waitForStricteningSwitch()
        continue
      }
      if approvalPolicy == .never {
        guard let option = Self.selectAutoApproveOption(from: subject.request.options) else {
          return nil
        }
        session.appendCommitted(.autoApproved(title: subject.historyTitle))
        return .selected(optionId: option.optionId)
      }
      guard evaluatesHooks else { return nil }
      let evaluation = await evaluatePermissionHooks(payload, for: session)
      guard isPermissionAlive(session, origin: origin) else { return .cancelled }
      switch evaluation {
      case .terminating:
        return .cancelled
      case .cancelled:
        continue
      case .decided(let decision):
        if approvalPolicy == .never { continue }
        return selectHookDecision(decision, subject: subject, for: session)
      }
    }
  }

  private func selectHookDecision(
    _ decision: HarnessHookPermissionDecision, subject: PermissionSubject,
    for session: HarnessSession
  ) -> HarnessACPPermissionOutcome? {
    switch decision {
    case .allow:
      guard let option = subject.request.options.first(where: { $0.kind == .allowOnce }) else {
        return nil
      }
      session.appendCommitted(.autoApproved(title: subject.historyTitle))
      return .selected(optionId: option.optionId)
    case .deny:
      guard let option = subject.request.options.first(where: { $0.kind == .rejectOnce }) else {
        return nil
      }
      return .selected(optionId: option.optionId)
    case .delegate:
      return nil
    }
  }

  private func isPermissionAlive(_ session: HarnessSession, origin: PermissionOrigin) -> Bool {
    !closing
      && !(hookRunner?.isTerminating ?? false)
      && session.acceptsTools
      && session.turn === origin.turn
      && session.connectionToken == origin.connectionToken
      && session.process == .ready
      && session.connection?.hasExited == false
      && !Task.isCancelled
  }

  private func enqueuePermissionInquiry(
    _ subject: PermissionSubject, for session: HarnessSession
  ) async -> HarnessACPPermissionOutcome {
    let merged = subject.merged
    let previewOptions = HarnessTextSanitizer.sanitizePermissionOptions(subject.request.options)
    let previewContent = HarnessTextSanitizer.sanitizePermissionContent(merged.content)
    let previewInput = HarnessTextSanitizer.formatPermissionRawInput(merged.rawInput)
    let inquiry = HarnessPermissionInquiry(
      toolCallId: subject.request.toolCall.toolCallId,
      title: HarnessTranscript.resolvedApprovalTitle(
        merged: merged, fallbackTitle: subject.fallbackTitle),
      kind: merged.kind, options: previewOptions, content: previewContent.items,
      contentTruncated: previewContent.truncated, rawInput: previewInput.text,
      rawInputTruncated: previewInput.truncated
    )
    return await inquiryQueue.enqueuePermission(
      sessionId: session.id, inquiry: inquiry, historyTitle: subject.historyTitle
    ) { [weak self] in
      guard let self, !self.closing else { return }
      self.notify(.inquiriesChanged)
      self.notify(.sessionsChanged)
    }
  }
}
