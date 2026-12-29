import Foundation

extension BackgroundProcess {
  func capture(_ data: Data, into captured: inout Captured, _ rule: Capture) {
    let limit = max(0, rule.limit)
    switch rule.retention {
    case .head:
      captureHead(data, into: &captured, limit: limit, overflowStops: rule.overflowStops)
    case .tail:
      captureTail(data, into: &captured, limit: limit, overflowStops: rule.overflowStops)
    }
  }

  private func captureHead(
    _ data: Data,
    into captured: inout Captured,
    limit: Int,
    overflowStops: Bool
  ) {
    guard !captured.truncated else { return }
    let room = limit - captured.data.count
    guard data.count > room else {
      captured.data.append(data)
      return
    }
    captured.data.append(data.prefix(max(0, room)))
    captured.truncated = true
    if overflowStops { terminate(.limited(.output)) }
  }

  private func captureTail(
    _ data: Data,
    into captured: inout Captured,
    limit: Int,
    overflowStops: Bool
  ) {
    guard !data.isEmpty else { return }
    let overflowed = data.count > limit - captured.data.count
    if limit == 0 {
      captured.data.removeAll(keepingCapacity: false)
    } else if data.count >= limit {
      captured.data = Data(data.suffix(limit))
    } else {
      captured.data.append(data)
      let excess = captured.data.count - limit
      if excess > 0 {
        captured.data.removeSubrange(captured.data.startIndex..<(captured.data.startIndex + excess))
      }
    }
    if overflowed {
      captured.truncated = true
      if overflowStops { terminate(.limited(.output)) }
    }
  }
}
