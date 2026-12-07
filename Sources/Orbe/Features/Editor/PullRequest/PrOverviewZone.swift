import AppKit
import OrbeEditorCore

/// PR の概要——概要の一覧の先頭の絵の区画（→ `PrOverviewPicture`）。概要の一覧を作るときに PR の状態と PR のパネルを
/// 受け取って作り、一覧と一緒に手放される。値は PR の状態と PR のパネルから導き、絵のための状態は、押せる場所のホバーと、
/// 説明を幅ごとに組んだキャッシュ（→ `PrCommentBodies`）と、区分ごとに最後に組んだ層だけを持つ。値の変わらない区分は同じ層を
/// 返す（ホバーや開閉の描き直しで、説明の本文を描く材料へ変換し直さない）。
///
/// 描き直すのは、絵を組むときに読んだ値が変わったとき（runloop の次の 1 周）、説明を組み終えたとき、並びが見せている間の
/// 1 分ごと（相対の時刻）。押下は、PR のパネルの処理（`onOpenURL`・`showThread`・開閉の状態）へ届ける。
@MainActor
final class PrOverviewZone: EditorDiffLead {
  let panel: PrPanel
  let state: PullRequestState
  /// 文言の言語（エディター面の言語）。
  let language: () -> Language
  var redraw: () -> Void = {}
  private(set) var hovered: PrOverviewControl?
  private let bodies = PrCommentBodies()
  /// 相対の時刻を出す今の時刻（並びが見せている間、1 分ごとに進む）。
  private var now = Date()
  private var timer: Timer?
  /// `withObservationTracking` で絵を組むたびに 1 つ進む番号（最後に組んだときの変化だけを受けて描き直す）。
  private var tracking = 0
  /// バックグラウンドで段の列へ変換している説明の本文（→ `PrDescription.convert`）。
  private var converting: String?
  private var head: Cached<HeadKey>?
  private var status: Cached<StatusKey>?
  private var threads: Cached<ThreadsKey>?
  /// 最後に描いた説明のリンクの行き先（押せる場所の通し番号 → URL）。
  private var links: [Int: URL] = [:]
  /// 説明を開いている間に最後に組めた本文（本文が書き換わっても新しい本文を組み終えるまで保つ）。
  private var lastDescription: PrCommentBody?

  private static let tick: TimeInterval = 60

  var coversTop: Bool { true }
  var rulesFirstHeader: Bool { true }

  init(panel: PrPanel, state: PullRequestState, language: @escaping () -> Language) {
    self.panel = panel
    self.state = state
    self.language = language
    bodies.done = { [weak self] in self?.redraw() }
  }

  deinit {
    timer?.invalidate()
  }

  func setWatching(_ on: Bool) {
    timer?.invalidate()
    timer = nil
    guard on else { return }
    timer = Timer.scheduledTimer(withTimeInterval: Self.tick, repeats: true) { [weak self] timer in
      MainActor.assumeIsolated {
        guard let self else {
          timer.invalidate()
          return
        }
        self.advance()
      }
    }
    advance()
  }

  func picture(width: CGFloat) -> ZonePicture {
    tracking += 1
    let generation = tracking
    let value = withObservationTracking {
      derive()
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self, self.tracking == generation else { return }
        self.redraw()
      }
    }
    guard let value, let content = state.content else { return ZonePicture(height: 0) }
    let contentWidth = PrOverviewPicture.contentWidth(width)
    let language = value.language
    let head = cached(
      &head,
      HeadKey(
        head: value.head, hovered: hovered == .description ? hovered : nil, width: contentWidth,
        language: language)
    ) {
      PrOverviewPicture.head(
        value.head, hovered: $0.hovered, width: contentWidth, language: language)
    }
    let statusHovered: PrOverviewControl? =
      switch hovered {
      case .checks, .log, .checkLog, .moreChecks: hovered
      default: nil
      }
    let status = cached(
      &status,
      StatusKey(
        status: value.status, hovered: statusHovered, width: contentWidth, language: language)
    ) {
      PrOverviewPicture.status(
        value.status, hovered: $0.hovered, width: contentWidth, language: language)
    }
    var threads: PrOverviewPicture.Section?
    if let value = value.threads {
      let threadHovered: PrOverviewControl? =
        switch hovered {
        case .place, .show: hovered
        default: nil
        }
      threads = cached(
        &self.threads,
        ThreadsKey(threads: value, hovered: threadHovered, width: contentWidth, language: language)
      ) {
        PrOverviewPicture.threads(
          value, hovered: $0.hovered, width: contentWidth, language: language)
      }
    }
    return PrOverviewPicture.compose(
      head: head,
      description: description(content.body, open: value.head.descriptionOpen, width: contentWidth),
      status: status, threads: threads)
  }

  func zone(_ event: ZoneEvent) {
    switch event {
    case .entered(let id):
      if let control = id.base as? PrOverviewControl { hover(control) }
    case .exited(let id):
      if hovered == id.base as? PrOverviewControl { hover(nil) }
    case .pressed(let id):
      if case .link(_, let index)? = id.base as? PrCommentControl, let url = links[index] {
        panel.onOpenURL(url)
      } else if let control = id.base as? PrOverviewControl {
        press(control)
      }
    }
  }

  /// 値（PR の中身がまだ無ければ nil）。説明の本文を段の列へ変換し終えていなければ、バックグラウンドで変換し始める（「説明を
  /// 表示」を出すかは、変換した結果が空かで決まる）。
  private func derive() -> PrOverviewValue? {
    guard let content = state.content else { return nil }
    let description = panel.pullRequestDescription
    let body = content.body
    if !body.isEmpty, !description.isConverted(body), converting != body {
      converting = body
      Task { [weak self] in
        await description.convert(body)
        self?.converting = nil
      }
    }
    let placements = state.review == nil ? nil : state.placements
    return PrOverviewValue(
      head: PrOverviewValue.Head(
        number: content.number, title: content.title, author: content.author,
        commitCount: content.commitCount, additions: content.additions,
        deletions: content.deletions, isDraft: content.isDraft, headRef: content.headRefName,
        baseRef: content.baseRefName, drift: panel.pullRequest.drift,
        descriptionOpen: description.isEmpty(body) ? nil : panel.isDescriptionOpen),
      status: PrOverviewValue.Status(
        results: state.results, failed: state.resultsFailure != nil,
        checksOpen: panel.isChecksOpen),
      threads: placements.map {
        PrOverviewValue.Threads(
          unresolved: $0.unresolvedThreads, resolved: $0.resolvedThreadCount, now: now)
      },
      language: language())
  }

  /// 開いている説明の本文の区分（組み終えるまでは、ほかの幅で組んだ本文か、書き換える前の本文を残し、無ければ nil）。
  private func description(_ body: String, open: Bool?, width: CGFloat) -> PrOverviewPicture
    .Section?
  {
    guard open == true else {
      lastDescription = nil
      links = [:]
      return nil
    }
    if let composed = bodies.bodies(
      [(PrOverviewPicture.descriptionID, body)], suggestion: nil, width: width)[
        PrOverviewPicture.descriptionID]
    {
      lastDescription = composed
    }
    guard let shown = lastDescription else {
      links = [:]
      return nil
    }
    links = shown.links
    return PrOverviewPicture.Section(layer: shown.layer, height: shown.height)
  }

  private func press(_ control: PrOverviewControl) {
    switch control {
    case .description: panel.isDescriptionOpen.toggle()
    case .checks: panel.isChecksOpen.toggle()
    case .log(let url), .checkLog(_, let url): panel.onOpenURL(url)
    case .moreChecks:
      if let url = state.content.flatMap({ URL(string: $0.url + "/checks") }) {
        panel.onOpenURL(url)
      }
    case .place(let id), .show(let id):
      guard state.review != nil,
        let thread = state.placements.unresolvedThreads.first(where: { $0.thread == id })
      else { return }
      panel.showThread(thread)
    }
  }

  private func hover(_ control: PrOverviewControl?) {
    guard hovered != control else { return }
    hovered = control
    redraw()
  }

  /// 相対の時刻を進めて描き直させる。
  private func advance() {
    now = Date()
    redraw()
  }

  /// キーが前と同じなら前の区分を、違えば `make` で組んだ区分を返してキャッシュする。
  private func cached<Key: Equatable>(
    _ cache: inout Cached<Key>?, _ key: Key, _ make: (Key) -> PrOverviewPicture.Section
  ) -> PrOverviewPicture.Section {
    if let cache, cache.key == key { return cache.section }
    let section = make(key)
    cache = Cached(key: key, section: section)
    return section
  }

  private struct Cached<Key: Equatable> {
    let key: Key
    let section: PrOverviewPicture.Section
  }

  private struct HeadKey: Equatable {
    let head: PrOverviewValue.Head
    let hovered: PrOverviewControl?
    let width: CGFloat
    let language: Language
  }

  private struct StatusKey: Equatable {
    let status: PrOverviewValue.Status
    let hovered: PrOverviewControl?
    let width: CGFloat
    let language: Language
  }

  private struct ThreadsKey: Equatable {
    let threads: PrOverviewValue.Threads
    let hovered: PrOverviewControl?
    let width: CGFloat
    let language: Language
  }
}
