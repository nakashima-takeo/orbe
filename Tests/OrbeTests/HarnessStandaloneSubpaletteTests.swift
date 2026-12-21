import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 「ローカル単発」サブパレットの 1 面構成・未信頼リポジトリからの信頼付与・単発役割の優先順編集と、
/// 外部変更・DB 破損からの安全な復帰を守る。
///
/// 壊れると何が起きるか: 単発が無い面で `←` / `Esc` が効かなくなる、未信頼や上書き済みの役割の優先順を
/// 編集できてしまう、優先順の保存が一覧の要約に出ない、編集中に信頼を取り消されても古い面に留まる。
@MainActor
final class HarnessStandaloneSubpaletteTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  /// ユーザー層に役割 `reviewer`・`writer`、未信頼の `.orbe/` に同名で上書きする `reviewer`・リポジトリ層だけの
  /// `triage`・フックを置く。
  private func makeEnv(corruptible: Bool = false) throws -> HarnessPluginsTestEnv {
    try HarnessPluginsTestEnv.make(corruptible: corruptible) { userRoot, orbe in
      try Fixture.roles(
        in: userRoot,
        #"""
        {"reviewer": {"description": "個人のレビュー担当"},
         "writer": {"description": "文書担当", "instructions": "簡潔に書く"}}
        """#)
      try Fixture.roles(
        in: orbe,
        #"{"reviewer": {"description": "チームのレビュー担当"}, "triage": {"description": "切り分け"}}"#)
      try Fixture.hooks(in: orbe, #"{"hooks": {"SessionStart": [{"command": "/usr/bin/true"}]}}"#)
    }
  }

  private func open(_ env: HarnessPluginsTestEnv) throws -> HarnessStandaloneSubpaletteController {
    env.palette.openSubpalette(.harnessStandalone)
    return try XCTUnwrap(env.palette.activeSubpalette as? HarnessStandaloneSubpaletteController)
  }

  private func select(
    _ row: HarnessStandaloneRows.RowKind, in ctrl: HarnessStandaloneSubpaletteController,
    _ env: HarnessPluginsTestEnv
  ) throws {
    env.palette.render.selected = try XCTUnwrap(ctrl.rows.firstIndex(of: row))
  }

  /// 上段に未信頼の誘導と実行対象の役割だけを並べ、下段に配置と定義を出す。信頼確認面で付与して戻ると
  /// リポジトリ層の役割へ置き換わり、誘導が消える。
  func testUntrustedGuideTrustRoundTripReplacesRoleRows() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let ctrl = try open(env)
    XCTAssertEqual(
      ctrl.rows, [.untrustedGuide, .rolesHeader, .role("reviewer"), .role("writer")],
      "未信頼のリポジトリ層の役割は編集対象に出さない")
    XCTAssertEqual(env.palette.render.rows.first?.label, "未信頼リポジトリの単発定義（3 件）— 確認して信頼")
    XCTAssertNotNil(env.palette.render.customBody)
    XCTAssertFalse(env.palette.render.customBodyFocusesCard)
    XCTAssertFalse(env.palette.render.fieldVisible)
    XCTAssertEqual(env.palette.render.selected, 0)

    env.palette.render.onActivate()
    XCTAssertEqual(ctrl.page, .repositoryTrust)
    env.palette.render.onActivate()
    XCTAssertTrue(env.store.isRepositoryTrusted(scope: env.target.scope))

    env.palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .overview)
    XCTAssertEqual(ctrl.rows, [.rolesHeader, .role("reviewer"), .role("triage"), .role("writer")])
    let index = try XCTUnwrap(ctrl.rows.firstIndex(of: .role("reviewer")))
    XCTAssertEqual(env.palette.render.selected, index, "誘導が消えたら先頭の役割を選ぶ")
    XCTAssertEqual(env.palette.render.rows[index].label, "reviewer  全体順を継承")

    env.palette.render.onLeft()
    XCTAssertNil(env.palette.activeSubpalette)
  }

  /// 単発が 1 件も無い面は下段だけになり、カードがキーを受けて `←` で root へ戻れる。
  func testEmptyStandaloneFocusesCardAndReturnsWithLeft() throws {
    let env = try HarnessPluginsTestEnv.make()
    defer { env.store.close() }
    _ = try open(env)
    XCTAssertTrue(env.palette.render.rows.isEmpty)
    XCTAssertTrue(env.palette.render.customBodyFocusesCard)
    XCTAssertEqual(env.palette.render.hint, "←/esc 戻る")

    env.palette.render.onLeft()
    XCTAssertNil(env.palette.activeSubpalette)
  }

  /// 役割の優先順編集はスコープを切り替えられ、保存した優先順は戻った一覧の要約に出る。
  func testRolePriorityEditAndReturnReflectsSummary() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let ctrl = try open(env)
    try select(.role("writer"), in: ctrl, env)
    XCTAssertTrue(env.palette.render.onRight())
    XCTAssertEqual(ctrl.page, .rolePriority("writer"))
    XCTAssertEqual(env.palette.render.breadcrumb, "‹ writer")
    XCTAssertTrue(env.palette.render.onTab())
    XCTAssertEqual(ctrl.rolePriority?.scope, .workspace)

    try env.store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "gpt-5")], for: "writer", scope: .global)
    env.palette.render.onEscape()
    XCTAssertEqual(ctrl.page, .overview)
    XCTAssertNil(ctrl.rolePriority)
    let index = try XCTUnwrap(ctrl.rows.firstIndex(of: .role("writer")))
    XCTAssertEqual(env.palette.render.selected, index, "戻り先は編集した役割の行")
    XCTAssertEqual(env.palette.render.rows[index].label, "writer  codex")
  }

  /// 役割の workspace 上書きへ候補を追加するピッカーを開いている間に外部から上書きを解除されたら、ピッカーを
  /// 閉じて検索欄を空にし、同じ役割の一覧の `この workspace で上書き` へ焦点を戻す。
  func testExternalRoleOverrideRemovalClosesPicker() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    _ = env.store.addChangeObserver { [signals = env.context.policySignals] _ in signals.bump() }
    let ctrl = try open(env)
    try select(.role("writer"), in: ctrl, env)
    XCTAssertTrue(env.palette.render.onRight())
    XCTAssertTrue(env.palette.render.onTab())
    let page = try XCTUnwrap(ctrl.rolePriority)
    env.palette.render.selected = try XCTUnwrap(page.rows.firstIndex(of: .createOverride))
    env.palette.render.onActivate()
    env.palette.render.selected = try XCTUnwrap(page.rows.firstIndex(of: .add))
    env.palette.render.onActivate()
    env.palette.render.query = "codex"
    env.palette.render.onQueryChange()
    XCTAssertTrue(page.isPickerOpen, "前提: ピッカーを開いている")
    let focusToken = env.palette.render.focusToken

    try env.store.removeRoleFallbackPriority(
      for: "writer", scope: .workspace(env.context.workspaceId))
    XCTAssertTrue(waitUntil { !env.palette.render.fieldVisible }, "ピッカーを閉じる")
    XCTAssertFalse(page.isPickerOpen)
    XCTAssertEqual(ctrl.page, .rolePriority("writer"), "役割の優先順の面に留まる")
    XCTAssertEqual(env.palette.render.query, "")
    XCTAssertGreaterThan(env.palette.render.focusToken, focusToken, "入力欄から一覧へ焦点を戻す")
    XCTAssertEqual(
      env.palette.render.selected, page.rows.firstIndex(of: .createOverride),
      "上書きが無くなったので `この workspace で上書き` を選ぶ")
  }

  /// リポジトリ層だけの役割を編集中に信頼が取り消されたら一覧へ戻り、選択を先頭の選択可能行へ置き直す。
  /// ユーザー層にも同名の役割があれば、取り消し後はその役割が実行対象になる。優先順は役割名単位のため、編集は続く。
  func testRevokedTrustWhileEditingFallsBackToOverview() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    try env.store.setRepositoryTrust(scope: env.target.scope)
    let ctrl = try open(env)
    try select(.role("reviewer"), in: ctrl, env)
    env.palette.render.onActivate()
    _ = try env.store.revokeRepositoryTrust(scope: env.target.scope)
    XCTAssertEqual(ctrl.page, .rolePriority("reviewer"), "ユーザー層の reviewer が実行対象になる")

    try env.store.setRepositoryTrust(scope: env.target.scope)
    env.palette.render.onEscape()
    try select(.role("triage"), in: ctrl, env)
    env.palette.render.onActivate()
    XCTAssertNotNil(ctrl.rolePriority)

    let focusToken = env.palette.render.focusToken
    _ = try env.store.revokeRepositoryTrust(scope: env.target.scope)
    XCTAssertEqual(ctrl.page, .overview)
    XCTAssertNil(ctrl.rolePriority)
    XCTAssertNotEqual(env.palette.render.focusToken, focusToken, "戻した面へ焦点を置き直す")
    XCTAssertEqual(env.palette.render.query, "")
    XCTAssertFalse(ctrl.rows.contains(.role("triage")))
    XCTAssertEqual(ctrl.rows.first, .untrustedGuide)
    XCTAssertEqual(env.palette.render.selected, 0, "消えた役割の代わりに先頭の選択可能行を選ぶ")
  }

  /// 編集中の書込で DB の破損が分かったら一覧へ戻り、先頭に失敗の理由を出して役割を選べなくする。
  func testDatabaseFaultWhileEditingFallsBackWithBanner() throws {
    let env = try makeEnv(corruptible: true)
    defer { env.store.close() }
    try env.store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "gpt-5")], for: "writer", scope: .global)
    let ctrl = try open(env)
    try select(.role("writer"), in: ctrl, env)
    env.palette.render.onActivate()
    env.palette.render.selected = try XCTUnwrap(
      ctrl.rolePriority?.rows.firstIndex(of: .candidate(0)))

    try env.corruptDatabase()
    env.palette.render.onDelete()
    XCTAssertEqual(ctrl.page, .overview)
    XCTAssertEqual(ctrl.rows.first, .errorBanner)
    let banner = try XCTUnwrap(env.palette.render.rows.first)
    XCTAssertTrue(banner.failure)
    XCTAssertNotEqual(
      banner.label, env.palette.localization.string(.settingsHarnessDbUnavailable),
      "汎用の DB 利用不可ではなく書込の失敗理由を出す")
    XCTAssertFalse(ctrl.rows.contains(.untrustedGuide), "DB 利用不可では信頼の誘導を出さない")
    let index = try XCTUnwrap(ctrl.rows.firstIndex(of: .role("writer")))
    XCTAssertFalse(env.palette.render.rows[index].enabled)
  }

  /// 有効な単発役割が無く、定義エラーの役割だけがあるときは編集できない理由を 1 行で示す。
  func testInvalidRolesOnlyShowUnavailableNote() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, _ in
      try Fixture.roles(in: userRoot, #"{"Bad Name": {"description": "不正な名前"}}"#)
    }
    defer { env.store.close() }
    let ctrl = try open(env)
    XCTAssertEqual(ctrl.rows, [.rolesHeader, .noRoles])
    XCTAssertEqual(env.palette.render.hint, "←/esc 戻る")
  }
}
