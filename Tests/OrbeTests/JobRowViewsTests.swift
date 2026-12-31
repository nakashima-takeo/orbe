import OrbeJobCore
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class JobRowViewsTests: OrbeTestCase {
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func job(_ state: JobState, next: Date? = nil, last: Date? = nil) -> ListedJob {
    ListedJob(
      key: JobStoreTests.key("nightly"), name: "夜間テスト", state: state, nextStart: next,
      lastEnd: last)
  }

  private var states: [JobState] {
    let since = Self.now - 12 * 60
    let wait = ConversationWait(
      conversation: UUID(), run: UUID(), job: JobStoreTests.key("nightly"), name: "夜間テスト",
      notify: .onFailure, since: since)
    return [
      .waiting(wait), .problem(.stopped, since: since), .problem(.check, since: since),
      .problem(.condition(reason: ""), since: since), .failed(at: since), .held(since: since),
      .running(since: since), .idle, .disabled,
    ]
  }

  func testTheNameOfAJobGivesWayToTheWorkspaceOnlyWhileItCanBeRead() {
    func widths(_ name: CGFloat, _ workspace: CGFloat) -> [CGFloat] {
      let widths = JobNameLayout.widths(name: name, workspace: workspace, in: 300)
      return [widths.name, widths.workspace]
    }
    let readable = JobNameLayout.readableName
    XCTAssertEqual(widths(100, 60), [100, 60])
    XCTAssertEqual(widths(400, 60), [240, 60])
    XCTAssertEqual(widths(400, 500), [readable, 300 - readable])
    XCTAssertEqual(widths(20, 500), [20, 280], "短い名前の後ろを空けない")
  }

  func testTheTimeOfAJobSaysWhatItCounts() throws {
    let (ja, en) = (LocalizationStore(language: .ja), LocalizationStore(language: .en))
    let next = try XCTUnwrap(
      Calendar(identifier: .gregorian).date(
        from: DateComponents(year: 2027, month: 1, day: 4, hour: 9)))
    XCTAssertEqual(
      states.map { job($0).time(at: Self.now, ja) },
      ["12m", "12m", "12m", "12m", "12m", "12m", "12m 経過", "未実行", nil])
    let idle = job(.idle, next: next, last: Self.now - 3 * 3600)
    let ran = job(.idle, last: Self.now - 3 * 3600)
    XCTAssertEqual([idle, ran].map { $0.time(at: Self.now, ja) }, ["次回 1/4 09:00", "前回 3h 前"])
    XCTAssertEqual(
      [idle, ran].map { $0.time(at: Self.now, en) }, ["Next 1/4 09:00", "Last 3h ago"])
  }

  func testTheStateAndTimeOfEveryJobFitOnOneLine() throws {
    func height(_ job: ListedJob, _ language: Language) -> CGFloat {
      let l10n = LocalizationStore(language: language)
      let row = JobRowView(job: job, workspaceName: "main", columns: JobRowColumns(l10n))
        .environment(\.localization, l10n).frame(width: 600)
      return NSHostingView(rootView: row).fittingSize.height
    }
    let long = Date() - 365 * 24 * 3600
    let yearEnd = try XCTUnwrap(
      Calendar(identifier: .gregorian).date(
        from: DateComponents(year: 2027, month: 12, day: 31, hour: 23, minute: 59)))
    let jobs =
      states.map { job($0) } + [
        job(.running(since: long)), job(.failed(at: long)), job(.held(since: long)),
        job(.idle, last: long), job(.idle, next: yearEnd),
      ]
    let line = height(job(.disabled), .ja)
    for language in Language.allCases {
      for job in jobs {
        XCTAssertEqual(height(job, language), line, accuracy: 1, "\(language) \(job.state)")
      }
    }
  }

  func testTheDraftNamesTheJobAndItsState() {
    let ja = LocalizationStore(language: .ja)
    for (state, word) in [
      (JobState.problem(.check, since: Self.now), "監視失敗"), (.failed(at: Self.now), "失敗"),
    ] {
      XCTAssertEqual(
        job(state).draft(ja),
        "ジョブ「夜間テスト」（ID: nightly）が「\(word)」になっています。原因を調べて、直し方を教えてください。")
    }
    for state in [
      JobState.idle, .disabled, .held(since: Self.now), .running(since: Self.now),
    ] {
      XCTAssertEqual(
        job(state).draft(ja), "ジョブ「夜間テスト」（ID: nightly）の状態と、最近の実行の結果を教えてください。")
    }
  }
}
