import OrbeTerminalWire

struct UnappliedReports {
  private static let sizeLimit = 1024 * 1024

  private var entries: ArraySlice<Entry>
  private(set) var hasStatusToClear: Bool
  private var size: Int
  private var removedCount = 0
  // 渡して、まだ答えの無い分の終わり。捨てた分も含めて、最初の報告から数える。
  private var deliveryEnd: Int?

  init(_ reports: [TerminalReport] = [], hasStatusToClear: Bool = false) {
    entries = reports.map(Entry.init)[...]
    self.hasStatusToClear = hasStatusToClear
    size = entries.reduce(0) { $0 + $1.size }
  }

  var all: [TerminalReport] { entries.map(\.report) }

  var isAwaitingAnswer: Bool { deliveryEnd != nil }

  mutating func append(_ report: TerminalReport) {
    guard mayChangeState(report) else { return }
    let merged = undelivered.last?.report.merging(report)
    if merged != nil { size -= entries.removeLast().size }
    let entry = Entry(merged ?? report)
    entries.append(entry)
    size += entry.size
    while size > Self.sizeLimit { removeFirst(1) }
  }

  mutating func deliver(upTo limit: Int = .max) -> [TerminalReport] {
    let delivery = undelivered.prefix(limit)
    guard !delivery.isEmpty else { return [] }
    deliveryEnd = removedCount + deliveredCount + delivery.count
    return delivery.map(\.report)
  }

  mutating func removeDelivered() {
    removeFirst(deliveredCount)
    deliveryEnd = nil
  }

  mutating func forgetDelivery() {
    deliveryEnd = nil
  }

  private var deliveredCount: Int { max(0, (deliveryEnd ?? removedCount) - removedCount) }

  private var undelivered: ArraySlice<Entry> {
    entries.dropFirst(deliveredCount)
  }

  // clear は、通知を使わない端末でも、空の Enter や reset コマンドのたびに届く。
  private mutating func mayChangeState(_ report: TerminalReport) -> Bool {
    guard case .programStatus(let status, _) = report else { return true }
    let isClear = status.state == .clear
    defer { hasStatusToClear = !isClear }
    return !isClear || hasStatusToClear
  }

  private mutating func removeFirst(_ count: Int) {
    size -= entries.prefix(count).reduce(0) { $0 + $1.size }
    entries = entries.dropFirst(count)
    removedCount += count
    // 外した分も ArraySlice に残り、メモリを使い続ける。外した分が残りの件数に達するたびに詰めれば、1 件あたりの手間は件数によらない。
    if entries.startIndex >= entries.count { entries = Array(entries)[...] }
  }
}

private struct Entry {
  let report: TerminalReport
  let size: Int

  init(_ report: TerminalReport) {
    self.report = report
    size =
      switch report {
      case .hook(let bytes): bytes.count
      // 文言だけで数えると、短い通知が並んだときに、通信の 1 通の上限を超える。
      case .programStatus: WireJSON.encode(WireReport(value: report)).count
      }
  }
}

extension TerminalReport {
  // 進み具合を送り続けるプログラムが、上限から hook の報告を押し出さないようにする。
  fileprivate func merging(_ next: TerminalReport) -> TerminalReport? {
    guard case .programStatus(var status, let receivedAt) = self,
      case .programStatus(let newer, _) = next
    else { return nil }
    status.message = newer.message
    return status == newer ? .programStatus(status, receivedAt: receivedAt) : nil
  }
}
