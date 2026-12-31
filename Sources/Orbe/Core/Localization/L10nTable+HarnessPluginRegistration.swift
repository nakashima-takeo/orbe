import Foundation

extension L10n {
  static let pluginRegistrationTable: [L10nKey: (ja: String, en: String)] = [
    .harnessPluginErrUnavailable: (
      "別プロセスの Orbe が同じデータ領域を使用中、またはデータベースを利用できないため、プラグインを登録・更新・解除できません。",
      "Cannot register, update, or unregister plugins while another Orbe instance "
        + "uses this state directory or the databases are unavailable."
    ),
    .harnessPluginErrCancelled: ("操作はキャンセルされました。", "Operation was cancelled."),
    .harnessPluginErrUnsupportedURL: (
      "対応していない指定です。owner/repo か、リポジトリの https または SSH の URL を入力してください。",
      "Unsupported input. Enter owner/repo, or the repository's https or SSH URL."
    ),
    .harnessPluginErrRepository: (
      "リポジトリが見つからないか、アクセス権がありません。",
      "The repository was not found, or you do not have access."
    ),
    .harnessPluginErrRef: (
      "ブランチまたはタグが見つかりません: %@", "Branch or tag not found: %@"
    ),
    .harnessPluginErrNoPlugin: ("プラグインが見つかりません。", "No plugin found."),
    .harnessPluginErrMarketplaceFolder: (
      "マーケットプレイスのフォルダです。中のプラグインのフォルダを選択してください。",
      "This is a marketplace folder. Choose a plugin folder inside it."
    ),
    .harnessPluginErrInvalidMarketplace: (
      "マーケットプレイスの定義を読み込めません: %@", "The marketplace definition cannot be read: %@"
    ),
    .harnessPluginErrSinglePlugin: (
      "1 つのプラグインとして登録するリポジトリでは、プラグイン名を指定できません。",
      "Plugin names cannot be given for a repository registered as a single plugin."
    ),
    .harnessPluginErrItemNotFound: (
      "マーケットプレイスに「%@」がありません。", "The marketplace has no \"%@\"."
    ),
    .harnessPluginErrAlreadyRegistered: (
      "「%@」として登録済みです。", "Already registered as \"%@\"."
    ),
    .harnessPluginErrInvalidPlugin: ("プラグインが不正です: %@", "Invalid plugin: %@"),
    .harnessPluginErrRegistrationChanged: (
      "「%@」の登録が変更されたため、更新を中止しました。",
      "The update was stopped because the registration of \"%@\" changed."
    ),
    .harnessPluginErrNotRegistered: ("「%@」は登録されていません。", "\"%@\" is not registered."),
    .harnessPluginErrNotUpdatable: (
      "「%@」はローカルフォルダの登録のため、更新の対象ではありません。",
      "\"%@\" is registered from a local folder and has no updates."
    ),
    .harnessPluginErrStorage: (
      "プラグインのフォルダを操作できません: %@", "Plugin folders cannot be changed: %@"
    ),
    .harnessPluginItemOtherSource: ("別の取得元: %@", "Other source: %@"),
    .harnessPluginItemFolderMissing: ("フォルダなし", "Folder not found"),
    .harnessPluginItemRegistered: ("登録済み", "Registered"),
    .settingsHarnessPluginsRegister: ("+ プラグインを登録", "+ Register plugin"),
    .settingsHarnessPluginRegisterBreadcrumb: ("‹ プラグイン › 登録", "‹ Plugins › Register"),
    .settingsHarnessPluginRegisterPlaceholder: (
      "owner/repo または GitHub の URL", "owner/repo or GitHub URL"
    ),
    .settingsHarnessPluginRegisterHint: ("↵ 実行   esc 戻る", "↵ Run   esc Back"),
    .settingsHarnessPluginRegisterHintBusy: (
      "↵ キャンセル   esc 戻る", "↵ Cancel   esc Back"
    ),
    .settingsHarnessPluginRegisterRemote: ("GitHub から登録", "Register from GitHub"),
    .settingsHarnessPluginRegisterLocal: ("ローカルフォルダを選択…", "Choose local folder…"),
    .settingsHarnessPluginRegisterSelected: ("%lld 件を登録", "Register %lld"),
    .settingsHarnessPluginSelectionHint: (
      "↵ 切替/登録   ←/esc 戻る", "↵ Toggle/Register   ←/esc Back"
    ),
    .settingsHarnessPluginSelectionHintBusy: (
      "↵ キャンセル   ←/esc 戻る", "↵ Cancel   ←/esc Back"
    ),
    .settingsHarnessPluginFetching: ("取得中…", "Fetching…"),
    .settingsHarnessPluginVerifying: ("検証中…", "Verifying…"),
    .settingsHarnessPluginAutoUpdate: ("自動更新", "Auto-update"),
    .settingsHarnessPluginAutoUpdateNote: (
      "更新されたフックと MCP サーバーも、確認なしで動きます。",
      "Updated hooks and MCP servers also run without confirmation."
    ),
    .settingsHarnessPluginUpdateFailed: ("更新の失敗: %@", "Update failed: %@"),
    .settingsHarnessPluginDetailSecSource: ("取得元", "Source"),
    .settingsHarnessPluginUpdate: ("更新", "Update"),
    .settingsHarnessPluginUpToDate: ("最新（%@）", "Up to date (%@)"),
    .settingsHarnessPluginUpdatedTo: ("%@ に更新", "Updated to %@"),
    .settingsHarnessPluginUnregister: ("登録を解除", "Unregister"),
    .settingsHarnessPluginUnregisterLocalNote: (
      "元のフォルダは残ります。", "The original folder is kept."
    ),
  ]
}
