import SwiftUI

struct HarnessStreamItemView: View {
  let item: HarnessStreamItem
  let showsStreamingCaret: Bool
  let data: HarnessSessionStreamData

  @Environment(\.harnessTextMetrics) private var textMetrics

  var body: some View {
    content
      .harnessStreamFocusScope(HarnessStreamFocusScope(itemId: item.id))
      .environment(
        \.harnessSearchScope,
        HarnessSearchScope(
          model: data.search, fragment: HarnessSearchFragmentID(itemId: item.id)))
  }

  @ViewBuilder
  private var content: some View {
    switch item.kind {
    case .userTurn(let skill, let text):
      HarnessUserTurnCardView(
        itemId: item.id, skill: skill, text: text, spine: data.turnSpine,
        isStaticPreview: data.isStaticPreview)
    case .assistantMessage(let blocks, let copySource):
      HarnessAssistantMessageView(
        blocks: blocks, copySource: copySource, highlightStore: data.highlightStore,
        showsStreamingCaret: showsStreamingCaret, isStaticPreview: data.isStaticPreview
      )
      .environment(\.harnessFileLinks, data.fileLinks)
    case .turnMeta(let display):
      turnMetaView(display)
    case .parentHandoff(let handoff):
      HarnessParentHandoffRowView(
        item: handoff,
        isExpanded: data.isLogExpanded(handoff.id),
        fileLinks: data.fileLinks,
        onToggle: { data.onToggleLog(handoff.id) },
        onOpenSession: data.onOpenSession
      )
    case .log(let logItem):
      HarnessStreamLogRowView(
        item: logItem,
        isExpanded: data.isLogExpanded(logItem.id),
        fileLinks: data.fileLinks,
        onToggle: { data.onToggleLog(logItem.id) },
        onOpenSession: data.onOpenSession
      )
    case .workGroup(let group):
      HarnessWorkGroupRowView(
        group: group, fileLinks: data.fileLinks, isLogExpanded: data.isLogExpanded,
        onToggle: data.onToggleLog, onOpenSession: data.onOpenSession)
    }
  }

  private func turnMetaView(_ display: HarnessTurnMetaDisplay) -> some View {
    let color = Color.theme.harnessTextSubtle.opacity(Theme.Opacity.harnessTurnMeta)
    return HStack(spacing: Theme.Space.note) {
      if let pair = display.modelPair {
        HarnessModelPairView(
          parts: pair, font: textMetrics.nsFont(Theme.Typography.harnessMeta),
          modelColor: color, cliColor: color)
      } else if let model = display.modelOnly {
        HarnessSearchableText(string: model)
          .harnessSearchPart(.model)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      if let duration = display.duration {
        if display.modelPair != nil || display.modelOnly != nil {
          Text(verbatim: "·").fixedSize()
        }
        HarnessSearchableText(string: duration)
          .harnessSearchPart(.duration)
          .fixedSize()
      }
    }
    .font(textMetrics.font(Theme.Typography.harnessMeta))
    .foregroundStyle(color)
    .textSelection(.enabled)
    .frame(maxWidth: .infinity, alignment: .leading)
    .harnessStreamFocusAnchor()
    .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
  }
}
