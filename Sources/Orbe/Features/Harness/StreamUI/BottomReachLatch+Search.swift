import AppKit

/// 会話に出ている検索の一致の位置と、そこへのスクロール。
extension BottomReachLatch {
  /// 一致を描くビューと、その中の矩形。
  struct MatchLocation {
    let view: any HarnessSearchTextLocating
    let rect: NSRect
    /// 「…」に省略されて見えていないか。
    var isTruncated = false
  }

  /// 現在の一致の位置。表示項目が画面に出ていないか、折りたたみの中にあれば `nil`。
  func currentMatchLocation(of search: HarnessStreamSearchModel) -> MatchLocation? {
    guard let match = search.current, let view = searchTextViews()[match.fragment] else {
      return nil
    }
    let ranges = HarnessStreamSearchIndex.ranges(
      of: search.highlightedNeedle, in: view.searchString)
    guard ranges.indices.contains(match.ordinal),
      let rect = view.searchMatchRect(for: ranges[match.ordinal])
    else { return nil }
    return MatchLocation(
      view: view, rect: rect,
      isTruncated: view.isSearchMatchTruncated(ranges[match.ordinal]))
  }

  /// 未反映の描画更新を確定させたうえで、現在の一致が見えているか。
  func showsCurrentMatch(of search: HarnessStreamSearchModel) -> Bool {
    scrollView?.window?.contentView?.layoutSubtreeIfNeeded()
    guard let location = currentMatchLocation(of: search), !location.isTruncated else {
      return false
    }
    let targets = scrollTargets(for: location)
    return !targets.isEmpty
      && targets.allSatisfy { scrollView, target in
        let origin = scrollView.contentView.bounds.origin
        return abs(origin.x - target.x) < 0.5 && abs(origin.y - target.y) < 0.5
      }
  }

  func reveal(_ location: MatchLocation) {
    for (scrollView, target) in scrollTargets(for: location) {
      scroll(scrollView, to: target)
    }
  }

  /// 会話に出ている項目から `itemID` の項目までの隔たり。
  func distanceFromShownItems(
    to itemID: String, in itemIDs: [String]
  ) -> HarnessSearchItemApproach.Distance {
    let shown = Set(searchTextViews().keys.map(\.itemId))
    guard let first = itemIDs.firstIndex(where: shown.contains),
      let last = itemIDs.lastIndex(where: shown.contains),
      let target = itemIDs.firstIndex(of: itemID)
    else { return .unknown }
    if target < first { return .items(first - target, .previous) }
    if target > last { return .items(target - last, .next) }
    return .shown
  }

  /// 会話に出ている項目の端を表示範囲の中央へ寄せ、隣の項目を出す。
  func scrollToNeighbor(_ direction: HarnessTurnDirection) {
    guard let scrollView, let document = scrollView.documentView else { return }
    let shown = searchTextViews().values
      .map { $0.convert($0.bounds, to: document) }
      .reduce(NSRect.null) { $0.union($1) }
    guard !shown.isNull else { return }
    let clipView = scrollView.contentView
    scroll(
      scrollView,
      toY: HarnessStreamScrollMath.pageTargetY(
        direction: direction, passing: shown, documentBounds: document.bounds,
        clipBounds: clipView.bounds, contentInsets: clipView.contentInsets,
        isFlipped: document.isFlipped))
  }

  /// 会話の先頭の側へ `pages` ページ戻る。
  func scrollBack(pages: Int) {
    guard let scrollView, let document = scrollView.documentView else { return }
    let clipView = scrollView.contentView
    scroll(
      scrollView,
      toY: HarnessStreamScrollMath.pageTargetY(
        direction: .previous, pages: pages, documentBounds: document.bounds,
        clipBounds: clipView.bounds, contentInsets: clipView.contentInsets,
        isFlipped: document.isFlipped))
  }

  /// 会話の順に並ぶ `matches` のうち、見えている位置以降の最初の一致の添字。折りたたみの中の一致は、畳まれた行の位置にあるとみなす。
  /// `itemIDs` は表示項目の並び。画面に出ているビューが無い項目のうち、出ている項目より前のものは上に外れている。
  func firstMatchIndexInView(
    of matches: [HarnessSearchMatch], itemIDs: [String], needle: String
  ) -> Int? {
    scrollView?.window?.contentView?.layoutSubtreeIfNeeded()
    let views = searchTextViews()
    let shown = Set(views.keys.map(\.itemId))
    let following = Set(itemIDs.drop { !shown.contains($0) })
    var remaining = matches.drop { !following.contains($0.fragment.itemId) }
    while let first = remaining.first {
      let sameText = remaining.prefix { $0.fragment == first.fragment }
      let index: Int
      if let view = views[first.fragment] {
        index = firstIndexInView(of: sameText, needle: needle, in: view)
      } else if let row = first.expansions.reversed().lazy.compactMap({ views[$0.row] }).first,
        isAboveView(MatchLocation(view: row, rect: row.bounds))
      {
        index = sameText.endIndex
      } else {
        index = sameText.startIndex
      }
      if index < sameText.endIndex { return index }
      remaining = remaining[sameText.endIndex...]
    }
    return nil
  }

  /// 1 つの文字列の一致は上から順に並ぶので、二分探索で求める。すべて上に外れていれば `endIndex`。
  private func firstIndexInView(
    of matches: ArraySlice<HarnessSearchMatch>, needle: String,
    in view: any HarnessSearchTextLocating
  ) -> Int {
    let ranges = HarnessStreamSearchIndex.ranges(of: needle, in: view.searchString)
    var low = matches.startIndex
    var high = matches.endIndex
    while low < high {
      let middle = (low + high) / 2
      let ordinal = matches[middle].ordinal
      if ranges.indices.contains(ordinal), let rect = view.searchMatchRect(for: ranges[ordinal]),
        isAboveView(MatchLocation(view: view, rect: rect))
      {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return low
  }

  /// 見せるには上へ戻る必要があるか。会話の先頭で検索バーに隠れる一致は、それ以上動かせないので当てはまらない。
  private func isAboveView(_ location: MatchLocation) -> Bool {
    guard let scrollView, let document = scrollView.documentView,
      let target = scrollTargets(for: location).first?.target
    else { return false }
    let offset = target.y - scrollView.contentView.bounds.minY
    return document.isFlipped ? offset < -0.5 : offset > 0.5
  }

  /// 会話に出ている、検索対象の文字列のビュー。`LazyVStack` は画面外の項目のビューを隠して保持し、その間は位置を更新しないので、
  /// 隠れているビューは含めない。
  private func searchTextViews() -> [HarnessSearchFragmentID: any HarnessSearchTextLocating] {
    guard let document = scrollView?.documentView, document.window != nil,
      !document.isHiddenOrHasHiddenAncestor
    else { return [:] }
    var views: [HarnessSearchFragmentID: any HarnessSearchTextLocating] = [:]
    func collect(_ view: NSView) {
      guard !view.isHidden else { return }
      if let view = view as? any HarnessSearchTextLocating {
        if let fragment = view.searchFragment { views[fragment] = view }
        return
      }
      view.subviews.forEach(collect)
    }
    collect(document)
    return views
  }

  /// 一致を見せるための、縦（会話）と横（コード・表・diff の内側）のスクロールの行き先。
  private func scrollTargets(
    for location: MatchLocation
  ) -> [(scrollView: NSScrollView, target: NSPoint)] {
    guard let scrollView, let document = scrollView.documentView else { return [] }
    let clipView = scrollView.contentView
    var targets = [
      (
        scrollView,
        NSPoint(
          x: clipView.bounds.minX,
          y: HarnessStreamScrollMath.searchTargetY(
            matchRect: location.view.convert(location.rect, to: document),
            documentBounds: document.bounds, clipBounds: clipView.bounds,
            contentInsets: clipView.contentInsets, isFlipped: document.isFlipped))
      )
    ]
    if let inner = location.view.enclosingScrollView, inner !== scrollView,
      let innerDocument = inner.documentView
    {
      let innerBounds = inner.contentView.bounds
      targets.append(
        (
          inner,
          NSPoint(
            x: HarnessStreamScrollMath.searchTargetX(
              matchRect: location.view.convert(location.rect, to: innerDocument),
              documentBounds: innerDocument.bounds, clipBounds: innerBounds),
            y: innerBounds.minY)
        ))
    }
    return targets
  }
}
