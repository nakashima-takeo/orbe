import OrbeJobCore
import SwiftUI

extension EventTriggerState.Problem {
  var label: L10nKey {
    switch self {
    case .stopped: .menubarJobStopped
    case .check: .menubarJobCheckFailed
    case .condition: .menubarJobConditionError
    }
  }
}

extension JobState {
  fileprivate static let labels: [L10nKey] = [
    .menubarJobWaiting, .menubarJobStopped, .menubarJobCheckFailed, .menubarJobConditionError,
    .menubarJobFailed, .jobStateHeld, .jobStateRunning, .jobStateIdle, .jobStateDisabled,
  ]

  fileprivate var label: L10nKey {
    switch self {
    case .waiting: .menubarJobWaiting
    case .problem(let problem, _): problem.label
    case .failed: .menubarJobFailed
    case .held: .jobStateHeld
    case .running: .jobStateRunning
    case .idle: .jobStateIdle
    case .disabled: .jobStateDisabled
    }
  }

  fileprivate var color: Color {
    switch self {
    case .problem, .failed: .theme.danger
    case .waiting, .running: .theme.statusText
    case .held, .idle, .disabled: .theme.textSecondary
    }
  }
}

extension ListedJob {
  var isWaiting: Bool {
    if case .waiting = state { true } else { false }
  }

  func time(at now: Date, _ l10n: LocalizationStore) -> String? {
    func elapsed(_ since: Date) -> String { AttentionSnapshot.elapsedLabel(from: since, to: now) }
    switch state {
    case .waiting(let wait): return elapsed(wait.since)
    case .problem(_, since: let at), .failed(at: let at), .held(since: let at): return elapsed(at)
    case .running(let since): return l10n.format(.jobTimeRunning, elapsed(since))
    case .disabled: return nil
    case .idle:
      if let nextStart { return l10n.format(.jobTimeNextStart, Self.monthDayTime(nextStart)) }
      if let lastEnd { return l10n.format(.jobTimeLastEnd, elapsed(lastEnd)) }
      return l10n.string(.jobTimeNeverRun)
    }
  }

  private static func monthDayTime(_ date: Date) -> String {
    let parts = Calendar(identifier: .gregorian)
      .dateComponents([.month, .day, .hour, .minute], from: date)
    return String(
      format: "%d/%d %02d:%02d", parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0,
      parts.minute ?? 0)
  }

  func draft(_ l10n: LocalizationStore) -> String {
    switch state {
    case .problem, .failed:
      l10n.format(.jobDraftProblem, name, key.id, l10n.string(state.label))
    case .waiting, .held, .running, .idle, .disabled:
      l10n.format(.jobDraftStatus, name, key.id)
    }
  }
}

struct JobRowColumns {
  let state: CGFloat
  let time: CGFloat

  init(_ l10n: LocalizationStore) {
    let longest = "999d"
    state = Self.width(of: JobState.labels.map(l10n.string))
    time = Self.width(of: [
      l10n.format(.jobTimeRunning, longest), l10n.format(.jobTimeNextStart, "12/31 23:59"),
      l10n.format(.jobTimeLastEnd, longest), l10n.string(.jobTimeNeverRun),
    ])
  }

  private static func width(of texts: [String]) -> CGFloat {
    texts.map { ceil(($0 as NSString).size(withAttributes: [.font: Theme.Typography.meta]).width) }
      .max() ?? 0
  }
}

struct JobNameLayout: Layout {
  static let readableName: CGFloat = 88

  let spacing: CGFloat

  static func widths(
    name: CGFloat, workspace: CGFloat, in available: CGFloat
  ) -> (name: CGFloat, workspace: CGFloat) {
    let shownName = min(name, max(readableName, available - workspace))
    return (shownName, min(workspace, max(0, available - shownName)))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let widths = widths(in: proposal.width, subviews)
    let heights = subviews.map { $0.sizeThatFits(.unspecified).height }
    return CGSize(width: widths.name + spacing + widths.workspace, height: heights.max() ?? 0)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let widths = widths(in: bounds.width, subviews)
    subviews[0].place(
      at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
      proposal: ProposedViewSize(width: widths.name, height: bounds.height))
    subviews[1].place(
      at: CGPoint(x: bounds.minX + widths.name + spacing, y: bounds.midY), anchor: .leading,
      proposal: ProposedViewSize(width: widths.workspace, height: bounds.height))
  }

  private func widths(
    in available: CGFloat?, _ subviews: Subviews
  ) -> (name: CGFloat, workspace: CGFloat) {
    let (name, workspace) = (
      subviews[0].sizeThatFits(.unspecified).width, subviews[1].sizeThatFits(.unspecified).width
    )
    return Self.widths(name: name, workspace: workspace, in: (available ?? .infinity) - spacing)
  }
}

struct JobRowView: View {
  let job: ListedJob
  let workspaceName: String
  let columns: JobRowColumns

  @Environment(\.agentIconResolver) private var iconResolver
  @Environment(\.chromeFontResolver) private var fontResolver
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      mark
      JobNameLayout(spacing: Theme.Space.step) {
        fontResolver.text(job.name, base: Theme.Typography.workspaceName)
          .font(Font.theme.workspaceName)
          .foregroundStyle(Color.theme.textPrimary)
          .lineLimit(1)
        fontResolver.text(workspaceName, base: Theme.Typography.meta)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
      }
      .layoutPriority(1)
      Spacer(minLength: 0)
      Text(l10n.string(job.state.label))
        .font(Font.theme.meta)
        .foregroundStyle(job.state.color)
        .frame(width: columns.state, alignment: .leading)
      VisibleTimelineView(.periodic(from: .now, by: 1)) { date in
        Text(job.time(at: date, l10n) ?? "")
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
      }
      .frame(width: columns.time, alignment: .trailing)
    }
    .padding(.vertical, Theme.Space.hair)
  }

  @ViewBuilder private var mark: some View {
    switch job.state {
    case .waiting: agentGlyph(.waiting)
    case .running: agentGlyph(.working)
    case .problem, .failed:
      MarkGlyph(kind: .warning, width: 12, color: Color.theme.danger)
    case .held: MarkGlyph(kind: .jobHeld, width: 12, color: Color.theme.textMuted)
    case .idle, .disabled: MarkGlyph(kind: .job, width: 12, color: Color.theme.textMuted)
    }
  }

  private func agentGlyph(_ kind: AgentStateIcon.Kind) -> some View {
    StatusGlyphView(kind: kind, size: 12, symbol: iconResolver.symbol(for: kind))
  }
}

struct JobsEntryRowView: View {
  let summary: JobSummary

  @Environment(\.paletteRowSelected) private var isSelected
  @Environment(\.localization) private var l10n

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      MarkGlyph(kind: .job, width: 12, color: summary.markColor)
      Text(l10n.string(.jobsTitle))
        .font(Font.theme.workspaceName)
        .foregroundStyle(isSelected ? Color.theme.textPrimary : Color.theme.textSecondary)
      Text(l10n.string(summary.label))
        .font(Font.theme.meta)
        .foregroundStyle(summary.labelColor)
        .padding(.leading, Theme.Space.hair)
      Spacer(minLength: 0)
      Text("›")
        .font(Font.theme.workspaceName)
        .foregroundStyle(Color.theme.textMuted)
    }
    .padding(.vertical, Theme.Space.hair)
  }
}

extension JobSummary {
  fileprivate var label: L10nKey {
    switch self {
    case .failed: .menubarJobFailed
    case .running: .jobStateRunning
    case .idle: .jobStateIdle
    case .disabled: .jobStateDisabled
    }
  }

  fileprivate var markColor: Color {
    switch self {
    case .failed: .theme.danger
    case .running: .theme.stateWorking
    case .idle, .disabled: .theme.textMuted
    }
  }

  fileprivate var labelColor: Color {
    switch self {
    case .failed: .theme.danger
    case .running: .theme.statusText
    case .idle, .disabled: .theme.textSecondary
    }
  }
}
