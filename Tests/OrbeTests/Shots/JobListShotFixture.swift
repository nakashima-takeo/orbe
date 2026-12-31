import OrbeJobCore
import XCTest

@testable import Orbe

@MainActor
struct JobListShotFixture {
  private static let longWorkspace =
    "very-long-workspace-name-here-for-the-monorepo-of-every-service"
  private static let workspaces = [
    "orbe-core": UUID(), "api-gateway": UUID(), "Home": UUID(),
    longWorkspace: UUID(),
  ]
  private let now = Date()

  private func ago(minutes: Double = 0, hours: Double = 0, days: Double = 0) -> Date {
    now - ((days * 24 + hours) * 60 + minutes) * 60 - 1
  }

  private func job(
    _ name: String, _ workspace: String, _ state: JobState, next: Date? = nil, last: Date? = nil
  ) -> ListedJob {
    ListedJob(
      key: JobKey(workspace: Self.workspaces[workspace] ?? UUID(), id: name), name: name,
      state: state, nextStart: next, lastEnd: last)
  }

  func wait(_ name: String, minutes: Double) -> ConversationWait {
    ConversationWait(
      conversation: UUID(), run: UUID(), job: JobKey(workspace: UUID(), id: name), name: name,
      notify: .onFailure, since: ago(minutes: minutes))
  }

  private var nextStart: Date? {
    Calendar(identifier: .gregorian).date(
      from: DateComponents(year: 2027, month: 1, day: 4, hour: 9))
  }

  private var waiting: ListedJob {
    job("リリースノートの下書き", "orbe-core", .waiting(wait("リリースノートの下書き", minutes: 1)))
  }
  private var running: ListedJob {
    job("夜間テストと修正", "orbe-core", .running(since: ago(minutes: 12)))
  }
  private var planned: ListedJob { job("週次の依存棚卸し", "api-gateway", .idle, next: nextStart) }
  private var ran: ListedJob { job("レビュー依頼の自動レビュー", "Home", .idle, last: ago(days: 4)) }
  private var disabled: ListedJob { job("会話 DB のバックアップ", "Home", .disabled) }

  var jobs: [ListedJob] {
    [
      waiting, job("依存の更新確認", "api-gateway", .failed(at: ago(minutes: 18))), running, planned, ran,
      disabled,
    ]
  }

  var everyState: [ListedJob] {
    [
      waiting,
      job("push 後の自動整形", "orbe-core", .problem(.stopped, since: ago(minutes: 6))),
      job("依存の更新確認", "api-gateway", .problem(.check, since: ago(minutes: 18))),
      job(
        "PR の自動ラベル付け", "api-gateway",
        .problem(.condition(reason: ""), since: ago(minutes: 40))),
      job("ステージングへの反映", "api-gateway", .failed(at: ago(hours: 2))),
      job("本番への反映", "api-gateway", .held(since: ago(minutes: 25))),
      running, planned, ran, job("月初の利用料まとめ", "Home", .idle), disabled,
    ]
  }

  var longNames: [ListedJob] {
    let long = "依存パッケージの更新確認と公開前の点検をまとめて行い、結果を報告するジョブ"
    return [
      job(long, "Home", .problem(.condition(reason: ""), since: ago(minutes: 40))),
      job(long, Self.longWorkspace, .running(since: ago(minutes: 12))),
      job("夜間テストと修正", Self.longWorkspace, .idle, next: nextStart),
      job("nightly", "Home", .idle, last: ago(days: 4)),
    ]
  }

  var manyJobs: [ListedJob] {
    (1...20).map { job("定期ジョブ \($0)", "orbe-core", .idle, last: ago(hours: Double($0))) }
  }

  var attentionRows: [AttentionRow] {
    let asked = wait("リリースノートの下書き", minutes: 1)
    return [
      AttentionRow(
        source: .tab(9401), workspaceName: "api-gateway", title: "deploy スクリプト整理",
        state: "waiting", message: "Bash の許可が必要です — bin/rails db:migrate",
        stateChangedAt: now - 45),
      AttentionRow(
        source: .job(asked), workspaceName: "orbe-core", title: asked.name, state: "waiting",
        message: "v0.11.0 の変更点に、内部のリファクタリングも含めますか？", stateChangedAt: asked.since),
      AttentionRow(
        source: .tab(9402), workspaceName: "ghostty-fork", title: "renderer テスト追加",
        state: "working", message: nil, stateChangedAt: ago(minutes: 2)),
      AttentionRow(
        source: .tab(9403), workspaceName: "orbe-core", title: "docs 同期", state: "done",
        message: "PR #142 を作成しました +18 −4", stateChangedAt: ago(minutes: 3)),
    ]
  }

  var manyRows: [AttentionRow] {
    (0..<12).map { index in
      AttentionRow(
        source: .tab(9500 + index), workspaceName: "orbe-core", title: "emit API 移行 \(index + 1)",
        state: "waiting", message: "Bash の許可が必要です", stateChangedAt: ago(minutes: Double(index)))
    }
  }

  func palette(
    _ jobs: [ListedJob], rows: [AttentionRow] = [], language: Language = .ja
  ) -> AttentionPaletteModel {
    let palette = AttentionPaletteModel(localization: LocalizationStore(language: language))
    palette.readJobSummary = { JobSummary(jobs.map(\.state)) }
    palette.readJobs = { jobs }
    palette.workspaceName = { id in Self.workspaces.first { $0.value == id }?.key ?? "" }
    palette.setRows(rows)
    palette.reloadJobs()
    return palette
  }

  func jobList(
    _ jobs: [ListedJob], selecting index: Int = 0, language: Language = .ja
  ) -> AttentionPaletteModel {
    let palette = palette(jobs, language: language)
    palette.activate()
    palette.render.selected = index
    return palette
  }
}
