import Foundation

/// `HarnessStreamModel` の写像コンテキスト。確定側はセッション内再利用表と有界キャッシュ、進行中側は単一スロットを使い分ける。
extension HarnessStreamModel {
  final class CommittedReuseCollector {
    let previousMarkdown: [String: [PrCommentBlock]]
    let previousDiff: [HarnessDiffCacheKey: HarnessDiffResult]
    var nextMarkdown: [String: [PrCommentBlock]] = [:]
    var nextDiff: [HarnessDiffCacheKey: HarnessDiffResult] = [:]

    init(
      previousMarkdown: [String: [PrCommentBlock]],
      previousDiff: [HarnessDiffCacheKey: HarnessDiffResult]
    ) {
      self.previousMarkdown = previousMarkdown
      self.previousDiff = previousDiff
    }
  }

  func makeCommittedMappingContext(
    for sessionId: String,
    collector: CommittedReuseCollector
  ) -> HarnessStreamEntryMapper.Context {
    let sessionsById = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
    let isRoot = sessionsById[sessionId]?.parentId == nil
    return HarnessStreamEntryMapper.Context(
      isRootSession: isRoot,
      sessionsById: sessionsById,
      activeGroups: activeGroups(forParent: sessionId),
      activeInquiries: inquiries,
      sessionWaits: waits(for: sessionId),
      markdownBlocks: { [weak self] text in
        guard let self else { return [] }
        if let reused = collector.nextMarkdown[text] ?? collector.previousMarkdown[text] {
          collector.nextMarkdown[text] = reused
          return reused
        }
        let blocks = self.committedMarkdownCache.value(for: text) {
          PrCommentMarkdown.blocks(text, style: .harnessStream)
        }
        collector.nextMarkdown[text] = blocks
        return blocks
      },
      diffResult: { [weak self] oldText, newText in
        guard let self else { return .empty }
        if HarnessDiffMetrics.exceedsByteLimit(oldText: oldText, newText: newText) {
          return .inputTooLarge
        }
        let key = HarnessDiffCacheKey(oldText: oldText, newText: newText)
        if let reused = collector.nextDiff[key] ?? collector.previousDiff[key] {
          collector.nextDiff[key] = reused
          return reused
        }
        let result = self.committedDiffCache.value(for: key) {
          HarnessDiffBuilder.build(oldText: oldText, newText: newText)
        }
        collector.nextDiff[key] = result
        return result
      },
      sessionKind: sessionsById[sessionId]?.kind,
      sessionRole: sessionsById[sessionId]?.role,
      isWaitingRecovery: sessionsById[sessionId]?.recoveryWait != nil
    )
  }

  func makePendingMappingContext(for sessionId: String) -> HarnessStreamEntryMapper.Context {
    let sessionsById = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
    let isRoot = sessionsById[sessionId]?.parentId == nil
    return HarnessStreamEntryMapper.Context(
      isRootSession: isRoot,
      sessionsById: sessionsById,
      activeGroups: activeGroups(forParent: sessionId),
      activeInquiries: inquiries,
      sessionWaits: waits(for: sessionId),
      markdownBlocks: { [weak self] text in
        self?.pendingMarkdownBlocks(for: text) ?? []
      },
      diffResult: { oldText, newText in
        HarnessDiffBuilder.build(oldText: oldText, newText: newText)
      },
      sessionRole: sessionsById[sessionId]?.role,
      isWaitingRecovery: sessionsById[sessionId]?.recoveryWait != nil
    )
  }

  private func pendingMarkdownBlocks(for text: String) -> [PrCommentBlock] {
    if let slot = pendingMarkdownSlot, slot.text == text {
      return slot.blocks
    }
    let blocks = PrCommentMarkdown.blocks(text, style: .harnessStream)
    pendingMarkdownSlot = (text: text, blocks: blocks)
    return blocks
  }

  private func activeGroups(forParent parentId: String) -> [HarnessGroupTracker.GroupSnapshot] {
    if let preview = previewSource {
      return preview.activeGroupsByParent[parentId] ?? []
    }
    return liveHub?.activeGroups(forParent: parentId) ?? []
  }
}
