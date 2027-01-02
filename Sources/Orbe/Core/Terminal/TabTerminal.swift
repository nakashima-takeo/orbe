import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

struct TerminalLaunch {
  let cwd: String
  var command: String?
  var env: [String: String] = [:]
}

enum TerminalEvent {
  case title(String)
  case pwd(String)
  case agentReports([TerminalReport])
  case closeRequested
  // シェルが終わったのに、閉じるよう求めず、最後の画面を残す。
  case exitedStayingOpen
  // 入力がそのまま届くようになり、エージェントの状態も最新になった。
  case inputReady
}

enum TerminalStatus: Equatable {
  enum HostLaunchFailure: Equatable {
    case notBundled
    case rejected(reason: String)
    case endsAtLaunch(stateDirectory: URL)
  }

  enum LaunchFailure: Equatable {
    case rejected(reason: String)
    case unreadableInput
  }

  case available
  case preparing
  case notResponding(hasRunningShells: Bool)
  case hostStopped
  case hostLaunchFailed(HostLaunchFailure)
  case launchFailed(LaunchFailure)
  case disconnected
  case lost
}

protocol SurfaceTerminal: AnyObject {
  var onStatusChange: (() -> Void)? { get set }
  var status: TerminalStatus { get }

  func makeSurface(in view: SurfaceView) -> GhosttySurface?
  func recover()
}

protocol TabTerminal: SurfaceTerminal {
  var onEvent: ((TerminalEvent) -> Void)? { get set }
  var isAwaitingStart: Bool { get set }
  var acceptsInput: Bool { get }
  // 起動の応答が届いてから、シェルが終わるか失われるまで。
  var hasRunningShell: Bool { get }
  // つなぎ直しの途中で、エージェントの状態が古いかもしれない。
  var isCatchingUp: Bool { get }
  // シェル統合の無いシェル・ssh 先・tmux の中では、プロンプトにいても false になる。
  var isAtPrompt: Bool { get }
  var passesInput: Bool { get }

  func start(_ launch: TerminalLaunch)
  func reconnect(to terminal: RunningTerminal)
  func keep(_ value: Data)
  func paste(_ text: String)
  func press(_ key: TerminalKeyPress)
  func discardHeldInputs()
  // 時間の上限までに読み取れなければ nil で答える。
  func readText(scrollback: Bool, completion: @escaping (String?) -> Void)
  func close()
}

protocol TabTerminals: AnyObject {
  var isListing: Bool { get }
  var canStartTerminals: Bool { get }
  // 最後にウィンドウの中で決まった、端末の大きさ。画面の部品が無い端末は、この大きさで起動する。
  var sizeInWindow: TerminalSize? { get }
  // 前から動いている端末ホストの一覧かどうかも渡す。
  var onListed: ((_ running: [RunningTerminal], _ isRemainingHost: Bool) -> Void)? { get set }
  // 端末ホストを使えず、一覧が届かないと決まったときに呼ぶ。
  var onUnavailable: (() -> Void)? { get set }
  var onLost: ((_ showsNotice: Bool) -> Void)? { get set }
  var needsConfirmQuit: Bool { get }

  func makeTerminal(for tabId: Int) -> any TabTerminal
  // つなぎ直した端末がすべて追いついたときか、待つ時間の上限で、1 回だけ呼ぶ。
  func whenCaughtUp(_ body: @escaping () -> Void)
  @MainActor func stopAll() async
  @MainActor func leaveAll() async
}
