import SwiftUI

/// 進行中状態（`HarnessStreamLiveActivity.Mode`）からストリーム末尾 1 行とコンポーザー上段 1 行の
/// 表示要素を単一導出する表示モデル。
struct HarnessLiveStatusPresentation: Equatable {
  struct BackgroundTarget: Equatable {
    let id: String
    let isRoot: Bool
    let shortName: String
  }

  let phaseKey: L10nKey
  let detail: String?
  let detailIsMono: Bool
  let startedAt: Date?
  let backgroundTarget: BackgroundTarget?

  static func make(
    from activity: HarnessStreamLiveActivity,
    localization: LocalizationStore
  ) -> Self? {
    switch activity.mode {
    case .hidden:
      return nil
    case .active(let phase, let tool, let excerpt, let startedAt):
      let phaseKey = Self.phaseKey(for: phase)
      let detail: String?
      let detailIsMono: Bool
      switch phase {
      case .runningTool:
        detail = tool.map { "\($0.verb) · \($0.summary)" }
        detailIsMono = true
      case .thinking:
        detail = (excerpt?.isEmpty == false) ? excerpt : nil
        detailIsMono = false
      case .connecting, .waitingResponse, .streaming, .waitingChild, .waitingRecovery, .idle,
        .completed:
        detail = nil
        detailIsMono = false
      }
      return Self(
        phaseKey: phaseKey,
        detail: detail,
        detailIsMono: detailIsMono,
        startedAt: startedAt,
        backgroundTarget: nil
      )
    case .waitingChildren(let children, let startedAt):
      let names = children.map {
        HarnessSessionPresentation.shortName(
          id: $0.id, isRoot: $0.isRoot, role: $0.role, localization: localization)
      }
      return Self(
        phaseKey: .harnessLivePhaseWaitingChildren,
        detail: names.isEmpty ? nil : names.joined(separator: " · "),
        detailIsMono: false,
        startedAt: startedAt,
        backgroundTarget: nil
      )
    case .backgroundWorking(let sessions, let startedAt):
      let names = sessions.map {
        HarnessSessionPresentation.shortName(
          id: $0.id, isRoot: $0.isRoot, role: $0.role, localization: localization)
      }
      let target = sessions.first.map { first in
        let rawName = HarnessSessionPresentation.shortName(
          id: first.id, isRoot: first.isRoot, role: first.role, localization: localization)
        let shortName = HarnessTextSanitizer.sanitizeTitle(rawName, limit: 28)
        return BackgroundTarget(id: first.id, isRoot: first.isRoot, shortName: shortName)
      }
      return Self(
        phaseKey: .harnessLivePhaseBackgroundWorking,
        detail: names.isEmpty ? nil : names.joined(separator: " · "),
        detailIsMono: false,
        startedAt: startedAt,
        backgroundTarget: target
      )
    }
  }

  private static func phaseKey(for phase: HarnessLivePhase) -> L10nKey {
    switch phase {
    case .connecting: .harnessLivePhaseConnecting
    case .thinking: .harnessLivePhaseThinking
    case .runningTool: .harnessLivePhaseRunningTool
    case .streaming: .harnessLivePhaseStreaming
    case .waitingChild: .harnessLivePhaseWaitingChildren
    case .waitingRecovery: .harnessLivePhaseWaitingRecovery
    case .idle, .waitingResponse, .completed: .harnessLivePhaseWaitingResponse
    }
  }
}

/// 進行中フェーズ語の穏やかな光沢シマー（`textSecondary → textPrimary → textSecondary`）。
/// Reduce Motion・固定時刻プレビュー時は `TimelineView` を張らず完全静止にする。
struct HarnessLiveShimmerText: View {
  let text: String
  let isStatic: Bool

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if reduceMotion || isStatic {
      Text(verbatim: text)
        .font(Font.theme.harnessLivePhase)
        .foregroundStyle(Color.theme.textSecondary)
    } else {
      TimelineView(.animation) { context in
        let period = Theme.Motion.harnessLiveShimmer
        let raw = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(
          dividingBy: period)
        let cycle = (raw >= 0 ? raw : raw + period) / period
        let eased = (1 - cos(cycle * .pi)) / 2
        let centerX = -0.5 + 2.0 * eased
        let base = Color.theme.textSecondary
        let peak = Color.theme.textPrimary
        Text(verbatim: text)
          .font(Font.theme.harnessLivePhase)
          .foregroundStyle(
            LinearGradient(
              stops: [
                .init(color: base, location: 0),
                .init(color: base, location: 0.35),
                .init(color: peak, location: 0.5),
                .init(color: base, location: 0.65),
                .init(color: base, location: 1),
              ],
              startPoint: UnitPoint(x: centerX - 0.6, y: 0.5),
              endPoint: UnitPoint(x: centerX + 0.6, y: 0.5)
            )
          )
      }
    }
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
      .foregroundStyle(Color.theme.harnessTextSubtle)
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

/// ストリーム末尾の独立進行中 1 行（`LazyVStack` 外で `stream.liveActivity` のみを直接購読）。
/// 同一マウント内で非表示→表示へ転じて高さが確定した瞬間だけ、末尾固定アンカーへの自動追従を通知する。
struct HarnessStreamLiveInlineView: View {
  let stream: HarnessStreamModel
  let onAppearHeightGrow: () -> Void

  @Environment(\.localization) private var localization
  @State private var lastShowsInline: Bool?
  @State private var awaitsAppearFollow = false
  @State private var currentHeight: CGFloat = 0

  var body: some View {
    let activity = stream.liveActivity
    let showsInline = activity.showsInline
    VStack(alignment: .leading, spacing: 0) {
      if showsInline,
        let presentation = HarnessLiveStatusPresentation.make(
          from: activity, localization: localization)
      {
        row(presentation)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onAppear {
      lastShowsInline = showsInline
    }
    .onChange(of: showsInline) { _, next in
      if !next {
        awaitsAppearFollow = false
      } else if lastShowsInline == false {
        if currentHeight > 0 {
          awaitsAppearFollow = false
          onAppearHeightGrow()
        } else {
          awaitsAppearFollow = true
        }
      }
      lastShowsInline = next
    }
    .onGeometryChange(for: CGFloat.self, of: \.size.height) { _, newHeight in
      currentHeight = newHeight
      if awaitsAppearFollow, newHeight > 0 {
        awaitsAppearFollow = false
        onAppearHeightGrow()
      }
    }
  }

  private func row(_ presentation: HarnessLiveStatusPresentation) -> some View {
    HStack(spacing: Theme.Layout.harnessLiveInlineGap) {
      StatusGlyphView(kind: .working, size: Theme.Layout.harnessLiveInlineGlyphSize)
        .fixedSize()
      HarnessLiveShimmerText(
        text: localization.string(presentation.phaseKey),
        isStatic: stream.previewNow != nil
      )
      .lineLimit(1)
      .fixedSize()
      if let detail = presentation.detail {
        Text(verbatim: detail)
          .font(
            presentation.detailIsMono
              ? Font.theme.harnessLiveDetailCode : Font.theme.harnessLiveDetailProse
          )
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      Spacer(minLength: 0)
      if let startedAt = presentation.startedAt {
        HarnessElapsedTimeText(startedAt: startedAt, fixedNow: stream.previewNow)
          .fixedSize()
      }
    }
    .padding(.top, Theme.Layout.harnessLiveInlinePadTop)
    .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
    .padding(.bottom, Theme.Layout.harnessLiveInlinePadBottom)
  }
}

/// スクロール離脱時・別セッション裏稼働時のみコンポーザー上段へ現れる静かな 1 行（青線・青帯・青枠発光なし）。
/// 高頻度に変わる `stream.liveActivity` はこのビューの中だけで購読し、カード本体と入力欄を再評価させない。
struct HarnessComposerLiveStatusView: View {
  let stream: HarnessStreamModel

  @Environment(\.localization) private var localization
  @State private var isJumpHovered = false

  var body: some View {
    if let presentation = HarnessLiveStatusPresentation.make(
      from: stream.liveActivity, localization: localization)
    {
      HStack(spacing: Theme.Layout.harnessLiveInlineGap) {
        StatusGlyphView(kind: .working, size: Theme.Layout.harnessLiveStatusGlyphSize)
          .fixedSize()
        HarnessLiveShimmerText(
          text: localization.string(presentation.phaseKey),
          isStatic: stream.previewNow != nil
        )
        .lineLimit(1)
        .fixedSize()
        if let detail = presentation.detail {
          Text(verbatim: detail)
            .font(
              presentation.detailIsMono
                ? Font.theme.harnessLiveDetailCode : Font.theme.harnessLiveDetailProse
            )
            .foregroundStyle(Color.theme.textMuted)
            .lineLimit(1)
            .truncationMode(.tail)
        }
        Spacer(minLength: 0)
        if let startedAt = presentation.startedAt {
          HarnessElapsedTimeText(startedAt: startedAt, fixedNow: stream.previewNow)
            .fixedSize()
        }
        jumpButton(presentation)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Theme.Layout.harnessComposerInputPadX)
      .padding(.vertical, Theme.Layout.harnessLiveStatusPadY)
      .overlay(alignment: .bottom) {
        Rectangle()
          .fill(Color.theme.surface1)
          .frame(height: Theme.Stroke.hairline)
      }
      .clipShape(HarnessComposerCardTopShape())
    }
  }

  @ViewBuilder
  private func jumpButton(_ presentation: HarnessLiveStatusPresentation) -> some View {
    let color = isJumpHovered ? Color.theme.textPrimary : Color.theme.textSecondary
    let background = Color.theme.surfaceInk.opacity(
      isJumpHovered ? Theme.Opacity.harnessLiveJumpHoverBg : Theme.Opacity.harnessLiveJumpBg)
    if let target = presentation.backgroundTarget {
      Button {
        stream.inspectSession(target.isRoot ? nil : target.id)
      } label: {
        HStack(spacing: 3) {
          Text(localization.format(.harnessLiveJumpSession, target.shortName))
            .lineLimit(1)
            .truncationMode(.tail)
          MarkGlyph(
            kind: .chevronRight,
            width: Theme.Layout.harnessHandoffChevronSize,
            color: color
          )
          .fixedSize()
        }
        .font(Font.theme.harnessLiveJumpButton)
        .foregroundStyle(color)
        .padding(.horizontal, Theme.Layout.harnessLiveJumpPadX)
        .padding(.vertical, Theme.Layout.harnessLiveJumpPadY)
        .background(
          background, in: RoundedRectangle(cornerRadius: Theme.Layout.harnessLiveJumpRadius)
        )
        .contentShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessLiveJumpRadius))
      }
      .buttonStyle(.plain)
      .layoutPriority(1)
      .onHover { isJumpHovered = $0 }
    } else {
      Button {
        stream.jumpToBottom()
      } label: {
        HStack(spacing: 3) {
          MarkGlyph(
            kind: .arrowDown,
            width: Theme.Layout.harnessLiveJumpGlyphSize,
            color: color
          )
          .fixedSize()
          Text(localization.string(.harnessLiveJumpLatest))
            .lineLimit(1)
            .fixedSize()
        }
        .font(Font.theme.harnessLiveJumpButton)
        .foregroundStyle(color)
        .padding(.horizontal, Theme.Layout.harnessLiveJumpPadX)
        .padding(.vertical, Theme.Layout.harnessLiveJumpPadY)
        .background(
          background, in: RoundedRectangle(cornerRadius: Theme.Layout.harnessLiveJumpRadius)
        )
        .contentShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessLiveJumpRadius))
      }
      .buttonStyle(.plain)
      .fixedSize()
      .onHover { isJumpHovered = $0 }
    }
  }
}
