import SwiftUI

/// 1 セッション分の履歴と進行中出力を独立描画するビュー（パンくず・バナー・入力欄に非依存）。
struct HarnessSessionStreamView: View {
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
  @State private var isUserScrolling = false
  /// 下端到達の最新実測値と、明示的な下端追従直後の次描画確定調停。
  @State private var bottomReach = BottomReachLatch()

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 0) {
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
            onAppearHeightGrow: {
              guard !isUserScrolling, data.isPinnedToBottom() else { return }
              followBottomAnchor(proxy)
            }
          )
          Color.clear
            .frame(height: Theme.Layout.harnessStreamPadBottom)
            .id(HarnessSessionStreamView.bottomAnchorId)
        }
        .padding(.horizontal, Theme.Layout.harnessStreamPadX)
        .padding(.top, Theme.Layout.harnessStreamPadTop)
        .frame(maxWidth: Theme.Layout.harnessStreamMaxWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .top)
      }
      .onAppear {
        bottomReach.isDisposed = false
      }
      .onDisappear {
        bottomReach.isDisposed = true
        bottomReach.isSettlingBottomFollow = false
      }
      .onScrollPhaseChange { oldPhase, newPhase, context in
        let isUser = newPhase == .interacting || newPhase == .decelerating
        let wasUser = oldPhase == .interacting || oldPhase == .decelerating
        isUserScrolling = isUser
        if newPhase == .interacting {
          bottomReach.isSettlingBottomFollow = false
          bottomReach.settleGeneration &+= 1
          data.onUserScrollStart()
        }
        if isUser, !Self.isAtBottom(context.geometry) {
          data.onBottomPinChange(false)
        }
        if wasUser, newPhase == .idle {
          data.onBottomPinChange(Self.isAtBottom(context.geometry))
        }
      }
      .onScrollGeometryChange(for: Bool.self) { geometry in
        let atBottom = Self.isAtBottom(geometry)
        bottomReach.latest = atBottom
        return atBottom
      } action: { _, pinned in
        let latest = bottomReach.latest ?? pinned
        if latest {
          bottomReach.isSettlingBottomFollow = false
          bottomReach.settleGeneration &+= 1
          data.onNearBottomChange(true)
        } else {
          let hasPendingNonAnimatedBottomRequest =
            data.scrollRequest?.targetId == HarnessSessionStreamView.bottomAnchorId
            && data.scrollRequest?.animated == false
          if isUserScrolling
            || (!bottomReach.isSettlingBottomFollow && !hasPendingNonAnimatedBottomRequest)
          {
            data.onNearBottomChange(false)
          }
        }
        if isUserScrolling, !pinned {
          data.onBottomPinChange(false)
        }
      }
      .onChange(of: data.scrollRequest, initial: true) { _, request in
        guard let request else { return }
        if request.targetId == HarnessSessionStreamView.bottomAnchorId, !request.animated {
          followBottomAnchor(proxy)
        } else if !request.animated || reduceMotion {
          proxy.scrollTo(request.targetId, anchor: request.anchor)
        } else {
          withAnimation(.easeOut(duration: Theme.Motion.base)) {
            proxy.scrollTo(request.targetId, anchor: request.anchor)
          }
        }
        data.onConsumeScrollRequest(request.serial)
      }
    }
  }

  /// 明示的な非アニメーション下端追従。レイアウト伸長による一時的な `atBottom = false` を
  /// 次ランループ描画後まで保留し、最下部へ追従済みなら離脱誤判定（チラつき）を出さない。
  private func followBottomAnchor(_ proxy: ScrollViewProxy) {
    bottomReach.isSettlingBottomFollow = true
    bottomReach.settleGeneration &+= 1
    let generation = bottomReach.settleGeneration
    proxy.scrollTo(HarnessSessionStreamView.bottomAnchorId, anchor: .bottom)
    DispatchQueue.main.async {
      guard !bottomReach.isDisposed,
        bottomReach.settleGeneration == generation,
        bottomReach.isSettlingBottomFollow
      else { return }
      bottomReach.isSettlingBottomFollow = false
      if let latest = bottomReach.latest {
        data.onNearBottomChange(latest)
      }
    }
  }

  /// 親ハンドオフの境界線の直後に来る項目（境界線が上の余白を持つので、直後のユーザー発話は上の余白を詰める）。
  private static func idsFollowingHandoff(_ items: [HarnessStreamItem]) -> Set<String> {
    Set(
      zip(items, items.dropFirst()).compactMap { previous, next in
        if case .parentHandoff = previous.kind { return next.id }
        return nil
      })
  }

  private static func isAtBottom(_ geometry: ScrollGeometry) -> Bool {
    (geometry.contentSize.height - geometry.visibleRect.maxY)
      <= Theme.Layout.harnessScrollBottomPinThreshold
  }

  @ViewBuilder
  private func itemView(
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
        group: group,
        isLogExpanded: data.isLogExpanded,
        onToggle: data.onToggleLog,
        onOpenSession: data.onOpenSession
      )
    }
  }

  private func assistantMessageView(
    _ blocks: [PrCommentBlock], showsStreamingCaret: Bool
  ) -> some View {
    HarnessMarkdownView(
      blocks: blocks,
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

/// 電紫の面で区切るユーザー発話カード（上端の内側ハイライト＋1px 枠）。発言ジャンプバーの着地ハイライトを
/// この末端だけで購読し、点灯・フェードの時間遷移はモデルの単一状態機械に従って描く（ビュー側にタイマーを持たない）。
struct HarnessUserTurnCardView: View {
  let itemId: String
  let skill: String?
  let text: String
  let isFirst: Bool
  let spine: HarnessTurnSpineModel
  let isStaticPreview: Bool

  @Environment(\.chromeFontResolver) private var fontResolver
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var highlightOpacity: Double = 0

  private var activeHighlight: HarnessTurnLandingHighlight? {
    spine.landingHighlight?.anchorId == itemId ? spine.landingHighlight : nil
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.harnessUserCardRadius)
    let active = activeHighlight
    return HStack(alignment: .firstTextBaseline, spacing: Theme.Layout.harnessUserCardGap) {
      Text(verbatim: "❯")
        .font(Font.theme.harnessUserPrompt)
        .foregroundStyle(Color.theme.accentBright)
        .fixedSize()
      userTurnText(skill: skill, text: text)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, Theme.Layout.harnessUserCardPadX)
    .padding(.vertical, Theme.Layout.harnessUserCardPadY)
    .background {
      shape
        .fill(Color.theme.harnessUserSurface)
        .overlay(alignment: .top) {
          Rectangle()
            .fill(Color.theme.harnessUserSurfaceHighlight)
            .frame(height: Theme.Stroke.hairline)
            .padding(.horizontal, Theme.Layout.harnessUserCardRadius)
        }
    }
    .overlay {
      shape.strokeBorder(Color.theme.harnessUserSurfaceBorder, lineWidth: Theme.Stroke.hairline)
    }
    .overlay { landingHighlightView(shape, active: active) }
    .onAppear { syncHighlight(active) }
    .onChange(of: active) { _, next in syncHighlight(next) }
    .padding(.top, isFirst ? 0 : Theme.Layout.harnessTurnTopGap)
    .padding(.bottom, Theme.Layout.harnessTurnBottomGap)
  }

  @ViewBuilder
  private func userTurnText(skill: String?, text: String) -> some View {
    if let skill {
      if text.isEmpty {
        Text(verbatim: skill)
          .font(Font.theme.harnessUserSkill)
          .foregroundStyle(Color.theme.accentBright)
      } else {
        (Text(verbatim: "\(skill) ")
          .font(Font.theme.harnessUserSkill)
          .foregroundStyle(Color.theme.accentBright)
          + fontResolver.text(text, base: Theme.Typography.harnessUserBody)
          .font(Font.theme.harnessUserBody)
          .foregroundStyle(Color.theme.harnessUserTextStrong))
          .lineSpacing(
            Theme.Typography.harnessUserBody.extraLeading(
              lineHeight: Theme.Typography.harnessUserBodyLineHeight)
          )
          .fixedSize(horizontal: false, vertical: true)
      }
    } else {
      fontResolver.text(text, base: Theme.Typography.harnessUserBody)
        .font(Font.theme.harnessUserBody)
        .lineSpacing(
          Theme.Typography.harnessUserBody.extraLeading(
            lineHeight: Theme.Typography.harnessUserBodyLineHeight)
        )
        .foregroundStyle(Color.theme.harnessUserTextStrong)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func landingHighlightView(
    _ shape: RoundedRectangle, active: HarnessTurnLandingHighlight?
  ) -> some View {
    let opacity = reduceMotion || isStaticPreview ? (active == nil ? 0 : 1) : highlightOpacity
    return
      shape
      .fill(Color.theme.harnessTurnLandingFill)
      .overlay {
        shape.strokeBorder(
          Color.theme.harnessTurnLandingBorder,
          lineWidth: Theme.Layout.harnessTurnLandingBorderWidth)
      }
      .opacity(opacity)
      .allowsHitTesting(false)
  }

  /// 現在フェーズへ合わせる。`.fading` は開始時刻からの経過に応じた値から残余時間で消す。
  private func syncHighlight(_ active: HarnessTurnLandingHighlight?) {
    guard !reduceMotion, !isStaticPreview else { return }
    var instant = Transaction()
    instant.disablesAnimations = true
    switch active?.phase {
    case nil:
      withTransaction(instant) { highlightOpacity = 0 }
    case .lit:
      withTransaction(instant) { highlightOpacity = 1 }
    case .fading(let startedAt, let duration):
      let remaining = max(0, duration - Date().timeIntervalSince(startedAt))
      let start = duration > 0 ? remaining / duration : 0
      guard abs(highlightOpacity - start) > 0.05 else {
        withAnimation(.easeOut(duration: remaining)) { highlightOpacity = 0 }
        return
      }
      // フェード途中で遅延マウントされたカードは、残余に応じた値を一度描いてから残り時間で消す。
      withTransaction(instant) { highlightOpacity = start }
      Task { @MainActor in
        withAnimation(.easeOut(duration: remaining)) { highlightOpacity = 0 }
      }
    }
  }
}

/// 下端到達の最新実測値と明示的追従の保留状態（描画更新を起こさない参照型）。
private final class BottomReachLatch {
  var latest: Bool?
  var isSettlingBottomFollow = false
  var settleGeneration: UInt64 = 0
  var isDisposed = false
}
