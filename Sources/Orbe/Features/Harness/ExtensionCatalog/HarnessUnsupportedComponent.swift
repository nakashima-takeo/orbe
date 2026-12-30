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
    .note(.unsupportedComponent(rawValue), message)
  }

  private var message: String {
    let label: String
    switch self {
    case .commands: label = "コマンド"
    case .rules: label = "ルール"
    case .hooks: label = "この形式のフック"
    case .lspServers: label = "LSP サーバー"
    case .outputStyles: label = "出力スタイル"
    case .workflows: label = "ワークフロー"
    case .themes: label = "テーマ"
    case .monitors: label = "モニター"
    case .bin: return "「bin」フォルダの PATH への追加には対応していません。"
    case .experimental: label = "試験的機能（experimental）"
    case .channels: label = "チャンネル"
    case .dependencies: label = "依存プラグイン"
    case .userConfig: label = "利用者設定（userConfig）"
    case .variables: label = "変数（variables）"
    case .defaultEnabled: label = "有効・無効の既定値（defaultEnabled）"
    }
    return "\(label)には対応していないため、読み込みません。"
  }
}
