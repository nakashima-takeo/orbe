import SwiftUI

@main struct OrbeMobileApp: App {
  @State private var state = Self.startScreen(ProcessInfo.processInfo.arguments).makeState()

  var body: some Scene {
    WindowGroup {
      RootScreen()
        .environment(state)
        .preferredColorScheme(.dark)
    }
  }

  private static func startScreen(_ arguments: [String]) -> SampleScreen {
    let names = SampleScreen.allCases.map(\.rawValue)
    if arguments.contains("--screens") {
      print(names.joined(separator: "\n"))
      exit(EXIT_SUCCESS)
    }
    guard let option = arguments.firstIndex(of: "--screen") else { return .list }
    let name = arguments.dropFirst(option + 1).first ?? ""
    guard let screen = SampleScreen(rawValue: name) else {
      let message = "画面 \(name) はありません。次の名前を指定してください: \(names.joined(separator: " "))\n"
      FileHandle.standardError.write(Data(message.utf8))
      exit(EXIT_FAILURE)
    }
    return screen
  }
}
