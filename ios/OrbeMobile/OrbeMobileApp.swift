import SwiftUI

@main struct OrbeMobileApp: App {
  @State private var state = Self.startScreen(ProcessInfo.processInfo.arguments).makeState()

  var body: some Scene {
    WindowGroup {
      RootScreen()
        .environment(state)
        .environment(\.codeSource, .sample(SampleData.registration.code))
    }
  }

  private static func startScreen(_ arguments: [String]) -> SampleScreen {
    guard let option = arguments.firstIndex(of: "--screen") else { return .list }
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
