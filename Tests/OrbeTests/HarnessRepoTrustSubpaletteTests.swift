import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 「リポジトリの信頼」サブパレットの静的プレビュー・キーでの付与と取消・外部変更と DB 破損への追従を守る。
///
/// 壊れると何が起きるか: 信頼前に `.orbe/` の実行要素や不可視文字が見えない、`Enter` の連打で信頼を
/// 取り消す、別画面での信頼変更や DB 破損が表示に反映されず誤った操作を受け付ける。
@MainActor
final class HarnessRepoTrustSubpaletteTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private func makeEnv() throws -> HarnessPluginsTestEnv {
    try HarnessPluginsTestEnv.make { _, orbe in
      try Fixture.hooks(in: orbe, #"{"hooks": {"SessionStart": [{"command": "/usr/bin/true"}]}}"#)
      try Fixture.roles(in: orbe, #"{"reviewer": {"description": "確認\u200b役"}}"#)
      try Fixture.write(
        #"{"name": "lint"}"#, to: orbe.appendingPathComponent("plugins/lint/plugin.json"))
    }
  }

  private func controller(_ env: HarnessPluginsTestEnv) throws
    -> HarnessRepoTrustSubpaletteController
  {
    env.palette.openSubpalette(.harnessRepositoryTrust)
    return try XCTUnwrap(env.palette.activeSubpalette as? HarnessRepoTrustSubpaletteController)
  }

  /// 未信頼の静的プレビューは `.orbe/` の全要素と不可視文字の検出を示し、`Enter` で付与、`⌫` で取消する。
  /// 信頼済みでの `Enter` は取消しない。
  func testPreviewTrustAndRevokeWithKeys() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    let ctrl = try controller(env)
    let model = ctrl.model
    XCTAssertEqual(model.state, .untrusted)
    XCTAssertEqual(model.plugins.count, 1)
    XCTAssertEqual(model.standalone.hooks.count, 1)
    XCTAssertEqual(model.standalone.roles.count, 1)
    XCTAssertTrue(model.containsHiddenCharacters, "説明文の幅ゼロ空白を検出する")
    XCTAssertTrue(env.palette.render.customBodyFocusesCard)
    XCTAssertTrue(env.palette.render.rows.isEmpty)

    env.palette.render.onDelete()
    XCTAssertFalse(env.store.isRepositoryTrusted(scope: env.target.scope), "未信頼の ⌫ は何もしない")

    env.palette.render.onActivate()
    XCTAssertTrue(env.store.isRepositoryTrusted(scope: env.target.scope))
    XCTAssertTrue(ctrl.model.canRevoke)

    env.palette.render.onActivate()
    XCTAssertTrue(env.store.isRepositoryTrusted(scope: env.target.scope), "信頼済みの Enter は取消しない")

    env.palette.render.onDelete()
    XCTAssertFalse(env.store.isRepositoryTrusted(scope: env.target.scope))
    XCTAssertEqual(ctrl.model.state, .untrusted)

    env.palette.render.onEscape()
    XCTAssertNil(env.palette.activeSubpalette)
  }

  /// 別画面からの信頼付与と DB 破損は表示へ即時に反映し、破損後は操作を受け付けない。
  func testExternalTrustAndDatabaseFaultAreReflected() throws {
    let env = try makeEnv()
    let ctrl = try controller(env)
    try env.store.setRepositoryTrust(scope: env.target.scope)
    XCTAssertTrue(ctrl.model.canRevoke, "外部からの信頼付与を反映する")

    env.store.close()
    XCTAssertEqual(ctrl.model.state, .databaseUnavailable)
    XCTAssertEqual(ctrl.model.plugins.count, 1, "DB 利用不可でもプレビューは表示する")
    env.palette.render.onDelete()
    env.palette.render.onActivate()
    XCTAssertNil(ctrl.errorMessage, "DB 利用不可では書込を試みない")
  }
}
