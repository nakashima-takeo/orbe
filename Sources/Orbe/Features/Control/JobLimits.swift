struct IntLimit {
  let range: ClosedRange<Int>
  let defaultValue: Int
}

enum JobLimits {
  static let dryRunDays = IntLimit(range: 1...366, defaultValue: 31)
  static let planDays = IntLimit(range: 1...366, defaultValue: 7)
  static let runsPerPage = IntLimit(range: 1...500, defaultValue: 50)
  static let logTailBytes = IntLimit(range: 1...StepOutput.limit, defaultValue: 16_384)
  static let emittedPayloadBytes = 256 * 1024
  static let shownValueBytes = 16_384
}
