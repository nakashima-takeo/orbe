import Foundation

/// 会話内検索の状態（語・件数・一致の列・現在の一致）と、裏での照合の間引き。画面を動かす操作は持たない。
@MainActor
@Observable
final class HarnessStreamSearchModel {
  /// 照合のクエリ。届いた結果が今の画面に当てはまるかは、この組が等しいかで見分ける（表示項目の ID はセッション間で重複する）。
  private struct Query: Equatable, Sendable {
    let needle: String
    let sessionId: String
    let language: Language
  }

  private struct ItemMatches {
    let item: HarnessStreamItem
    let matches: [HarnessSearchMatch]
  }

  private struct Answer {
    let matches: [HarnessSearchMatch]
    let isLimited: Bool
    let itemMatches: [String: ItemMatches]
  }

  private static let searchDelay = Duration.milliseconds(100)

  let bar = SearchBarModel()
  private(set) var isPresented = false
  /// 画面が塗っている語（照合の結果が届いた語）。
  private(set) var highlightedNeedle = ""
  private(set) var current: HarnessSearchMatch?

  @ObservationIgnored private(set) var matches: [HarnessSearchMatch] = []
  /// 語かセッションが変わってから、まだ一致へ移動していないか。
  @ObservationIgnored private(set) var awaitsFirstMove = false
  /// 結果が届く前、または最初の移動先が決まる前に求められた移動（最後の 1 回だけ）。
  @ObservationIgnored private(set) var pendingStep: HarnessTurnDirection?
  @ObservationIgnored private weak var mountedMatchView: (any HarnessSearchMatchLocating)?
  @ObservationIgnored private weak var stream: HarnessStreamModel?
  @ObservationIgnored private var currentIndex: Int?
  /// `matches` を求めたクエリ。
  @ObservationIgnored private var answered: Query?
  @ObservationIgnored private var itemMatches: [String: ItemMatches] = [:]
  @ObservationIgnored private var needsSearch = false
  @ObservationIgnored private var searchLoop: Task<Void, Never>?
  @ObservationIgnored private var running: (query: Query, task: Task<Answer?, Never>)?

  /// 今のクエリの結果が揃っているか（会話の追記による照合し直しの間も真）。
  var hasAnswer: Bool { answered != nil && answered == query }

  /// 現在の一致を描いているビュー（表示項目が画面に出ていなければ `nil`）。`LazyVStack` は画面外の項目のビューを隠して保持し、
  /// その間は位置を更新しないので、隠れているビューは返さない。
  var currentMatchView: (any HarnessSearchMatchLocating)? {
    mountedMatchView.flatMap { $0.window == nil || $0.isHiddenOrHasHiddenAncestor ? nil : $0 }
  }

  func attach(stream: HarnessStreamModel) {
    self.stream = stream
  }

  // MARK: - 開閉と語

  func present() {
    isPresented = true
  }

  func dismiss() {
    isPresented = false
    bar.needle = ""
    reset()
  }

  func updateNeedle(_ needle: String) {
    guard bar.needle != needle else { return }
    bar.needle = needle
    pendingStep = nil
    if needle.isEmpty {
      reset()
    } else {
      setNeedsSearch()
    }
  }

  /// 表示するセッションが替わった。件数の表示は、新しい結果が届くまで残す。
  func sessionDidSwitch() {
    clearMatches()
    setNeedsSearch()
  }

  func cancelBackgroundWork() {
    needsSearch = false
    searchLoop?.cancel()
    searchLoop = nil
    running?.task.cancel()
    running = nil
  }

  private func reset() {
    cancelBackgroundWork()
    clearMatches()
    highlightedNeedle = ""
    bar.updateCount(selected: nil, total: nil)
  }

  private func clearMatches() {
    matches = []
    select(nil)
    answered = nil
    itemMatches = [:]
    pendingStep = nil
    awaitsFirstMove = false
  }

  // MARK: - 照合

  private var query: Query? {
    guard isPresented, !bar.needle.isEmpty, let stream else { return nil }
    return Query(
      needle: bar.needle, sessionId: stream.activeDisplayedSessionId,
      language: stream.localization.language)
  }

  /// 照合を予約する。予約済みなら重ねず、照合中に変化があれば、終わった後にもう一度だけ照合する。
  func setNeedsSearch() {
    guard let query else { return }
    needsSearch = true
    if let running, running.query != query { running.task.cancel() }
    guard searchLoop == nil else { return }
    searchLoop = Task { [weak self] in
      while self?.needsSearch == true {
        try? await Task.sleep(for: Self.searchDelay)
        guard !Task.isCancelled else { return }
        self?.needsSearch = false
        await self?.search()
        guard !Task.isCancelled else { return }
      }
      self?.searchLoop = nil
    }
  }

  private func search() async {
    guard let query, let stream else { return }
    let items = stream.displayedItems
    let now = stream.previewNow ?? Date()
    let reusable = query == answered ? itemMatches : [:]
    let task = Task.detached(priority: .userInitiated) {
      Self.answer(query, items: items, reusing: reusable, now: now)
    }
    running = (query, task)
    let answer = await task.value
    guard !Task.isCancelled else { return }
    running = nil
    guard let answer, query == self.query else { return }
    apply(answer, to: query)
  }

  private nonisolated static func answer(
    _ query: Query, items: [HarnessStreamItem], reusing known: [String: ItemMatches],
    now: Date
  ) -> Answer? {
    var matches: [HarnessSearchMatch] = []
    var itemMatches: [String: ItemMatches] = [:]
    for item in items {
      guard !Task.isCancelled else { return nil }
      let found: ItemMatches
      if let reusable = known[item.id], reusable.item == item,
        !HarnessStreamSearchIndex.dependsOnTime(item)
      {
        found = reusable
      } else {
        found = ItemMatches(
          item: item,
          matches: HarnessStreamSearchIndex.matches(
            of: query.needle, in: item, language: query.language, now: now))
      }
      itemMatches[item.id] = found
      matches += found.matches.prefix(HarnessStreamSearchIndex.limit - matches.count)
    }
    return Answer(
      matches: matches, isLimited: matches.count >= HarnessStreamSearchIndex.limit,
      itemMatches: itemMatches)
  }

  private func apply(_ answer: Answer, to query: Query) {
    let isNewQuery = query != answered
    answered = query
    itemMatches = answer.itemMatches
    matches = answer.matches
    if highlightedNeedle != query.needle { highlightedNeedle = query.needle }
    if isNewQuery || current == nil {
      select(firstVisibleIndex())
      awaitsFirstMove = current != nil
    } else {
      select(sameMatchIndex())
    }
    bar.updateCount(
      selected: currentIndex.map { $0 + 1 }, total: matches.count, limited: answer.isLimited)
    if pendingStep != nil { stream?.resolvePendingSearchStep() }
  }

  // MARK: - 現在の一致

  /// 見えている最初の表示項目以降の最初の一致。無ければ会話の先頭の一致。
  private func firstVisibleIndex() -> Int? {
    guard !matches.isEmpty else { return nil }
    guard let stream else { return 0 }
    let items = stream.displayedItems
    let visible = stream.scrollTracker(for: stream.activeDisplayedSessionId).visibleItemIDs
    guard let first = items.firstIndex(where: { visible.contains($0.id) }) else { return 0 }
    let following = Set(items[first...].map(\.id))
    return matches.firstIndex { following.contains($0.fragment.itemId) } ?? 0
  }

  /// 同じ所在で、文字列内の順番も同じ一致。無ければ一致の列で同じ番号の一致（履歴は末尾に足されるだけなので、確定で ID が変わった回答でも同じ箇所を指す）。
  private func sameMatchIndex() -> Int? {
    guard let current, let currentIndex, !matches.isEmpty else { return nil }
    return matches.firstIndex { $0.isSameLocation(as: current) }
      ?? min(currentIndex, matches.count - 1)
  }

  private func select(_ index: Int?) {
    currentIndex = index
    let next = index.map { matches[$0] }
    guard next != current else { return }
    if let next, let current, next.isSameLocation(as: current) {
      self.current = next
      return
    }
    mountedMatchView = nil
    current = next
  }

  /// 次 / 前の一致を現在の一致にする。端で循環する。
  func step(_ direction: HarnessTurnDirection) {
    guard let currentIndex else { return }
    let delta = direction == .next ? 1 : -1
    let next = (currentIndex + delta + matches.count) % matches.count
    select(next)
    bar.matchSelected = next + 1
  }

  /// 現在の一致への最初の移動を済ませた。
  func finishFirstMove() {
    awaitsFirstMove = false
  }

  func deferStep(_ direction: HarnessTurnDirection) {
    pendingStep = direction
  }

  func takePendingStep() -> HarnessTurnDirection? {
    defer { pendingStep = nil }
    return pendingStep
  }

  func discardPendingStep() {
    pendingStep = nil
  }

  // MARK: - 画面の末端

  /// `fragment` の文字列に付ける検索の表示。
  func highlight(for fragment: HarnessSearchFragmentID) -> HarnessSearchHighlight? {
    guard !highlightedNeedle.isEmpty else { return nil }
    let ordinal = current.flatMap { $0.fragment == fragment ? $0.ordinal : nil }
    return HarnessSearchHighlight(needle: highlightedNeedle, currentOrdinal: ordinal)
  }

  /// 現在の一致を描いたビューを受け取る（それ以外の一致のビューは保持しない）。
  func report(
    _ view: any HarnessSearchMatchLocating, fragment: HarnessSearchFragmentID, ordinal: Int
  ) {
    guard let current, current.fragment == fragment, current.ordinal == ordinal else { return }
    mountedMatchView = view
  }
}
