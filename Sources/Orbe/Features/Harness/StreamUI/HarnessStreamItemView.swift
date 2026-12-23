import SwiftUI

/// ストリームの表示項目 1 件。
struct HarnessStreamItemView: View {
  let item: HarnessStreamItem
  let data: HarnessSessionStreamData
  let isFirst: Bool
  let showsStreamingCaret: Bool

  @Environment(\.harnessTextMetrics) private var textMetrics

  var body: some View {
    switch item.kind {
    case .userTurn(let skill, let text):
      HarnessUserTurnCardView(
        itemId: item.id, skill: skill, text: text, isFirst: isFirst,
        spine: data.turnSpine, isStaticPreview: data.isStaticPreview)
    case .assistantMessage(let blocks, let copySource):
      HarnessAssistantMessageView(
        blocks: blocks, copySource: copySource, highlightStore: data.highlightStore,
        showsStreamingCaret: showsStreamingCaret, isStaticPreview: data.isStaticPreview)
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

  /// ターン完了の着地メタ（モデル・CLI・所要時間）。等幅・控えめな色で本文と分ける。
  private func turnMetaView(_ display: HarnessTurnMetaDisplay) -> some View {
    let color = Color.theme.harnessTextSubtle.opacity(Theme.Opacity.harnessTurnMeta)
    return HStack(spacing: Theme.Space.note) {
      if let pair = display.modelPair {
        HarnessModelPairView(
          parts: pair, font: textMetrics.nsFont(Theme.Typography.harnessMeta),
          modelColor: color, cliColor: color)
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
    .font(textMetrics.font(Theme.Typography.harnessMeta))
    .foregroundStyle(color)
    .textSelection(.enabled)
    .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
    .padding(.top, Theme.Layout.harnessTurnMetaTopGap)
  }
}
