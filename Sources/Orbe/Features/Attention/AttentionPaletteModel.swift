import OrbeJobCore
import SwiftUI

@Observable final class AttentionPaletteModel {
  private enum Screen {
    case attention
    case jobs([ListedJob])
  }

  private enum Anchor: Equatable {
    case row(AttentionRow.Source)
    case jobsEntry
    case job(JobKey)

    var stableId: String {
      switch self {
      case .row(.tab(let id)): "tab:\(id)"
      case .row(.job(let wait)): "wait:\(wait.id)"
      case .jobsEntry: "jobs"
      case .job(let key): "job:\(key.workspace):\(key.id)"
      }
    }
  }

  var onFocusRow: ((AttentionRow) -> Void)?
  var onOpenJob: ((ListedJob) -> Void)?
  var onDismiss: (() -> Void)?
  var readJobSummary: () -> JobSummary? = { nil }
  var readJobs: () -> [ListedJob] = { [] }
  var workspaceName: (UUID) -> String = { _ in "" }

  let render = PaletteModel()
  private var screen = Screen.attention
  private var rows: [AttentionRow] = []
  private var jobSummary: JobSummary?
  private let localization: LocalizationStore

  init(localization: LocalizationStore = LocalizationStore(language: .systemDefault)) {
    self.localization = localization
    render.surface = .popup
    render.scrimStrength = .normal
    render.onScrimTap = { [weak self] in self?.onDismiss?() }
    render.onTapRow = { [weak self] i in
      self?.render.selected = i
      self?.activate()
    }
    render.onSelectionChanged = { [weak self] _ in self?.updateHint() }
    render.onUp = { [weak self] in self?.render.move(-1) }
    render.onDown = { [weak self] in self?.render.move(1) }
    render.onJumpTop = { [weak self] in self?.render.jump(-1) }
    render.onJumpBottom = { [weak self] in self?.render.jump(1) }
    render.onActivate = { [weak self] in self?.activate() }
    render.onLeft = { [weak self] in _ = self?.goBack() }
    render.onRight = { [weak self] in self?.drillIn() ?? false }
    render.onEscape = { [weak self] in
      if self?.goBack() == false { self?.onDismiss?() }
    }
    rebuild()
  }

  func focus() { render.focus() }

  func setRows(_ rows: [AttentionRow]) { update { self.rows = rows } }

  func reloadJobs() {
    update {
      if case .jobs = screen {
        let jobs = readJobs()
        jobSummary = JobSummary(jobs.map(\.state))
        screen = jobs.isEmpty ? .attention : .jobs(jobs)
        if jobs.isEmpty { render.restoreSelection(0) }
      } else {
        jobSummary = readJobSummary()
      }
    }
  }

  func activate() {
    switch anchor {
    case .row: onFocusRow?(rows[render.selected])
    case .jobsEntry: _ = drillIn()
    case .job: selectedJob.map { onOpenJob?($0) }
    case nil: break
    }
  }

  private func drillIn() -> Bool {
    guard anchor == .jobsEntry else { return false }
    let jobs = readJobs()
    guard !jobs.isEmpty else { return false }
    screen = .jobs(jobs)
    rebuild()
    render.selected = 0
    return true
  }

  private func goBack() -> Bool {
    guard case .jobs = screen else { return false }
    screen = .attention
    rebuild()
    render.selected = render.rows.count - 1
    render.requestScrollEdge(.top)
    return true
  }

  private var selectedJob: ListedJob? {
    guard case .jobs(let jobs) = screen, jobs.indices.contains(render.selected) else { return nil }
    return jobs[render.selected]
  }

  private var anchor: Anchor? {
    if let selectedJob { return .job(selectedJob.key) }
    if render.pinnedRowIndex == render.selected { return .jobsEntry }
    return rows.indices.contains(render.selected) ? .row(rows[render.selected].source) : nil
  }

  private func index(of anchor: Anchor) -> Int? {
    switch (anchor, screen) {
    case (.row(let source), .attention): rows.firstIndex { $0.source == source }
    case (.jobsEntry, .attention): render.pinnedRowIndex
    case (.job(let key), .jobs(let jobs)): jobs.firstIndex { $0.key == key }
    default: nil
    }
  }

  private func update(_ change: () -> Void) {
    let previous = anchor
    change()
    rebuild()
    render.restoreSelection(previous.flatMap(index(of:)) ?? nearestIndex)
    updateHint()
  }

  private var nearestIndex: Int {
    let index = min(render.selected, (render.pinnedRowIndex ?? render.rows.count) - 1)
    return render.rows[index].enabled ? index : render.firstEnabledRowIndex ?? index
  }

  private func rebuild() {
    switch screen {
    case .attention:
      render.breadcrumb = "attention"
      render.headerPills = [PaletteModel.HeaderPill(label: "⌘⌘")]
      render.rows = attentionRows + (jobSummary.map { [jobsEntry($0)] } ?? [])
    case .jobs(let jobs):
      render.breadcrumb = "‹ " + localization.string(.jobsTitle)
      render.headerPills = []
      let columns = JobRowColumns(localization)
      render.rows = jobs.map { jobRow($0, columns) }
    }
    updateHint()
  }

  private var attentionRows: [PaletteModel.RowItem] {
    guard !rows.isEmpty else {
      return [PaletteModel.RowItem(label: localization.string(.attentionEmpty), enabled: false)]
    }
    return rows.map { row in
      PaletteModel.RowItem(
        label: "\(row.workspaceName) › \(row.title)",
        customContent: AnyView(AttentionRowView(row: row)),
        stableId: Anchor.row(row.source).stableId)
    }
  }

  private func jobsEntry(_ summary: JobSummary) -> PaletteModel.RowItem {
    PaletteModel.RowItem(
      label: localization.string(.jobsTitle),
      customContent: AnyView(JobsEntryRowView(summary: summary)),
      stableId: Anchor.jobsEntry.stableId, pinned: true)
  }

  private func jobRow(_ job: ListedJob, _ columns: JobRowColumns) -> PaletteModel.RowItem {
    PaletteModel.RowItem(
      label: job.name, dimmed: job.state == .disabled,
      customContent: AnyView(
        JobRowView(job: job, workspaceName: workspaceName(job.key.workspace), columns: columns)),
      stableId: Anchor.job(job.key).stableId)
  }

  private func updateHint() {
    let activation: L10nKey =
      switch anchor {
      case .jobsEntry: .attentionHintJobs
      case .job: selectedJob?.isWaiting == true ? .attentionHintAnswer : .attentionHintAskAI
      case .row, nil: .attentionHintJump
      }
    let escape: L10nKey =
      if case .jobs = screen { .attentionHintBack } else { .attentionHintClose }
    render.hintKeys = [("↵", activation), ("↑↓", .attentionHintSelect), ("esc", escape)].map {
      PaletteModel.HintKey(key: $0, label: localization.string($1))
    }
  }
}
