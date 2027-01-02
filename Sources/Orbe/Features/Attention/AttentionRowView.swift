import SwiftUI

struct AttentionRowView: View {
  let row: AttentionRow

  private static let elapsedWidth: CGFloat = 26

  @Environment(\.agentIconResolver) private var iconResolver
  @Environment(\.chromeFontResolver) private var fontResolver
  @Environment(\.localization) private var l10n

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Theme.Space.step) {
        if let kind = AgentStateIcon.kind(state: row.state) {
          StatusGlyphView(kind: kind, size: 12, symbol: iconResolver.symbol(for: kind))
        }
        fontResolver.text(row.workspaceName, base: Theme.Typography.workspaceName)
          .font(Font.theme.workspaceName)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
          .layoutPriority(1)
        TruncatingSlot(row.title) { title in
          HStack(spacing: Theme.Space.step) {
            Text("›")
              .font(Font.theme.meta)
              .foregroundStyle(Color.theme.textMuted)
            fontResolver.text(title, base: Theme.Typography.chrome)
              .font(Font.theme.chrome)
              .foregroundStyle(Color.theme.textSecondary)
          }
        }
        if case .job = row.source {
          MarkGlyph(kind: .job, width: 12, color: Color.theme.textMuted)
        }
        Spacer(minLength: Theme.Space.step)
        if row.inquiryCount > 1 {
          PaletteTag(text: l10n.format(.harnessAttentionInquiryCount, row.inquiryCount))
        }
        if let mac = row.mac {
          MacBadge(name: mac, placement: .row)
            .layoutPriority(1)
        }
        VisibleTimelineView(.periodic(from: .now, by: 1)) { date in
          Text(AttentionSnapshot.elapsedLabel(from: row.stateChangedAt, to: date))
            .font(Font.theme.meta)
            .foregroundStyle(Color.theme.textMuted)
        }
        .frame(minWidth: row.mac == nil ? nil : Self.elapsedWidth, alignment: .trailing)
      }
      if let message = row.message {
        fontResolver.text(message, base: Theme.Typography.chrome)
          .font(Font.theme.chrome)
          .foregroundStyle(
            row.state == "waiting" ? Color.theme.statusText : Color.theme.textMuted
          )
          .lineSpacing(Theme.Typography.chrome.pointSize * (Theme.Typography.lineTerminal - 1))
          .lineLimit(3)
          .multilineTextAlignment(.leading)
          .padding(.top, Theme.Space.tick)
          .padding(.bottom, Theme.Space.hair)
          .padding(.leading, Theme.Space.span)
      }
    }
    .padding(.vertical, Theme.Space.hair)
  }
}

#if DEBUG
  #Preview("AttentionRowView") {
    VStack(spacing: 0) {
      AttentionRowView(
        row: AttentionRow(
          source: .tab(1), workspaceName: "api-gateway", title: "deploy スクリプト整理",
          state: "waiting",
          message:
            "ビルド成果物の掃除方法を選んでください。1) rm -rf dist で全削除して作り直す 2) dist/legacy だけ残して選択削除 3) 何もしない。"
            + "CI キャッシュは 1) の場合のみ無効化が必要です。どれで進めますか？",
          stateChangedAt: Date().addingTimeInterval(-45)))
      AttentionRowView(
        row: AttentionRow(
          source: .tab(2), workspaceName: "ghostty-fork", title: "renderer テスト追加",
          state: "working", message: nil, stateChangedAt: Date().addingTimeInterval(-60)))
      AttentionRowView(
        row: AttentionRow(
          source: .tab(3), workspaceName: "orbe-core", title: "docs 同期", state: "done",
          message: "PR #142 を作成しました +18 −4。emit API の説明を README と docs/emit.md の両方に反映済み。",
          stateChangedAt: Date().addingTimeInterval(-120)))
    }
    .padding(Theme.Space.bar)
    .frame(width: 520)
    .background(Color.theme.bgBase)
  }
#endif
