import SwiftUI

struct HarnessSessionStreamView: View {
  static let topAnchorId = "__harness_stream_top_anchor__"
  static let bottomAnchorId = "__harness_stream_bottom_anchor__"

  let data: HarnessSessionStreamData
  let liveStream: HarnessStreamModel

  @Environment(\.harnessTextZoom) private var textZoom

  var body: some View {
    HarnessSessionScrollContentView(data: data, liveStream: liveStream)
      .id(data.sessionId)
      .environment(\.harnessTextMetrics, textZoom?.metrics ?? .standard)
  }
}

private struct HarnessSessionScrollContentView: View {
  let data: HarnessSessionStreamData
  let liveStream: HarnessStreamModel

  @Environment(\.localization) private var localization
  @Environment(\.harnessTextMetrics) private var textMetrics
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var bottomReach = BottomReachLatch()

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        streamStack(proxy: proxy)
      }
      .onAppear {
        bottomReach.activate()
        liveStream.registerScrollLatch(bottomReach, for: data.sessionId)
        if let request = data.layoutSettleRequest {
          handleLayoutSettleRequest(request)
        }
      }
      .onDisappear {
        bottomReach.dispose()
        liveStream.unregisterScrollLatch(bottomReach, for: data.sessionId)
      }
      .onScrollPhaseChange { oldPhase, newPhase, context in
        handleScrollPhaseChange(oldPhase: oldPhase, newPhase: newPhase, geometry: context.geometry)
      }
      .onScrollGeometryChange(for: HarnessStreamScrollMetrics.self) { geometry in
        let metrics = HarnessStreamScrollMetrics(geometry, textMetrics: textMetrics)
        bottomReach.latest = metrics.atBottom
        return metrics
      } action: { oldMetrics, newMetrics in
        handleScrollGeometryChange(oldMetrics: oldMetrics, newMetrics: newMetrics, proxy: proxy)
      }
      .onChange(of: data.scrollRequest, initial: true) { _, request in
        handleScrollRequest(request, proxy: proxy)
      }
      .onChange(of: data.layoutSettleRequest, initial: true) { _, request in
        handleLayoutSettleRequest(request)
      }
    }
  }

  private func streamStack(proxy: ScrollViewProxy) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Color.clear
        .frame(height: Theme.Layout.harnessStreamPadTop)
        .background(alignment: .topLeading) {
          HarnessStreamScrollViewBridge(latch: bottomReach)
            .frame(width: 0, height: 0)
        }
        .id(HarnessSessionStreamView.topAnchorId)
      LazyVStack(alignment: .leading, spacing: 0) {
        if data.items.isEmpty {
          if data.showsEmptyPlaceholder {
            Text(localization.string(.harnessStreamEmpty))
              .font(textMetrics.font(Theme.Typography.harnessStateBody))
              .foregroundStyle(Color.theme.textMuted)
              .padding(.top, Theme.Space.step)
          }
        } else {
          let firstId = data.items.first?.id
          let afterHandoff = Self.idsFollowingHandoff(data.items)
          ForEach(data.items) { item in
            HarnessStreamItemView(
              item: item, isFirst: item.id == firstId || afterHandoff.contains(item.id),
              showsStreamingCaret: item.id == data.streamingCaretItemId, data: data
            )
            .id(item.id)
            .onScrollVisibilityChange(threshold: 0.01) { visible in
              data.onItemVisibilityChange(item.id, visible)
            }
            .onDisappear {
              data.onItemVisibilityChange(item.id, false)
            }
          }
        }
      }
      HarnessStreamLiveInlineView(
        stream: liveStream,
        onHeightChange: { handleLiveInlineHeightChange($0, proxy: proxy) },
        onShowsInlineChange: { handleLiveInlineVisibilityChange($0) }
      )
      Color.clear
        .frame(height: Theme.Layout.harnessStreamPadBottom)
        .id(HarnessSessionStreamView.bottomAnchorId)
    }
    .padding(.horizontal, Theme.Layout.harnessStreamPadX)
    .frame(maxWidth: Theme.Layout.harnessStreamMaxWidth, alignment: .leading)
    .frame(maxWidth: .infinity, alignment: .top)
  }

  private func handleScrollPhaseChange(
    oldPhase: ScrollPhase,
    newPhase: ScrollPhase,
    geometry: ScrollGeometry
  ) {
    let isUser = newPhase == .interacting || newPhase == .decelerating
    let wasUser = oldPhase == .interacting || oldPhase == .decelerating
    bottomReach.isUserScrolling = isUser
    let atBottom = HarnessStreamScrollMath.isAtBottom(geometry)
    if newPhase == .interacting || (isUser && !wasUser) {
      bottomReach.beginIntent(.userScrollStart)
      bottomReach.latest = atBottom
      data.onUserScrollStart()
      data.onNearBottomChange(atBottom)
    }
    guard !bottomReach.isConvergingToBottom else { return }
    if isUser, !atBottom {
      data.onBottomPinChange(false)
    }
    if wasUser, newPhase == .idle {
      bottomReach.latest = atBottom
      if bottomReach.userScrollEndDeterminesPin { data.onBottomPinChange(atBottom) }
      data.onNearBottomChange(atBottom)
    }
  }

  private func handleScrollGeometryChange(
    oldMetrics: HarnessStreamScrollMetrics,
    newMetrics: HarnessStreamScrollMetrics,
    proxy: ScrollViewProxy
  ) {
    if newMetrics.textMetrics != oldMetrics.textMetrics, !bottomReach.isUserScrolling,
      data.canAutoFollowBottom()
    {
      bottomReach.beginIntent(.autoFollowBottom)
      bottomReach.scrollToBottom(proxy)
      convergeToBottomAnchor(proxy)
      return
    }
    if newMetrics.contentHeight != oldMetrics.contentHeight {
      bottomReach.contentHeightDidChange()
      guard
        newMetrics.atBottom != oldMetrics.atBottom
          || newMetrics.viewportHeight != oldMetrics.viewportHeight
      else { return }
    }
    let latest = bottomReach.latest ?? newMetrics.atBottom
    let viewportShrank =
      oldMetrics.viewportHeight > 0
      && newMetrics.viewportHeight > 0
      && newMetrics.viewportHeight < oldMetrics.viewportHeight
    if viewportShrank, !bottomReach.isUserScrolling, data.canAutoFollowBottom() {
      followBottomAnchorAfterViewportShrink(proxy)
      return
    }
    if latest {
      bottomReach.isSettlingBottomFollow = false
      bottomReach.settleGeneration &+= 1
      data.onNearBottomChange(true)
      return
    }
    let pending = liveStream.sessionStates[data.sessionId]?.scrollRequest
    let hasPendingImmediateBottomRequest =
      pending?.movesImmediatelyToBottom(reduceMotion: reduceMotion) == true
    if bottomReach.isUserScrolling {
      let isJumpingToBottom =
        bottomReach.isConvergingToBottom
        || (hasPendingImmediateBottomRequest && pending?.origin == .userJump)
      guard !isJumpingToBottom else { return }
      data.onNearBottomChange(false)
      data.onBottomPinChange(false)
    } else if !bottomReach.isSuppressingUnpinReport, !hasPendingImmediateBottomRequest {
      data.onNearBottomChange(false)
    }
  }

  private func handleScrollRequest(_ request: HarnessScrollRequest?, proxy: ScrollViewProxy) {
    guard let request,
      liveStream.sessionStates[data.sessionId]?.scrollRequest?.serial == request.serial
    else { return }
    if request.origin == .searchMatch {
      moveToSearchMatch(proxy)
    } else if request.movesImmediatelyToBottom(reduceMotion: reduceMotion) {
      moveToBottom(origin: request.origin, proxy: proxy)
    } else if request.targetId == HarnessSessionStreamView.topAnchorId {
      moveToTop(proxy)
    } else {
      moveToTarget(request, proxy: proxy)
    }
    data.onConsumeScrollRequest(request.serial)
  }

  private func moveToBottom(origin: HarnessScrollRequest.Origin, proxy: ScrollViewProxy) {
    switch origin {
    case .autoFollow:
      guard !bottomReach.isUserScrolling else { return }
      bottomReach.beginIntent(.autoFollowBottom)
      followBottomAnchor(proxy)
    case .userJump, .searchMatch:
      bottomReach.beginIntent(.jumpToBottom(animated: false))
      followBottomAnchor(proxy)
      convergeToBottomAnchor(proxy)
    }
  }

  private func convergeToBottomAnchor(_ proxy: ScrollViewProxy) {
    bottomReach.convergeToBottom(
      move: { bottomReach.scrollToBottom(proxy) },
      onSettled: data.onNearBottomChange)
  }

  private func moveToTop(_ proxy: ScrollViewProxy) {
    bottomReach.beginIntent(.jumpToTop)
    proxy.scrollTo(HarnessSessionStreamView.topAnchorId, anchor: .top)
    bottomReach.scheduleKeyboardSettle(data.onNearBottomChange)
  }

  private func moveToSearchMatch(_ proxy: ScrollViewProxy) {
    bottomReach.beginIntent(.jumpToTarget)
    if let latest = bottomReach.latest { data.onNearBottomChange(latest) }
    bottomReach.convergeToSearchMatch(
      in: data.search, revealItem: { proxy.scrollTo($0, anchor: .top) },
      onSettled: data.onNearBottomChange)
  }

  private func moveToTarget(_ request: HarnessScrollRequest, proxy: ScrollViewProxy) {
    let isBottom = request.targetId == HarnessSessionStreamView.bottomAnchorId
    let wasSuppressing = bottomReach.isSuppressingUnpinReport
    bottomReach.beginIntent(isBottom ? .jumpToBottom(animated: true) : .jumpToTarget)
    if !isBottom || wasSuppressing, let latest = bottomReach.latest {
      data.onNearBottomChange(latest)
    }
    let scroll = { proxy.scrollTo(request.targetId, anchor: request.anchor) }
    if !request.animated || reduceMotion {
      scroll()
    } else {
      bottomReach.performAnimatedMove {
        withAnimation(.easeOut(duration: Theme.Motion.base)) { scroll() }
      }
    }
  }

  private func handleLiveInlineHeightChange(_ newHeight: CGFloat, proxy: ScrollViewProxy) {
    bottomReach.liveInlineHeight = newHeight
    guard bottomReach.awaitsLiveInlineAppear, newHeight > 0 else { return }
    bottomReach.awaitsLiveInlineAppear = false
    if !bottomReach.isUserScrolling {
      followBottomAnchor(proxy)
    } else if !bottomReach.isSuppressingUnpinReport, let latest = bottomReach.latest {
      data.onNearBottomChange(latest)
    }
  }

  private func handleLiveInlineVisibilityChange(_ showsInline: Bool) {
    guard !showsInline else { return }
    let wasAwaiting = bottomReach.awaitsLiveInlineAppear
    bottomReach.awaitsLiveInlineAppear = false
    if wasAwaiting, !bottomReach.isSuppressingUnpinReport, let latest = bottomReach.latest {
      data.onNearBottomChange(latest)
    }
  }

  private func handleLayoutSettleRequest(_ request: HarnessLayoutSettleRequest?) {
    guard let request,
      liveStream.sessionStates[data.sessionId]?.layoutSettleRequest?.serial == request.serial
    else { return }
    bottomReach.beginIntent(.layoutSettle(request.kind))
    bottomReach.layoutSettleGeneration &+= 1
    let generation = bottomReach.layoutSettleGeneration
    let serial = request.serial
    DispatchQueue.main.async {
      guard !bottomReach.isDisposed, bottomReach.layoutSettleGeneration == generation else {
        return
      }
      let atBottom = bottomReach.isUserScrolling ? nil : bottomReach.latest
      data.onLayoutSettled(serial, atBottom)
    }
  }

  private func followBottomAnchorAfterViewportShrink(_ proxy: ScrollViewProxy) {
    bottomReach.isSettlingBottomFollow = true
    bottomReach.settleGeneration &+= 1
    let generation = bottomReach.settleGeneration
    bottomReach.scrollToBottom(proxy)
    DispatchQueue.main.async {
      guard !bottomReach.isDisposed,
        bottomReach.settleGeneration == generation,
        bottomReach.isSettlingBottomFollow
      else { return }
      guard !bottomReach.isUserScrolling, data.canAutoFollowBottom() else {
        bottomReach.isSettlingBottomFollow = false
        if !bottomReach.isSuppressingUnpinReport, let latest = bottomReach.latest {
          data.onNearBottomChange(latest)
        }
        return
      }
      followBottomAnchor(proxy)
    }
  }

  private func followBottomAnchor(_ proxy: ScrollViewProxy) {
    if liveStream.liveActivity.showsInline, bottomReach.liveInlineHeight <= 0 {
      bottomReach.awaitsLiveInlineAppear = true
    }
    bottomReach.isSettlingBottomFollow = true
    bottomReach.settleGeneration &+= 1
    let generation = bottomReach.settleGeneration
    bottomReach.scrollToBottom(proxy)
    DispatchQueue.main.async {
      guard !bottomReach.isDisposed,
        bottomReach.settleGeneration == generation,
        bottomReach.isSettlingBottomFollow
      else { return }
      bottomReach.isSettlingBottomFollow = false
      if !bottomReach.isSuppressingUnpinReport, let latest = bottomReach.latest {
        data.onNearBottomChange(latest)
      }
    }
  }
}

extension HarnessSessionScrollContentView {
  fileprivate static func idsFollowingHandoff(_ items: [HarnessStreamItem]) -> Set<String> {
    Set(
      zip(items, items.dropFirst()).compactMap { previous, next in
        if case .parentHandoff = previous.kind { return next.id }
        return nil
      })
  }
}
