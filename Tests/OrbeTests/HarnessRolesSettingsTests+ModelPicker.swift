import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 役割割り当てのモデル選択・自由入力面（キャッシュ安全化・前方一致優先フィルタ・`createStyle` 行・
/// 長さ/禁止文字バリデーション・未接続時自由入力保存・`Esc` 破棄＆クエリクリア）を守る。
extension HarnessRolesSettingsTests {
  /// `sanitizedCachedOptions` が不正モデル ID を除外し、先勝ち重複排除・200 件上限・
  /// `sanitizeTitle` 無害化と空落ちフォールバックを適用することを検証する。
  func testModelPickerSanitizesCachedOptionsDedupesCapsAt200AndSanitizesTitles() {
    var rawOptions: [HarnessACPSelectOption] = [
      HarnessACPSelectOption(value: "", name: "empty"),
      HarnessACPSelectOption(value: " leading-space", name: "spaced"),
      HarnessACPSelectOption(value: "bad\u{202E}id", name: "bidi"),
      HarnessACPSelectOption(value: "tag\u{E0041}id", name: "tag"),
      HarnessACPSelectOption(value: "\u{E0041}\u{E0042}", name: "tag-only"),
      HarnessACPSelectOption(value: "zwsp\u{200B}id", name: "zwsp"),
      HarnessACPSelectOption(value: "annot\u{FFF9}id", name: "annot"),
      HarnessACPSelectOption(value: "fmt\u{0600}id", name: "fmt"),
      HarnessACPSelectOption(value: "nbsp\u{00A0}id", name: "nbsp"),
      HarnessACPSelectOption(value: "full\u{3000}id", name: "full-space"),
      HarnessACPSelectOption(value: String(repeating: "x", count: 257), name: "too-long"),
      HarnessACPSelectOption(value: "dup-model", name: "First\u{202E}\nTitle"),
      HarnessACPSelectOption(value: "dup-model", name: "Second Title"),
      HarnessACPSelectOption(value: "fallback-model", name: "\u{202E}\u{0007}\n"),
    ]
    for i in 0..<220 {
      rawOptions.append(HarnessACPSelectOption(value: "model-\(i)", name: "Model \(i)"))
    }

    let choice = HarnessModelChoice(
      configId: "model", currentValue: "dup-model", options: rawOptions)
    let sanitized = HarnessRoleAssignmentRows.sanitizedCachedOptions(from: choice)

    XCTAssertEqual(sanitized.count, 200, "200 件上限で打ち切る")
    XCTAssertEqual(sanitized[0].value, "dup-model")
    XCTAssertEqual(sanitized[0].displayName, "First Title", "先勝ち重複排除＋sanitizeTitle 無害化")
    XCTAssertEqual(sanitized[1].value, "fallback-model")
    XCTAssertEqual(sanitized[1].displayName, "fallback-model", "name 空落ち時は value へフォールバック")
    XCTAssertFalse(sanitized.contains { $0.value == "" || $0.value == " leading-space" })
    XCTAssertFalse(sanitized.contains { $0.value.contains("\u{202E}") })
    for forbidden in [
      "tag\u{E0041}id", "\u{E0041}", "zwsp\u{200B}id", "zwj\u{200D}id",
      "annot\u{FFF9}id", "fmt\u{0600}id", "nbsp\u{00A0}id", "full\u{3000}id", "fill\u{3164}id",
    ] {
      XCTAssertFalse(
        HarnessCatalogIdentifier.isValidModelName(forbidden),
        "不可視・偽装・非 ASCII 空白モデル ID を拒否する: \(forbidden)")
    }
    XCTAssertFalse(
      sanitized.contains {
        $0.value.contains("\u{E0041}") || $0.value.contains("\u{200B}")
          || $0.value.contains("\u{FFF9}") || $0.value.contains("\u{0600}")
          || $0.value.contains("\u{00A0}") || $0.value.contains("\u{3000}")
      })
  }

  /// モデル選択面の前方一致優先フィルタ、未一致有効 ID への `createStyle` 行提示、
  /// 256 スカラー超過／禁止文字の失敗行出し分けと保存拒否、`Esc` 破棄＋クエリクリアを検証する。
  func testModelPickerPrefixFilterCreateStyleValidationAndEscapeQueryClear() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("role-picker-filter", git: true)
    try writeRole(at: repoDir.appendingPathComponent(".orbe/roles/reviewer.md"))
    try store.setRoleAssignment(
      HarnessRoleAssignment(kind: .claude, model: "claude-opus-4-6"),
      for: "reviewer", scope: .global)

    let cached = HarnessModelChoice(
      configId: "model", currentValue: "claude-opus-4-6",
      options: [
        HarnessACPSelectOption(value: "claude-sonnet-4-5", name: "Claude Sonnet 4.5"),
        HarnessACPSelectOption(value: "sonnet-fast", name: "Sonnet Fast"),
        HarnessACPSelectOption(value: "claude-opus-4-6", name: "Claude Opus 4.6"),
      ])
    let ctx = makeContext(
      store: store, dir: repoDir, cachedModelChoice: { $0 == .claude ? cached : nil })
    let (palette, ctrl) = try openRoles(context: ctx)

    palette.render.onTapSegment(1)
    palette.render.selected = try assignListRowIndex(of: "reviewer", in: ctrl)
    palette.render.onActivate()
    palette.render.selected = try assignEditRowIndex(of: .model, in: ctrl)
    palette.render.onActivate()

    // 入力欄は自由入力モード（fieldIsFilter == false）で、←/→ でモデル選択面から離脱しない。
    let pickerPage: HarnessRolesSubpaletteController.Page = .assignmentModelPicker(
      roleName: "reviewer", scopeTab: .global, kind: .claude, returnTo: .list)
    XCTAssertTrue(palette.render.fieldVisible && !palette.render.fieldIsFilter)
    XCTAssertFalse(palette.render.onRight())
    palette.render.onLeft()
    XCTAssertEqual(ctrl.page, pickerPage)

    // 初期選択は現在モデル claude-opus-4-6 に着地する。
    XCTAssertEqual(ctrl.modelPickerRows[palette.render.selected], .cachedOption("claude-opus-4-6"))

    // 前方一致（sonnet-fast）が部分一致（claude-sonnet-4-5）より先に並び、未一致有効 ID に createStyle 行が出る。
    palette.render.query = "son"
    palette.render.onQueryChange()
    XCTAssertEqual(
      ctrl.modelPickerRows,
      [.cachedOption("sonnet-fast"), .cachedOption("claude-sonnet-4-5"), .createCustom("son")])
    XCTAssertTrue(palette.render.rows[2].createStyle)

    // キャッシュ value と完全一致する入力では重複する createCustom 行を出さない。
    palette.render.query = "claude-opus-4-6"
    palette.render.onQueryChange()
    XCTAssertEqual(ctrl.modelPickerRows, [.cachedOption("claude-opus-4-6")])

    // 256 スカラー超過と禁止文字は別々の failure 行を出し、createStyle 行を出さず Enter でも保存しない。
    let l10n = LocalizationStore(language: .ja)
    palette.render.query = String(repeating: "a", count: 257)
    palette.render.onQueryChange()
    XCTAssertEqual(ctrl.modelPickerRows, [.banner])
    XCTAssertTrue(palette.render.rows[0].failure)
    XCTAssertEqual(palette.render.rows[0].label, l10n.string(.settingsHarnessModelErrTooLong))
    palette.render.onActivate()
    XCTAssertEqual(store.roleAssignment(for: "reviewer", scope: .global)?.model, "claude-opus-4-6")

    palette.render.query = "bad\u{202E}model"
    palette.render.onQueryChange()
    XCTAssertEqual(ctrl.modelPickerRows, [.banner])
    XCTAssertEqual(palette.render.rows[0].label, l10n.string(.settingsHarnessModelErrForbidden))
    palette.render.onActivate()
    XCTAssertEqual(store.roleAssignment(for: "reviewer", scope: .global)?.model, "claude-opus-4-6")

    // Esc で入力を破棄して割り当て編集面へ戻り、query がクリアされる。
    palette.render.query = "unsaved-model-id"
    palette.render.onQueryChange()
    palette.render.onEscape()
    XCTAssertEqual(
      ctrl.page, .assignment(roleName: "reviewer", scopeTab: .global, returnTo: .list))
    XCTAssertTrue(
      palette.render.query.isEmpty
        && store.roleAssignment(for: "reviewer", scope: .global)?.model == "claude-opus-4-6")
  }

  /// 未接続（キャッシュ空）環境で未接続案内を出しつつ任意有効モデル ID を自由入力保存でき、
  /// 再入場で現在カスタム指定行表示と `CLI 既定` への復帰ができることを検証する。
  func testModelPickerSavesFreeformModelWhenDisconnectedAndResetsToDefault() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("role-picker-unconn", git: true)
    try writeRole(at: repoDir.appendingPathComponent(".orbe/roles/builder.md"))
    try store.setRoleAssignment(
      HarnessRoleAssignment(kind: .codex, model: nil), for: "builder", scope: .global)

    let ctx = makeContext(store: store, dir: repoDir, cachedModelChoice: { _ in nil })
    let (palette, ctrl) = try openRoles(context: ctx)

    palette.render.onTapSegment(1)
    palette.render.selected = try assignListRowIndex(of: "builder", in: ctrl)
    palette.render.onActivate()
    palette.render.selected = try assignEditRowIndex(of: .model, in: ctrl)
    palette.render.onActivate()

    XCTAssertEqual(ctrl.modelPickerRows, [.cliDefault, .info])
    XCTAssertFalse(palette.render.rows[1].enabled, "未接続案内は非活性情報行")

    // 自由入力でモデルを保存すると割り当て編集面へ戻り query がクリアされる。
    palette.render.query = "o3-pro-custom"
    palette.render.onQueryChange()
    XCTAssertEqual(ctrl.modelPickerRows, [.createCustom("o3-pro-custom")])
    XCTAssertEqual(palette.render.selected, 0)
    palette.render.onActivate()

    XCTAssertEqual(
      ctrl.page, .assignment(roleName: "builder", scopeTab: .global, returnTo: .list))
    XCTAssertEqual(palette.render.query, "")
    XCTAssertEqual(
      store.roleAssignment(for: "builder", scope: .global),
      HarnessRoleAssignment(kind: .codex, model: "o3-pro-custom"))

    // 再入場するとキャッシュ外の現在カスタム指定行へ着地し、CLI 既定選択で nil へ戻せる。
    palette.render.selected = try assignEditRowIndex(of: .model, in: ctrl)
    palette.render.onActivate()
    XCTAssertEqual(
      ctrl.modelPickerRows, [.cliDefault, .currentCustom("o3-pro-custom"), .info])
    XCTAssertEqual(
      ctrl.modelPickerRows[palette.render.selected], .currentCustom("o3-pro-custom"))

    palette.render.selected = 0  // .cliDefault
    palette.render.onActivate()
    XCTAssertEqual(
      store.roleAssignment(for: "builder", scope: .global),
      HarnessRoleAssignment(kind: .codex, model: nil))
  }

  /// モデル選択面の `breadcrumb` が役割名を含まない固定短文に留まり、`caption` へ無害化済み役割名
  /// （長名・制御文字混入名を含む）が表示されることを日英両言語で検証する。
  func testModelPickerKeepsFixedBreadcrumbAndShowsSanitizedRoleNameInCaption() throws {
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoDir = try makeDir("role-picker-crumb", git: true)
    let longRole = String(repeating: "r", count: 64)
    try writeRole(at: repoDir.appendingPathComponent(".orbe/roles/\(longRole).md"))
    try store.setRoleAssignment(
      HarnessRoleAssignment(kind: .claude, model: nil), for: longRole, scope: .global)

    let ctx = makeContext(store: store, dir: repoDir)
    for (lang, expectedCrumb, expectedCaption) in [
      (Language.ja, "‹ モデル (claude)", "役割: \(longRole)"),
      (Language.en, "‹ Model (claude)", "Role: \(longRole)"),
    ] {
      let (palette, ctrl) = try openRoles(context: ctx, language: lang)
      palette.render.onTapSegment(1)
      palette.render.selected = try assignListRowIndex(of: longRole, in: ctrl)
      palette.render.onActivate()
      palette.render.selected = try assignEditRowIndex(of: .model, in: ctrl)
      palette.render.onActivate()

      XCTAssertEqual(palette.render.breadcrumb, expectedCrumb, "breadcrumb に役割名を埋め込まない")
      XCTAssertFalse(palette.render.breadcrumb?.contains(longRole) ?? false)
      XCTAssertEqual(palette.render.caption, expectedCaption, "長名役割は caption へ表示する")
    }

    // 制御文字・Bidi を含む役割名でも caption 側で無害化され breadcrumb には混入しない。
    let (palette, ctrl) = try openRoles(context: ctx, language: .ja)
    ctrl.page = .assignmentModelPicker(
      roleName: "rev\u{202E}\nname", scopeTab: .workspace, kind: .codex, returnTo: .list)
    palette.rebuildFromSubpalette(refocus: false)
    XCTAssertEqual(palette.render.breadcrumb, "‹ モデル (codex)")
    XCTAssertEqual(palette.render.caption, "役割: rev name")
  }
}
