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
      "対応していない URL です。https または SSH の URL を入力してください。",
      "Unsupported URL. Enter an https or SSH URL."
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
    .harnessPluginErrNotMarketplace: (
      "マーケットプレイスではないリポジトリでは、プラグイン名を指定できません。",
      "Plugin names can be given only for a marketplace repository."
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
  ]
}
