import Foundation
import os

enum HarnessRewindFailure: Error, Equatable {
  case cancelled
  case notConnected
}

extension HarnessHub {
  var sessionHistories: [HarnessSessionHistory] { sessionList.map(\.history) }

  var canRewind: Bool {
    parentHandoffBlocker == nil && !isRootTurnActive && rootSession.recoveryWait == nil
  }

  func rewind(to entryIndex: Int, sending text: String) async throws(HarnessRewindFailure) {
    let root = rootSession
    guard canRewind, let plan = HarnessRewindPlan(to: entryIndex, in: sessionHistories)
    else {
      throw .notConnected
    }
    let settings = plan.root.settings
    let replacement = ConnectionReplacementSpec(
      session: root,
      request: .init(
        purpose: .rewind, targetKind: settings.kind, opening: plan.opening,
        initialModel: settings.model, initialModelMode: root.resumedModelMode,
        effortScene: .reconnect(model: settings.model, effort: settings.effort?.desired),
        extractContext: {
          plan.opening == .new ? self.lastHandoffContext(of: plan.histories) : nil
        }))
    do {
      try await replaceConnection(replacement) { committed, _ in
        self.truncateHistory(with: plan)
        root.appendFallbacks(of: committed)
        self.store?.appendInputHistory(cwd: self.cwd, text: text)
        self.send(self.utterance(text))
      }
    } catch {
      switch error {
      case .closing, .cancelled, .aborted:
        throw .cancelled
      case .conflicted, .notSelected:
        throw .notConnected
      case .launchFailed(let error):
        let detail = Self.rewindFailureDetail(error)
        Log.harness.error(
          """
          failed to rewind conversation \(self.conversationId, privacy: .public): \
          \(Log.errorSummary(error), privacy: .public) \
          (\(detail, privacy: .private))
          """)
        throw .notConnected
      }
    }
  }

  static func rewindFailureDetail(_ error: any Error) -> String {
    if case HarnessACPError.unsupportedProtocolVersion = error {
      return "未対応の ACP プロトコルバージョンです。"
    }
    return HarnessTextSanitizer.sanitizeErrorMessage(
      HarnessSession.describeError(error), fallback: "会話の巻き戻しに失敗しました。")
  }

  private func truncateHistory(with plan: HarnessRewindPlan) {
    nextTurnModel = nil
    let entries = rootSession.transcript.committed
    if !HarnessRewindPoint.exists(in: Array(entries[..<plan.root.keptCount])),
      case .delivered(let items, _) = entries[plan.root.keptCount],
      let first = items.first(where: \.kind.isUserInput)
    {
      clearTitle(derivedFrom: first.shown)
    }

    for session in sessionList where plan.removedSessionIds.contains(session.id) {
      session.markStopped()
      sessionById.removeValue(forKey: session.id)
      truncatedSessionIds.remove(session.id)
      if writtenCounts.removeValue(forKey: session.id) != nil {
        removedSessionIds.insert(session.id)
      }
    }
    sessionList.removeAll { plan.removedSessionIds.contains($0.id) }

    truncate(rootSession, to: plan.root)
    for child in plan.children {
      guard let session = sessionById[child.id] else { continue }
      session.restoreConnectionSettings(of: child)
      truncate(session, to: child)
    }
  }

  private func truncate(_ session: HarnessSession, to plan: HarnessRewindPlan.Session) {
    session.restoreHistory(plan.entries)
    writtenCounts[session.id] = min(writtenCounts[session.id] ?? 0, plan.keptCount)
    truncatedSessionIds.insert(session.id)
    notify(.historyTruncated(sessionId: session.id, count: plan.keptCount))
  }
}

extension HarnessSession {
  fileprivate func restoreConnectionSettings(of plan: HarnessRewindPlan.Session) {
    guard case .position(let position) = plan.context else { return }
    if kind != plan.settings.kind { latestModelChoice = nil }
    kind = plan.settings.kind
    agentSession.rewind(to: position.sessionId)
    currentModel = plan.settings.model
    setDesiredEffort(plan.settings.effort?.desired)
    contextUsage = nil
  }
}
