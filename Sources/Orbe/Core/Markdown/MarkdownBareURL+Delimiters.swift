import Foundation
import cmark_gfm

struct DelimiterTracker {
  private struct SyncedRecord {
    let position: Int
    let undoPoint: Int
  }

  private struct SimulatedDelimiter {
    let char: UInt8
    let origLength: Int
    var remaining: Int
    let canOpen: Bool
    let canClose: Bool
    var active: Bool
    var prevActive: Int
    var nextActive: Int
  }

  private enum UndoOp {
    case popAppended(oldTail: Int)
    case restoreActive(index: Int, oldPrev: Int, oldNext: Int, oldTail: Int)
    case restoreRemaining(index: Int, oldRemaining: Int)
    case restoreOpenersBottom(slot: Int, oldValue: Int)
  }

  private struct RawDelimiter {
    let pos: Int
    let char: UInt8
    let length: Int
    let canOpen: Bool
    let canClose: Bool
  }

  private var records: [SyncedRecord] = []
  private var stack: [SimulatedDelimiter] = []
  private var activeTail = -1
  private var openersBottom = Array(repeating: -1, count: 9)
  private var openCounts = Array(repeating: 0, count: 14)
  private var undoLog: [UndoOp] = []

  mutating func reset() {
    records.removeAll(keepingCapacity: true)
    stack.removeAll(keepingCapacity: true)
    activeTail = -1
    for i in 0..<openersBottom.count { openersBottom[i] = -1 }
    for i in 0..<openCounts.count { openCounts[i] = 0 }
    undoLog.removeAll(keepingCapacity: true)
  }

  mutating func sync(lastDelimiter: UnsafeMutablePointer<delimiter>?) {
    guard let last = lastDelimiter else {
      if !records.isEmpty { reset() }
      return
    }
    let lastSyncedPos = records.last?.position ?? -1
    var collected: [RawDelimiter] = []
    var cursor: UnsafeMutablePointer<delimiter>? = last
    while let node = cursor {
      let pos = Int(node.pointee.position)
      if pos <= lastSyncedPos { break }
      collected.append(
        RawDelimiter(
          pos: pos,
          char: node.pointee.delim_char,
          length: Int(node.pointee.length),
          canOpen: node.pointee.can_open != 0,
          canClose: node.pointee.can_close != 0))
      cursor = node.pointee.previous
    }
    let survivingPos = cursor.map { Int($0.pointee.position) } ?? -1
    while let top = records.last, top.position > survivingPos {
      rewind(to: top.undoPoint)
      records.removeLast()
    }
    if (records.last?.position ?? -1) != survivingPos {
      rebuildAll(from: last)
      return
    }
    for raw in collected.reversed() {
      ingest(raw)
    }
  }

  func hasOpenDelimiter(for char: UInt8) -> Bool {
    switch char {
    case 0x2A: return (0..<6).contains { openCounts[$0] > 0 }
    case 0x5F: return (6..<12).contains { openCounts[$0] > 0 }
    case 0x7E: return openCounts[12] > 0 || openCounts[13] > 0
    default: return false
    }
  }

  func canCloseOpenDelimiter(
    char: UInt8, runLength: Int, canOpen: Bool, canClose: Bool
  ) -> Bool {
    guard canClose else { return false }
    if char == 0x7E {
      guard runLength == 1 || runLength == 2 else { return false }
      return openCounts[runLength == 2 ? 13 : 12] > 0
    }
    guard char == 0x2A || char == 0x5F else { return false }
    let base = char == 0x2A ? 0 : 6
    let closerMod3 = runLength % 3
    for openerCanClose in [false, true] {
      for openerMod3 in 0..<3 {
        let slot = base + (openerCanClose ? 3 : 0) + openerMod3
        guard openCounts[slot] > 0 else { continue }
        if !(canOpen || openerCanClose) || closerMod3 == 0 || (openerMod3 + closerMod3) % 3 != 0 {
          return true
        }
      }
    }
    return false
  }

  private mutating func rebuildAll(from last: UnsafeMutablePointer<delimiter>) {
    reset()
    var all: [RawDelimiter] = []
    var cursor: UnsafeMutablePointer<delimiter>? = last
    while let node = cursor {
      all.append(
        RawDelimiter(
          pos: Int(node.pointee.position),
          char: node.pointee.delim_char,
          length: Int(node.pointee.length),
          canOpen: node.pointee.can_open != 0,
          canClose: node.pointee.can_close != 0))
      cursor = node.pointee.previous
    }
    for raw in all.reversed() {
      ingest(raw)
    }
  }

  private mutating func ingest(_ raw: RawDelimiter) {
    let undoPoint = undoLog.count
    records.append(SyncedRecord(position: raw.pos, undoPoint: undoPoint))
    guard raw.char == 0x2A || raw.char == 0x5F || raw.char == 0x7E, raw.length > 0 else { return }
    let closerIndex = appendSimulated(raw)
    guard raw.canClose else { return }
    processCloser(closerIndex)
  }

  private mutating func processCloser(_ closerIndex: Int) {
    while stack[closerIndex].active && stack[closerIndex].remaining > 0 {
      let closer = stack[closerIndex]
      let bottomSlot = bottomIndex(char: closer.char, length: closer.origLength)
      let foundOpener = findMatchingOpener(for: closer, bottom: openersBottom[bottomSlot])
      if foundOpener < 0 {
        let oldBottom = openersBottom[bottomSlot]
        if oldBottom != closerIndex {
          undoLog.append(.restoreOpenersBottom(slot: bottomSlot, oldValue: oldBottom))
          openersBottom[bottomSlot] = closerIndex
        }
        if !closer.canOpen { deactivate(closerIndex) }
        return
      }
      if closer.char == 0x7E {
        deactivateRange(from: closerIndex, through: foundOpener)
        return
      }
      consumeEmphasisPair(openerIndex: foundOpener, closerIndex: closerIndex)
    }
  }

  private func findMatchingOpener(for closer: SimulatedDelimiter, bottom: Int) -> Int {
    var openerIndex = closer.prevActive
    while openerIndex >= 0 && openerIndex >= bottom {
      let opener = stack[openerIndex]
      if opener.canOpen && opener.char == closer.char {
        let rulePassed =
          !(closer.canOpen || opener.canClose)
          || closer.origLength % 3 == 0
          || (opener.origLength + closer.origLength) % 3 != 0
        if rulePassed { return openerIndex }
      }
      openerIndex = opener.prevActive
    }
    return -1
  }

  private mutating func consumeEmphasisPair(openerIndex: Int, closerIndex: Int) {
    let useDelims =
      (stack[closerIndex].remaining >= 2 && stack[openerIndex].remaining >= 2) ? 2 : 1
    var between = stack[closerIndex].prevActive
    while between >= 0 && between != openerIndex {
      let prev = stack[between].prevActive
      deactivate(between)
      between = prev
    }
    reduceRemaining(openerIndex, by: useDelims)
    reduceRemaining(closerIndex, by: useDelims)
    if stack[openerIndex].remaining == 0 { deactivate(openerIndex) }
    if stack[closerIndex].remaining == 0 { deactivate(closerIndex) }
  }

  private mutating func deactivateRange(from closerIndex: Int, through openerIndex: Int) {
    var cursor = closerIndex
    while cursor >= 0 {
      let prev = stack[cursor].prevActive
      deactivate(cursor)
      if cursor == openerIndex { break }
      cursor = prev
    }
  }

  private mutating func appendSimulated(_ raw: RawDelimiter) -> Int {
    let index = stack.count
    let oldTail = activeTail
    let item = SimulatedDelimiter(
      char: raw.char,
      origLength: raw.length,
      remaining: raw.length,
      canOpen: raw.canOpen,
      canClose: raw.canClose,
      active: true,
      prevActive: oldTail,
      nextActive: -1)
    stack.append(item)
    if oldTail >= 0 { stack[oldTail].nextActive = index }
    activeTail = index
    adjustOpenCount(for: item, delta: 1)
    undoLog.append(.popAppended(oldTail: oldTail))
    return index
  }

  private mutating func deactivate(_ index: Int) {
    let item = stack[index]
    guard item.active else { return }
    let oldPrev = item.prevActive
    let oldNext = item.nextActive
    let oldTail = activeTail
    undoLog.append(
      .restoreActive(index: index, oldPrev: oldPrev, oldNext: oldNext, oldTail: oldTail))
    stack[index].active = false
    if oldPrev >= 0 { stack[oldPrev].nextActive = oldNext }
    if oldNext >= 0 { stack[oldNext].prevActive = oldPrev } else { activeTail = oldPrev }
    adjustOpenCount(for: item, delta: -1)
  }

  private mutating func reduceRemaining(_ index: Int, by amount: Int) {
    let oldRemaining = stack[index].remaining
    undoLog.append(.restoreRemaining(index: index, oldRemaining: oldRemaining))
    stack[index].remaining = oldRemaining - amount
  }

  private mutating func rewind(to undoPoint: Int) {
    while undoLog.count > undoPoint {
      switch undoLog.removeLast() {
      case .popAppended(let oldTail):
        let removed = stack.removeLast()
        if removed.active { adjustOpenCount(for: removed, delta: -1) }
        if oldTail >= 0 { stack[oldTail].nextActive = -1 }
        activeTail = oldTail
      case .restoreActive(let index, let oldPrev, let oldNext, let oldTail):
        stack[index].active = true
        stack[index].prevActive = oldPrev
        stack[index].nextActive = oldNext
        if oldPrev >= 0 { stack[oldPrev].nextActive = index }
        if oldNext >= 0 { stack[oldNext].prevActive = index }
        activeTail = oldTail
        adjustOpenCount(for: stack[index], delta: 1)
      case .restoreRemaining(let index, let oldRemaining):
        stack[index].remaining = oldRemaining
      case .restoreOpenersBottom(let slot, let oldValue):
        openersBottom[slot] = oldValue
      }
    }
  }

  private mutating func adjustOpenCount(for item: SimulatedDelimiter, delta: Int) {
    guard item.canOpen, let slot = openCountSlot(for: item) else { return }
    openCounts[slot] += delta
  }

  private func openCountSlot(for item: SimulatedDelimiter) -> Int? {
    switch item.char {
    case 0x2A: return (item.canClose ? 3 : 0) + (item.origLength % 3)
    case 0x5F: return 6 + (item.canClose ? 3 : 0) + (item.origLength % 3)
    case 0x7E:
      guard item.origLength == 1 || item.origLength == 2 else { return nil }
      return item.origLength == 2 ? 13 : 12
    default: return nil
    }
  }

  private func bottomIndex(char: UInt8, length: Int) -> Int {
    let charIndex = char == 0x2A ? 0 : (char == 0x5F ? 1 : 2)
    return charIndex * 3 + (length % 3)
  }
}
