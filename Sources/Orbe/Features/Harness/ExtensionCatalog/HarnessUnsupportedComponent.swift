enum HarnessUnsupportedComponent: String, CaseIterable, Sendable {
  case commands
  case rules
  case hooks
  case lspServers
  case outputStyles
  case workflows
  case themes
  case monitors
  case bin
  case experimental
  case channels
  case dependencies
  case userConfig
  case variables
  case defaultEnabled

  init?(manifestKey key: String) {
    guard let component = Self(rawValue: key), !Self.folderOnly.contains(component) else {
      return nil
    }
    self = component
  }

  private static let folderOnly: Set<Self> = [.themes, .monitors, .bin]

  var rootEntry: String? {
    switch self {
    case .commands, .rules, .workflows, .themes, .monitors, .bin: rawValue
    case .outputStyles: "output-styles"
    case .lspServers: ".lsp.json"
    case .hooks, .experimental, .channels, .dependencies, .userConfig, .variables,
      .defaultEnabled:
      nil
    }
  }

  var diagnostic: HarnessExtensionDiagnostic {
    .note(.unsupportedComponent(rawValue), "\(label)には対応していないため、読み込みません。")
  }

  private var label: String {
    switch self {
    case .commands: "コマンド"
    case .rules: "ルール"
    case .hooks: "この形式のフック"
    case .lspServers: "LSP サーバー"
    case .outputStyles: "出力スタイル"
    case .workflows: "ワークフロー"
    case .themes: "テーマ"
    case .monitors: "モニター"
    case .bin: "PATH に追加するコマンド（bin）"
    case .experimental: "試験的機能（experimental）"
    case .channels: "チャンネル"
    case .dependencies: "依存プラグイン"
    case .userConfig: "利用者設定（userConfig）"
    case .variables: "変数（variables）"
    case .defaultEnabled: "有効・無効の既定値（defaultEnabled）"
    }
  }
}
