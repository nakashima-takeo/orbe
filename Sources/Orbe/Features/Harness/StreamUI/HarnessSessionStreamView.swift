import SwiftUI

/// 1 セッション分の履歴と進行中出力を独立描画するビュー（パンくず・バナー・入力欄に非依存）。
struct HarnessSessionStreamView: View {
  /// 先頭の余白の ID。`⌘↑` / `Home` のターゲット。
  static let topAnchorId = "__harness_stream_top_anchor__"
  /// 末尾固定アンカーの ID。すべての下端追従・`↓ 最新へ` ジャンプの共通ターゲット。
  static let bottomAnchorId = "__harness_stream_bottom_anchor__"

  let data: HarnessSessionStreamData
  let liveStream: HarnessStreamModel

  var body: some View {
    HarnessSessionScrollContentView(data: data, liveStream: liveStream)
      .id(data.sessionId)
  }
}

private struct HarnessSessionScrollContentView: View {
  let data: HarnessSessionStreamData
  let liveStream: HarnessStreamModel

  @Environment(\.localization) private var localization
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// 下端到達の最新実測値と、明示的な下端追従・レイアウト確定・手動スクロールの調停。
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
        let metrics = HarnessStreamScrollMetrics(geometry)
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
              .font(Font.theme.harnessStateBody)
              .foregroundStyle(Color.theme.textMuted)
              .padding(.top, Theme.Space.step)
          }
        } else {
          let firstId = data.items.first?.id
          let afterHandoff = Self.idsFollowingHandoff(data.items)
          ForEach(data.items) { item in
            itemView(
              item, isFirst: item.id == firstId || afterHandoff.contains(item.id),
              showsStreamingCaret: item.id == data.streamingCaretItemId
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
    // 収束中の下端外は行の高さの確定によるもので、利用者の離脱ではない。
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
    if request.movesImmediatelyToBottom(reduceMotion: reduceMotion) {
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
    case .userJump:
      bottomReach.beginIntent(.jumpToBottom(animated: false))
      followBottomAnchor(proxy)
      bottomReach.convergeToBottom(
        move: { bottomReach.scrollToBottom(proxy) },
        onSettled: data.onNearBottomChange)
    }
  }

  private func moveToTop(_ proxy: ScrollViewProxy) {
    bottomReach.beginIntent(.jumpToTop)
    proxy.scrollTo(HarnessSessionStreamView.topAnchorId, anchor: .top)
    bottomReach.scheduleKeyboardSettle(data.onNearBottomChange)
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

  /// レイアウト更新（`onScrollGeometryChange`）の最中にビューポート縮小を検知したときの追従。
  /// 進行中のレイアウトパス内では `scrollTo` の反映が次フレームへ回るため、先に保留を立てて
  /// 一時的な離脱誤報告を抑止しつつ、次のメインターンで `followBottomAnchor` を確定実行する。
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

  /// 明示的な非アニメーション下端追従。レイアウト伸長による一時的な `atBottom = false` を
  /// 次ランループ描画後まで保留し、最下部へ追従済みなら離脱誤判定（チラつき）を出さない。
  /// 末尾進行中行の高さがまだ 0 のときは高さ確定後にもう一度追従する。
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
  /// 親ハンドオフの境界線の直後に来る項目（境界線が上の余白を持つので、直後のユーザー発話は上の余白を詰める）。
  fileprivate static func idsFollowingHandoff(_ items: [HarnessStreamItem]) -> Set<String> {
    Set(
      zip(items, items.dropFirst()).compactMap { previous, next in
        if case .parentHandoff = previous.kind { return next.id }
        return nil
      })
  }

  @ViewBuilder
  fileprivate func itemView(
    _ item: HarnessStreamItem, isFirst: Bool, showsStreamingCaret: Bool = false
  ) -> some View {
    switch item.kind {
    case .userTurn(let skill, let text):
      HarnessUserTurnCardView(
        itemId: item.id, skill: skill, text: text, isFirst: isFirst,
        spine: data.turnSpine, isStaticPreview: data.isStaticPreview)
    case .assistantMessage(let blocks):
      assistantMessageView(blocks, showsStreamingCaret: showsStreamingCaret)
    case .turnMeta(let display):
      turnMetaView(display)
    case .parentHandoff(let handoff):
      HarnessParentHandoffRowView(
        item: handoff,
        isExpanded: data.isLogExpanded(handoff.id),
        onToggle: { data.onToggleLog(handoff.id) },
        onOpenSession: data.onOpenSession
      )
    case .log(let logItem):
      HarnessStreamLogRowView(
        item: logItem,
        isExpanded: data.isLogExpanded(logItem.id),
        onToggle: { data.onToggleLog(logItem.id) },
        onOpenSession: data.onOpenSession
      )
    case .workGroup(let group):
      HarnessWorkGroupRowView(
        group: group, isLogExpanded: data.isLogExpanded,
        onToggle: data.onToggleLog, onOpenSession: data.onOpenSession)
    }
  }

  private func assistantMessageView(
    _ blocks: [HarnessMarkdownBlock], showsStreamingCaret: Bool
  ) -> some View {
    HarnessMarkdownView(
      blocks: blocks,
      highlightStore: data.highlightStore,
      showsStreamingCaret: showsStreamingCaret,
      isStaticPreview: data.isStaticPreview
    )
    .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
    .padding(.vertical, Theme.Layout.harnessAssistantGapY)
  }

  /// ターン完了の着地メタ（モデル・CLI・所要時間）。等幅・控えめな色で本文と分ける。
  private func turnMetaView(_ display: HarnessTurnMetaDisplay) -> some View {
    let color = Color.theme.harnessTextSubtle.opacity(Theme.Opacity.harnessTurnMeta)
    return HStack(spacing: Theme.Space.note) {
      if let pair = display.modelPair {
        HarnessModelPairView(
          parts: pair, font: Theme.Typography.harnessMeta, modelColor: color, cliColor: color)
      } else if let model = display.modelOnly {
        Text(verbatim: model)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      if let duration = display.duration {
        if display.modelPair != nil || display.modelOnly != nil {
          Text(verbatim: "·").fixedSize()
        }
        Text(verbatim: duration).fixedSize()
      }
    }
    .font(Font.theme.harnessMeta)
    .foregroundStyle(color)
    .textSelection(.enabled)
    .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
    .padding(.top, Theme.Layout.harnessTurnMetaTopGap)
  }
}
