import OrbeTerminalCore
import OrbeTerminalWire

// 1 つの端末を複数の画面で見るときの、画面の要求の順序と操作の引き継ぎ。大きさの知らせが届くまでは何も決めない。
struct ScreenSharing {
  struct ScreenRequest: Equatable {
    var encoding: ScreenEncoding?
    var historyRows: Int?
  }

  enum Step: Equatable {
    case requestScreen(ScreenRequest)
    case resize
  }

  private static let historyRows = 2_000
  // 描画の部品が、打鍵と関係なく書く列。フォーカス、配色、表示、クリップボードの応答。
  private static let automaticInputs = ["\u{1b}[I", "\u{1b}[O"].map { Array($0.utf8) }
  private static let automaticPrefixes = ["\u{1b}[?997;", "\u{1b}[?999;", "\u{1b}]5522;"]
    .map { Array($0.utf8) }

  private(set) var grid: TerminalGrid?
  private(set) var isAdditional = false
  private(set) var isReclaimingControl = false
  var isInKeystroke = false
  private var hasTakenControl = false
  private var isFitting = false
  private var isSettled = true
  private var needed: ScreenRequest?
  private var awaited: ScreenRequest?
  private var toldSize: TerminalSize?

  var isShared: Bool { grid != nil }
  var isViewOnly: Bool { grid?.isInControl == false }
  var isControlVacant: Bool { isViewOnly && !isAdditional && grid?.controller == nil }
  var gathersScreen: Bool { isAdditional || isViewOnly }
  var needsScreen: Bool { needed != nil }

  // 描画の部品を合わせ直すときは true。直前と同じ知らせは、画面の要求への答え。
  mutating func receive(
    _ next: TerminalGrid, isAdditional: Bool, size: TerminalSize?
  ) -> Bool {
    guard next != grid else {
      awaited = nil
      needScreen()
      return false
    }
    let previous = grid
    let wasViewOnly = isViewOnly
    grid = next
    self.isAdditional = isAdditional
    isReclaimingControl = false
    if previous == nil { toldSize = size }
    if next.isInControl {
      hasTakenControl = false
      if wasViewOnly { needScreen() }
    } else {
      let isUnchanged = !wasViewOnly || previous?.hasSameSize(as: next) == true
      if !isUnchanged || size.map(next.matches) != true { needScreen() }
    }
    return true
  }

  mutating func needScreen(as encoding: ScreenEncoding? = nil) {
    needed = ScreenRequest(encoding: encoding, historyRows: isAdditional ? 0 : nil)
  }

  mutating func requested(_ request: ScreenRequest) { awaited = request }

  mutating func beginFitting() {
    isFitting = true
    isSettled = false
  }

  mutating func endFitting(at final: TerminalSize, size: TerminalSize?, reclaimsControl: Bool) {
    isFitting = false
    isSettled = size == final
    guard reclaimsControl else { return }
    isReclaimingControl = true
    toldSize = nil
  }

  // 大きさを探す途中の値は、端末ホストに伝えない。
  mutating func resized(to size: TerminalSize) {
    if !isFitting { isSettled = true }
    if isViewOnly, needed == nil, grid?.matches(size) != true { needScreen() }
  }

  mutating func nextStep(at size: TerminalSize) -> Step? {
    guard let grid, isSettled else { return nil }
    let isFitted = grid.isInControl || grid.matches(size)
    if let request = needed, awaited == nil, isFitted {
      needed = nil
      toldSize = size
      return .requestScreen(request)
    }
    let tellsSize = isReclaimingControl || (isFitted && !isControlVacant)
    guard tellsSize, size != toldSize else { return nil }
    toldSize = size
    return .resize
  }

  // 求めていない画面には履歴が無い。続けて届かないことを確かめてから求め直すときは true。
  mutating func screenEnded(isIntact: Bool) -> Bool {
    let answered = awaited
    awaited = nil
    guard isShared else { return false }
    guard isIntact else {
      needScreen(as: .vt)
      return false
    }
    guard isAdditional, needed == nil else { return false }
    guard let answered else { return true }
    if answered.historyRows == 0 { needHistory() }
    return false
  }

  mutating func needHistory() {
    guard isShared, needed == nil, awaited == nil else { return }
    needed = ScreenRequest(historyRows: Self.historyRows)
  }

  mutating func takeControl() -> Bool {
    guard isViewOnly, !hasTakenControl else { return false }
    hasTakenControl = true
    return true
  }

  mutating func takeControl(writing input: [UInt8]) -> Bool {
    guard isInKeystroke, !Self.isAutomatic(input) else { return false }
    return takeControl()
  }

  private static func isAutomatic(_ input: [UInt8]) -> Bool {
    automaticInputs.contains(input) || automaticPrefixes.contains { input.starts(with: $0) }
  }
}

extension TerminalGrid {
  fileprivate func matches(_ size: TerminalSize) -> Bool {
    (columns, rows) == (size.columns, size.rows)
  }

  fileprivate func hasSameSize(as other: TerminalGrid) -> Bool {
    (columns, rows) == (other.columns, other.rows)
  }
}
