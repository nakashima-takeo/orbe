import Foundation

/// ACP アダプタエラー全 34 種と回復案内の日英辞書。
extension L10n {
  static let harnessAdapterErrorsTable: [L10nKey: (ja: String, en: String)] = [
    .harnessAdapterErrStateDir: (
      "状態ディレクトリの場所を解決できません。", "Unable to resolve the state directory."
    ),
    .harnessAdapterErrMutationUnavail: (
      "別プロセスの Orbe が同じデータ領域を使用中、またはデータベースを利用できないため、ACP アダプタを導入・更新・削除できません。",
      "Cannot install, update, or remove ACP adapters while another Orbe instance "
        + "uses this state directory or the databases are unavailable."
    ),
    .harnessAdapterErrTestBlocked: (
      "テスト環境では外部ネットワーク通信およびパッケージ導入が遮断されています。",
      "External network access and package installation are blocked in tests."
    ),
    .harnessAdapterErrCancelled: ("操作はキャンセルされました。", "Operation was cancelled."),
    .harnessAdapterErrInProgress: (
      "%@ のアダプタ操作が進行中です。", "An adapter operation for %@ is already in progress."
    ),
    .harnessAdapterErrInvalidCmd: (
      "%@ のカスタムアダプタコマンド構文が不正です: %@", "Invalid custom adapter command syntax for %@: %@"
    ),
    .harnessAdapterErrUnsafePath: (
      "管理導入先のパスが安全ではありません: %@", "Managed adapter directory path is unsafe: %@"
    ),
    .harnessAdapterErrCorrupt: (
      "%@ の管理導入済みアダプタが破損しています: %@", "Managed adapter for %@ is corrupt: %@"
    ),
    .harnessAdapterErrMissingNode: (
      "%@ の管理導入済みアダプタ起動に必要な node が PATH に見つかりません。",
      "Required node runtime for the managed %@ adapter was not found on PATH."
    ),
    .harnessAdapterErrMissingTools: (
      "npx 配布アダプタの導入に必要なツールが見つかりません: %@",
      "Required tools for npx adapter installation are missing: %@"
    ),
    .harnessAdapterErrNoneInstalled: (
      "利用可能な ACP アダプタが見つかりません。", "No available ACP adapter was found."
    ),
    .harnessAdapterErrNotInstalled: (
      "%@ の ACP アダプタが見つかりません。", "ACP adapter for %@ was not found."
    ),
    .harnessAdapterErrAlreadyUpToDate: (
      "%@ は最新版（v%@）が導入済みです。", "%@ is already up to date (v%@)."
    ),
    .harnessAdapterErrDowngrade: (
      "%@ は導入済み版（v%@）より古い版（v%@）へ更新できません。",
      "Cannot downgrade %@ from v%@ to older v%@."
    ),
    .harnessAdapterErrPlatform: ("非対応のプラットフォームです: %@", "Unsupported platform: %@"),
    .harnessAdapterErrDist: (
      "%@ に対応する配布形式がありません。", "No supported distribution is available for %@."
    ),
    .harnessAdapterErrDistSwitch: (
      "%@ は binary 配布から npx 配布へ自動切替できません。",
      "%@ cannot automatically switch from binary to npx distribution."
    ),
    .harnessAdapterErrDupRegistry: (
      "公式 Registry に対象エントリが重複しています: %@", "Duplicate entry in Official Registry: %@"
    ),
    .harnessAdapterErrMissingRegistry: (
      "公式 Registry に対象エントリが見つかりません: %@", "Entry not found in Official Registry: %@"
    ),
    .harnessAdapterErrBadRegistry: (
      "公式 Registry の形式が不正です: %@", "Invalid Official Registry format: %@"
    ),
    .harnessAdapterErrInsecureURL: (
      "HTTPS 以外の URL または資格情報付き URL は許可されていません: %@",
      "Non-HTTPS URLs or URLs containing credentials are not allowed: %@"
    ),
    .harnessAdapterErrRedirects: (
      "HTTP リダイレクト回数が上限（%lld）を超えました。", "Exceeded maximum HTTP redirects (%lld)."
    ),
    .harnessAdapterErrHTTP: (
      "HTTP 応答エラーが発生しました（ステータス %lld）。", "HTTP error response (status %lld)."
    ),
    .harnessAdapterErrTooLarge: (
      "応答サイズが上限（%@）を超えました。", "Response size exceeded the limit (%@)."
    ),
    .harnessAdapterErrNetwork: ("ネットワーク通信に失敗しました: %@", "Network request failed: %@"),
    .harnessAdapterErrChecksum: (
      "SHA-256 チェックサムが一致しません（期待: %@、実際: %@）。",
      "SHA-256 checksum mismatch (expected: %@, actual: %@)."
    ),
    .harnessAdapterErrBadChecksum: (
      "SHA-256 チェックサムの指定が不正です: %@", "Invalid SHA-256 checksum specification: %@"
    ),
    .harnessAdapterErrBadArchive: ("アーカイブの検証に失敗しました: %@", "Archive verification failed: %@"),
    .harnessAdapterErrBadRelPath: ("相対パスが不正です: %@", "Invalid relative path: %@"),
    .harnessAdapterErrBadEnv: ("環境変数の指定が不正です: %@", "Invalid environment variable: %@"),
    .harnessAdapterErrBadPkgSpec: ("npm パッケージ指定が不正です: %@", "Invalid npm package spec: %@"),
    .harnessAdapterErrNpmFailed: (
      "npm パッケージの導入に失敗しました: %@", "Failed to install npm package: %@"
    ),
    .harnessAdapterErrBadInstalledPkg: (
      "導入済み npm パッケージの検証に失敗しました: %@", "Failed to verify installed npm package: %@"
    ),
    .harnessAdapterErrIO: ("ファイル操作に失敗しました: %@", "File operation failed: %@"),

    // MARK: 回復案内
    .harnessAdapterRecDistSwitch: (
      "binary 配布から npx 配布への自動更新には対応していません。一度管理導入を削除してから再導入するか、手動導入・カスタムコマンドを利用してください。",
      "Automatic updates from binary to npx are not supported. "
        + "Remove the managed adapter and reinstall, or use manual installation / a custom command."
    ),
    .harnessAdapterRecDowngrade: (
      "導入済み版より古い版へは更新できません。必要な場合は一度管理導入を削除してから再導入してください。",
      "Updates to an older version are not allowed. Remove the managed adapter first if you need to reinstall."
    ),
    .harnessAdapterRecNodeRuntime: (
      "Node.js（node）を PATH へ導入するか、カスタムコマンドで別の実行経路を指定してください。",
      "Install Node.js (node) on PATH or configure a custom command."
    ),
    .harnessAdapterRecNodeTools: (
      "Node.js（node・npm）を PATH へ導入するか、手動導入・カスタムコマンドを利用してください。",
      "Install Node.js (node and npm) on PATH, or use manual installation / a custom command."
    ),
    .harnessAdapterRecCorrupt: (
      "「再導入して修復」または「管理導入を削除」を実行してください。",
      "Run Reinstall to repair or Remove managed adapter."
    ),
    .harnessAdapterRecUnsafePath: (
      "管理導入を削除して修復を試すか、保存先ディレクトリの配置・シンボリックリンクを手動で確認してください。",
      "Try removing the managed adapter, or inspect the managed directory layout and symlinks manually."
    ),
    .harnessAdapterRecInvalidCmd: (
      "「カスタムコマンドを編集」から構文を修正するか、設定を解除してください。",
      "Fix the syntax in Edit custom command, or clear the custom command."
    ),
    .harnessAdapterRecPlatform: (
      "管理導入は Apple Silicon（darwin-aarch64）向け配布がある場合のみ対応しています。手動導入またはカスタムコマンドを利用してください。",
      "Managed installs require Apple Silicon (darwin-aarch64) with a matching distribution. "
        + "Use manual installation or a custom command."
    ),
    .harnessAdapterRecRetryNetwork: (
      "ネットワーク接続とプロキシ設定を確認して再試行するか、手動導入・カスタムコマンドを利用してください。",
      "Check your network or proxy settings and retry, or use manual installation / a custom command."
    ),
    .harnessAdapterRecNpmFailed: (
      "npm の状態・ネットワーク・Node.js 版を確認して再試行するか、手動導入・カスタムコマンドを利用してください。",
      "Check npm, network, and Node.js version and retry, or use manual installation / a custom command."
    ),
    .harnessAdapterRecIO: (
      "保存先ディレクトリの権限や空き容量を確認してから再試行してください。",
      "Check permissions and available disk space for the state directory, then retry."
    ),
    .harnessAdapterRecMutationUnavail: (
      "他の Orbe インスタンスを終了して再起動するか、カスタムコマンド設定または手動導入を利用してください。",
      "Quit other Orbe instances and relaunch, or use a custom command or manual installation."
    ),
  ]
}
