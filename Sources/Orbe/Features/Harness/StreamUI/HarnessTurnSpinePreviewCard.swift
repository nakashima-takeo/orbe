import SwiftUI

/// プレビューカード本体（1 段目: 発言 2 行抜粋、2 段目: 番号・CLI／モデル・状態・作業量のコンパクトメタ）。
struct HarnessTurnSpinePreviewCard: View {
  let preview: HarnessTurnSpineOverlayView.Preview
  let width: CGFloat

  @Environment(\.localization) private var localization
  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    GlassPanel(level: .popup, cornerRadius: Theme.Layout.harnessTurnSpinePreviewRadius) {
      VStack(alignment: .leading, spacing: Theme.Layout.harnessTurnSpinePreviewGapY) {
        switch preview {
        case .turn(let item):
          title(item.promptExcerpt)
          HarnessTurnSpineMetaRow(item: item)
        case .overflowAbove(let hidden):
          title(localization.format(.harnessTurnSpineOverflowAbove, hidden))
        case .overflowBelow(let hidden):
          title(localization.format(.harnessTurnSpineOverflowBelow, hidden))
        }
      }
      .padding(.horizontal, Theme.Layout.harnessTurnSpinePreviewPadX)
      .padding(.vertical, Theme.Layout.harnessTurnSpinePreviewPadY)
      .frame(width: width, alignment: .leading)
    }
  }

  private func title(_ text: String) -> some View {
    fontResolver.text(text, base: Theme.Typography.harnessTurnPreviewTitle)
      .font(Font.theme.harnessTurnPreviewTitle)
      .foregroundStyle(Color.theme.textPrimary)
      .lineSpacing(
        Theme.Typography.harnessTurnPreviewTitle.extraLeading(
          lineHeight: Theme.Typography.harnessTurnPreviewTitleLineHeight)
      )
      .lineLimit(2)
      .truncationMode(.tail)
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// プレビューカード 2 段目。識別子・数値は等幅、状態語・ステップ数はサンセリフで、CLI／モデルだけを優先的に省略する。
private struct HarnessTurnSpineMetaRow: View {
  let item: HarnessTurnSpineItem

  @Environment(\.localization) private var localization

  private enum Part: Identifiable {
    case text(id: String, Text)
    case modelPair(HarnessModelPairParts)

    var id: String {
      switch self {
      case .text(let id, _): id
      case .modelPair: "modelPair"
      }
    }
  }

  var body: some View {
    let parts = makeParts()
    HStack(spacing: Theme.Space.step / 2) {
      ForEach(Array(parts.enumerated()), id: \.element.id) { offset, part in
        if offset > 0 {
          mono("·", Color.theme.harnessTextSubtle)
            .fixedSize()
        }
        switch part {
        case .text(_, let text):
          text
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        case .modelPair(let pair):
          HarnessModelPairView(
            parts: pair, font: Theme.Typography.harnessTurnPreviewMeta,
            modelColor: Color.theme.harnessTextSubtle, cliColor: Color.theme.harnessTextSubtle)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func mono(_ text: String, _ color: Color) -> Text {
    Text(verbatim: text).font(Font.theme.harnessTurnPreviewMeta).foregroundStyle(color)
  }

  private func label(_ text: String, _ color: Color) -> Text {
    Text(verbatim: text).font(Font.theme.harnessTurnPreviewMetaLabel).foregroundStyle(color)
  }

  private func makeParts() -> [Part] {
    let subtle = Color.theme.harnessTextSubtle
    var parts = [Part.text(id: "index", mono("#\(item.turnIndex + 1)", subtle))]
    if let pair = item.modelPair {
      parts.append(.modelPair(pair))
    }
    if let status = statusText() { parts.append(.text(id: "status", status)) }
    if item.workStepCount > 0 {
      let steps = localization.plural(
        item.workStepCount, one: .harnessTurnSpineStepsOne, other: .harnessTurnSpineStepsOther)
      parts.append(.text(id: "steps", label(steps, subtle)))
    }
    if let diff = item.totalDiffStats {
      parts.append(.text(id: "diff", diffText(diff)))
    }
    if item.failedStepCount > 0, item.status != .failed {
      let failed = localization.format(.harnessWorkFailedCount, item.failedStepCount)
      parts.append(.text(id: "toolFailed", label(failed, Color.theme.danger)))
    }
    if item.workStepCount == 0, item.totalDiffStats == nil, item.status == .normal,
      let duration = item.durationMs
    {
      let text = HarnessStreamEntryMapper.formatTurnDuration(ms: duration)
      parts.append(.text(id: "duration", mono(text, subtle)))
    }
    return parts
  }

  /// 作業まとめ行の diff 表記と同じく、0 の側は出さない。
  private func diffText(_ diff: HarnessDiffStats) -> Text {
    let added = diff.added > 0 ? mono("+\(diff.added)", Color.theme.diffAdded) : nil
    let removed = diff.removed > 0 ? mono("−\(diff.removed)", Color.theme.diffRemoved) : nil
    switch (added, removed) {
    case (let added?, let removed?): return added + mono(" ", Color.clear) + removed
    case (let added?, nil): return added
    case (nil, let removed?): return removed
    case (nil, nil): return Text(verbatim: "")
    }
  }

  private func statusText() -> Text? {
    switch item.status {
    case .normal:
      return nil
    case .waiting(let count):
      let text =
        count > 1
        ? localization.format(.harnessTurnSpineWaitingCount, count)
        : localization.string(.harnessSessionStateWaitingUser)
      return label(text, Color.theme.stateWaiting)
    case .running(let runningLabel):
      let key: L10nKey =
        switch runningLabel {
        case .running: .harnessLogNoteRunning
        case .waitingChild: .harnessSessionStateWaitingChild
        case .waitingParent: .harnessSessionStateWaitingParent
        case .waitingRecovery: .harnessSessionStateWaitingRecovery
        }
      return label(localization.string(key), Color.theme.stateWorking)
    case .failed:
      return label(localization.string(.harnessSessionStateFailed), Color.theme.danger)
    case .cancelled:
      return label(
        localization.string(.harnessSessionStateCancelled), Color.theme.harnessTextSubtle)
    }
  }
}
