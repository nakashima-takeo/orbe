import Foundation
import OrbeTerminalWire

struct TerminalLaunch {
  let cwd: String
  var command: String?
  var env: [String: String] = [:]
}

enum TerminalEvent {
  case title(String)
  case pwd(String)
  case agentReports([Data])
  case closeRequested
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

  var isStartFailure: Bool {
    switch self {
    case .hostStopped, .hostLaunchFailed, .launchFailed: true
    case .available, .preparing, .notResponding, .disconnected, .lost: false
    }
  }
}

protocol TabTerminal: AnyObject {
  var onEvent: ((TerminalEvent) -> Void)? { get set }
  var onStatusChange: (() -> Void)? { get set }
  var status: TerminalStatus { get }
  var acceptsInput: Bool { get }
  // 起動の応答が届いてから、シェルが終わるか失われるまで。
  var hasRunningShell: Bool { get }
  // つなぎ直しの途中で、エージェントの状態が古いかもしれない。
  var isCatchingUp: Bool { get }

  func start(_ launch: TerminalLaunch)
  func reconnect(to terminal: RunningTerminal)
  func keep(_ value: Data)
  func paste(_ text: String)
  func press(_ key: SurfaceKeyInput)
  // 時間の上限までに読み取れなければ nil で答える。
  func readText(scrollback: Bool, completion: @escaping (String?) -> Void)
  func makeSurface(in view: SurfaceView) -> GhosttySurface?
  func recover()
  func close()
}

protocol TabTerminals: AnyObject {
  var isListing: Bool { get }
  var canStartTerminals: Bool { get }
  var onListed: (([RunningTerminal]) -> Void)? { get set }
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
