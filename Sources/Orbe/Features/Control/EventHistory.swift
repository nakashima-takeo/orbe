struct EventHistory {
  enum Replay {
    case match(ControlEventRecord)
    case none
    case evicted
    case future
  }

  static let retainedRecords = 4096

  let capacity: Int
  private var records: [ControlEventRecord] = []
  private var head = 0
  private(set) var latestSeq = 0

  init(capacity: Int) {
    self.capacity = capacity
  }

  mutating func append(_ event: ControlEvent) -> ControlEventRecord {
    latestSeq += 1
    let record = ControlEventRecord(seq: latestSeq, event: event)
    if records.count < capacity {
      records.append(record)
    } else {
      records[head] = record
      head = (head + 1) % capacity
    }
    return record
  }

  func replay(after: Int, where matches: (ControlEvent) -> Bool) -> Replay {
    if after > latestSeq { return .future }
    if after == latestSeq { return .none }
    let oldestSeq = latestSeq - records.count + 1
    if after + 1 < oldestSeq { return .evicted }
    for offset in (after + 1 - oldestSeq)..<records.count {
      let record = records[(head + offset) % capacity]
      if matches(record.event) { return .match(record) }
    }
    return .none
  }
}
