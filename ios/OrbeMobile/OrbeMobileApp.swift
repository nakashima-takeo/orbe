import SwiftUI

@main struct OrbeMobileApp: App {
  @State private var state: AppState
  @State private var suspension: Task<Void, Never>?
  @Environment(\.scenePhase) private var phase
  @UIApplicationDelegateAdaptor private var receiver: PushReceiver
  private let codeSource: CodeSource

  init() {
    if let screen = Self.sampleScreen(ProcessInfo.processInfo.arguments) {
      _state = State(initialValue: screen.makeState())
      codeSource = .sample(SampleData.registration.code)
    } else {
      let macs = RemoteMacs()
      let state = AppState(macs: macs)
      _state = State(initialValue: state)
      codeSource = .camera
      receiver.start(macs, opening: state)
    }
  }

  var body: some Scene {
    WindowGroup {
      RootScreen()
        .environment(state)
        .environment(\.codeSource, codeSource)
    }
    .onChange(of: phase, initial: true) {
      switch phase {
      case .active: state.resume()
      case .background: suspend()
      default: break
      }
    }
  }

  private func suspend() {
    let application = UIApplication.shared
    let extraTime = application.beginBackgroundTask { suspension?.cancel() }
    // 起動の途中でも「背面」が伝わる。処理が遅れて前面に出た後に始まると、使用中の接続を切る。
    suspension = Task.immediate {
      await state.suspend()
      application.endBackgroundTask(extraTime)
    }
  }

  private static func sampleScreen(_ arguments: [String]) -> SampleScreen? {
    guard let option = arguments.firstIndex(of: "--screen") else { return nil }
    let name = arguments.dropFirst(option + 1).first ?? ""
    guard let screen = SampleScreen(rawValue: name) else {
      let names = SampleScreen.allCases.map(\.rawValue).joined(separator: " ")
      FileHandle.standardError.write(
        Data("画面 \(name) はありません。次の名前を指定してください: \(names)\n".utf8))
      exit(EXIT_FAILURE)
    }
    return screen
  }
}
