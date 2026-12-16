import AppKit
import OrbeEditorCore

/// コミットの概要・本文・空状態・エラー状態・読み込み中を描く、差分の並びの先頭の絵の区画（→ `CommitOverviewPicture`）。
///
/// 題・作者・時刻は左列と同じ `CommitSummary` を正とし、`GitCommitDetail` は本文・親 OID・変更ファイル数・合計行数
/// （および `summary` 側が欠けたときの補完）に使う。ヘッダ・本文・フッタを独立した `ZoneLayer` に分け、本文は
/// `CommitOverviewBodies` で裏スレッド非同期組版と直近 3 幅キャッシュを行うため、ホバーや相対時刻更新で本文を再組版しない。
@MainActor
final class CommitOverviewZone: EditorDiffLead {
  let summary: CommitSummary
  let store: CommitDetailStore
  let isUnpushed: () -> Bool
  let language: () -> Language
  var redraw: () -> Void = {}

  private(set) var hovered: CommitOverviewControl?
  private let bodies = CommitOverviewBodies()
  private var now = Date()
  private var timer: Timer?
  private var watching = false
  private var tracking = 0
  private var headCache: Cached<HeadKey>?
  private var footerCache: Cached<FooterKey>?
  private var lastBody: CommitOverviewBody?
  private var lastContentWidth: CGFloat?
  private var lastAuthoredAgo: String?

  private static let tick: TimeInterval = 60

  var coversTop: Bool { true }
  var rulesFirstHeader: Bool { true }

  /// 本文の組版が今の詳細の本文と幅に追いついている（本文が空なら true、非空なら現在または直近要求した幅・本文の組版が完了して最新が載っていれば true）。
  var isBodySettled: Bool {
    let body = currentBody
    guard !body.isEmpty else { return true }
    guard let width = lastContentWidth, let lastBody else { return false }
    return lastBody.width == width && lastBody.source == body
      && bodies.isSettled(body, width: width)
  }

  init(
    summary: CommitSummary, store: CommitDetailStore, isUnpushed: @escaping () -> Bool,
    language: @escaping () -> Language
  ) {
    self.summary = summary
    self.store = store
    self.isUnpushed = isUnpushed
    self.language = language
    bodies.done = { [weak self] in self?.bodiesDidFinish() }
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
        self.advance(forceRedraw: false)
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
    advance(forceRedraw: true)
  }

  func picture(width: CGFloat) -> ZonePicture {
    let contentWidth = CommitOverviewPicture.contentWidth(width)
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
    lastContentWidth = contentWidth
    lastAuthoredAgo = value.authoredAgo

    let head = cached(
      &headCache, HeadKey(head: value.head, width: contentWidth, language: value.language)
    ) { key in
      CommitOverviewPicture.head(key.head, width: key.width, language: key.language)
    }
    let bodySection = resolveBody(value.body, width: contentWidth)
    let footerSection: CommitOverviewPicture.Section?
    if let footer = value.footer {
      let footerHovered = hovered == .reload ? hovered : nil
      footerSection = cached(
        &footerCache,
        FooterKey(
          footer: footer, hovered: footerHovered, width: contentWidth, language: value.language)
      ) { key in
        CommitOverviewPicture.footer(
          key.footer, hovered: key.hovered, width: key.width, language: key.language)
      }
    } else {
      footerCache = nil
      footerSection = nil
    }
    return CommitOverviewPicture.compose(head: head, body: bodySection, footer: footerSection)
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

  private var currentBody: String {
    guard case .loaded(let detail)? = store.entries[summary.oid] else { return "" }
    return detail.body
  }

  private func resolveBody(_ body: String, width: CGFloat) -> CommitOverviewPicture.Section? {
    guard !body.isEmpty else {
      lastBody = nil
      return nil
    }
    guard let built = bodies.body(body, width: width) else {
      lastBody = nil
      return nil
    }
    lastBody = built
    return CommitOverviewPicture.Section(layer: built.layer, height: built.height)
  }

  private func bodiesDidFinish() {
    guard watching else { return }
    redraw()
  }

  private func derive() -> CommitOverviewValue {
    let entry = store.entries[summary.oid]
    let detail: GitCommitDetail? =
      if case .loaded(let loaded)? = entry { loaded } else { nil }
    let fallbackAuthor = detail.flatMap { $0.author.isEmpty ? nil : $0.author }
    let subject = summary.subject.isEmpty ? (detail?.subject ?? "") : summary.subject
    let author = summary.author ?? fallbackAuthor
    let authoredAt = summary.authoredAt ?? detail?.authoredAt
    let lang = language()
    let authoredAgo = authoredAt.map { ElapsedText.ago($0, now: now, language: lang) }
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
      shortSha: summary.shortSha, subject: subject, body: body, author: author,
      authoredAgo: authoredAgo, isUnpushed: isUnpushed(),
      firstParentShortSha: firstParentShortSha, stats: stats, state: state, language: lang)
  }

  private func hover(_ control: CommitOverviewControl?) {
    guard hovered != control else { return }
    hovered = control
    redraw()
  }

  private func advance(forceRedraw: Bool) {
    let nextNow = Date()
    let previousAgo = lastAuthoredAgo
    now = nextNow
    if forceRedraw {
      redraw()
      return
    }
    let authoredAt = summary.authoredAt ?? store.detail(oid: summary.oid)?.authoredAt
    let nextAgo = authoredAt.map { ElapsedText.ago($0, now: nextNow, language: language()) }
    if nextAgo != previousAgo {
      redraw()
    }
  }

  private func cached<Key: Equatable>(
    _ cache: inout Cached<Key>?, _ key: Key, _ make: (Key) -> CommitOverviewPicture.Section
  ) -> CommitOverviewPicture.Section {
    if let cache, cache.key == key { return cache.section }
    let section = make(key)
    cache = Cached(key: key, section: section)
    return section
  }

  private struct Cached<Key: Equatable> {
    let key: Key
    let section: CommitOverviewPicture.Section
  }

  private struct HeadKey: Equatable {
    let head: CommitOverviewValue.Head
    let width: CGFloat
    let language: Language
  }

  private struct FooterKey: Equatable {
    let footer: CommitOverviewValue.Footer
    let hovered: CommitOverviewControl?
    let width: CGFloat
    let language: Language
  }
}
