import Foundation

extension HarnessSession {
  func runTurn() async {
    guard let host, let conn = connection, !stopped, !host.isClosing else { return }
    let batch = inbox
    inbox.removeAll()
    guard !batch.isEmpty else { return }

    let deliveries = batch.map(\.delivery)
    let turnState = HarnessTurnState()
    turn = turnState
    emitEffect(transcript.startTurn())
    appendCommitted(.delivered(items: deliveries.map(HarnessDeliveredItem.init(from:))))
    host.onSessionStateChanged(self)

    let promptText = HarnessMessages.formatTurnPrompt(deliveries)
    let token = connectionToken
    let result: HarnessTurnResult

    do {
      let stopReason = try await conn.prompt(promptText)
      result = Self.turnResult(for: stopReason, cancelled: turnState.cancelled)
    } catch {
      if let cause = turnState.cancelled {
        result = .cancelled(cause)
      } else if case HarnessACPError.processExited(let reason) = error {
        if isRoot, token == connectionToken, !stopped, !host.isClosing, reason.cause != .requested {
          // `turn != nil` のまま呼ぶことで同期整理が 1 件の `cancelled(exit)` を確定できる。
          host.onTopSessionExited(reason)
          turn = nil
          return
        }
        result = .failed(reason.description)
      } else {
        result = .failed(Self.describeError(error))
      }
    }

    if host.isClosing {
      turn = nil
      return
    }
    let closeTools: Bool
    if case .completed = result { closeTools = false } else { closeTools = true }
    emitEffect(transcript.endTurn(closeRunningTools: closeTools))
    turn = nil
    host.onSessionTurnEnded(self, result: result)
    host.onSessionStateChanged(self)
  }

  func releaseConnection(exited: Bool) async {
    guard let conn = connection else {
      process = .none
      return
    }
    let server = mcpServer
    connection = nil
    mcpServer = nil
    connectionToken &+= 1
    process = .closing
    await closeConnection(conn, server: server)
    transcript.resetConnectionToolTracking()
    process = .none
    if let host, !host.isClosing {
      emitEffect(transcript.closeRunning())
      appendCommitted(.released(exited: exited))
      host.onSessionStateChanged(self)
    }
  }

  func makeACPEvents(token: UInt64) -> HarnessACPEvents {
    HarnessACPEvents(
      onUpdate: { [weak self] update in
        MainActor.assumeIsolated {
          self?.handleUpdate(update, token: token)
        }
      },
      onPermission: { [weak self] request in
        guard let self else { return .cancelled }
        return await self.handlePermission(request, token: token)
      },
      onExit: { [weak self] reason in
        MainActor.assumeIsolated {
          self?.handleExit(reason, token: token)
        }
      }
    )
  }

  func isActiveConnection(token: UInt64) -> Bool {
    token == connectionToken && !openCancelled && !stopped
  }

  private func handleUpdate(_ update: HarnessACPSessionUpdate, token: UInt64) {
    guard isActiveConnection(token: token), let host, !host.isClosing else { return }
    if case .configOptionUpdate(let options) = update {
      let choice = Self.resolveModelChoice(from: options)
      latestModelChoice = choice
      if let current = choice?.currentValue { currentModel = current }
      host.onSessionConfigUpdated(self, modelChoice: choice)
      return
    }
    emitEffect(transcript.apply(update, kind: kind, exposedTools: currentExposedTools))
  }

  private func handlePermission(
    _ request: HarnessACPPermissionRequest,
    token: UInt64
  ) async -> HarnessACPPermissionOutcome {
    guard isActiveConnection(token: token), let host, !host.isClosing, acceptsTools,
      !Task.isCancelled
    else {
      return .cancelled
    }
    return await host.handlePermission(request, for: self)
  }

  private func handleExit(_ reason: HarnessACPExitReason, token: UInt64) {
    guard isActiveConnection(token: token), let host, !host.isClosing else { return }
    if isRoot {
      if reason.cause != .requested {
        host.onTopSessionExited(reason)
      }
      return
    }
    reconcile()
  }

  private static func turnResult(
    for stopReason: HarnessACPStopReason,
    cancelled: HarnessCancelCause?
  ) -> HarnessTurnResult {
    if let cancelled { return .cancelled(cancelled) }
    switch stopReason {
    case .endTurn: return .completed
    case .cancelled, .maxTokens, .maxTurnRequests, .refusal:
      return .failed("ターンが終了しました（stopReason: \(stopReason.rawValue)）。")
    }
  }

  private static func resolveModelChoice(
    from options: [HarnessACPConfigOption]
  ) -> HarnessModelChoice? {
    guard let option = options.first(where: { $0.category == "model" }) else { return nil }
    return HarnessModelChoice(
      configId: option.id,
      currentValue: option.currentValue,
      options: option.options
    )
  }
}
