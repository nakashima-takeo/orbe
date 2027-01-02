import OrbeTerminalWire

struct FrameQueue {
  typealias Instant = ContinuousClock.Instant

  enum Content {
    case reply, screen, backlog
  }

  struct Limit {
    static let main = Limit(size: 64 * 1024 * 1024, age: nil)
    static let additional = Limit(size: 4 * 1024 * 1024, age: .seconds(1))

    let size: Int
    let age: Duration?
  }

  struct Element {
    let frame: Frame
    let content: Content
    let appendedAt: Instant

    var backlogSize: Int {
      content == .backlog ? frame.payload.count + FrameQueue.frameOverhead : 0
    }
  }

  // 中身の短い出力ばかりが溜まると、配列の管理に使うメモリのほうが中身より大きくなる。
  private static let frameOverhead = 64

  var limit = Limit.main
  private var next: [Element] = []
  private var appended: [Element] = []
  private(set) var backlogSize = 0
  private var unsentScreenFrames = 0
  private var isSendingScreenFrame = false
  private var screenSentAt: Instant?

  mutating func append(_ frames: [Frame], as content: Content, at now: Instant) {
    let elements = frames.map { Element(frame: $0, content: content, appendedAt: now) }
    appended += elements
    backlogSize += elements.reduce(0) { $0 + $1.backlogSize }
    if content == .screen { unsentScreenFrames += elements.count }
  }

  mutating func popFirst() -> Element? {
    if next.isEmpty {
      next = appended.reversed()
      appended = []
    }
    guard let element = next.popLast() else { return nil }
    backlogSize -= element.backlogSize
    isSendingScreenFrame = element.content == .screen
    return element
  }

  mutating func finishSending(at now: Instant) {
    guard isSendingScreenFrame else { return }
    isSendingScreenFrame = false
    unsentScreenFrames -= 1
    if unsentScreenFrames == 0 { screenSentAt = now }
  }

  mutating func dropExcessBacklog(at now: Instant) -> Bool {
    guard backlogSize > limit.size || isBacklogOverdue(at: now) else { return false }
    next.removeAll { $0.content == .backlog }
    appended.removeAll { $0.content == .backlog }
    backlogSize = 0
    return true
  }

  // 画面を送るのに limit.age より長くかかる回線で、送り終えるたびに捨てて送り直すと、永久に追いつかない。
  private func isBacklogOverdue(at now: Instant) -> Bool {
    guard let age = limit.age, backlogSize > 0, unsentScreenFrames == 0,
      let oldest = next.last(where: { $0.content == .backlog })
        ?? appended.first(where: { $0.content == .backlog })
    else { return false }
    let countedFrom = screenSentAt.map { max($0, oldest.appendedAt) } ?? oldest.appendedAt
    return now - countedFrom > age
  }
}
