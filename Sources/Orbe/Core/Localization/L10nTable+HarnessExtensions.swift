import Foundation

/// 設定パレット「リポジトリの信頼」「プラグイン」「ローカル単発」サブパレットと root 要約の日英辞書。
extension L10n {
  static let harnessExtensionsTable: [L10nKey: (ja: String, en: String)] =
    commonTable.merging(repositoryTrustTable) { a, _ in a }.merging(pluginsTable) { a, _ in a }
    .merging(standaloneTable) { a, _ in a }

  private static let commonTable: [L10nKey: (ja: String, en: String)] = [
    .settingsHarnessRepoTrustLabel: ("リポジトリの信頼", "Repository Trust"),
    .settingsHarnessPluginsLabel: ("プラグイン", "Plugins"),
    .settingsHarnessExtDbUnavailable: ("DB 利用不可", "DB unavailable"),
    .settingsHarnessExtTargetUnresolved: ("対象未解決", "Target unresolved"),
    .settingsHarnessExtTrusted: ("信頼済み", "Trusted"),
    .settingsHarnessExtUntrusted: ("未信頼", "Untrusted"),
    .settingsHarnessExtNeedsReview: ("要確認", "Needs review"),
    .settingsHarnessExtCountPlugins: ("プラグイン %lld", "Plugins %lld"),
    .settingsHarnessExtCountStandalone: ("単発 %lld", "Standalone %lld"),
    .settingsHarnessExtCountSkills: ("スキル %lld", "Skills %lld"),
    .settingsHarnessExtCountRoles: ("役割 %lld", "Roles %lld"),
    .settingsHarnessExtCountMcp: ("MCP サーバー %lld", "MCP servers %lld"),
    .settingsHarnessExtCountHooks: ("フック %lld", "Hooks %lld"),
    .settingsHarnessExtCountDiagnostics: ("診断 %lld", "Diagnostics %lld"),
    .settingsHarnessPluginsCountOne: ("%lld 件", "%lld plugin"),
    .settingsHarnessPluginsCountOther: ("%lld 件", "%lld plugins"),
    .settingsHarnessExtHiddenWarn: (
      "不可視文字または偽装に使われる文字が含まれるため、該当箇所を \\u{XXXX} 形式で表示しています。"
        + "原文を確認してください。",
      "Contains invisible or spoofing characters, shown as \\u{XXXX}. Review the original text."
    ),
    .settingsHarnessExtOmitted: ("ほか %lld 件を省略", "%lld more omitted"),
    .settingsHarnessExtShowBody: ("本文を表示", "Show body"),
    .settingsHarnessExtHideBody: ("本文を隠す", "Hide body"),
    .settingsHarnessExtShowInstructions: ("指示を表示", "Show instructions"),
    .settingsHarnessExtHideInstructions: ("指示を隠す", "Hide instructions"),
    .settingsHarnessExtInvalidBadge: ("異常", "Invalid"),
    .settingsHarnessExtCollisionBadge: ("衝突中", "Collision"),
    .settingsHarnessExtReplacesUser: ("ユーザー層を置換", "Replaces user layer"),
    .settingsHarnessExtPackageUnreadable: (
      "定義エラーのため同梱要素を読み込めませんでした。診断を確認してください。",
      "Bundled items could not be loaded because of a definition error. Check the diagnostics."
    ),
    .settingsHarnessExtPackageEmpty: ("同梱要素はありません。", "No bundled items."),
    .settingsHarnessExtPackageIncomplete: (
      "読み込み上限の超過または読み込み失敗により、同梱要素の一部を読み込めていません。",
      "Some bundled items could not be loaded because a read limit was exceeded or reading failed."
    ),
    .settingsHarnessExtEnv: ("環境変数", "Environment"),
    .settingsHarnessExtHeaders: ("ヘッダー", "Headers"),
    .settingsHarnessExtDiagnosticLine: ("%lld 行目", "line %lld"),
    .settingsHarnessExtMetaDisplayName: ("表示名", "Display name"),
    .settingsHarnessExtMetaVersion: ("バージョン", "Version"),
    .settingsHarnessExtMetaDescription: ("説明", "Description"),
    .settingsHarnessExtMetaAuthor: ("作成者", "Author"),
    .settingsHarnessExtMetaHomepage: ("ホームページ", "Homepage"),
    .settingsHarnessExtMetaRepository: ("リポジトリ", "Repository"),
    .settingsHarnessExtMetaLicense: ("ライセンス", "License"),
    .settingsHarnessExtMetaPrivacyPolicy: ("プライバシーポリシー", "Privacy policy"),
    .settingsHarnessExtMetaTerms: ("利用規約", "Terms of service"),
    .settingsHarnessExtMetaKeywords: ("キーワード", "Keywords"),
    .settingsHarnessExtSecDiagnostics: ("診断", "Diagnostics"),
    .settingsHarnessRolePriorityCrumb: ("‹ %@", "‹ %@"),
    .settingsHarnessRolePriorityCaption: (
      "未設定または空のときは全体の既定優先順を継承します。"
        + "設定時はこの候補だけで評価し、全体の既定優先順へは退避しません。",
      "When unset or empty, the global default priority is inherited. When set, only these "
        + "candidates are evaluated, with no fallback to the global default."
    ),
  ]

  private static let repositoryTrustTable: [L10nKey: (ja: String, en: String)] = [
    .settingsHarnessRepoTrustBreadcrumb: ("‹ リポジトリの信頼", "‹ Repository Trust"),
    .settingsHarnessRepoTrustScopeGit: (
      "git リポジトリ（全 worktree 共有）", "Git repository (shared by all worktrees)"
    ),
    .settingsHarnessRepoTrustScopeFolder: ("フォルダ（このフォルダのみ）", "Folder (this folder only)"),
    .settingsHarnessRepoTrustTrustedAt: ("信頼日時: %@", "Trusted at: %@"),
    .settingsHarnessRepoTrustWarnRepo: (
      "このリポジトリを信頼すると、.orbe/ 配下のフック（Orbe の子プロセスとして Orbe と同じ権限で実行）、"
        + "MCP サーバー（CLI アダプタが起動）、およびそれらから呼ぶスクリプトの実行を許可します。"
        + "これらは承認ポリシーと CLI のサンドボックスでは止まりません。"
        + "この信頼は他の worktree と今後チェックアウトするブランチ・PR の .orbe/ にも適用されますが、"
        + "この画面に表示されるのは現在の worktree の内容だけです。"
        + "信頼は .orbe/ 配下の編集では失効しないため、内容を確認してから信頼してください。",
      "Trusting this repository allows hooks under .orbe/ (run as Orbe child processes with "
        + "Orbe's permissions), MCP servers (started by the CLI adapter), and the scripts they "
        + "call to run. Approval policies and CLI sandboxes do not stop them. This trust also "
        + "applies to .orbe/ in other worktrees and in branches and PRs checked out later, but "
        + "this screen shows only the current worktree. Trust does not expire when files under "
        + ".orbe/ are edited, so review the contents before trusting."
    ),
    .settingsHarnessRepoTrustWarnFolder: (
      "このフォルダを信頼すると、.orbe/ 配下のフック（Orbe の子プロセスとして Orbe と同じ権限で実行）、"
        + "MCP サーバー（CLI アダプタが起動）、およびそれらから呼ぶスクリプトの実行を許可します。"
        + "これらは承認ポリシーと CLI のサンドボックスでは止まりません。"
        + "信頼は .orbe/ 配下の編集では失効しないため、内容を確認してから信頼してください。",
      "Trusting this folder allows hooks under .orbe/ (run as Orbe child processes with "
        + "Orbe's permissions), MCP servers (started by the CLI adapter), and the scripts they "
        + "call to run. Approval policies and CLI sandboxes do not stop them. Trust does not "
        + "expire when files under .orbe/ are edited, so review the contents before trusting."
    ),
    .settingsHarnessRepoTrustTrustedNote: (
      ".orbe/ 配下のフック・MCP サーバー・それらから呼ぶスクリプトは、承認ポリシーと CLI のサンドボックスの外で"
        + "実行されます。編集では信頼が失効しないため、止めるには信頼を取り消すか、プラグインを無効化してください。"
        + "フックは次の発火から止まりますが、接続中の会話の MCP サーバーは、その会話が接続し直す"
        + "（会話を閉じる・CLI を切り替える・再接続する）まで動き続けます。",
      "Hooks, MCP servers, and the scripts they call under .orbe/ run outside approval policies "
        + "and CLI sandboxes. Editing does not revoke trust; to stop them, revoke trust or "
        + "disable the plugin. Hooks stop from their next run, but MCP servers of a connected "
        + "conversation keep running until that conversation reconnects (closing the "
        + "conversation, switching the CLI, or reconnecting)."
    ),
    .settingsHarnessRepoTrustTruncatedWarn: (
      "表示上限を超えた部分を省略しています。省略した部分を含め、.orbe/ 全体が信頼の対象になります。",
      "Content beyond the display limit is omitted. Trust applies to everything under .orbe/, "
        + "including the omitted parts."
    ),
    .settingsHarnessRepoTrustIncompleteWarn: (
      "読み込み上限の超過または読み込み失敗により、一部の定義を表示できていません。"
        + "表示されていない定義も信頼の対象になります。",
      "Some definitions are not shown because a read limit was exceeded or reading failed. "
        + "Trust also applies to definitions that are not shown."
    ),
    .settingsHarnessRepoTrustUnresolvedBody: (
      "対象のリポジトリまたはフォルダを解決できないため、信頼を設定できません。",
      "The target repository or folder cannot be resolved, so trust cannot be set."
    ),
    .settingsHarnessRepoTrustActionRepo: (
      "このリポジトリを信頼して有効化", "Trust and Enable This Repository"
    ),
    .settingsHarnessRepoTrustActionFolder: ("このフォルダを信頼して有効化", "Trust and Enable This Folder"),
    .settingsHarnessRepoTrustActionRevoke: ("信頼を取り消す", "Revoke Trust"),
    .settingsHarnessRepoTrustSummaryTitle: (".orbe/ の構成", "Contents of .orbe/"),
    .settingsHarnessRepoTrustEmpty: (
      ".orbe/ に定義はありません。", "There are no definitions under .orbe/."
    ),
    .settingsHarnessRepoTrustSecPlugins: ("プラグイン（.orbe/plugins/）", "Plugins (.orbe/plugins/)"),
    .settingsHarnessRepoTrustSecStandalone: ("単発の定義（.orbe/ 直下）", "Standalone Definitions (.orbe/)"),
    .settingsHarnessRepoTrustSecDiagnostics: ("読み込みの診断", "Load Diagnostics"),
    .settingsHarnessRepoTrustHintTrust: (
      "↵ 信頼して有効化   ←/esc 戻る", "↵ Trust & Enable   ←/esc Back"
    ),
    .settingsHarnessRepoTrustHintRevoke: ("⌫ 信頼を取り消す   ←/esc 戻る", "⌫ Revoke Trust   ←/esc Back"),
    .settingsHarnessRepoTrustHintBack: ("←/esc 戻る", "←/esc Back"),
  ]

  private static let pluginsTable: [L10nKey: (ja: String, en: String)] = [
    .settingsHarnessPluginsBreadcrumb: ("‹ プラグイン", "‹ Plugins"),
    .settingsHarnessPluginsPlaceholder: ("プラグインを絞り込み", "Filter plugins"),
    .settingsHarnessPluginsListHint: ("↵ 詳細   ←/esc 戻る", "↵ Details   ←/esc Back"),
    .settingsHarnessPluginsUntrustedGuide: (
      "未信頼リポジトリのプラグイン %lld 件 · 確認して信頼",
      "Untrusted repository plugins: %lld · Review and trust"
    ),
    .settingsHarnessPluginsCollisionNote: (
      "MCP サーバー名の衝突 %lld 件（衝突した定義は接続しません）",
      "MCP server name collisions: %lld (colliding definitions are not connected)"
    ),
    .settingsHarnessPluginsLayerDiagNote: (
      "プラグイン一覧の読み込みの診断 %lld 件", "Plugin list load diagnostics: %lld"
    ),
    .settingsHarnessPluginsEmpty: ("プラグインが見つかりません", "No plugins found"),
    .settingsHarnessPluginsNoMatch: ("一致するプラグインがありません", "No matching plugins"),
    .settingsHarnessPluginsLayerRepoReplacing: (
      "リポジトリ（ユーザー層を置換）", "Repository (replaces user)"
    ),
    .settingsHarnessPluginsLayerRepo: ("リポジトリ", "Repository"),
    .settingsHarnessPluginsLayerUser: ("ユーザー", "User"),
    .settingsHarnessPluginsLayerUserCandidate: (
      "ユーザー · 未信頼候補あり", "User · untrusted candidate"
    ),
    .settingsHarnessPluginsStatusEnabled: ("有効", "Enabled"),
    .settingsHarnessPluginsStatusDisabled: ("無効", "Disabled"),
    .settingsHarnessPluginsStatusDisabledWs: ("無効（この WS）", "Disabled (this WS)"),
    .settingsHarnessPluginDetailBreadcrumb: ("‹ プラグイン › %@", "‹ Plugins › %@"),
    .settingsHarnessPluginDetailUntrustedRepo: (
      "このプラグインは未信頼のリポジトリにあります — 確認して信頼",
      "This plugin is in an untrusted repository — review and trust"
    ),
    .settingsHarnessPluginDetailCandidate: (
      "未信頼のリポジトリに同名のプラグインがあります — 確認して信頼",
      "An untrusted repository has a plugin with the same name — review and trust"
    ),
    .settingsHarnessPluginDetailSecEnablement: ("有効設定", "Enablement"),
    .settingsHarnessPluginDetailSecRoles: ("役割（モデル優先順）", "Roles (Model Priority)"),
    .settingsHarnessPluginDetailWorkspace: ("この workspace（%@）", "This workspace (%@)"),
    .settingsHarnessPluginDetailWsEffective: ("（この WS では %@）", "(%@ in this WS)"),
    .settingsHarnessPluginDetailRolesHidden: (
      "無効化されているため、役割を優先順の編集対象に表示しません。",
      "Roles are not shown for priority editing because this plugin is disabled."
    ),
    .settingsHarnessPluginDetailInstructions: ("指示あり", "Has instructions"),
    .settingsHarnessPluginDetailHint: (
      "↵ 切替・編集   ⌫ 継承に戻す   ←/esc 戻る", "↵ Toggle/Edit   ⌫ Revert to inherited   ←/esc Back"
    ),
    .settingsHarnessPluginDetailHintBack: ("←/esc 戻る", "←/esc Back"),
    .settingsHarnessPluginInfoTitle: ("プラグイン情報", "Plugin"),
    .settingsHarnessPluginInfoLocation: ("配置", "Location"),
    .settingsHarnessPluginInfoLayer: ("層", "Layer"),
    .settingsHarnessPluginInfoReplacedUser: ("置換したユーザー層: %@", "Replaced user layer: %@"),
    .settingsHarnessPluginInfoCandidate: (
      "未信頼の置換候補: %@（内容と診断はリポジトリの信頼で確認できます）",
      "Untrusted replacement candidate: %@ (review its contents and diagnostics in Repository Trust)"
    ),
    .settingsHarnessPluginInfoBundledTitle: ("同梱要素", "Bundled Items"),
  ]

  private static let standaloneTable: [L10nKey: (ja: String, en: String)] = [
    .settingsHarnessStandaloneLabel: ("ローカル単発", "Local Standalone"),
    .settingsHarnessStandaloneCountOne: ("%lld 件", "%lld item"),
    .settingsHarnessStandaloneCountOther: ("%lld 件", "%lld items"),
    .settingsHarnessStandaloneBreadcrumb: ("‹ ローカル単発", "‹ Local Standalone"),
    .settingsHarnessStandaloneHint: ("↵ 確認・編集   ←/esc 戻る", "↵ Review/Edit   ←/esc Back"),
    .settingsHarnessStandaloneHintBack: ("←/esc 戻る", "←/esc Back"),
    .settingsHarnessStandaloneUntrustedGuide: (
      "未信頼リポジトリの単発定義（%lld 件）— 確認して信頼",
      "Untrusted repository standalone definitions (%lld) — review and trust"
    ),
    .settingsHarnessStandaloneUntrustedReview: (
      "未信頼リポジトリの単発定義（要確認）— 確認して信頼",
      "Untrusted repository standalone definitions (needs review) — review and trust"
    ),
    .settingsHarnessStandaloneSecRoles: ("役割（モデル優先順）", "Roles (Model Priority)"),
    .settingsHarnessStandaloneNoRoles: (
      "有効な単発役割はありません（未信頼または定義エラーのため優先順を編集できません）。",
      "No active standalone roles (untrusted or invalid roles cannot have their priority edited)."
    ),
    .settingsHarnessStandaloneUser: ("ユーザー", "User"),
    .settingsHarnessStandaloneRepo: ("リポジトリ", "Repository"),
    .settingsHarnessStandaloneRepoOverriding: (
      "リポジトリ（ユーザー層を上書き）", "Repository (overrides user)"
    ),
    .settingsHarnessStandaloneUserCandidate: (
      "ユーザー · 未信頼候補あり", "User · untrusted candidate"
    ),
    .settingsHarnessStandaloneInstructions: ("指示あり", "Has instructions"),
    .settingsHarnessStandaloneBadgeOverriding: ("リポジトリ（上書き中）", "Repository (overriding)"),
    .settingsHarnessStandaloneBadgeOverridden: (
      "ユーザー（上書きにより無効）", "User (inactive, overridden)"
    ),
    .settingsHarnessStandaloneBadgeUntrusted: (
      "リポジトリ · 未信頼のため無効", "Repository · inactive (untrusted)"
    ),
    .settingsHarnessStandaloneBadgeCandidate: ("未信頼候補あり", "Untrusted candidate"),
    .settingsHarnessStandaloneLayoutTitle: ("配置と構成", "Location and Contents"),
    .settingsHarnessStandaloneUserLayer: ("ユーザー層", "User layer"),
    .settingsHarnessStandaloneRepoLayer: ("リポジトリ層", "Repository layer"),
    .settingsHarnessStandaloneDefsTitle: ("単発の定義", "Standalone Definitions"),
    .settingsHarnessStandaloneEmpty: (
      "ユーザー層・リポジトリ層ともに単発の定義はありません。",
      "There are no standalone definitions in the user or repository layer."
    ),
    .settingsHarnessStandaloneIncomplete: (
      "読み込み上限の超過または読み込み失敗により、単発定義の一部を読み込めていません。",
      "Some standalone definitions could not be loaded because a read limit was exceeded or "
        + "reading failed."
    ),
    .settingsHarnessStandaloneTruncatedWarn: (
      "表示上限を超えた部分を省略しています。", "Content beyond the display limit is omitted."
    ),
    .settingsHarnessStandaloneHooksNote: (
      "フックは上書きされず、ユーザー層 → 信頼済みリポジトリ層の順で合算実行されます。",
      "Hooks are not overridden; user layer hooks run first, then trusted repository layer hooks."
    ),
  ]
}
