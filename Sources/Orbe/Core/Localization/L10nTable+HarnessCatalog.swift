import Foundation

/// 設定パレットのハーネス スキル・役割カタログ・信頼制御・役割割り当ての日英辞書。
extension L10n {
  static let harnessCatalogSettingsTable: [L10nKey: (ja: String, en: String)] = [
    // MARK: ルート入口・共通
    .settingsHarnessSkillsLabel: ("スキル", "Skills"),
    .settingsHarnessRolesLabel: ("役割", "Roles"),
    .settingsHarnessCatDbUnavailShort: ("DB 利用不可", "DB unavailable"),
    .settingsHarnessCatCountUntrusted: ("未信頼 %lld", "%lld untrusted"),
    .settingsHarnessCatCountInvalid: ("不正 %lld", "%lld invalid"),
    .settingsHarnessCatCountSkipped: ("未読込 %lld", "%lld unread"),
    .settingsHarnessCatPartialUnread: ("一部未読込", "Partially unread"),
    .settingsHarnessCatLayerRepo: ("リポジトリ", "Repository"),
    .settingsHarnessCatLayerUser: ("ユーザー", "User"),
    .settingsHarnessCatStatusActive: ("有効", "Active"),
    .settingsHarnessCatStatusOverriding: ("有効・上書き中", "Active · Overriding"),
    .settingsHarnessCatStatusUntrusted: ("未信頼", "Untrusted"),
    .settingsHarnessCatStatusChanged: ("変更あり", "Changed"),
    .settingsHarnessCatStatusUnreadable: ("読込不能", "Unreadable"),
    .settingsHarnessCatStatusInvalid: ("不正", "Invalid"),
    .settingsHarnessCatStatusOverridden: ("上書きされ", "Overridden"),
    .settingsHarnessCatStatusAbsent: ("信頼記録のみ（不在）", "Trust record only (missing)"),
    .settingsHarnessCatNoteCandidate: ("上書き候補", "Override candidate"),
    .settingsHarnessCatNoteProtected: ("保護中", "Protected"),
    .settingsHarnessCatAbsentSection: (
      "信頼記録のみ（ファイル不在）", "Trust records only (files missing)"
    ),
    .settingsHarnessCatTargetUnresolved: (
      "対象リポジトリを解決できないため、ユーザー層のみ表示しています。",
      "Target repository could not be resolved; showing user layer only."
    ),
    .settingsHarnessCatDigestUnavail: (
      "現在の構成から SHA-256 を算出できないため照合できません（改変されたとは限りません）。",
      "SHA-256 could not be calculated from the current files and cannot be verified "
        + "(this does not necessarily mean tampering)."
    ),
    .settingsHarnessCatDiagTitle: ("診断", "Diagnostics"),
    .settingsHarnessCatPreviewTitle: (
      "本文プレビュー（frontmatter 除去後）", "Body preview (without frontmatter)"
    ),
    .settingsHarnessCatHiddenWarn: (
      "不可視文字または制御文字が含まれるため、\\u{XXXX} 形式で可視表示しています。原文全体を確認してください。",
      "Contains invisible or control characters, shown as \\u{XXXX}. "
        + "Review the full text carefully."
    ),
    .settingsHarnessCatDescTruncWarn: (
      "説明文は先頭 1,024 文字のみを表示しています。システムプロンプトへ反映される内容と原文を確認してください。",
      "Showing only the first 1,024 characters of the description. "
        + "Review the effective prompt text and raw text."
    ),
    .settingsHarnessCatEffectiveDescTitle: (
      "システムプロンプトへ反映される説明", "Effective description in system prompt"
    ),
    .settingsHarnessCatCopyRawDesc: ("説明の原文をコピー", "Copy raw description"),
    .settingsHarnessCatEffectiveDescEmpty: (
      "（空：システムプロンプトには含まれません）", "(Empty: omitted from system prompt)"
    ),
    .settingsHarnessCatDescExpandRaw: ("原文プレビューを展開", "Expand raw description"),
    .settingsHarnessCatDescCollapseRaw: ("原文プレビューを折りたたむ", "Collapse raw description"),
    .settingsHarnessCatTruncatedWarn: (
      "先頭 32,768 文字のみを表示しています。未表示の後半を含む全文が対象になります。",
      "Showing only the first 32,768 characters. "
        + "The full text including trailing content applies."
    ),
    .settingsHarnessCatEmptyBody: ("本文が空です。", "Body is empty."),
    .settingsHarnessCatMoreItems: ("他 %lld 件", "+%lld more"),

    // MARK: スキル
    .settingsHarnessSkillBreadcrumb: ("‹ スキル", "‹ Skills"),
    .settingsHarnessSkillDetailCrumb: ("‹ スキル › /%@", "‹ Skills › /%@"),
    .settingsHarnessSkillListHint: ("↵/→ 詳細を確認   ←/esc 戻る", "↵/→ View details   ←/esc Back"),
    .settingsHarnessSkillDbUnavail: (
      "設定データベースを利用できないため、リポジトリスキルは無効化され信頼操作は停止しています。",
      "Settings database is unavailable; repository skills are disabled "
        + "and trust actions are paused."
    ),
    .settingsHarnessSkillSkippedOne: (
      "サイズ上限（64 MiB）により未読込の未信頼リポジトリスキルが %lld 件あります（%@）。",
      "%lld untrusted repository skill was skipped due to the 64 MiB limit (%@)."
    ),
    .settingsHarnessSkillSkippedOther: (
      "サイズ上限（64 MiB）により未読込の未信頼リポジトリスキルが %lld 件あります（%@）。",
      "%lld untrusted repository skills were skipped due to the 64 MiB limit (%@)."
    ),
    .settingsHarnessSkillIncomplete: (
      "スキル一覧の読み込みが一部不完全です。権限やファイル構造を確認してください。",
      "Skill catalog loading is partially incomplete. Check permissions and file structure."
    ),
    .settingsHarnessSkillEmpty: (
      "スキルがありません（%@ または .orbe/skills/ に配置してください）。",
      "No skills found (place skills in %@ or .orbe/skills/)."
    ),
    .settingsHarnessSkillDigestLabel: (
      "SHA-256（ディレクトリ全体マニフェスト）", "SHA-256 (directory manifest)"
    ),
    .settingsHarnessSkillDigestNote: (
      "SKILL.md およびディレクトリ配下の付属ファイルを 1 バイトでも変更すると再び未信頼に戻ります。",
      "Changing even 1 byte in SKILL.md or any bundled file in this directory reverts trust."
    ),
    .settingsHarnessSkillOverrideWarn: (
      "信頼して有効化すると、同名のユーザー層スキルを上書きします。",
      "Trusting and enabling this skill will override the user-layer skill of the same name."
    ),
    .settingsHarnessSkillOverridden: (
      "有効なリポジトリスキルにより上書きされているため、現在は実行対象外です。",
      "Currently inactive because an active repository skill overrides it."
    ),
    .settingsHarnessSkillAbsentNote: (
      "このリポジトリに該当スキルは見つかりませんが、過去の信頼記録が残っています。",
      "This skill is missing in the repository, but a previous trust record remains."
    ),
    .settingsHarnessSkillActionInsert: ("入力欄へ挿入", "Insert into Composer"),
    .settingsHarnessSkillHintInsert: (
      "↵ 入力欄へ挿入   ←/esc 一覧へ戻る", "↵ Insert   ←/esc Back to list"
    ),
    .settingsHarnessSkillHintInsertRev: (
      "↵ 入力欄へ挿入   ⌫ 信頼を取り消す   ←/esc 一覧へ戻る",
      "↵ Insert   ⌫ Revoke Trust   ←/esc Back to list"
    ),

    // MARK: 役割
    .settingsHarnessRoleBreadcrumb: ("‹ 役割", "‹ Roles"),
    .settingsHarnessRoleDetailCrumb: ("‹ 役割 › %@", "‹ Roles › %@"),
    .settingsHarnessRoleTabCatalog: ("定義・信頼", "Definitions & Trust"),
    .settingsHarnessRoleTabAssign: ("割り当て", "Assignments"),
    .settingsHarnessRoleListHint: (
      "↵/→ 詳細を確認   ⇥ タブ   ←/esc 戻る", "↵/→ View details   ⇥ Tab   ←/esc Back"
    ),
    .settingsHarnessRoleAssignHint: (
      "↵/→ 優先順を編集   ⇥ タブ   ←/esc 戻る", "↵/→ Edit priority   ⇥ Tab   ←/esc Back"
    ),
    .settingsHarnessRoleDbUnavail: (
      "設定データベースを利用できないため、リポジトリ役割は無効化され信頼・割り当て操作は停止しています。",
      "Settings database is unavailable; repository roles are disabled "
        + "and trust or assignment actions are paused."
    ),
    .settingsHarnessRoleSkippedOne: (
      "サイズ上限（16 MiB）により未読込の未信頼リポジトリ役割が %lld 件あります（%@）。",
      "%lld untrusted repository role was skipped due to the 16 MiB limit (%@)."
    ),
    .settingsHarnessRoleSkippedOther: (
      "サイズ上限（16 MiB）により未読込の未信頼リポジトリ役割が %lld 件あります（%@）。",
      "%lld untrusted repository roles were skipped due to the 16 MiB limit (%@)."
    ),
    .settingsHarnessRoleIncomplete: (
      "役割一覧の読み込みが一部不完全です。権限やファイル構造を確認してください。",
      "Role catalog loading is partially incomplete. Check permissions and file structure."
    ),
    .settingsHarnessRoleEmpty: (
      "役割がありません（%@ または .orbe/roles/ に配置してください）。",
      "No roles found (place roles in %@ or .orbe/roles/)."
    ),
    .settingsHarnessRoleAssignEmpty: ("割り当て対象の役割がありません。", "No roles available for assignment."),
    .settingsHarnessRoleAssignIncomp: (
      "カタログの読み込みが一部不完全または対象未解決のため、未表示の役割がある可能性があります。",
      "Catalog loading is incomplete or the target is unresolved; some roles may not be listed."
    ),
    .settingsHarnessRoleSecCatalog: ("現在のカタログの役割", "Roles in Current Catalog"),
    .settingsHarnessRoleSecOutside: (
      "現在のカタログ外の割り当て（他リポジトリ定義・定義不在）", "Saved Assignments Outside Current Catalog"
    ),
    .settingsHarnessRoleSkippedNote: ("サイズ上限により未読込", "Unread (size limit)"),
    .settingsHarnessRoleDigestLabel: ("SHA-256（ファイル生バイト）", "SHA-256 (raw file bytes)"),
    .settingsHarnessRoleDigestNote: (
      "役割ファイルを 1 バイトでも変更すると再び未信頼に戻ります。",
      "Changing even 1 byte in this role file reverts trust."
    ),
    .settingsHarnessRoleOverrideWarn: (
      "信頼して有効化すると、同名のユーザー層役割を上書きします。",
      "Trusting and enabling this role will override the user-layer role of the same name."
    ),
    .settingsHarnessRoleOverridden: (
      "有効なリポジトリ役割により上書きされているため、現在は実行対象外です。",
      "Currently inactive because an active repository role overrides it."
    ),
    .settingsHarnessRoleAbsentNote: (
      "このリポジトリに該当役割は見つかりませんが、過去の信頼記録が残っています。",
      "This role is missing in the repository, but a previous trust record remains."
    ),
    .settingsHarnessRoleRefsTitle: (
      "参照権限（allowed-skills / allowed-roles）", "Permissions (allowed-skills / allowed-roles)"
    ),
    .settingsHarnessRoleRefsSkills: ("許可スキル", "Allowed skills"),
    .settingsHarnessRoleRefsRoles: ("許可役割", "Allowed roles"),
    .settingsHarnessRoleRefsEmpty: (
      "許可スキル・役割の指定なし（子セッションへ Skill / Agent ツールは未公開）",
      "No allowed skills or roles specified (Skill / Agent tools are not exposed to child sessions)"
    ),
    .settingsHarnessRoleRefsUnresolved: (
      "指定されたスキル・役割を解決できません（上の診断を確認してください）。",
      "Declared skills or roles could not be resolved (see diagnostics above)."
    ),
    .settingsHarnessRoleHoldUntrusted: (
      "未信頼のリポジトリ定義のため保留", "Held: untrusted repository definition"
    ),
    .settingsHarnessRoleHoldInvRepo: (
      "不正なリポジトリ定義のため保留", "Held: invalid repository definition"
    ),
    .settingsHarnessRoleHoldInvUser: ("不正なユーザー定義のため保留", "Held: invalid user definition"),
    .settingsHarnessRoleHoldRepoLayer: (
      "リポジトリ層が不完全なため保留", "Held: repository layer incomplete"
    ),
    .settingsHarnessRoleHoldUserLayer: ("ユーザー層が不完全なため保留", "Held: user layer incomplete"),
    .settingsHarnessRoleAssignCard: ("フォールバック優先順", "Fallback Priority"),
    .settingsHarnessRoleAssignDbUnavail: (
      "設定データベースを利用できないため、保存済みの役割の優先順を参照・変更できません。",
      "Settings database is unavailable; saved role priorities cannot be viewed or changed."
    ),
    .settingsHarnessRoleEffective: ("実効", "Effective"),
    .settingsHarnessRoleGlobalLabel: ("グローバル", "Global"),
    .settingsHarnessRoleWsLabel: ("この workspace", "This workspace"),
    .settingsHarnessRoleWsOverride: ("この workspace で上書き", "Overridden in this workspace"),
    .settingsHarnessRoleInheritGlobal: ("グローバルを継承", "Inherit global"),
    .settingsHarnessRoleInheritChain: ("全体順を継承", "Inherit fallback order"),
    .settingsHarnessRolePriorityCrumb: ("‹ 役割 / %@", "‹ Roles / %@"),
    .settingsHarnessRoleActionAssign: ("優先順を編集…", "Edit Priority…"),
    .settingsHarnessRoleHintTrustAssn: (
      "↵ 信頼して有効化   → 優先順   ←/esc 一覧へ戻る",
      "↵ Trust & Enable   → Priority   ←/esc Back to list"
    ),
    .settingsHarnessRoleHintTrustBoth: (
      "↵ 信頼して有効化   → 優先順   ⌫ 信頼を取り消す   ←/esc 戻る",
      "↵ Trust   → Priority   ⌫ Revoke   ←/esc Back"
    ),
    .settingsHarnessRoleHintAssign: (
      "↵/→ 優先順を編集   ←/esc 一覧へ戻る", "↵/→ Edit priority   ←/esc Back to list"
    ),
    .settingsHarnessRoleHintAssignRev: (
      "↵/→ 優先順を編集   ⌫ 信頼を取り消す   ←/esc 一覧へ戻る",
      "↵/→ Edit priority   ⌫ Revoke Trust   ←/esc Back to list"
    ),
  ]
}
