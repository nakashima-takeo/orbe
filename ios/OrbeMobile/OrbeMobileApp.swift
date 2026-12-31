import SwiftUI

@main struct OrbeMobileApp: App {
  @State private var state: AppState
  @State private var suspension: Task<Void, Never>?
  @Environment(\.scenePhase) private var phase
  private let codeSource: CodeSource

  init() {
    let screen = Self.sampleScreen(ProcessInfo.processInfo.arguments)
    _state = State(initialValue: screen?.makeState() ?? AppState(macs: RemoteMacs()))
    codeSource = screen == nil ? .camera : .sample(SampleData.registration.code)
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
    suspension = Task {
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
