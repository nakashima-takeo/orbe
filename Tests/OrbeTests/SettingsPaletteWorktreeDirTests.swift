import XCTest

@testable import Orbe

@MainActor
extension SettingsPaletteTests {
  private var worktreeDirRow: Int { rootRow(.worktreeDir) }

  private func drillIntoWorktreeDir(_ p: SettingsPaletteModel) {
    p.render.selected = worktreeDirRow
    p.render.onActivate()
  }

  private func drillIntoCustom(_ p: SettingsPaletteModel) {
    drillIntoWorktreeDir(p)
    p.render.selected = customRow
    p.render.onActivate()
  }

  private var customRow: Int { WorktreePathTemplate.presets.count }

  private var vocabularyLabels: [String] {
    let l = LocalizationStore(language: .ja)
    return [
      l.string(.settingsWorktreeDirDescParent), l.string(.settingsWorktreeDirDescRepo),
      l.string(.settingsWorktreeDirDescRepoPath), l.string(.settingsWorktreeDirDescSlug),
      l.string(.settingsWorktreeDirDescTilde),
    ]
  }

  private func notice(_ p: SettingsPaletteModel) -> String? {
    p.render.rows.count == vocabularyLabels.count ? nil : p.render.rows[0].label
  }

  private func assertVocabularyShown(_ p: SettingsPaletteModel, line: UInt = #line) {
    XCTAssertEqual(
      p.render.rows.suffix(vocabularyLabels.count).map(\.label), vocabularyLabels,
      "語彙の説明行は消さない", line: line)
    XCTAssertTrue(p.render.rows.allSatisfy { !$0.enabled }, "情報行は選択・実行の対象にしない", line: line)
  }

  func testWorktreeDirDrillInShowsPresetList() {
    let p = model()
    drillIntoWorktreeDir(p)
    XCTAssertEqual(p.render.breadcrumb, "‹ worktree の作成場所")
    XCTAssertFalse(p.render.fieldVisible, "一覧は絞り込み欄なし")
    XCTAssertEqual(p.render.rows.count, WorktreePathTemplate.presets.count + 1)
    XCTAssertTrue(p.render.rows[0].label.contains("リポジトリの隣（既定）"))
    XCTAssertEqual(p.render.rows[0].detail, WorktreePathTemplate.defaultTemplate, "補足はテンプレート文字列")
    XCTAssertTrue(p.render.rows[customRow].label.contains("カスタム…"))
    XCTAssertTrue(p.render.rows[customRow].chevron, "カスタム…だけが 1 段深い")
  }

  func testWorktreeDirPresetMarkerOnConfiguredPreset() {
    let p = model(worktreeDir: WorktreePathTemplate.presets[2].template)
    drillIntoWorktreeDir(p)
    XCTAssertEqual(p.render.selected, 2)
    XCTAssertTrue(p.render.rows[2].label.hasPrefix("● "))
  }

  func testWorktreeDirCustomRowMarkedWhenNoPresetMatches() {
    let p = model(worktreeDir: "~/wt/{repo}/{slug}")
    drillIntoWorktreeDir(p)
    XCTAssertEqual(p.render.selected, customRow)
    XCTAssertTrue(p.render.rows[customRow].label.hasPrefix("● "))
    XCTAssertEqual(p.render.rows[customRow].detail, "~/wt/{repo}/{slug}", "一致しない現在値を補足に出す")
  }

  func testWorktreeDirCustomRowHasNoDetailWhenPresetMatches() {
    let p = model()
    drillIntoWorktreeDir(p)
    XCTAssertEqual(p.render.selected, 0, "既定と一致する行を初期選択")
    XCTAssertTrue(p.render.rows[0].label.hasPrefix("● "))
    XCTAssertNil(p.render.rows[customRow].detail)
  }

  func testWorktreeDirPresetConfirmAppliesAndReturnsToRoot() {
    let p = model()
    drillIntoWorktreeDir(p)
    let applied = captureApply(p)
    p.render.selected = 1
    p.render.onActivate()
    XCTAssertEqual(
      applied()?[SettingKeys.worktreeDir], WorktreePathTemplate.presets[1].template)
    XCTAssertNil(p.render.breadcrumb, "root へ戻る")
    XCTAssertEqual(p.render.selected, worktreeDirRow, "潜った行へ選択を復元")
  }

  func testWorktreeDirRightArrowDrillsInOnlyFromCustomRow() {
    let p = model()
    drillIntoWorktreeDir(p)
    p.render.selected = 0
    XCTAssertFalse(p.render.onRight(), "プリセット行の → は潜らない")
    XCTAssertEqual(p.render.breadcrumb, "‹ worktree の作成場所", "一覧に留まる")
    p.render.selected = customRow
    XCTAssertTrue(p.render.onRight())
    XCTAssertEqual(p.render.breadcrumb, "‹ カスタム…", "カスタム入力へ潜る")
  }

  func testWorktreeDirCustomPrefillsEffectiveTemplate() {
    let p = model()
    drillIntoCustom(p)
    XCTAssertEqual(p.render.breadcrumb, "‹ カスタム…")
    XCTAssertTrue(p.render.fieldVisible, "editor 入力欄が出る")
    XCTAssertFalse(p.render.fieldIsFilter, "editor＝← をカーソル移動に残す")
    XCTAssertEqual(p.render.query, WorktreePathTemplate.defaultTemplate, "未設定は既定テンプレートをプリフィル")
    XCTAssertNil(notice(p), "妥当な現在値では注意を出さない")
    assertVocabularyShown(p)
    XCTAssertEqual(
      p.render.rows.map(\.label),
      [
        "{parent} — リポジトリの親ディレクトリ", "{repo} — リポジトリ名", "{repo_path} — リポジトリの場所",
        "{slug} — ブランチ名（/ は - にする）", "先頭の ~ — ホームディレクトリ",
      ], "各行はトークンとその意味")
  }

  func testWorktreeDirCustomDescribesEveryPlaceholder() {
    let p = model()
    drillIntoCustom(p)
    for token in WorktreePathTemplate.placeholders {
      XCTAssertTrue(
        p.render.rows.contains { $0.label.hasPrefix(token) }, "\(token) の説明行が無い")
    }
  }

  func testWorktreeDirValidConfirmAppliesAndReturnsToRoot() {
    let p = model()
    drillIntoCustom(p)
    let applied = captureApply(p)
    p.render.query = "~/wt/{repo}/{slug}"
    p.render.onQueryChange()
    p.render.onActivate()
    XCTAssertEqual(applied()?[SettingKeys.worktreeDir], "~/wt/{repo}/{slug}")
    XCTAssertNil(p.render.breadcrumb, "root へ戻る")
    XCTAssertEqual(p.render.selected, worktreeDirRow, "潜った行へ選択を復元")
    XCTAssertTrue(p.render.rows[worktreeDirRow].label.contains("~/wt/{repo}/{slug}"), "行表示が更新される")
  }

  func testWorktreeDirEmptyConfirmClearsSetting() {
    let p = model(worktreeDir: "~/wt/{repo}/{slug}")
    drillIntoCustom(p)
    var appliedValue: String? = "SENTINEL"
    p.onApply = { change, _ in
      var layer = SettingsLayer()
      layer[SettingKeys.worktreeDir] = "SENTINEL"
      layer.apply(change)
      appliedValue = layer[SettingKeys.worktreeDir]
    }
    p.render.query = ""
    p.render.onQueryChange()
    p.render.onActivate()
    XCTAssertNil(appliedValue, "worktreeDir=nil（解除）を適用")
    XCTAssertNil(p.render.breadcrumb, "root へ戻る")
    XCTAssertTrue(
      p.render.rows[worktreeDirRow].label.contains(WorktreePathTemplate.defaultTemplate), "既定へ戻る")
  }

  func testWorktreeDirInvalidConfirmShowsErrorAndStays() {
    let p = model()
    drillIntoCustom(p)
    let applied = captureApply(p)
    p.render.query = "~/wt/{repo}"
    p.render.onQueryChange()
    p.render.onActivate()
    XCTAssertNil(applied(), "不正は適用しない")
    XCTAssertEqual(p.render.breadcrumb, "‹ カスタム…", "入力モードに留まる")
    XCTAssertEqual(notice(p), "{slug} を含めてください", "先頭にエラー理由が入る")
    assertVocabularyShown(p)
  }

  func testWorktreeDirErrorClearsOnEdit() {
    let p = model()
    drillIntoCustom(p)
    p.render.query = "~/wt/{repo}"
    p.render.onActivate()
    XCTAssertNotNil(notice(p))
    p.render.query = "~/wt/{repo}/{slug}"
    p.render.onQueryChange()
    XCTAssertNil(notice(p))
    assertVocabularyShown(p)
  }

  func testWorktreeDirMissingRepoWarnsOnEntry() {
    let p = model(worktreeDir: "~/wt/{slug}")
    drillIntoCustom(p)
    XCTAssertEqual(p.render.query, "~/wt/{slug}", "実効テンプレートがプリフィルされる")
    XCTAssertEqual(
      notice(p), "{repo} も {repo_path} も無いため別リポジトリの同名ブランチと衝突します",
      "プリフィルした現在値に対して入場時点で警告する")
    assertVocabularyShown(p)
  }

  func testWorktreeDirMissingRepoWarnsButSaves() {
    let p = model()
    drillIntoCustom(p)
    let applied = captureApply(p)
    p.render.query = "~/wt/{slug}"
    p.render.onQueryChange()
    XCTAssertEqual(
      notice(p), "{repo} も {repo_path} も無いため別リポジトリの同名ブランチと衝突します", "入力に追従して警告が出る")
    p.render.onActivate()
    XCTAssertEqual(applied()?[SettingKeys.worktreeDir], "~/wt/{slug}", "警告しても保存は拒否しない")
    XCTAssertNil(p.render.breadcrumb, "root へ戻る")
  }

  func testWorktreeDirMissingRepoWarningOnlyForValidTemplate() {
    let p = model()
    drillIntoCustom(p)
    p.render.query = "~/wt/{sl"
    p.render.onQueryChange()
    XCTAssertNil(notice(p))
    p.render.query = ""
    p.render.onQueryChange()
    XCTAssertNil(notice(p), "空（＝解除）は警告しない")
    assertVocabularyShown(p)
  }

  func testWorktreeDirEscReturnsToPresetsWithoutApply() {
    let p = model()
    drillIntoCustom(p)
    let applied = captureApply(p)
    p.render.query = "~/wt/{repo}/{slug}"
    p.render.onEscape()
    XCTAssertNil(applied(), "Esc は保存しない")
    XCTAssertEqual(p.render.breadcrumb, "‹ worktree の作成場所", "プリセット一覧へ戻る")
    XCTAssertEqual(p.render.selected, customRow, "潜った「カスタム…」行へ選択を復元")
    p.render.onEscape()
    XCTAssertNil(p.render.breadcrumb, "もう 1 段で root")
    XCTAssertTrue(
      p.render.rows[worktreeDirRow].label.contains(WorktreePathTemplate.defaultTemplate),
      "表示は元の実効値のまま")
  }
}
