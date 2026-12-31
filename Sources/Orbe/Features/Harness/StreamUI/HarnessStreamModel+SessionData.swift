extension HarnessStreamModel {
  func makeSessionStreamData() -> HarnessSessionStreamData {
    let sid = activeDisplayedSessionId
    return HarnessSessionStreamData(
      id: HarnessDisplayedStreamID(sessionId: sid, revision: displayedStreamRevision),
      sessionId: sid,
      items: displayedItems,
      showsEmptyPlaceholder: !isFreshConnecting && !isFreshFailure && !hasRunningTurn,
      streamingCaretItemId: isDisplayedStreaming ? streamingMessageItemId : nil,
      isStaticPreview: previewNow != nil,
      highlightStore: codeHighlightStore,
      fileLinks: HarnessFileLinkContext(model: self, scope: fileReferenceScope),
      turnSpine: turnSpine,
      search: search,
      scrollRequest: sessionStates[sid]?.scrollRequest,
      layoutSettleRequest: sessionStates[sid]?.layoutSettleRequest,
      isLogExpanded: { [weak self] logId in self?.isLogExpanded(logId, in: sid) ?? false },
      canAutoFollowBottom: { [weak self] in self?.canAutoFollowBottom(in: sid) ?? false },
      onToggleLog: { [weak self] logId in self?.toggleLogExpanded(logId, in: sid) },
      onOpenSession: { [weak self] targetId in self?.inspectSession(targetId) },
      onItemVisibilityChange: { [weak self] itemId, visible in
        self?.updateItemVisibility(itemId: itemId, isVisible: visible, in: sid)
      },
      onUserScrollStart: { [weak self] in self?.markUserScrollStarted(in: sid) },
      onBottomPinChange: { [weak self] pinned in self?.updateBottomPin(pinned, in: sid) },
      onNearBottomChange: { [weak self] atBottom in self?.updateNearBottom(atBottom, in: sid) },
      onLayoutSettled: { [weak self] serial, atBottom in
        self?.completeLayoutSettle(serial: serial, atBottom: atBottom, in: sid)
      },
      onConsumeScrollRequest: { [weak self] serial in
        self?.consumeScrollRequest(serial: serial, in: sid)
      }
    )
  }
}
