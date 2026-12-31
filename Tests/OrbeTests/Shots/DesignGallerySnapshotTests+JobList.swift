import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderJobListSnapshots(dir: URL) throws {
    let fixture = JobListShotFixture()
    func shoot(
      _ name: String, _ palette: AttentionPaletteModel, height: CGFloat, language: Language = .ja
    ) throws {
      let stage = NSSize(width: 640, height: height)
      try writePNG(
        paletteOverlaySnapshot(palette.render, canvas: stage)
          .environment(\.localization, LocalizationStore(language: language)),
        size: stage, name: "\(name).png", dir: dir)
    }

    try shoot(
      "attention_jobs_entry", fixture.palette(fixture.jobs, rows: fixture.attentionRows),
      height: 520)
    try shoot(
      "attention_jobs_entry_quiet", fixture.palette(fixture.jobs.suffix(3)), height: 300)
    try shoot(
      "attention_jobs_entry_scroll", fixture.palette(fixture.jobs, rows: fixture.manyRows),
      height: 520)
    try shoot(
      "attention_jobs_entry_low", fixture.palette(fixture.jobs, rows: fixture.manyRows),
      height: 240)
    try shoot("job_list", fixture.jobList(fixture.jobs), height: 440)
    try shoot("job_list_failed", fixture.jobList(fixture.jobs, selecting: 1), height: 440)
    for language in [Language.ja, .en] {
      try shoot(
        "job_list_states_\(language.rawValue)",
        fixture.jobList(fixture.everyState, language: language), height: 520, language: language)
    }
    try shoot("job_list_long_names", fixture.jobList(fixture.longNames), height: 360)
    try shoot("job_list_scroll", fixture.jobList(fixture.manyJobs, selecting: 19), height: 520)

    let summaries = VStack(spacing: Theme.Space.step) {
      ForEach([JobSummary.failed, .running, .idle, .disabled], id: \.self) { summary in
        JobsEntryRowView(summary: summary)
      }
    }
    try writePNG(
      summaries.padding(Theme.Space.phrase).background(Color.theme.bgBase)
        .environment(\.localization, LocalizationStore(language: .ja)),
      size: NSSize(width: 560, height: 180), name: "job_summary_states.png", dir: dir)
  }
}
