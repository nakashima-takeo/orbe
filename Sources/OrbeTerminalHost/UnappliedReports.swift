import Foundation

struct UnappliedReports {
  private static let sizeLimit = 1024 * 1024

  private(set) var all: [Data]
  private var size: Int
  private var removedCount = 0
  // 渡した 1 通ごとの終わり。捨てた分も含めて、最初の報告から数える。
  private var deliveryEnds: [Int] = []

  init(_ reports: [Data] = []) {
    all = reports
    size = reports.reduce(0) { $0 + $1.count }
  }

  mutating func append(_ report: Data) {
    all.append(report)
    size += report.count
    while size > Self.sizeLimit { removeFirst(1) }
  }

  mutating func deliver(upTo limit: Int = .max) -> [Data] {
    let deliveredCount = max(0, (deliveryEnds.last ?? removedCount) - removedCount)
    let undelivered = all.dropFirst(deliveredCount).prefix(limit)
    guard !undelivered.isEmpty else { return [] }
    deliveryEnds.append(removedCount + undelivered.endIndex)
    return Array(undelivered)
  }

  mutating func removeOldestDelivery() {
    guard !deliveryEnds.isEmpty else { return }
    removeFirst(max(0, deliveryEnds.removeFirst() - removedCount))
  }

  mutating func forgetDeliveries() {
    deliveryEnds = []
  }

  private mutating func removeFirst(_ count: Int) {
    size -= all.prefix(count).reduce(0) { $0 + $1.count }
    all.removeFirst(count)
    removedCount += count
  }
}
