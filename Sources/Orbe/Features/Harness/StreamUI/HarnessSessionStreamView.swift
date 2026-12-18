import SwiftUI

/// 1 セッション分の履歴と進行中出力を独立描画するビュー（パンくず・バナー・入力欄に非依存）。
struct HarnessSessionStreamView: View {
  let data: HarnessSessionStreamData

  var body: some View {
    HarnessSessionScrollContentView(data: data)
      .id(data.sessionId)
  }
}

private struct HarnessSessionScrollContentView: View {
  let data: HarnessSessionStreamData

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isUserScrolling = false

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        LazyVStack(alignment: .leading, spacing: 0) {
          if let meta = data.meta {
            metaLineView(meta)
          }
          if data.committedItems.isEmpty, data.pendingItems.isEmpty {
            Text(localization.string(.harnessStreamEmpty))
              .font(Font.theme.harnessStateBody)
              .foregroundStyle(Color.theme.textMuted)
              .padding(.top, Theme.Space.step)
          } else {
            let afterHandoff = Self.idsFollowingHandoff(data.committedItems)
            ForEach(data.committedItems) { item in
              itemView(item, isFirst: item.displayIndex == 0 || afterHandoff.contains(item.id))
                .id(item.id)
                .onScrollVisibilityChange(threshold: 0.01) { visible in
                  if let index = item.displayIndex {
                    data.onItemVisibilityChange(index, visible)
                  }
                }
                .onDisappear {
                  if let index = item.displayIndex {
                    data.onItemVisibilityChange(index, false)
                  }
                }
            }
            ForEach(data.pendingItems) { item in
              itemView(
                item, isFirst: false,
                showsStreamingCaret: data.isDisplayedStreaming
                  && item.id == data.pendingItems.last?.id
              )
              .id(item.id)
            }
          }
        }
        .padding(.horizontal, Theme.Layout.harnessStreamPadX)
        .padding(.top, Theme.Layout.harnessStreamPadTop)
        .padding(.bottom, Theme.Layout.harnessStreamPadBottom)
        .frame(maxWidth: Theme.Layout.harnessStreamMaxWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .top)
      }
      .onScrollPhaseChange { oldPhase, newPhase, context in
        let isUser = newPhase == .interacting || newPhase == .decelerating
        let wasUser = oldPhase == .interacting || oldPhase == .decelerating
        isUserScrolling = isUser
        if newPhase == .interacting {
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
        Self.isAtBottom(geometry)
      } action: { _, pinned in
        if isUserScrolling, !pinned {
          data.onBottomPinChange(false)
        }
      }
      .onChange(of: data.scrollRequest, initial: true) { _, request in
        guard let request else { return }
        if !request.animated || reduceMotion {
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

  private func metaLineView(_ meta: HarnessSessionMeta) -> some View {
    let idPart = meta.role.map { "\(meta.sessionId) (\($0))" } ?? meta.sessionId
    let modelPart = meta.model.map { " / \($0)" } ?? ""
    let repoPart = meta.repoName.isEmpty ? "" : " · \(meta.repoName)"
    let line = "\(idPart) · \(meta.kind.rawValue)\(modelPart)\(repoPart)"
    return fontResolver.text(line, base: Theme.Typography.harnessMeta)
      .font(Font.theme.harnessMeta)
      .foregroundStyle(Color.theme.harnessTextSubtle)
      .textSelection(.enabled)
      .padding(.bottom, Theme.Layout.harnessMetaBottomGap)
  }

  @ViewBuilder
  private func itemView(
    _ item: HarnessStreamItem, isFirst: Bool, showsStreamingCaret: Bool = false
  ) -> some View {
    switch item.kind {
    case .userTurn(let skill, let text):
      userTurnView(skill: skill, text: text, isFirst: isFirst)
    case .thought(let text):
      thoughtView(text)
    case .assistantMessage(let blocks):
      assistantMessageView(blocks, showsStreamingCaret: showsStreamingCaret)
    case .turnMeta(let text):
      turnMetaView(text)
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
    }
  }

  /// 電紫の面で区切るユーザー発話カード（上端の内側ハイライト＋1px 枠）。
  private func userTurnView(skill: String?, text: String, isFirst: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.harnessUserCardRadius)
    return HStack(alignment: .firstTextBaseline, spacing: Theme.Space.step) {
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

  private func thoughtView(_ text: String) -> some View {
    Text(verbatim: "✻ \(text)")
      .font(Font.theme.harnessThought)
      .lineSpacing(
        Theme.Typography.harnessThought.extraLeading(lineHeight: Theme.Typography.lineTerminal)
      )
      .foregroundStyle(Color.theme.harnessTextSubtle)
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
      .padding(.vertical, Theme.Layout.harnessThoughtGapY)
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

  /// ターン完了の着地メタ（種別・モデル・所要時間）。等幅・控えめな色で本文と分ける。
  private func turnMetaView(_ text: String) -> some View {
    Text(verbatim: text)
      .font(Font.theme.harnessMeta)
      .foregroundStyle(Color.theme.harnessTextSubtle.opacity(Theme.Opacity.harnessTurnMeta))
      .lineLimit(1)
      .truncationMode(.tail)
      .textSelection(.enabled)
      .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
      .padding(.top, Theme.Layout.harnessTurnMetaTopGap)
  }
}
