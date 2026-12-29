import Foundation

extension SessionStore {

  static func segments(of tabs: [WorkspaceTab]) -> [Range<Int>] {
    var out: [Range<Int>] = []
    var start = 0
    for i in tabs.indices
    where i + 1 == tabs.count || tabs[i + 1].segmentKey != tabs[i].segmentKey {
      out.append(start..<(i + 1))
      start = i + 1
    }
    return out
  }

  static func segment(containing i: Int, in tabs: [WorkspaceTab]) -> Range<Int> {
    let key = tabs[i].segmentKey
    var lo = i
    var hi = i + 1
    while lo > 0, tabs[lo - 1].segmentKey == key { lo -= 1 }
    while hi < tabs.count, tabs[hi].segmentKey == key { hi += 1 }
    return lo..<hi
  }

  private static func side(ofJobTabs isJobTab: Bool, in tabs: [WorkspaceTab]) -> Range<Int> {
    let jobStart = tabs.firstIndex(where: \.isJobTab) ?? tabs.count
    return isJobTab ? jobStart..<tabs.count : 0..<jobStart
  }

  static func insertionIndex(forKey key: TabSegmentKey, in tabs: [WorkspaceTab]) -> Int {
    tabs.lastIndex { $0.segmentKey == key }.map { $0 + 1 }
      ?? side(ofJobTabs: key.isJobTab, in: tabs).upperBound
  }

  static func grouped(_ tabs: [WorkspaceTab]) -> [WorkspaceTab] {
    var order: [TabSegmentKey] = []
    var buckets: [TabSegmentKey: [WorkspaceTab]] = [:]
    for tab in tabs {
      if buckets[tab.segmentKey] == nil { order.append(tab.segmentKey) }
      buckets[tab.segmentKey, default: []].append(tab)
    }
    return (order.filter { !$0.isJobTab } + order.filter(\.isJobTab))
      .flatMap { buckets[$0] ?? [] }
  }

  @discardableResult func regroup(_ tab: WorkspaceTab) -> Int? {
    guard
      let wsIndex = workspaces.firstIndex(where: { ws in ws.tabs.contains { $0 === tab } })
    else { return nil }
    let ws = workspaces[wsIndex]
    guard let idx = ws.tabs.firstIndex(where: { $0 === tab }) else { return nil }
    let key = tab.segmentKey
    let left = idx > 0 ? ws.tabs[idx - 1].segmentKey : nil
    let right = idx + 1 < ws.tabs.count ? ws.tabs[idx + 1].segmentKey : nil
    let attached = left == key || right == key
    let strayPeer = !attached && ws.tabs.contains { $0 !== tab && $0.segmentKey == key }
    let splitting = !attached && left != nil && left == right
    guard strayPeer || splitting else { return nil }
    ws.tabs.remove(at: idx)
    let dest =
      strayPeer
      ? Self.insertionIndex(forKey: key, in: ws.tabs)
      : Self.segment(containing: idx - 1, in: ws.tabs).upperBound
    ws.tabs.insert(tab, at: dest)
    return wsIndex
  }

  @discardableResult func moveSegment(containing from: Int, to: Int) -> Bool {
    let tabs = current.tabs
    guard tabs.indices.contains(from) else { return false }
    let side = Self.side(ofJobTabs: tabs[from].isJobTab, in: tabs)
    guard (side.lowerBound...side.upperBound).contains(to) else { return false }
    let r = Self.segment(containing: from, in: tabs)
    guard
      to == side.lowerBound || Self.segments(of: tabs).contains(where: { $0.upperBound == to })
    else { return false }
    guard to != r.lowerBound, to != r.upperBound else { return false }
    let dest = to > r.upperBound ? to - r.count : to
    let ws = current
    let moved = Array(ws.tabs[r])
    ws.tabs.removeSubrange(r)
    ws.tabs.insert(contentsOf: moved, at: dest)
    return true
  }
}
