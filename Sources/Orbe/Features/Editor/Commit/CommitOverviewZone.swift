import AppKit
import OrbeEditorCore

/// コミットの概要・空状態・エラー状態・読み込み中を描く、差分の並びの先頭の絵の区画（→ `CommitOverviewPicture`）。
///
/// 題・作者・時刻は左列と同じ `CommitSummary` を正とし、`GitCommitDetail` は本文・親 OID・変更ファイル数・合計行数
/// （および `summary` 側が欠けたときの補完）に使う。`isUnpushed` クロージャと `CommitDetailStore.entries[oid]` を
/// `withObservationTracking` 内で評価するため、詳細確定や push 完了時に自動で描き直す。
@MainActor
final class CommitOverviewZone: EditorDiffLead {
  let summary: CommitSummary
  let store: CommitDetailStore
  let isUnpushed: () -> Bool
  let language: () -> Language
  var redraw: () -> Void = {}

  private(set) var hovered: CommitOverviewControl?
  private var now = Date()
  private var timer: Timer?
  private var watching = false
  private var tracking = 0
  private var cached: (key: RenderKey, picture: ZonePicture)?

  private static let tick: TimeInterval = 60

  var coversTop: Bool { true }
  var rulesFirstHeader: Bool { true }

  init(
    summary: CommitSummary, store: CommitDetailStore, isUnpushed: @escaping () -> Bool,
    language: @escaping () -> Language
  ) {
    self.summary = summary
    self.store = store
    self.isUnpushed = isUnpushed
    self.language = language
  }

  deinit {
    timer?.invalidate()
  }

  func setWatching(_ on: Bool) {
    watching = on
    tracking += 1
    timer?.invalidate()
    timer = nil
    guard on else { return }
    let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] timer in
      MainActor.assumeIsolated {
        guard let self else {
          timer.invalidate()
          return
        }
        self.advance()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
    advance()
  }

  func picture(width: CGFloat) -> ZonePicture {
    tracking += 1
    let generation = tracking
    let value: CommitOverviewValue =
      if watching {
        withObservationTracking {
          derive()
        } onChange: { [weak self] in
          DispatchQueue.main.async {
            guard let self, self.watching, self.tracking == generation else { return }
            self.redraw()
          }
        }
      } else {
        derive()
      }
    let key = RenderKey(value: value, hovered: hovered, width: width)
    if let cached, cached.key == key { return cached.picture }
    let picture = CommitOverviewPicture.render(value, hovered: hovered, width: width)
    cached = (key, picture)
    return picture
  }

  func zone(_ event: ZoneEvent) {
    switch event {
    case .entered(let id):
      if let control = id.base as? CommitOverviewControl { hover(control) }
    case .exited(let id):
      if hovered == id.base as? CommitOverviewControl { hover(nil) }
    case .pressed(let id):
      if case .reload? = id.base as? CommitOverviewControl {
        store.load(summary.oid, force: true)
      }
    }
  }

  private func derive() -> CommitOverviewValue {
    let entry = store.entries[summary.oid]
    let detail: GitCommitDetail? =
      if case .loaded(let loaded)? = entry { loaded } else { nil }
    let fallbackAuthor = detail.flatMap { $0.author.isEmpty ? nil : $0.author }
    let subject = summary.subject.isEmpty ? (detail?.subject ?? "") : summary.subject
    let author = summary.author ?? fallbackAuthor
    let authoredAt = summary.authoredAt ?? detail?.authoredAt
    let body = detail?.body ?? ""
    let firstParentShortSha =
      detail?.isMerge == true ? detail?.firstParent.map { String($0.prefix(7)) } : nil
    let stats = detail.map {
      CommitOverviewValue.Stats(
        fileCount: $0.files.count, added: $0.totalAdded, deleted: $0.totalDeleted)
    }
    let state: CommitOverviewValue.State =
      switch entry {
      case .loaded(let detail):
        detail.files.isEmpty ? .empty : .ready
      case .failed(let failure):
        .failed(failure)
      case .loading, nil:
        .loading
      }
    return CommitOverviewValue(
      oid: summary.oid, shortSha: summary.shortSha, subject: subject, body: body,
      author: author, authoredAt: authoredAt, isUnpushed: isUnpushed(),
      firstParentShortSha: firstParentShortSha, stats: stats, state: state, now: now,
      language: language())
  }

  private func hover(_ control: CommitOverviewControl?) {
    guard hovered != control else { return }
    hovered = control
    redraw()
  }

  private func advance() {
    now = Date()
    redraw()
  }

  private struct RenderKey: Equatable {
    let value: CommitOverviewValue
    let hovered: CommitOverviewControl?
    let width: CGFloat
  }
}
