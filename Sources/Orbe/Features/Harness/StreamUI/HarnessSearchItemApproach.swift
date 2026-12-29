struct HarnessSearchItemApproach {
  enum Distance: Equatable {
    case shown
    case items(Int, HarnessTurnDirection)
    case unknown
  }

  enum Step: Equatable {
    case jump
    case neighbor(HarnessTurnDirection)
    case backtrack(pages: Int)
  }

  private var hasJumped = false
  private var usesNeighbor = false
  private var nearestCount: Int?
  private var backtrackPages = 1

  mutating func next(distance: Distance) -> (step: Step, isCloser: Bool) {
    defer { hasJumped = true }
    switch distance {
    case .unknown where hasJumped:
      defer { backtrackPages *= 2 }
      return (.backtrack(pages: backtrackPages), false)
    case .shown, .unknown:
      return (.jump, false)
    case .items(let count, let direction):
      backtrackPages = 1
      let isCloser = nearestCount.map { count < $0 } ?? true
      if isCloser {
        nearestCount = count
      } else if !usesNeighbor {
        usesNeighbor = true
        nearestCount = count
      }
      return (usesNeighbor ? .neighbor(direction) : .jump, isCloser)
    }
  }
}
