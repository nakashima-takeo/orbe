import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  private typealias Step = (label: String, action: () -> Void)

  func testSettingsPaletteHarnessPluginRegistration() throws {
    let fixture = try HarnessExtensionShotFixture.make(name: "flow-harness-plugin-registration")
    defer { fixture.store.close() }
    let context = fixture.context
    let settings = makeHarnessFlowPalette(context: context)
    let entryIdx = try scannedRootIndex(.harnessPlugins, in: settings)
    let remote = try pluginMarketplace()
    let stage = NSSize(width: 560, height: 640)
    settings.render.selected = entryIdx
    settings.render.onActivate()
    let plugins = try XCTUnwrap(settings.activeSubpalette as? HarnessPluginsSubpaletteController)
    selectRow(plugins.listRows.firstIndex(of: .register), in: settings)
    settings.render.onActivate()

    try flow(
      "settings_palette_harness_plugin_registration", size: stage,
      render: { jaPaletteSnapshot(settings.render, canvas: stage) },
      appearances: [true, false],
      steps: registrationSteps(plugins, in: settings, from: remote)
        + registeredDetailSteps(plugins, in: settings, from: remote))
    settings.settleSubpalette()
  }

  private func registrationSteps(
    _ plugins: HarnessPluginsSubpaletteController, in settings: SettingsPaletteModel,
    from remote: HarnessPluginRemoteFixture
  ) -> [Step] {
    [
      ("input", {}),
      (
        "unsupported_url",
        {
          self.typeQuery("http://github.com/acme/market", in: settings)
          settings.render.onActivate()
        }
      ),
      (
        "fetching",
        {
          self.typeQuery(remote.url, in: settings)
          self.hold(remote)
          settings.render.onActivate()
          pumpMain(until: { remote.connections == 1 }, "取得の開始")
        }
      ),
      (
        "selection",
        {
          self.release(remote)
          pumpMain(until: { plugins.page == .selection }, "項目の一覧")
        }
      ),
      ("selected", { settings.render.onActivate() }),
      (
        "registered",
        {
          settings.render.selected = 0
          settings.render.onActivate()
          pumpMain(until: { plugins.page == .list }, "登録の完了")
        }
      ),
    ]
  }

  private func registeredDetailSteps(
    _ plugins: HarnessPluginsSubpaletteController, in settings: SettingsPaletteModel,
    from remote: HarnessPluginRemoteFixture
  ) -> [Step] {
    let activate = { (row: HarnessPluginRows.DetailRowKind) in
      self.selectRow(plugins.detailRows.firstIndex(of: row), in: settings)
      settings.render.onActivate()
    }
    return [
      ("detail_github", { settings.render.onActivate() }),
      (
        "detail_up_to_date",
        {
          activate(.update)
          pumpMain(
            until: { settings.render.rows.contains { $0.detail?.hasPrefix("最新") == true } }, "更新の完了"
          )
        }
      ),
      (
        "detail_update_failed",
        {
          self.refuse(remote)
          activate(.update)
          pumpMain(until: { plugins.detailRows.contains(.updateFailure) }, "失敗の表示")
        }
      ),
      (
        "detail_local",
        {
          settings.render.onEscape()
          self.selectRow(plugins.listRows.firstIndex(of: .plugin("release-kit")), in: settings)
          settings.render.onActivate()
        }
      ),
    ]
  }

  private func hold(_ remote: HarnessPluginRemoteFixture) {
    XCTAssertNoThrow(try remote.holdConnections())
  }

  private func release(_ remote: HarnessPluginRemoteFixture) {
    XCTAssertNoThrow(try remote.releaseConnections())
  }

  private func refuse(_ remote: HarnessPluginRemoteFixture) {
    XCTAssertNoThrow(try remote.refuseConnections("ERROR: Repository not found."))
  }

  private func pluginMarketplace() throws -> HarnessPluginRemoteFixture {
    let remote = try HarnessPluginRemoteFixture("acme/market")
    for name in ["sales", "legal"] { try remote.skill("draft", in: name) }
    try remote.marketplace(
      """
      {"name":"acme","plugins":[
        {"name":"gone","source":"./gone","description":"廃止した資料"},
        {"name":"analytics","source":{"source":"github","repo":"acme-labs/analytics-toolkit"}},
        {"name":"sales","source":"./sales",
          "description":"商談の準備から提案書の下書き、受注後の引き継ぎまで、営業の作業をまとめて扱う"},
        {"name":"legal","source":"./legal","description":"契約書の確認"}
      ]}
      """)
    remote.publish()
    return remote
  }
}
