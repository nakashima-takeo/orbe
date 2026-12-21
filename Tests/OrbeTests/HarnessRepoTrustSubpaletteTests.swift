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

  /// 不可視文字は、識別子・URL などの機械項目では絵文字の結合子も検出し、表示名などの自然文では
  /// 絵文字の結合子を誤検出しない。
  func testHiddenCharacterDetectionDependsOnFieldKind() throws {
    let family = "👨‍👩‍👧"
    let env = try HarnessPluginsTestEnv.make { _, orbe in
      try Fixture.write(
        #"{"name": "kit", "displayName": "\#(family) Kit", "homepage": "https://exa\u200Dmple.com"}"#,
        to: orbe.appendingPathComponent("plugins/kit/plugin.json"))
    }
    defer { env.store.close() }
    let model = try controller(env).model
    let meta = try XCTUnwrap(model.plugins.items.first).meta
    func field(_ key: L10nKey) throws -> HarnessExtensionText {
      try XCTUnwrap(meta.first { $0.labelKey == key }).value
    }
    let displayName = try field(.settingsHarnessExtMetaDisplayName)
    let homepage = try field(.settingsHarnessExtMetaHomepage)

    XCTAssertEqual(displayName.text, "\(family) Kit")
    XCTAssertFalse(displayName.containsHiddenCharacters)
    XCTAssertEqual(homepage.text, #"https://exa\u{200D}mple.com"#)
    XCTAssertTrue(homepage.containsHiddenCharacters)
    XCTAssertTrue(model.containsHiddenCharacters)
  }

  /// 1 セクションの表示は 50 件までで、省略した件数と切り詰めを示し、省略した定義の不可視文字も検出する。
  func testSectionShowsFiftyItemsAndStillScansOmittedOnes() throws {
    let env = try HarnessPluginsTestEnv.make { _, orbe in
      let roles = (0...50).map { index in
        let description = index == 50 ? #"末尾\u200B"# : "役割"
        return String(format: #""r%02d": {"description": "%@"}"#, index, description)
      }
      try Fixture.roles(in: orbe, "{" + roles.joined(separator: ", ") + "}")
    }
    defer { env.store.close() }
    let model = try controller(env).model

    XCTAssertEqual(model.standalone.roles.items.count, 50)
    XCTAssertEqual(model.standalone.roles.omitted, 1)
    XCTAssertTrue(model.hasTruncatedContent)
    XCTAssertTrue(model.containsHiddenCharacters, "表示しなかった 51 件目の不可視文字も警告する")
  }

  /// プラグイン × MCP サーバー × 環境変数の入れ子でも、描画する行の合計はプレビュー全体の予算に収まり、
  /// 予算を超えて表示しなかった定義の不可視文字も検出する。
  func testNestedPreviewStaysWithinRenderedLineBudget() throws {
    let env = try HarnessPluginsTestEnv.make { _, orbe in
      for plugin in 0..<4 {
        let servers = (0..<50).map { server in
          let pairs = (0..<30).map { key in
            let hidden = plugin == 3 && server == 49 && key == 29
            return #""K\#(key)": "\#(hidden ? #"v\u200B"# : "v")""#
          }
          let variables = pairs.joined(separator: ", ")
          return #""s\#(server)": {"command": "/bin/cat", "env": {\#(variables)}}"#
        }
        try Fixture.mcp(
          in: orbe.appendingPathComponent("plugins/p\(plugin)"),
          #"{"mcpServers": {\#(servers.joined(separator: ", "))}}"#)
      }
    }
    defer { env.store.close() }
    let model = try controller(env).model

    XCTAssertEqual(model.plugins.count, 4)
    XCTAssertGreaterThan(model.plugins.omitted, 0, "予算を使い切った後のプラグインは省略する")
    let firstServer = try XCTUnwrap(model.plugins.items.first?.items?.mcpServers.items.first)
    XCTAssertEqual(firstServer.pairs.items.count, HarnessExtensionPreviewBuilder.maxPairsPerItem)
    XCTAssertEqual(firstServer.pairs.omitted, 30 - HarnessExtensionPreviewBuilder.maxPairsPerItem)
    XCTAssertLessThanOrEqual(
      Self.renderedLines(model), HarnessExtensionPreviewBuilder.maxTotalRenderedLines)
    XCTAssertTrue(model.hasTruncatedContent)
    XCTAssertTrue(model.containsHiddenCharacters, "予算を超えて表示しなかった定義の不可視文字も警告する")
  }

  /// 同名の組は予算の境目でも分断せず、収まらない組が出たら、以降の組も後続の一覧も展開しない。
  func testRenderedLineBudgetKeepsGroupsWholeAndStopsAfterOverflow() {
    var builder = HarnessExtensionPreviewBuilder(maxRenderedLines: 3)
    let grouped = builder.groupedSection([["a", "b"], ["c", "d"], ["e"]]) {
      $0.text($1, .identifier).text
    }
    XCTAssertEqual(grouped.items, ["a", "b"])
    XCTAssertEqual(grouped.omitted, 2, "残り 1 行に収まらない組で予算を使い切り、後続の組も展開しない")
    let next = builder.section(["f\u{200B}"]) { $0.text($1, .identifier).text }
    XCTAssertTrue(next.items.isEmpty)
    XCTAssertEqual(next.omitted, 1)
    XCTAssertTrue(builder.hasTruncatedContent)
    XCTAssertTrue(builder.containsHiddenCharacters)
  }

  /// 要素が 0 件でも診断だけある `.orbe/` は、構成に「定義はありません」と出さない。
  func testDiagnosticsOnlyRepositoryIsNotEmpty() throws {
    let env = try HarnessPluginsTestEnv.make { _, orbe in
      try Fixture.mcp(in: orbe, #"{"foo": 1, "mcpServers": {}}"#)
    }
    defer { env.store.close() }
    let model = try controller(env).model
    XCTAssertTrue(model.standalone.isEmpty)
    XCTAssertFalse(model.standalone.diagnostics.isEmpty)
    XCTAssertFalse(model.isEmpty)
  }

  /// 確認面からの信頼付与は自身の変更として扱い、変更通知を自分へ配らない（外部変更は配る）。
  func testOwnTrustWriteDoesNotNotifyListeners() throws {
    let env = try makeEnv()
    defer { env.store.close() }
    _ = try controller(env)
    let session = try XCTUnwrap(env.palette.harnessSession?.extensionSummary)
    var notified = 0
    let listener = session.addListener { _ in notified += 1 }
    defer { session.removeListener(listener) }

    env.palette.render.onActivate()
    XCTAssertTrue(env.store.isRepositoryTrusted(scope: env.target.scope))
    XCTAssertEqual(notified, 0)

    _ = try env.store.revokeRepositoryTrust(scope: env.target.scope)
    XCTAssertEqual(notified, 1)
  }

  /// 描画する行の合計（プラグインと単発の要素・環境変数とヘッダーの各組・診断）。
  private static func renderedLines(_ model: HarnessRepositoryTrustModel) -> Int {
    func lines(_ diagnostics: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>) -> Int
    {
      diagnostics.items.count
    }
    func lines(_ items: HarnessExtensionPackageItems) -> Int {
      let mcp = items.mcpServers.items.reduce(0) {
        $0 + 1 + $1.pairs.items.count + lines($1.diagnostics)
      }
      let hooks = items.hooks.items.reduce(0) { $0 + 1 + lines($1.diagnostics) }
      let documents = (items.roles.items + items.skills.items).reduce(0) {
        $0 + 1 + lines($1.diagnostics)
      }
      return mcp + hooks + documents + lines(items.diagnostics)
    }
    let plugins = model.plugins.items.reduce(0) {
      $0 + 1 + lines($1.diagnostics) + ($1.items.map(lines) ?? 0)
    }
    return plugins + lines(model.standalone) + lines(model.layerDiagnostics)
  }

  /// 未信頼でも、ユーザー層と同名のプラグインには、信頼するとユーザー層を置き換えることを示し、
  /// 同名の無いプラグインには示さない。
  func testUntrustedSameNamePluginShowsReplacesUser() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, orbe in
      try Fixture.write(
        #"{"name": "kit"}"#, to: userRoot.appendingPathComponent("plugins/kit/plugin.json"))
      try Fixture.write(
        #"{"name": "kit"}"#, to: orbe.appendingPathComponent("plugins/kit/plugin.json"))
      try Fixture.write(
        #"{"name": "lint"}"#, to: orbe.appendingPathComponent("plugins/lint/plugin.json"))
    }
    defer { env.store.close() }
    let model = try controller(env).model
    XCTAssertEqual(model.state, .untrusted)
    let replaces = Dictionary(
      uniqueKeysWithValues: model.plugins.items.map { ($0.name.text, $0.replacesUser) })
    XCTAssertEqual(replaces, ["kit": true, "lint": false])
  }

  /// ユーザー層どうしの MCP サーバー名の衝突があっても、同名のサーバーを持つだけの未信頼リポジトリのプラグインには
  /// 衝突中の印を付けない。
  func testUserLayerCollisionDoesNotMarkUntrustedRepositoryPlugin() throws {
    let env = try HarnessPluginsTestEnv.make { userRoot, orbe in
      for name in ["alpha", "beta"] {
        try Fixture.mcp(
          in: userRoot.appendingPathComponent("plugins/\(name)"),
          #"{"mcpServers": {"search": {"command": "\#(name)"}}}"#)
      }
      try Fixture.mcp(
        in: orbe.appendingPathComponent("plugins/remote"),
        #"{"mcpServers": {"search": {"command": "remote"}}}"#)
    }
    defer { env.store.close() }
    let model = try controller(env).model
    XCTAssertEqual(model.state, .untrusted)
    let card = try XCTUnwrap(model.plugins.items.first { $0.name.text == "remote" })
    let servers = try XCTUnwrap(card.items).mcpServers.items
    XCTAssertEqual(servers.map(\.name.text), ["search"])
    XCTAssertEqual(servers.map(\.isConflicted), [false])
  }

  /// 対象リポジトリを解決できない開封では、信頼の付与も取消も受け付けない。
  func testUnresolvedTargetRejectsTrustOperations() throws {
    let env = try HarnessPluginsTestEnv.make(resolvesTarget: false)
    defer { env.store.close() }
    let ctrl = try controller(env)
    XCTAssertEqual(ctrl.model.state, .unresolved)
    XCTAssertEqual(
      env.palette.render.hint,
      env.palette.localization.string(.settingsHarnessRepoTrustHintBack))

    env.palette.render.onActivate()
    env.palette.render.onDelete()
    XCTAssertTrue(env.store.snapshot().extensions.trustedRepositories.isEmpty)
    XCTAssertNil(ctrl.errorMessage)
  }
}
