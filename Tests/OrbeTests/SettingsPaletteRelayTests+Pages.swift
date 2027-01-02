import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SettingsPaletteRelayTests {
  func testAMissingRelayIsReplacedWithOneAuthorization() throws {
    let settings = try makeSettings(registeredBy: .relay)
    settings.cloudflare.workers = []
    settings.relay.refusal = .init(status: 404)
    settings.mac.network.change()
    pumpMain(until: { settings.mac.access.status == .relay(.missing) })
    try settings.activate("中継サーバー")
    XCTAssertEqual(
      settings.selected?.detail?.hasPrefix(
        "新しい中継サーバーを設置します。デバイスの登録はすべて削除されるため、登録し直してください。"), true)
    settings.palette.render.onActivate()
    XCTAssertEqual(
      settings.labels.first,
      "ブラウザーで、Cloudflare の許可を待っています。「Example」だけを選択して許可し、この画面に戻ってください。")
    settings.relay.refusal = nil
    try RelaySettings.answerAuthorization()
    settings.wait(for: "登録の情報をコピー")
    XCTAssertEqual(
      settings.labels,
      [
        "中継サーバーが Cloudflare から削除されていたため、新しく設置しました。デバイスを登録し直してください。",
        "登録の情報をコピー",
      ])
    XCTAssertEqual(settings.mac.access.devices.count, 0)
    settings.palette.render.onEscape()
    try settings.activate("中継サーバー")
    XCTAssertEqual(settings.labels, ["もう一度設置", "削除"])
  }

  func testAMissingRelayIsToldWhereItIsSetUpAgain() throws {
    let settings = try makeSettings(registeredBy: .relay)
    try settings.saveRelay(programHash: Data([1]))
    settings.relay.refusal = .init(status: 404)
    settings.mac.network.change()
    pumpMain(until: { settings.mac.access.status == .relay(.missing) })
    XCTAssertEqual(settings.row("中継サーバー")?.detail, "Example")
    try settings.activate("中継サーバー")
    XCTAssertEqual(
      settings.labels,
      ["中継サーバーが見つかりません。Cloudflare の画面で削除された可能性があります。", "もう一度設置", "削除"])
    XCTAssertEqual(settings.palette.render.rows.first?.failure, true)
    XCTAssertEqual(settings.selected?.label, "もう一度設置")
    XCTAssertEqual(settings.palette.render.caption, "Example\n\(RelaySettings.url)")

    settings.relay.refusal = nil
    settings.mac.network.change()
    pumpMain(until: { settings.labels == ["もう一度設置", "削除"] }, "\(settings.labels)")
    XCTAssertEqual(settings.selected?.label, "もう一度設置")
    XCTAssertEqual(
      settings.palette.render.caption, "Example\n\(RelaySettings.url)\n新しいプログラムがあります")
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.row("中継サーバー")?.detail, "Example・新しいプログラムがあります")
  }

  func testTheRelayIsUpdatedMovedAndDeletedFromItsPage() throws {
    let settings = try makeSettings(registeredBy: .relay)
    try settings.saveRelay(programHash: Data([1]))
    XCTAssertEqual(settings.row("中継サーバー")?.detail, "Example・新しいプログラムがあります")
    try settings.activate("中継サーバー")
    XCTAssertEqual(settings.labels, ["もう一度設置", "削除"])
    XCTAssertEqual(settings.selected?.label, "もう一度設置")
    XCTAssertEqual(
      settings.palette.render.caption, "Example\n\(RelaySettings.url)\n新しいプログラムがあります")

    settings.palette.render.onActivate()
    XCTAssertEqual(settings.selected?.label, "ブラウザーをもう一度開く")
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.selected?.label, "もう一度設置", "許可の受け取りをやめて、中継の画面に残る")
    settings.palette.render.onActivate()
    try RelaySettings.answerAuthorization()
    settings.wait(for: "削除")
    XCTAssertEqual(
      settings.palette.render.caption,
      "中継サーバーのプログラムを置き換えました。\nExample\n\(RelaySettings.url)")

    settings.cloudflare.subdomain = "renamed"
    try settings.activate("もう一度設置")
    try RelaySettings.answerAuthorization()
    settings.wait(for: "登録の情報をコピー")
    XCTAssertEqual(
      settings.labels,
      ["中継サーバーの URL が変わりました。" + Self.rescan, "登録の情報をコピー"])
    XCTAssertEqual(
      settings.mac.access.registrationInfo?.endpoint.text,
      "https://orbe-relay-0123456789abcdef.renamed.workers.dev")
    XCTAssertEqual(settings.mac.access.devices.count, 1)
    settings.palette.render.onEscape()

    try settings.activate("中継サーバー")
    try settings.activate("削除")
    try RelaySettings.answerAuthorization()
    settings.wait(for: "デバイスを登録")
    XCTAssertEqual(settings.palette.render.caption, "中継サーバーを削除しました。")
    XCTAssertEqual(
      settings.labels, ["接続を受け付ける  オン", "デバイスを登録", "接続方法  Cloudflare", "通知の鍵"])
    XCTAssertEqual(settings.row("デバイスを登録")?.detail, Self.permission)
  }

  func testOnlyTheInfoOnThisMacIsDeletedWhenTheAccountIsLost() throws {
    let settings = try makeSettings(registeredBy: .relay)
    settings.cloudflare.accounts = [.init(id: "other", name: "Other")]
    try settings.activate("中継サーバー")
    try settings.activate("削除")
    try RelaySettings.answerAuthorization()
    settings.wait(for: "再試行")
    XCTAssertEqual(
      settings.labels,
      [
        "「Example」が許可されなかったため、変更しませんでした。許可の画面で、このアカウントを選択してください。",
        "再試行", "この Mac の情報だけを削除",
      ])
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.selected?.label, "削除")
    settings.palette.render.onActivate()
    try RelaySettings.answerAuthorization()
    settings.wait(for: "再試行")
    try settings.activate("この Mac の情報だけを削除")
    XCTAssertNil(settings.mac.access.relay)
    XCTAssertEqual(settings.mac.access.devices.count, 0)
    XCTAssertEqual(
      settings.labels, ["接続を受け付ける  オン", "デバイスを登録", "接続方法  Cloudflare", "通知の鍵"])
  }

  func testChangingTheRouteKeepsTheDevicesAndShowsTheCode() throws {
    let settings = try makeSettings(registeredBy: .tailscale)
    let port = try XCTUnwrap(settings.mac.port)
    XCTAssertNil(settings.row("接続を受け付ける  オン")?.detail, "状態を 2 つの行に出す")
    XCTAssertEqual(
      settings.row("接続方法  Tailscale")?.detail, "Tailscale で待ち受け中（ポート \(port)）")
    try settings.activate("接続方法  Tailscale")
    XCTAssertEqual(
      settings.labels,
      [
        "Cloudflare を使用した接続に変更します。"
          + "登録はそのまま使えます。変更した後に表示する QR コードを、登録したデバイスで読み取ってください。",
        "変更", "キャンセル",
      ])
    XCTAssertEqual(settings.selected?.detail, Self.permission)
    settings.palette.render.onActivate()
    XCTAssertEqual(settings.labels, [Self.authorizing, "ブラウザーをもう一度開く"])
    settings.palette.render.onEscape()
    XCTAssertEqual(settings.selected?.label, "変更")
    XCTAssertEqual(settings.mac.access.contents?.route, .tailscale)

    settings.palette.render.onActivate()
    try RelaySettings.answerAuthorization()
    settings.wait(for: "登録の情報をコピー")
    XCTAssertEqual(settings.labels, [Self.installed + Self.rescan, "登録の情報をコピー"])
    XCTAssertEqual(settings.mac.access.contents?.route, .relay)
    XCTAssertEqual(settings.mac.access.devices.count, 1)

    settings.palette.render.onEscape()
    try settings.activate("接続方法  Cloudflare")
    settings.palette.render.onActivate()
    settings.wait(for: "登録の情報をコピー")
    XCTAssertEqual(settings.labels, [Self.rescan, "登録の情報をコピー"])
    XCTAssertEqual(settings.mac.access.contents?.route, .tailscale)
  }

  func testWithoutDevicesTheRouteChangesInPlace() throws {
    let settings = try makeSettings(registeredBy: .tailscale)
    settings.mac.access.remove(settings.mac.access.devices[0].deviceKey)
    try settings.activate("接続方法  Tailscale")
    XCTAssertEqual(settings.selected?.label, "接続方法  Cloudflare")
    XCTAssertEqual(settings.row("デバイスを登録")?.detail, Self.permission)
    XCTAssertEqual(TestIsolation.openedExternally.count, 0)
  }

  func testARouteThatIsNotSavedStays() throws {
    let settings = try makeSettings(registeredBy: .relay)
    try settings.activate("接続方法  Cloudflare")
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
    settings.palette.render.onActivate()
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
    XCTAssertEqual(settings.palette.render.rows.first?.failure, true)
    XCTAssertEqual(settings.selected?.label, "変更")
    XCTAssertEqual(settings.mac.access.contents?.route, .relay)
  }

  func testAnAuthorizationThatRemainsIsToldOnEveryPage() throws {
    let settings = try makeSettings()
    settings.cloudflare.faults[.revoke] = Array(repeating: .refused(500), count: 4)
    settings.open()
    try settings.activate("デバイスを登録")
    try RelaySettings.answerAuthorization()
    settings.wait(for: "登録の情報をコピー")
    settings.waitUntilRevocationIsGivenUp()
    let notRevoked =
      "Cloudflare の許可を取り消せませんでした。"
      + "Cloudflare の「接続済みアプリケーション」（Connected Applications）で、Orbe の許可を取り消してください。"
      + "取り消さなくても、許可は 1 時間で切れます。"
    XCTAssertEqual(
      settings.labels,
      [Self.installed, notRevoked, "登録の情報をコピー", "「接続済みアプリケーション」を開く"])
    settings.palette.render.onEscape()
    XCTAssertEqual(Array(settings.labels.prefix(2)), [notRevoked, "「接続済みアプリケーション」を開く"])
    XCTAssertEqual(settings.selected?.label, "デバイスを登録")
  }

  func testADeviceThatKeepsFailingIsMarked() throws {
    let settings = try makeSettings(registeredBy: .tailscale)
    let device = settings.mac.access.devices[0]
    let peers = settings.mac.access.expectedPeers
    while !settings.mac.access.hasRepeatedFailures(device) {
      _ = peers.record(.mismatched, of: device.linkSecret.registrationId)
    }
    settings.mac.access.notify()
    XCTAssertEqual(settings.row(device.name)?.detail, "接続の失敗が続いています")
    XCTAssertEqual(settings.row(device.name)?.failure, true)
  }
}
