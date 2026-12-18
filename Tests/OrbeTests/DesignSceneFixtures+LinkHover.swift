import SwiftUI

@testable import Orbe

extension DesignSceneFixtures {
  /// 端末リンク ⌘ ホバーの visual-check 用ステージ（幅 800pt の端末面＋実 `UpdateToastView`＋実 `LinkHoverCanvas`）。
  struct LinkHoverStageView: View {
    let model: LinkHoverModel
    let updateState: UpdateState
    let translucency: ChromeTranslucency
    let displayPrefix: String
    let linkLabel: String
    let bottomLine: Bool

    var body: some View {
      ZStack {
        Color.theme.bgBase
        terminalLines
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
        if updateState.toastVisible {
          VStack {
            Spacer(minLength: 0)
            HStack {
              Spacer(minLength: 0)
              UpdateToastView(state: updateState)
                .padding(Theme.Space.bar)
            }
          }
        }
        LinkHoverCanvas(model: model, translucency: translucency, updateState: updateState)
      }
      .environment(\.chromeTranslucency, translucency)
      .environment(\.localization, LocalizationStore(language: .ja))
    }

    @ViewBuilder private var terminalLines: some View {
      VStack(alignment: .leading, spacing: 4) {
        if bottomLine {
          logLine("❯ ", accent: true, rest: "swift test --filter UntrustedLinkTests")
          logLine("✓ ", accent: false, rest: "Executed 33 tests, with 0 failures in 0.05s")
          Text("  docs/spec/terminal/links.md")
            .font(Font.theme.code)
            .foregroundStyle(Color.theme.textMuted)
          Spacer(minLength: 0)
          activeLinkLine
        } else {
          logLine("❯ ", accent: true, rest: "claude --resume session-42")
          logLine("✓ ", accent: false, rest: "Checks passed on main (554676f7)")
          Text(" ").font(Font.theme.code)
          activeLinkLine
          Text(" ").font(Font.theme.code)
          Text("  Tips: ⌘+クリックで既定ブラウザを開く")
            .font(Font.theme.code)
            .foregroundStyle(Color.theme.textMuted)
          Spacer(minLength: 0)
          logLine("❯ ", accent: true, rest: "_")
        }
      }
      .lineLimit(1)
    }

    private func logLine(_ head: String, accent: Bool, rest: String) -> some View {
      HStack(spacing: 0) {
        Text(head)
          .foregroundStyle(accent ? Color.theme.accentPrimary : Color.theme.stateDone)
        Text(rest)
          .foregroundStyle(Color.theme.textSecondary)
      }
      .font(Font.theme.code)
    }

    private var activeLinkLine: some View {
      HStack(spacing: 0) {
        Text(displayPrefix)
          .font(Font.theme.code)
          .foregroundStyle(Color.theme.textMuted)
        Text(linkLabel)
          .font(Font.theme.code)
          .foregroundStyle(Color.theme.success)
          .underline()
          .truncationMode(.tail)
        Text("⌘ ホバー中")
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.accentBright)
          .padding(.horizontal, 5)
          .padding(.vertical, 1)
          .background(
            RoundedRectangle(cornerRadius: Theme.Radius.xs).fill(Color.theme.selectionFill)
          )
          .padding(.leading, Theme.Space.note)
      }
    }
  }
}
