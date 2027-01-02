import OrbeTerminalCore
import OrbeTerminalWire

// 端末を映している画面 1 つ。端末のキューの中だけで使う。
final class TerminalViewer {
  enum Role: Equatable, Sendable {
    case main
    case additional(name: String, owner: String? = nil)

    var name: String? {
      switch self {
      case .main: nil
      case .additional(let name, _): name
      }
    }

    fileprivate var inputOwner: String? {
      switch self {
      case .main: nil
      case .additional(_, let owner): owner
      }
    }
  }

  struct ScreenRequest {
    let encoding: ScreenEncoding
    let historyRows: Int?
  }

  let receiver: any TerminalReceiver
  let role: Role
  let input: ViewerInput?
  private(set) var isVisible = false
  var cell: CellSize?
  var awaitsScreenShown = false
  private(set) var encoding = ScreenEncoding.vt
  private(set) var request: ScreenRequest?
  private(set) var receivesOutput = false
  private(set) var lacksPrimaryScreen = false
  private var isHidden = false
  private var hasShownScreen = false
  private var grid: TerminalGrid?
  private var awaitsFit = false
  private var knowsSharing: Bool
  private var isNextInputTyped = false

  // 主の画面は、自分が操作中で、端末が自分の大きさに合っているものとして付く。
  init(_ receiver: any TerminalReceiver, as role: Role, size: TerminalSize) {
    self.receiver = receiver
    self.role = role
    input = role.inputOwner.map(ViewerInput.init)
    knowsSharing = role != .main
    grid =
      role == .main
      ? TerminalGrid(columns: size.columns, rows: size.rows, isInControl: true, controller: nil)
      : nil
  }

  // 隠れた追加の画面は、表示に戻ると画面を求め直す。主の画面は、隠れている間も出力を受け取り、続きから映す。
  func setVisible(_ isVisible: Bool) {
    self.isVisible = isVisible
    guard role != .main else { return }
    isHidden = !isVisible
    if isHidden {
      receivesOutput = false
      lacksPrimaryScreen = false
    }
  }

  // 引き継ぎと入力の間に、ほかの画面が引き継いでも、打った入力として渡す。
  func willWriteTypedInput() { isNextInputTyped = true }

  // 主の画面は、最初の知らせを受け取るまで、自分だけの端末だと思って、打った入力に引き継ぎを付けない。
  func gridReceived() { knowsSharing = true }

  func takeTypedInput() -> Bool {
    defer { isNextInputTyped = false }
    return isNextInputTyped || !knowsSharing
  }

  func requestScreen(as encoding: ScreenEncoding, historyRows: Int?) {
    awaitsFit = false
    setRequest(as: encoding, historyRows: historyRows)
  }

  func requestLatestScreen(as encoding: ScreenEncoding) {
    guard request == nil, !awaitsFit else { return }
    setRequest(as: encoding, historyRows: role == .main ? nil : 0)
  }

  private func setRequest(as encoding: ScreenEncoding, historyRows: Int?) {
    self.encoding = role == .main ? encoding : .vt
    request = ScreenRequest(encoding: self.encoding, historyRows: historyRows)
  }

  func send(_ screen: [UInt8], _ state: TerminalState, isAlternate: Bool) {
    request = nil
    receivesOutput = !isHidden
    awaitsScreenShown = role == .main && !hasShownScreen
    lacksPrimaryScreen = role != .main && !isHidden && isAlternate
    receiver.receive(.screen(state, encoding, screen))
  }

  // 送り直した画面が原因で落ちても、つなぎ直した後の最初の画面で見分けられる。
  func screenShown() {
    guard awaitsScreenShown else { return }
    awaitsScreenShown = false
    hasShownScreen = true
  }

  func fitted(to size: TerminalSize) {
    grid?.columns = size.columns
    grid?.rows = size.rows
  }

  func tell(_ current: TerminalGrid) {
    guard current != grid else { return }
    let isSameSize = grid?.columns == current.columns && grid?.rows == current.rows
    grid = current
    guard !isSameSize else { return receiver.receive(.grid(current, requiresFit: false)) }
    let isAnswerAwaited = request != nil
    sendGridRequiringFit()
    // 画面の要求 1 つに、答えを 1 つ返す。大きさが変わった知らせは、答えとは別に届く。
    if isAnswerAwaited { sendGridRequiringFit() }
  }

  func sendGridRequiringFit() {
    guard let grid else { return }
    awaitsFit = true
    request = nil
    receivesOutput = false
    receiver.receive(.grid(grid, requiresFit: true))
  }
}
