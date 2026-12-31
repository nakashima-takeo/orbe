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
      .problem(.condition(reason: ""), since: since), .failed(at: since), .running(since: since),
      .idle, .disabled,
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
      ["12m", "12m", "12m", "12m", "12m", "12m 経過", "未実行", nil])
    let idle = job(.idle, next: next, last: Self.now - 3 * 3600)
    let ran = job(.idle, last: Self.now - 3 * 3600)
    XCTAssertEqual([idle, ran].map { $0.time(at: Self.now, ja) }, ["次回 1/4 09:00", "前回 3h 前"])
    XCTAssertEqual(
      [idle, ran].map { $0.time(at: Self.now, en) }, ["Next 1/4 09:00", "Last 3h ago"])
  }

  func testTheColumnsFitEveryStateAndTime() {
    func width(_ text: String) -> CGFloat {
      NSHostingView(rootView: Text(text).font(Font.theme.meta).fixedSize()).fittingSize.width
    }
    let keys: [L10nKey] = [
      .menubarJobWaiting, .menubarJobStopped, .menubarJobCheckFailed, .menubarJobConditionError,
      .menubarJobFailed, .jobStateRunning, .jobStateIdle, .jobStateDisabled,
    ]
    let long = Self.now - 365 * 24 * 3600
    for language in Language.allCases {
      let l10n = LocalizationStore(language: language)
      let columns = JobRowColumns(l10n)
      for key in keys {
        XCTAssertLessThanOrEqual(width(l10n.string(key)), columns.state, "\(language) \(key)")
      }
      for job in [
        job(.running(since: long)), job(.idle, last: long), job(.idle),
        job(.idle, next: Self.now), job(.failed(at: long)),
      ] {
        let time = job.time(at: Self.now, l10n) ?? ""
        XCTAssertLessThanOrEqual(width(time), columns.time, "\(language) \(time)")
      }
    }
  }

  func testTheDraftNamesTheJobAndItsState() {
    let (ja, en) = (LocalizationStore(language: .ja), LocalizationStore(language: .en))
    let failed = "ジョブ「夜間テスト」（ID: nightly）が「監視失敗」になっています。原因を調べて、直し方を教えてください。"
    XCTAssertEqual(job(.problem(.check, since: Self.now)).draft(ja), failed)
    XCTAssertEqual(
      job(.failed(at: Self.now)).draft(en),
      "The job \"夜間テスト\" (ID: nightly) is in the state \"Failed\". "
        + "Find the cause and tell me how to fix it.")
    for state in [JobState.idle, .disabled, .running(since: Self.now)] {
      XCTAssertEqual(
        job(state).draft(ja), "ジョブ「夜間テスト」（ID: nightly）の状態と、最近の実行の結果を教えてください。")
    }
  }
}
