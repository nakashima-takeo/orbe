import SwiftUI

/// 浮遊コンポーザーカード上端の一体化ライブキャップ（上端 2px 青ライン＋光流・フェーズ語・詳細または並列子チップ・経過秒）。
/// 高頻度に変わる `stream.liveActivity` はこのビューの中だけで購読し、カード本体・入力欄・ストリームを再評価させない。
struct HarnessComposerLiveCapView: View {
  let stream: HarnessStreamModel

  @Environment(\.localization) private var localization

  var body: some View {
    let activity = stream.liveActivity
    HStack(spacing: Theme.Space.step) {
      StatusGlyphView(kind: .working, size: Theme.Layout.harnessLiveCapGlyphSize)
      Text(localization.string(phaseKey(activity.mode)))
        .font(Font.theme.harnessLivePhase)
        .foregroundStyle(Color.theme.stateWorking)
        .lineLimit(1)
        .fixedSize()
      detail(activity.mode)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let startedAt = activity.startedAt {
        HarnessElapsedTimeText(startedAt: startedAt, fixedNow: stream.previewNow)
          .fixedSize()
      }
    }
    .padding(.horizontal, Theme.Layout.harnessLiveCapPadX)
    .padding(.vertical, Theme.Layout.harnessLiveCapPadY)
    .background(Color.theme.harnessLiveCapBg)
    .overlay(alignment: .top) {
      HarnessLiveCapSheen(isStatic: stream.previewNow != nil)
    }
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(Color.theme.surface1)
        .frame(height: Theme.Stroke.hairline)
    }
    .clipShape(HarnessComposerCardTopShape())
  }

  private func phaseKey(_ mode: HarnessStreamLiveActivity.Mode) -> L10nKey {
    switch mode {
    case .hidden, .active(.idle, _, _, _), .active(.completed, _, _, _),
      .active(.waitingResponse, _, _, _):
      .harnessLivePhaseWaitingResponse
    case .active(.connecting, _, _, _): .harnessLivePhaseConnecting
    case .active(.thinking, _, _, _): .harnessLivePhaseThinking
    case .active(.runningTool, _, _, _): .harnessLivePhaseRunningTool
    case .active(.streaming, _, _, _): .harnessLivePhaseStreaming
    case .active(.waitingChild, _, _, _), .waitingChildren: .harnessLivePhaseWaitingChildren
    case .active(.waitingRecovery, _, _, _): .harnessLivePhaseWaitingRecovery
    case .backgroundWorking: .harnessLivePhaseBackgroundWorking
    }
  }

  @ViewBuilder
  private func detail(_ mode: HarnessStreamLiveActivity.Mode) -> some View {
    switch mode {
    case .active(.runningTool, let tool?, _, _):
      Text(verbatim: "\(tool.verb) · \(tool.summary)")
        .font(Font.theme.harnessLiveDetailCode)
        .foregroundStyle(Color.theme.textPrimary)
        .lineLimit(1)
        .truncationMode(.tail)
    case .active(.thinking, _, let excerpt?, _) where !excerpt.isEmpty:
      proseDetail(excerpt)
    case .active(let phase, _, _, _):
      proseDetail(localization.string(Self.guidanceKey(phase)))
    case .waitingChildren(let children, _) where !children.isEmpty:
      HarnessLiveChipRow(chips: children, stream: stream)
    case .waitingChildren:
      proseDetail(localization.string(.harnessLiveDetailWaitingChildren))
    case .backgroundWorking(let sessions, _):
      HarnessLiveChipRow(chips: sessions, stream: stream)
    case .hidden:
      EmptyView()
    }
  }

  private func proseDetail(_ text: String) -> some View {
    Text(verbatim: text)
      .font(Font.theme.harnessLiveDetailProse)
      .foregroundStyle(Color.theme.textSecondary)
      .lineLimit(1)
      .truncationMode(.tail)
  }

  private static func guidanceKey(_ phase: HarnessLivePhase) -> L10nKey {
    switch phase {
    case .connecting: .harnessLiveDetailConnecting
    case .thinking: .harnessLiveDetailThinking
    case .runningTool: .harnessLiveDetailRunningTool
    case .streaming: .harnessLiveDetailStreaming
    case .waitingChild: .harnessLiveDetailWaitingChildren
    case .waitingRecovery: .harnessLiveDetailWaitingRecovery
    case .idle, .waitingResponse, .completed: .harnessLiveDetailWaitingResponse
    }
  }
}

/// クリックで対象セッションへ移る並列子チップの横スクロール列。
private struct HarnessLiveChipRow: View {
  let chips: [HarnessLiveSessionChip]
  let stream: HarnessStreamModel

  var body: some View {
    ScrollView(.horizontal) {
      HStack(spacing: Theme.Space.tick) {
        ForEach(chips) { chip in
          HarnessLiveChildChip(chip: chip) {
            stream.inspectSession(chip.isRoot ? nil : chip.id)
          }
        }
      }
    }
    .scrollIndicators(.never)
  }
}

/// 並列子チップ（状態グリフ・短縮表示名・現在の動詞または状態）。
private struct HarnessLiveChildChip: View {
  let chip: HarnessLiveSessionChip
  let onOpen: () -> Void

  @Environment(\.localization) private var localization
  @State private var isHovered = false

  var body: some View {
    Button(action: onOpen) {
      HStack(spacing: Theme.Space.tick) {
        HarnessSessionStateGlyph(
          state: chip.state,
          isSuspended: HarnessSessionPresentation.isSuspended(
            state: chip.state, isConnected: chip.isConnected),
          size: Theme.Layout.harnessLiveChipGlyphSize
        )
        Text(
          verbatim: HarnessSessionPresentation.shortName(
            id: chip.id, isRoot: chip.isRoot, role: chip.role, localization: localization)
        )
        .font(Font.theme.harnessLiveChip)
        .foregroundStyle(isHovered ? Color.theme.textPrimary : Color.theme.textSecondary)
        if let status = statusText {
          Text(verbatim: status)
            .font(chip.tool != nil ? Font.theme.harnessLiveDetailCode : Font.theme.harnessLiveChip)
            .foregroundStyle(Color.theme.harnessTextSubtle)
        }
      }
      .lineLimit(1)
      .padding(.horizontal, Theme.Layout.harnessLiveChipPadX)
      .frame(height: Theme.Layout.harnessLiveChipHeight)
      .background(isHovered ? Color.theme.hoverFill : Color.theme.bgSunken)
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Layout.harnessLiveChipRadius)
          .strokeBorder(
            isHovered
              ? Color.theme.accentPrimary.opacity(Theme.Opacity.harnessChipHoverBorder)
              : Color.theme.surface1,
            lineWidth: Theme.Stroke.hairline)
      )
      .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessLiveChipRadius))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
  }

  /// 稼働中はツールの動詞（無ければフェーズ語）、それ以外は状態語。
  private var statusText: String? {
    if chip.state.isActiveExecution {
      if let tool = chip.tool { return tool.verb }
      return localization.string(phaseKey(chip.phase))
    }
    return HarnessSessionPresentation.stateLabelKey(chip.state).map(localization.string)
  }

  private func phaseKey(_ phase: HarnessLivePhase) -> L10nKey {
    switch phase {
    case .thinking: .harnessLivePhaseThinking
    case .runningTool: .harnessLivePhaseRunningTool
    case .streaming: .harnessLivePhaseStreaming
    case .connecting: .harnessLivePhaseConnecting
    case .waitingChild: .harnessLivePhaseWaitingChildren
    case .waitingRecovery: .harnessLivePhaseWaitingRecovery
    case .idle, .waitingResponse, .completed: .harnessLivePhaseWaitingResponse
    }
  }
}

/// ライブキャップ上端の 2px 青ラインと、その上を流れる光流。Reduce Motion・静止プレビュー時は静止ラインのみ。
struct HarnessLiveCapSheen: View {
  let isStatic: Bool

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Rectangle()
      .fill(Color.theme.stateWorking)
      .frame(height: Theme.Layout.harnessComposerTopAccentHeight)
      .overlay(alignment: .leading) {
        if !isStatic, !reduceMotion {
          GeometryReader { geometry in
            TimelineView(.animation) { context in
              let width = geometry.size.width
              let sheenWidth = width * Theme.Layout.harnessLiveSheenWidthRatio
              let period = Theme.Motion.harnessLiveSheen
              let t = context.date.timeIntervalSinceReferenceDate
              let cycle = t.truncatingRemainder(dividingBy: period) / period
              let eased = (1 - cos(cycle * .pi)) / 2
              LinearGradient(
                colors: [.clear, Color.theme.harnessLiveCapSheen, .clear],
                startPoint: .leading,
                endPoint: .trailing
              )
              .frame(width: sheenWidth)
              .offset(x: -sheenWidth + (width + sheenWidth) * eased)
            }
          }
        }
      }
      .clipped()
      .allowsHitTesting(false)
  }
}

/// 1 秒更新の等幅経過秒（`m:ss`、1 時間以上は `h:mm:ss`）。起点は不変の開始時刻で、チャンク更新でリセットされない。
struct HarnessElapsedTimeText: View {
  let startedAt: Date
  let fixedNow: Date?

  var body: some View {
    if let fixedNow {
      label(now: fixedNow)
    } else {
      TimelineView(.periodic(from: startedAt, by: 1)) { context in
        label(now: context.date)
      }
    }
  }

  private func label(now: Date) -> some View {
    Text(verbatim: Self.format(since: startedAt, now: now))
      .font(Font.theme.harnessLiveElapsed)
      .monospacedDigit()
      .foregroundStyle(Color.theme.textMuted)
  }

  static func format(since startedAt: Date, now: Date) -> String {
    let total = max(0, Int(now.timeIntervalSince(startedAt)))
    let hours = total / 3_600
    let minutes = (total % 3_600) / 60
    let seconds = total % 60
    if hours > 0 {
      return String(format: "%d:%02d:%02d", hours, minutes, seconds)
    }
    return String(format: "%d:%02d", minutes, seconds)
  }
}
